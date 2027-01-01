"""Convert the pinned EMAGE checkpoints locally. No network or remote Python.

Run with a checkout of haiyangliu0/emage_audio b04466b83bdebd656844a2c416797d3131e34ede.
Requires NumPy, PyTorch (weights_only), ONNX, ONNX Runtime.
Only the trained body audio path and upper/finger decoders are shipped.
The first four neutral pose hints for a 64-frame segment are constant.
"""
import argparse
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
import onnx
from onnx import helper as H, numpy_helper as NH, TensorProto as T
import onnxruntime as ort
import torch
from torch.nn import functional as F


SHA = {"": "09c98da6f13445b8a1de1a82cc66cc0582026eb6d1aacdf278f03ef9b665a37a",
       "upper": "fe2f67701f9fc63c7f1bb0857d37dec3a6cdb082e2fe92b4556d1f9cc70afb88",
       "hands": "72872387623e13c45dea2307d61b029506fd08f5b0eb0824600fc138ad0290fb"}


def read(root, part):
    folder = root / "emage_vq" / part if part else root
    path = folder / "pytorch_model.bin"
    with path.open("rb") as fp:
        digest = sha256()
        while block := fp.read(1 << 20):
            digest.update(block)
        if digest.hexdigest() != SHA[part]:
            raise ValueError(f"Unexpected weights: {path}")
        fp.seek(0)
        return torch.load(fp, map_location="cpu", weights_only=True)


def seed(s):
    """Evaluate unchanged motion conditioning with speaker zero, no history."""
    x = s["mask_embedding"].expand(1, 64, 337).clone()
    x[:, :4, :330] = torch.tensor([1, 0, 0, 0, 1, 0]).repeat(55)
    x[:, :4, 330:] = 0
    x = x.transpose(1, 2)

    def pair(name):
        return s[name + ".weight"], s[name + ".bias"]

    def conv(t, name):
        return F.conv1d(t, *pair("motion_encoder.main." + name), padding=1)

    for stage in [0, 3, 6]:
        x = F.leaky_relu(conv(x, str(stage)), .2)
        key = f"{stage + 2}.model."
        x = x + conv(F.leaky_relu(conv(x, key + "0"), .2), key + "2")
    x = F.leaky_relu(F.linear(x.transpose(1, 2), *pair("bodyhints_body.fc1")), .1)
    x = F.linear(F.linear(x, *pair("bodyhints_body.fc2")), *pair("moton_proj"))
    position = s["position_embeddings.pe"][:, :64]
    speaker = s["speaker_embedding_body.weight"]
    layer = torch.nn.TransformerEncoderLayer(768, 4, 1536, batch_first=True).eval()
    prefix = "motion_self_encoder.layers.0."
    layer.load_state_dict({k[len(prefix):]: v for k, v in s.items() if k.startswith(prefix)})
    return layer(x + position + speaker) + speaker + position


