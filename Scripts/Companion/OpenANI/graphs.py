"""Trace adapters for the original OpenANI-1 modules. Build-time only."""
import copy

import torch
from torch import nn
from torch.nn import functional as F

from openani import garment


class Attention(nn.Module):
    """Decompose batch-first, no-dropout MHA without fused SDPA or native MHA ops."""

    def __init__(self, original):
        super().__init__()
        if (not original.batch_first or not original._qkv_same_embed_dim
                or original.bias_k is not None or original.bias_v is not None
                or original.add_zero_attn or original.training):
            raise ValueError("Unexpected upstream attention configuration")
        self.heads = original.num_heads
        self.dim = original.head_dim
        self.width = original.embed_dim
        self.out = original.out_proj
        for name, weight, bias in zip("qkv", original.in_proj_weight.chunk(3), original.in_proj_bias.chunk(3)):
            self.register_buffer(name + "_w", weight.detach().contiguous())
            self.register_buffer(name + "_b", bias.detach().contiguous())

    def split(self, z, w, b):
        return F.linear(z, w, b).reshape(1, -1, self.heads, self.dim).transpose(1, 2)

    def forward(self, query, key, value, need_weights=False):
        q = self.split(query, self.q_w, self.q_b) * (self.dim ** -.5)
        k = self.split(key, self.k_w, self.k_b)
        v = self.split(value, self.v_w, self.v_b)
        score = torch.matmul(q, k.transpose(-2, -1))
        result = torch.matmul(torch.softmax(score, dim=-1), v)
        return self.out(result.transpose(1, 2).reshape(1, -1, self.width)), None


def decompose(original):
    module = copy.deepcopy(original).eval().requires_grad_(False)

    def replace(parent):
        for name, child in parent.named_children():
            if isinstance(child, nn.MultiheadAttention):
                setattr(parent, name, Attention(child))
            else:
                replace(child)

    replace(module)
    return module


def statistic(value, count=None, positive=False):
    t = torch.as_tensor(value, dtype=torch.float32).detach().contiguous()
    if ((count is not None and t.numel() != count) or not torch.isfinite(t).all()
            or (positive and not (t > 0).all())):
        raise ValueError(f"Invalid checkpoint statistic, expected {count} items")
    return t


class Flow(nn.Module):
    def __init__(self, model, stats, body_stats, face=False):
        super().__init__()
        self.net = model
        prefix = "face_" if face else ""
        channels = 52 if face else 370
        mel = stats if "mel_mean" in stats and "mel_std" in stats else body_stats
        self.register_buffer("mean", statistic(stats[prefix+"mean"], channels).reshape(1, 1, channels))
        self.register_buffer("std", statistic(stats[prefix+"std"], channels, True).reshape(1, 1, channels))
        self.register_buffer("mel_mean", statistic(mel["mel_mean"], 1).reshape(1, 1, 1))
        self.register_buffer("mel_std", statistic(mel["mel_std"], 1, True).reshape(1, 1, 1))

    def forward(self, x, t, history, mel, turn, remaining, style, gesture, cue, anchor,
                garment_profile=None, command=None):
        hist = (history - self.mean) / self.std
        audio = (mel - self.mel_mean) / self.mel_std
        worn = None if garment_profile is None else garment.describe(garment_profile)
        return self.net(x, t, hist, audio, turn, remaining, style, gesture, cue, anchor,
                        garment=worn, command=command)


class Decoder(nn.Module):
    def __init__(self, ae, stats):
        super().__init__()
        self.ae = ae
        self.register_buffer("mean", statistic(stats["mean"], 370).reshape(1, 1, 370))
        self.register_buffer("std", statistic(stats["std"], 370, True).reshape(1, 1, 370))
        self.register_buffer("latent_scale", statistic(stats["latent_std"], positive=True))

    def forward(self, history, latent):
        normalized = (history - self.mean) / self.std
        return self.ae.decode(normalized, latent * self.latent_scale) * self.std + self.mean


def modules(ae, body, face, stats, face_stats):
    return {
        "BodyFlow": Flow(body, stats, stats).eval(),
        "MotionDecoder": Decoder(ae, stats).eval(),
        "FaceFlow": Flow(face, face_stats, stats, face=True).eval()
    }


def examples(name, module, rest):
    generator = torch.Generator().manual_seed(971)
    body = name == "BodyFlow"
    dims = (1, 6, 32) if body else (1, 12, 52)
    history = rest if body else module.mean.expand(1, 4, -1).contiguous()
    for i in range(4):
        if name == "MotionDecoder":
            yield {"history": rest, "latent": torch.randn(1, 6, 32, generator=generator)}
            continue
        mel = (torch.randn(1, 80, 72, generator=generator) * module.mel_std + module.mel_mean
               if i < 2 else torch.full((1, 80, 72), -11.512925))
        def index(x):
            return torch.tensor([x], dtype=torch.int32)
        case = {
            "x": torch.randn(*dims, generator=generator), "t": torch.tensor([i / 4]),
            "history": history, "mel": mel, "turn": index(i),
            "remaining": torch.tensor([[.75 - i * .25, 1.]]),
            "style": index([18, 41, 54, 0][i] % module.net.condition.style.num_embeddings),
            "gesture": index(int(body and i == 1)), "cue": torch.tensor([[.15, .3]]),
            "anchor": torch.tensor([[.0, .0, .11, -.01]])
        }
        if body:
            profile = garment.none()
            if i == 1:
                profile[:, 4:14] = torch.tensor([-.3, .3, -.2, .2, .22, .22, .22, .22])
            case["garment"] = profile
            case["command"] = torch.tensor([[-.7, 0., -.2, 1., 1.]]) if i == 3 else torch.zeros(1, 5)
        yield case


@torch.no_grad()
def trace(name, original, rest):
    cases = list(examples(name, original, rest))
    wrapped = decompose(original)
    traced = torch.jit.trace(wrapped, tuple(cases[0].values()), check_trace=False)
    references = []
    for case in cases:
        args = tuple(case.values())
        reference = original(*args)
        torch.testing.assert_close(traced(*args), reference, atol=3e-5, rtol=3e-5)
        references.append((case, reference))
    return traced, references
