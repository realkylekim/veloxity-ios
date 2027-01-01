"""Export dense Llama/Qwen2/Qwen3 Safetensors as one stateful Core ML decoder."""
import argparse
import hashlib
import json
import tempfile
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from gguf import GGUFReader
from transformers import AutoModelForCausalLM


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def check_pair(source, gguf, config):
    """Bind the whole GGUF including BPE merges, special IDs and template."""
    reader = GGUFReader(gguf)
    fields = reader.fields
    arch = config["model_type"]
    expected = {
        "general.architecture": arch,
        f"{arch}.block_count": config["num_hidden_layers"],
        f"{arch}.embedding_length": config["hidden_size"],
        f"{arch}.attention.head_count": config["num_attention_heads"],
        f"{arch}.attention.head_count_kv": config["num_key_value_heads"],
        "tokenizer.ggml.eos_token_id": config["eos_token_id"],
    }
    for key, value in expected.items():
        if fields[key].contents() not in (value if isinstance(value, list) else [value]):
            raise ValueError(f"Incompatible GGUF property {key}")
    tokenizer = json.loads((source / "tokenizer.json").read_text())
    vocab = tokenizer["model"]["vocab"].copy()
    vocab.update({t["content"]: t["id"] for t in tokenizer["added_tokens"]})
    tokens = fields["tokenizer.ggml.tokens"].contents()
    # Some Qwen vocabularies contain trailing reserved slots with no BPE entry.
    if len(tokens) != config["vocab_size"] or any(tokens[i] != token for token, i in vocab.items()):
        raise ValueError("GGUF token IDs differ from the source")
    merges = [" ".join(x) if isinstance(x, list) else x for x in tokenizer["model"]["merges"]]
    if fields["tokenizer.ggml.merges"].contents() != merges:
        raise ValueError("GGUF BPE merge order differs from the source")
    template = json.loads((source / "tokenizer_config.json").read_text()).get("chat_template")
    if not template and (source / "chat_template.jinja").exists():
        template = (source / "chat_template.jinja").read_text()
    if not template or fields["tokenizer.chat_template"].contents() != template:
        raise ValueError("GGUF chat template differs from the source")
    return digest(gguf)


class Decoder(torch.nn.Module):
    def __init__(self, model, capacity):
        super().__init__()
        c = model.config
        self.heads = c.num_attention_heads
        self.kv = c.num_key_value_heads
        self.width = getattr(c, "head_dim", None) or c.hidden_size // self.heads
        self.groups = self.heads // self.kv
        if self.heads % self.kv or self.width % 2:
            raise ValueError("Unsupported GQA or RoPE dimensions")
        self.transformer = model.model
        self.lm_head = model.lm_head
        # Precompute position tables once from the original model's RoPE implementation.
        positions = torch.arange(capacity).unsqueeze(0)
        cos, sin = model.model.rotary_emb(torch.zeros(1, dtype=torch.float32), positions)
        self.register_buffer("cos", cos.unsqueeze(1))
        self.register_buffer("sin", sin.unsqueeze(1))
        self.cache_shape = (1, self.kv, capacity, self.width)
        self.state_names = []
        for index in range(c.num_hidden_layers):
            for kind in ("key", "value"):
                name = f"{kind}{index}"
                self.register_buffer(name, torch.zeros(self.cache_shape, dtype=torch.float32))
                self.state_names.append(name)

    def rotate(self, x, cos, sin):
        a, b = x.chunk(2, dim=-1)
        return x * cos + torch.cat((-b, a), dim=-1) * sin

    def forward(self, input_ids, causal_mask):
        length = input_ids.shape[1]
        end = causal_mask.shape[-1]
        start = end - length
        x = self.transformer.embed_tokens(input_ids)
        cos, sin = self.cos[:, :, start:end], self.sin[:, :, start:end]
        # Pack GQA groups into the query axis. Only the small mask is tiled.
        mask = causal_mask.repeat(1, 1, self.groups, 1)
        for index, layer in enumerate(self.transformer.layers):
            attn = layer.self_attn
            norm = layer.input_layernorm(x)
            q = attn.q_proj(norm).view(1, length, self.heads, self.width)
            k = attn.k_proj(norm).view(1, length, self.kv, self.width)
            v = attn.v_proj(norm).view(1, length, self.kv, self.width)
            if hasattr(attn, "q_norm"):
                q, k = attn.q_norm(q), attn.k_norm(k)
            q = self.rotate(q.transpose(1, 2), cos, sin)
            k = self.rotate(k.transpose(1, 2), cos, sin)
            keys = getattr(self, f"key{index}")
            values = getattr(self, f"value{index}")
            keys[:, :, start:end, :] = k
            values[:, :, start:end, :] = v.transpose(1, 2)
            q = q.reshape(1, self.kv, -1, self.width) * (self.width ** -0.5)
            scores = torch.matmul(q, keys[:, :, :end, :].transpose(2,3))
            result = torch.matmul((scores + mask).softmax(-1), values[:, :, :end, :])
            result = result.view(1, self.heads, length, self.width).transpose(1, 2)
            x = x + attn.o_proj(result.reshape(1, length, self.heads * self.width))
            x = x + layer.mlp(layer.post_attention_layernorm(x))
        # Only project the final hidden vector, even on large prefill chunks.
        return self.lm_head(self.transformer.norm(x[:, -1:, :])).float()