class Graph:
    """Fixed-shape graph with per-channel INT8 projections and folded BatchNorm."""
    def __init__(self, quantized):
        self.packed = quantized
        self.weights = []
        self.ops = []

    def data(self, value):
        key = f"w{len(self.weights)}"
        self.weights.append(NH.from_array(np.asarray(value), key))
        return key

    def node(self, op, *sources, out=None, **attrs):
        dst = out or f"t{len(self.ops)}"
        self.ops.append(H.make_node(op, list(sources), [dst], **attrs))
        return dst

    def dense(self, x, w, b):
        if self.packed:
            gains = w.abs().amax(dim=1).clamp_min(1e-12) / 127
            q = torch.round(w / gains[:, None]).to(torch.int8)
            audio = [f"dyn{len(self.ops)}_{suffix}" for suffix in ("q", "scale", "zero")]
            self.ops.append(H.make_node("DynamicQuantizeLinear", [x], audio))
            y = self.node("MatMulInteger", audio[0], self.data(q.T), audio[2], self.data(np.int8(0)))
            scale = self.node("Mul", audio[1], self.data(gains))
            y = self.node("Mul", self.node("Cast", y, to=T.FLOAT), scale)
        else:
            y = self.node("MatMul", x, self.data(w.T))
        return self.node("Add", y, self.data(b))

    def linear(self, x, name):
        return self.dense(x, self.s[name + ".weight"], self.s[name + ".bias"])

    def mlp(self, x, name):
        hidden = self.node("LeakyRelu", self.linear(x, name + ".fc1"), alpha=.1)
        return self.linear(hidden, name + ".fc2")

    def conv(self, x, name, bn=None, step=1, pad=1):
        w, b = self.s[name + ".weight"], self.s[name + ".bias"]
        if bn:
            gain = self.s[bn + ".weight"] / torch.sqrt(self.s[bn + ".running_var"] + 1e-5)
            w, b = w * gain[:, None, None], (b - self.s[bn + ".running_mean"]) * gain + self.s[bn + ".bias"]
        kernel = self.node("Cast", self.data(w.half()), to=T.FLOAT) if self.packed else self.data(w)
        return self.node("Conv", x, kernel, self.data(b), strides=[step], pads=[pad, pad])

    def reshape(self, x, *shape):
        return self.node("Reshape", x, self.data(np.array(shape, np.int64)))

    def features(self):
        x = self.reshape("audio", 1, 1, 34133)
        for i, (step, pad) in enumerate([(5, 1600), (6, 0), (1, 7), (6, 0), (1, 7), (3, 0)]):
            prefix = f"audio_encoder_body.feat_extractor.{i}."
            y = self.conv(x, prefix + "conv1", prefix + "bn1", step, pad)
            y = self.conv(self.node("LeakyRelu", y, alpha=.01), prefix + "conv2", prefix + "bn2", pad=7)
            if step > 1:
                x = self.conv(x, prefix + "downsample.0", prefix + "downsample.1", step, pad)
            x = self.node("LeakyRelu", self.node("Add", x, y), alpha=.01)
        return self.linear(self.node("Transpose", x, perm=[0, 2, 1]), "audio_body_motion_proj")

    def refine(self, x, memory, prefix):
        """Four attention heads with post-residual normalization."""
        def norm(x, y, i):
            name = f"{prefix}.norm{i}"
            return self.node("LayerNormalization", self.node("Add", x, y),
                             self.data(self.s[name + ".weight"]), self.data(self.s[name + ".bias"]),
                             axis=-1, epsilon=1e-5)

        for i, mode in enumerate(["self_attn", "multihead_attn"], 1):
            base = prefix + "." + mode
            context = x if i == 1 else memory
            qkv = []
            for j, src in enumerate([x, context, context]):
                w = self.s[base + ".in_proj_weight"].chunk(3)[j]
                b = self.s[base + ".in_proj_bias"].chunk(3)[j]
                t = self.reshape(self.dense(src, w, b), 1, 64, 4, 192)
                qkv.append(self.node("Transpose", t, perm=[0, 2, 3, 1] if j == 1 else [0, 2, 1, 3]))
            q, k, v = qkv
            score = self.node("Mul", self.node("MatMul", q, k), self.data(np.float32(192**-.5)))
            mix = self.node("MatMul", self.node("Softmax", score, axis=-1), v)
            flat = self.reshape(self.node("Transpose", mix, perm=[0, 2, 1, 3]), 1, 64, 768)
            x = norm(x, self.linear(flat, base + ".out_proj"), i)
        hidden = self.node("Relu", self.linear(x, prefix + ".linear1"))
        return norm(x, self.linear(hidden, prefix + ".linear2"), 3)

    def unpack(self, scores, part):
        token = self.node("ArgMax", scores, axis=2, keepdims=0)
        latent = self.node("Gather", self.data(self.s["quantizer.embedding.weight"]), token, axis=0)
        x = self.node("Transpose", latent, perm=[0, 2, 1])
        for i in [0, 1]:
            base = f"decoder.main.{i}.model."
            h = self.node("LeakyRelu", self.conv(x, base + "0"), alpha=.2)
            x = self.node("Add", x, self.conv(h, base + "2"))
        for i in [2, 4]:
            x = self.node("LeakyRelu", self.conv(x, f"decoder.main.{i}"), alpha=.2)
        self.node("Transpose", self.conv(x, "decoder.main.6"), perm=[0, 2, 1], out=part)

    def save(self, root, destination):
        self.s = read(root, "")
        speaker = self.data(self.s["speaker_embedding_body.weight"])
        initial = self.data(seed(self.s))
        memory = self.features()
        x = initial
        for i in range(8):
            x = self.refine(x, memory, f"audio_motion_cross_attn.layers.{i}")
        x = self.node("Add", initial, x)
        upper, hands, lower = [self.mlp(x, "motion2latent_" + k) for k in ("upper", "hands", "lower")]
        logits = {}
        for part, own, other in (("upper", upper, hands), ("hands", hands, upper)):
            refined = self.refine(self.node("Add", own, speaker), self.node("Add", other, lower),
                                  "body_motion_decoder_" + part + ".layers.0")
            projected = self.linear(self.node("Add", own, refined), "motion_out_proj_" + part)
            logits[part] = self.mlp(projected, "motion_cls_" + part)
        for part, values in logits.items():
            self.s = read(root, part)
            self.unpack(values, part)

        graph = H.make_graph(self.ops, "EMAGE-Gesture",
                             [H.make_tensor_value_info("audio", T.FLOAT, [1, 34133])],
                             [H.make_tensor_value_info("upper", T.FLOAT, [1, 64, 78]),
                              H.make_tensor_value_info("hands", T.FLOAT, [1, 64, 180])], self.weights)
        model = H.make_model(graph, producer_name="Xythera", opset_imports=[H.make_opsetid("", 17)], ir_version=9)
        onnx.checker.check_model(model)
        onnx.save(model, destination)


