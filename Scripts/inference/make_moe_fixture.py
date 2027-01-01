"""Build a deterministic, untrained Qwen3MoE GGUF for numeric decoder tests.

Usage: python3 make_moe_fixture.py /tmp/qwen3moe-fixture.gguf

No external files or packages are required. Token IDs 0...255 are literal
bytes, followed by the control tokens EOS, BOS and PAD. The model is useful
only for comparing the same forward pass in two implementations.
"""
import argparse
import hashlib
import math
import random
import struct
from pathlib import Path


# GGUF v3 metadata types. Tensor types belong to a separate ggml enum.
UINT32, INT32, FLOAT32, BOOL, STRING, ARRAY = 4, 5, 6, 7, 8, 9
GGML_F32 = 0
ALIGNMENT = 32
WIDTH, HEADS, KV_HEADS = 64, 4, 2
HEAD_DIM = WIDTH // HEADS
LAYERS, EXPERTS, ACTIVE, FFN = 2, 4, 2, 96


def string(text):
    raw = text.encode("utf-8")
    return struct.pack("<Q", len(raw)) + raw


def encode(kind, value):
    if kind == STRING:
        return string(value)
    if kind == ARRAY:
        subtype, items = value
        return struct.pack("<IQ", subtype, len(items)) + b"".join(encode(subtype, x) for x in items)
    return struct.pack({UINT32: "<I", INT32: "<i", FLOAT32: "<f", BOOL: "<?"}[kind], value)


def vocabulary():
    # Standard reversible GPT-2 byte-to-Unicode alphabet, ordered by byte ID.
    alphabet = []
    replacement = 256
    for byte in range(256):
        if 33 <= byte <= 126 or 161 <= byte <= 172 or 174 <= byte <= 255:
            alphabet.append(chr(byte))
        else:
            alphabet.append(chr(replacement))
            replacement += 1
    return alphabet + ["<|im_end|>", "<|im_start|>", "<|endoftext|>"]


def metadata(tokens):
    yield "general.architecture", STRING, "qwen3moe"
    yield "general.name", STRING, "Synthetic Qwen3MoE decoder parity fixture (untrained)"
    yield "general.alignment", UINT32, ALIGNMENT
    yield "general.file_type", UINT32, 0
    for key, value in {
        "context_length": 1024,
        "block_count": LAYERS,
        "embedding_length": WIDTH,
        "feed_forward_length": FFN,
        "expert_feed_forward_length": FFN,
        "expert_count": EXPERTS,
        "expert_used_count": ACTIVE,
        "attention.head_count": HEADS,
        "attention.head_count_kv": KV_HEADS,
        "attention.key_length": HEAD_DIM,
        "attention.value_length": HEAD_DIM,
        "rope.dimension_count": HEAD_DIM,
        "vocab_size": len(tokens),
    }.items():
        yield "qwen3moe." + key, UINT32, value
    yield "qwen3moe.attention.layer_norm_rms_epsilon", FLOAT32, 1e-6
    yield "qwen3moe.rope.freq_base", FLOAT32, 1_000_000.0
    yield "tokenizer.ggml.model", STRING, "gpt2"
    yield "tokenizer.ggml.pre", STRING, "qwen2"
    yield "tokenizer.ggml.tokens", ARRAY, (STRING, tokens)
    yield "tokenizer.ggml.merges", ARRAY, (STRING, [])
    yield "tokenizer.ggml.token_type", ARRAY, (INT32, [1] * 256 + [3, 3, 3])
    for name, index in (("eos", 256), ("bos", 257), ("padding", 258)):
        yield f"tokenizer.ggml.{name}_token_id", UINT32, index
    yield "tokenizer.ggml.add_bos_token", BOOL, False
    yield "tokenizer.ggml.add_eos_token", BOOL, False


def tensors(vocab):
    # ggml dimensions are innermost first, experts occupy independent planes.
    yield "token_embd.weight", (WIDTH, vocab)
    yield "output_norm.weight", (WIDTH,)
    yield "output.weight", (WIDTH, vocab)
    for i in range(LAYERS):
        for name, shape in {
            "attn_norm": (WIDTH,),
            "attn_q": (WIDTH, HEADS * HEAD_DIM),
            "attn_k": (WIDTH, KV_HEADS * HEAD_DIM),
            "attn_v": (WIDTH, KV_HEADS * HEAD_DIM),
            "attn_q_norm": (HEAD_DIM,),
            "attn_k_norm": (HEAD_DIM,),
            "attn_output": (HEADS * HEAD_DIM, WIDTH),
            "ffn_norm": (WIDTH,),
            "ffn_gate_inp": (WIDTH, EXPERTS),
            "ffn_gate_exps": (WIDTH, FFN, EXPERTS),
            "ffn_up_exps": (WIDTH, FFN, EXPERTS),
            "ffn_down_exps": (FFN, WIDTH, EXPERTS),
        }.items():
            yield f"blk.{i}.{name}.weight", shape


def align(raw):
    raw.extend(bytes(-len(raw) % ALIGNMENT))


def fixture():
    rng = random.Random(20261216)
    tokens = vocabulary()
    entries = list(metadata(tokens))
    weights = list(tensors(len(tokens)))
    header = bytearray(struct.pack("<4sIQQ", b"GGUF", 3, len(weights), len(entries)))
    for key, kind, value in entries:
        header.extend(string(key) + struct.pack("<I", kind) + encode(kind, value))
    payload = bytearray()
    for name, shape in weights:
        header.extend(string(name) + struct.pack("<I", len(shape)))
        header.extend(struct.pack(f"<{len(shape)}QIQ", *shape, GGML_F32, len(payload)))
        # Nonidentical experts and nonuniform RMS gains make wrong routing,
        # transposition and missing normalization visible in the final logits.
        center, radius = (1.0, 0.10) if len(shape) == 1 else (0.0, 1.25 / math.sqrt(shape[0]))
        count = math.prod(shape)
        values = [center + radius * (2 * rng.random() - 1) for _ in range(count)]
        payload.extend(struct.pack(f"<{count}f", *values))
        align(payload)
    align(header)
    return header + payload


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New GGUF path outside the app bundle")
    path = parser.parse_args().output
    data = fixture()
    with path.open("xb") as output:
        output.write(data)
    print(path, len(data), "bytes", hashlib.sha256(data).hexdigest())