@torch.no_grad()
def convert(source, gguf, output, capacity, batch, fp32_reductions=False):
    c = json.loads((source / "config.json").read_text())
    if c["model_type"] not in ("llama", "qwen2", "qwen3") or c.get("quantization_config"):
        raise ValueError("Expected uncompressed dense Llama, Qwen2 or Qwen3 Safetensors")
    scaling = c.get("rope_scaling") or {}
    if (c.get("use_sliding_window") or c.get("rope_interleaved") or
            scaling.get("rope_type", scaling.get("type", "default")) not in ("default", "llama3") or
            any(t != "full_attention" for t in (c.get("layer_types") or []))):
        raise ValueError("This format requires full attention and fixed RoPE frequencies")
    if not 2 <= batch <= 1024 or not max(batch, 512) <= capacity <= min(131072, c["max_position_embeddings"]):
        raise ValueError("Invalid shape limits")
    if output.exists():
        raise FileExistsError(output)
    gguf_sha = check_pair(source, gguf, c)
    model, loading = AutoModelForCausalLM.from_pretrained(
        source, local_files_only=True, use_safetensors=True, trust_remote_code=False,
        dtype=torch.float32, output_loading_info=True
    )
    if any(loading.values()):
        raise ValueError(f"Incomplete checkpoint {loading}")
    graph = Decoder(model.eval(), capacity).eval()
    trace = torch.jit.trace(graph, (torch.zeros(1, 2, dtype=torch.int32),
        torch.zeros(1, 1, 2, 5, dtype=torch.float32)), check_trace=False)
    q = ct.RangeDim(1, batch, default=1)
    k = ct.RangeDim(1, capacity, default=1)
    precision = ct.precision.FLOAT16
    if fp32_reductions:
        precision = ct.transform.FP16ComputePrecision(
            op_selector=lambda op: op.op_type not in ("pow", "reduce_mean", "rsqrt", "add")
        )
    decoder = ct.convert(
        trace, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18,
        inputs=[ct.TensorType(name="inputIds", shape=(1, q), dtype=np.int32),
                ct.TensorType(name="causalMask", shape=(1, 1, q, k), dtype=np.float16)],
        states=[ct.StateType(name=name, wrapped_type=ct.TensorType(shape=graph.cache_shape, dtype=np.float16))
                for name in graph.state_names],
        outputs=[ct.TensorType(name="logits", dtype=np.float32)],
        compute_precision=precision, skip_model_load=True,
    )
    decoder.user_defined_metadata["org.xythera.veloxity.gguf"] = gguf_sha
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as workspace:
        root = Path(workspace)
        decoder.save(str(root / "Decoder.mlpackage"))
        manifest = {
            "schema": 1, "gguf": gguf_sha, "architecture": c["model_type"],
            "context": capacity, "batch": batch, "vocabSize": c["vocab_size"],
            "layers": len(graph.state_names) // 2, "kvHeads": graph.kv, "headDim": graph.width,
            "precision": "fp16", "source": {path.name: digest(path) for path in sorted(source.iterdir())
                if path.name in ("config.json", "tokenizer.json", "tokenizer_config.json") or path.suffix == ".safetensors"},
            "files": {path.relative_to(root).as_posix(): digest(path) for path in sorted(root.rglob("*")) if path.is_file()},
        }
        if fp32_reductions:
            manifest.update(schema=0, precision="fp32-reductions")
        (root / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
        root.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("gguf", type=Path, help="Matching verified GGUF used by Veloxity for tokenization")
    parser.add_argument("output", type=Path)
    parser.add_argument("--context", type=int, required=True)
    parser.add_argument("--batch", type=int, default=64)
    parser.add_argument("--fp32-reductions", action="store_true", help="Non-installable mixed-precision experiment")
    args = parser.parse_args()
    torch.set_num_threads(4)
    convert(args.source, args.gguf, args.output, args.context, args.batch, args.fp32_reductions)