def profile(path, probes):
    ort.disable_telemetry_events()
    opt = ort.SessionOptions()
    opt.intra_op_num_threads = 2
    net = ort.InferenceSession(str(path), opt, providers=["CPUExecutionProvider"])
    return [net.run(None, {"audio": source}) for source in probes]


def rotation_rows(values):
    # The VQ decoder emits an unnormalized pair of matrix rows for each
    # joint. Euclidean error in those rows would depend on their magnitudes.
    axes = values.reshape(64, -1, 6).astype(np.float64)
    x, y = np.split(axes, 2, axis=-1)
    x = x / np.linalg.norm(x, axis=-1, keepdims=True)
    z = np.cross(x, y)
    z /= np.linalg.norm(z, axis=-1, keepdims=True)
    result = np.stack((x, np.cross(z, x), z), axis=-2)
    if not np.isfinite(result).all():
        raise ValueError("Invalid EMAGE joint basis")
    return result


@torch.no_grad()
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] /
                        "App" / "CompanionAssets" / "EMAGE" / "emage.onnx")
    parser.add_argument("--check", action="store_true", help="Compare to a full-precision export")
    args = parser.parse_args()
    torch.set_num_threads(3)
    target = args.output
    target.parent.mkdir(exist_ok=True, parents=True)
    probes = [np.zeros((1, 34133), np.float32), np.random.default_rng(7).normal(0, .04, (1, 34133)).astype(np.float32)]
    with TemporaryDirectory() as folder:
        tmp = Path(folder)
        Graph(True).save(args.source, tmp / "packed.onnx")
        results = profile(tmp / "packed.onnx", probes)
        for a, b in zip(*results):
            if np.allclose(rotation_rows(a), rotation_rows(b)):
                raise ValueError("EMAGE lost all sensitivity to the audio input")
        if args.check:
            Graph(False).save(args.source, tmp / "reference.onnx")
            reference = profile(tmp / "reference.onnx", probes)
            for probe, a, b in zip(("silence", "noise"), results, reference):
                for area, x, y in zip(("upper", "hands"), a, b):
                    trace = (rotation_rows(x) * rotation_rows(y)).sum(axis=(-1,-2))
                    angles = np.degrees(np.arccos(np.clip((trace - 1) / 2, -1, 1)))
                    print(probe, area, "mean / peak degrees against FP32", angles.mean(), angles.max())
                    if angles.mean() > 3:
                        raise ValueError("Excessive quantization loss")
        (tmp / "packed.onnx").replace(target)
        print(target, target.stat().st_size, sha256(target.read_bytes()).hexdigest())


if __name__ == "__main__":
    main()
