#!/usr/bin/env python3
"""Export Llama2.c (.bin) or HuggingFace safetensors (e.g. SmolLM2-135M) to BloodPod BPLM v1."""
import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

BPLM_MAGIC = 0x4D4C5042  # "BPLM"
BPLM_VERSION = 1
FLAG_TIED_EMB = 1
FLAG_CHAT_MODE = 2
FLAG_ROPE_NEOX = 4
FLAG_QK_NORM = 8
HEADER_WORDS = 36
MAILBOX_MAGIC = 0x504D5250  # "PRMP"

_QUANT_C = r"""
#include <stdint.h>
#include <math.h>

static inline float bf16_to_f32(uint16_t b) {
    union { uint32_t u; float f; } v;
    v.u = ((uint32_t)b) << 16;
    return v.f;
}

static inline float f16_to_f32(uint16_t h) {
    uint32_t sign = ((uint32_t)(h & 0x8000)) << 16;
    uint32_t exp = (h >> 10) & 31;
    uint32_t mant = h & 1023;
    union { uint32_t u; float f; } v;
    if (exp == 0) {
        if (mant == 0) { v.u = sign; return v.f; }
        exp = 1;
        while ((mant & 1024) == 0) { mant <<= 1; exp--; }
        mant &= 1023;
        v.u = sign | ((exp + 112) << 23) | (mant << 13);
    } else if (exp == 31) {
        v.u = sign | 0x7f800000u | (mant << 13);
    } else {
        v.u = sign | ((exp + 112) << 23) | (mant << 13);
    }
    return v.f;
}

void quantize_q4(const void *src, uint32_t *dst, uint64_t n_elems, uint32_t gs, int dtype) {
    // dtype: 0=F32, 1=BF16, 2=F16
    uint64_t n_blocks = n_elems / gs;
    uint32_t pack = gs / 8;
    const float *sf = (const float *)src;
    const uint16_t *su = (const uint16_t *)src;
    uint32_t *out = dst;
    float buf[64];
    for (uint64_t b = 0; b < n_blocks; b++) {
        uint64_t base = b * gs;
        float max_a = 0.0f;
        for (uint32_t i = 0; i < gs; i++) {
            float v = (dtype == 0) ? sf[base + i] : (dtype == 1 ? bf16_to_f32(su[base + i]) : f16_to_f32(su[base + i]));
            buf[i] = v;
            float a = fabsf(v);
            if (a > max_a) max_a = a;
        }
        float scale = (max_a > 0.0f) ? (max_a / 7.0f) : 0.0f;
        float inv = (max_a > 0.0f) ? (7.0f / max_a) : 0.0f;
        union { uint32_t u; float f; } s;
        s.f = scale;
        *out++ = s.u;
        for (uint32_t k = 0; k < pack; k++) {
            uint32_t word = 0;
            for (uint32_t n = 0; n < 8; n++) {
                float f = buf[k * 8 + n] * inv;
                int q = (f >= 0.0f) ? (int)(f + 0.5f) : (int)(f - 0.5f);
                if (q > 7) q = 7;
                if (q < -7) q = -7;
                word |= ((uint32_t)(q + 8) & 15u) << (n * 4);
            }
            *out++ = word;
        }
    }
}

void convert_to_f32(const void *src, float *dst, uint64_t n_elems, int dtype) {
    const float *sf = (const float *)src;
    const uint16_t *su = (const uint16_t *)src;
    for (uint64_t i = 0; i < n_elems; i++) {
        dst[i] = (dtype == 0) ? sf[i] : (dtype == 1 ? bf16_to_f32(su[i]) : f16_to_f32(su[i]));
    }
}
"""

_QUANT_LIB = None


def _get_quant_lib():
    global _QUANT_LIB
    if _QUANT_LIB is not None:
        return _QUANT_LIB
    so_path = Path(tempfile.gettempdir()) / f"bloodpod_q4_{os.getuid()}.so"
    if not so_path.exists():
        c_path = so_path.with_suffix(".c")
        c_path.write_text(_QUANT_C)
        subprocess.check_call(["clang", "-O3", "-shared", "-fPIC", str(c_path), "-lm", "-o", str(so_path)])
    lib = ctypes.CDLL(str(so_path))
    lib.quantize_q4.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_int]
    lib.convert_to_f32.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64, ctypes.c_int]
    _QUANT_LIB = lib
    return lib


def quantize_bytes_q4(raw: bytes, n_elems: int, gs: int, dtype: int = 0) -> bytes:
    """Quantize raw F32/BF16/F16 tensor bytes to Q4_32 or Q4_64 (1 f32 scale + gs/8 nibble words)."""
    assert n_elems % gs == 0, f"{n_elems} not divisible by {gs}"
    lib = _get_quant_lib()
    out_words = (n_elems // gs) * (1 + gs // 8)
    out = (ctypes.c_uint32 * out_words)()
    src = ctypes.create_string_buffer(raw, len(raw))
    lib.quantize_q4(src, out, n_elems, gs, dtype)
    return bytes(out)


def to_f32_bytes(raw: bytes, n_elems: int, dtype: int) -> bytes:
    if dtype == 0:
        return raw[: n_elems * 4]
    lib = _get_quant_lib()
    out = (ctypes.c_float * n_elems)()
    src = ctypes.create_string_buffer(raw, len(raw))
    lib.convert_to_f32(src, out, n_elems, dtype)
    return bytes(out)


def pack_vocab_section(vocab_strs: list[bytes]) -> bytes:
    entries = []
    pool = bytearray()
    for s in vocab_strs:
        s = s[:255]
        entries.append((len(pool) << 8) | len(s))
        pool.extend(s)
    while len(pool) % 4:
        pool.append(0)
    return struct.pack(f"<{len(entries)}I", *entries) + bytes(pool)


def pack_prompts_section(presets: list[tuple[str, list[int]]]) -> bytes:
    out = bytearray()
    for label, toks in presets[:4]:
        lbl = label[:12].ljust(12).encode("ascii", "replace")
        out.extend(lbl)
        out.extend(struct.pack(f"<I{len(toks)}I", len(toks), *toks))
    return bytes(out)


def write_bplm(
    out_path: Path,
    *,
    name: str,
    dim: int,
    hidden: int,
    layers: int,
    heads: int,
    kv_heads: int,
    vocab: int,
    seq_len: int,
    gs: int,
    flags: int,
    rms_eps: float,
    rope_theta: float,
    bos: int,
    eos: int,
    eot: int,
    presets: list[tuple[str, list[int]]],
    chat_prefix: list[int],
    chat_suffix: list[int],
    vocab_strs: list[bytes],
    norms_f32: bytes,
    tok_emb_q4: bytes,
    wq_q4: bytes,
    wk_q4: bytes,
    wv_q4: bytes,
    wo_q4: bytes,
    w1_q4: bytes,
    w3_q4: bytes,
    w2_q4: bytes,
    lm_head_q4: bytes | None,
):
    head_dim = dim // heads
    rope_freqs = [rope_theta ** (-2.0 * i / head_dim) for i in range(head_dim // 2)]
    rope_bytes = struct.pack(f"<{len(rope_freqs)}f", *rope_freqs)
    prompts_bytes = pack_prompts_section(presets)
    prefix_bytes = struct.pack(f"<I{len(chat_prefix)}I", len(chat_prefix), *chat_prefix) if chat_prefix else b""
    suffix_bytes = struct.pack(f"<I{len(chat_suffix)}I", len(chat_suffix), *chat_suffix) if chat_suffix else b""
    vocab_bytes = pack_vocab_section(vocab_strs)

    buf = bytearray(HEADER_WORDS * 4)

    def append_blob(blob: bytes) -> int:
        assert len(buf) % 4 == 0 and len(blob) % 4 == 0
        off = len(buf) // 4
        buf.extend(blob)
        return off

    off_rope = append_blob(rope_bytes)
    off_prompts = append_blob(prompts_bytes) if prompts_bytes else 0
    off_prefix = append_blob(prefix_bytes) if prefix_bytes else 0
    off_suffix = append_blob(suffix_bytes) if suffix_bytes else 0
    off_vocab = append_blob(vocab_bytes)
    off_norms = append_blob(norms_f32)
    off_tok_emb = append_blob(tok_emb_q4)
    off_wq = append_blob(wq_q4)
    off_wk = append_blob(wk_q4)
    off_wv = append_blob(wv_q4)
    off_wo = append_blob(wo_q4)
    off_w1 = append_blob(w1_q4)
    off_w3 = append_blob(w3_q4)
    off_w2 = append_blob(w2_q4)
    off_lm_head = off_tok_emb if lm_head_q4 is None else append_blob(lm_head_q4)
    total_words = len(buf) // 4

    name_bytes = name[:16].ljust(16).encode("ascii", "replace")
    name_words = struct.unpack("<4I", name_bytes)
    eps_bits = struct.unpack("<I", struct.pack("<f", rms_eps))[0]

    header = [
        BPLM_MAGIC, BPLM_VERSION,
        dim, hidden, layers, heads, kv_heads, vocab, seq_len, gs, flags,
        eps_bits, bos, eos, eot, len(presets[:4]),
        off_rope, off_prompts, off_vocab, off_norms, off_tok_emb,
        off_wq, off_wk, off_wv, off_wo, off_w1, off_w3, off_w2, off_lm_head,
        total_words, off_prefix, off_suffix,
        *name_words,
    ]
    assert len(header) == HEADER_WORDS
    struct.pack_into(f"<{HEADER_WORDS}I", buf, 0, *header)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(buf)
    print(f"Wrote {out_path} ({len(buf):,} bytes = {len(buf) / 1048576:.2f} MiB, "
          f"dim={dim} hidden={hidden} layers={layers} heads={heads}/{kv_heads} vocab={vocab} Q4_{gs})")


def load_llama2c_tokenizer(path: Path, vocab_size: int) -> tuple[list[bytes], list[float], dict[bytes, int]]:
    data = path.read_bytes()
    pos = 4  # skip max_token_length
    raw_tokens: list[bytes] = []
    scores: list[float] = []
    lookup: dict[bytes, int] = {}
    for i in range(vocab_size):
        score, length = struct.unpack_from("<fi", data, pos)
        pos += 8
        tok = data[pos : pos + length]
        pos += length
        raw_tokens.append(tok)
        scores.append(score)
        lookup[tok] = i
    return raw_tokens, scores, lookup


def encode_llama2c_bpe(text: str, raw_tokens: list[bytes], scores: list[float], lookup: dict[bytes, int], bos: int) -> list[int]:
    # Standard Karpathy llama2.c SentencePiece BPE encoding.
    tokens = [bos]
    raw = text.encode("utf-8")
    for b in raw:
        ch = bytes([b])
        if ch in lookup:
            tokens.append(lookup[ch])
        else:
            byte_tok = f"<0x{b:02X}>".encode("ascii")
            tokens.append(lookup.get(byte_tok, 0))
    while len(tokens) >= 2:
        best_score = -1e10
        best_id = -1
        best_idx = -1
        for i in range(len(tokens) - 1):
            if i == 0 and tokens[0] == bos:
                continue
            merged = raw_tokens[tokens[i]] + raw_tokens[tokens[i + 1]]
            tid = lookup.get(merged)
            if tid is not None and scores[tid] > best_score:
                best_score = scores[tid]
                best_id = tid
                best_idx = i
        if best_idx == -1:
            break
        tokens[best_idx] = best_id
        tokens.pop(best_idx + 1)
    return tokens


def clean_sp_display(tok: bytes, tid: int) -> bytes:
    if tid in (0, 1, 2):
        return b""
    if tok == b"<0x0A>":
        return b"\n"
    if tok.startswith(b"<0x") and tok.endswith(b">") and len(tok) == 6:
        try:
            v = int(tok[3:5], 16)
            return bytes([v]) if v == 10 or 32 <= v <= 126 else b""
        except ValueError:
            return b""
    text = tok.decode("utf-8", "ignore").replace("\u2581", " ")
    return bytes(c for c in text.encode("ascii", "ignore") if c == 10 or 32 <= c <= 126)


def convert_llama2c(model_path: Path, tok_path: Path, out_path: Path, name: str | None, seq_override: int | None):
    raw = model_path.read_bytes()
    dim, hidden, layers, heads, kv_heads, vocab_signed, seq_len = struct.unpack_from("<7i", raw, 0)
    shared = vocab_signed > 0
    vocab = abs(vocab_signed)
    if seq_override:
        seq_len = min(seq_len, seq_override)
    seq_len = min(seq_len, 256)
    head_dim = dim // heads
    kv_dim = kv_heads * head_dim
    gs = 32

    pos = 28

    def take(n: int) -> bytes:
        nonlocal pos
        b = raw[pos : pos + n * 4]
        pos += n * 4
        return b

    tok_emb_f = take(vocab * dim)
    rms_att_f = take(layers * dim)
    wq_f = take(layers * dim * dim)
    wk_f = take(layers * kv_dim * dim)
    wv_f = take(layers * kv_dim * dim)
    wo_f = take(layers * dim * dim)
    rms_ffn_f = take(layers * dim)
    w1_f = take(layers * hidden * dim)
    w2_f = take(layers * dim * hidden)
    w3_f = take(layers * hidden * dim)
    rms_final_f = take(dim)
    # Skip freq_cis_real + freq_cis_imag if present in file before untied wcls.
    wcls_f = None
    if not shared:
        pos += 2 * seq_len * (head_dim // 2) * 4
        wcls_f = take(vocab * dim)

    raw_toks, scores, lookup = load_llama2c_tokenizer(tok_path, vocab)
    vocab_strs = [clean_sp_display(t, i) for i, t in enumerate(raw_toks)]

    presets = [
        ("ONCE UPON", encode_llama2c_bpe("Once upon a time, there was a little", raw_toks, scores, lookup, 1)),
        ("TINY ROBOT", encode_llama2c_bpe("One day, a tiny robot named Pip found", raw_toks, scores, lookup, 1)),
        ("MAGIC IPOD", encode_llama2c_bpe("Tim found a glowing magic box that could", raw_toks, scores, lookup, 1)),
    ]

    write_bplm(
        out_path,
        name=name or f"STORIES {model_path.stem[-3:].upper()} Q4",
        dim=dim, hidden=hidden, layers=layers, heads=heads, kv_heads=kv_heads,
        vocab=vocab, seq_len=seq_len, gs=gs,
        flags=FLAG_TIED_EMB if shared else 0,
        rms_eps=1e-5, rope_theta=10000.0, bos=1, eos=2, eot=2,
        presets=presets, chat_prefix=[], chat_suffix=[],
        vocab_strs=vocab_strs,
        norms_f32=rms_att_f + rms_ffn_f + rms_final_f,
        tok_emb_q4=quantize_bytes_q4(tok_emb_f, vocab * dim, gs),
        wq_q4=quantize_bytes_q4(wq_f, layers * dim * dim, gs),
        wk_q4=quantize_bytes_q4(wk_f, layers * kv_dim * dim, gs),
        wv_q4=quantize_bytes_q4(wv_f, layers * kv_dim * dim, gs),
        wo_q4=quantize_bytes_q4(wo_f, layers * dim * dim, gs),
        w1_q4=quantize_bytes_q4(w1_f, layers * hidden * dim, gs),
        w3_q4=quantize_bytes_q4(w3_f, layers * hidden * dim, gs),
        w2_q4=quantize_bytes_q4(w2_f, layers * dim * hidden, gs),
        lm_head_q4=None if shared else quantize_bytes_q4(wcls_f, vocab * dim, gs),
    )


def _gpt2_bytes_to_unicode():
    bs = list(range(33, 127)) + list(range(161, 173)) + list(range(174, 256))
    cs = bs[:]
    n = 0
    for b in range(256):
        if b not in bs:
            bs.append(b)
            cs.append(256 + n)
            n += 1
    return dict(zip(bs, (chr(c) for c in cs)))


_B2U = _gpt2_bytes_to_unicode()
_U2B = {v: k for k, v in _B2U.items()}


class SimpleHFBPE:
    """Minimal zero-dependency byte-level BPE encoder/decoder for HuggingFace tokenizer.json."""

    def __init__(self, tok_json: Path):
        data = json.loads(tok_json.read_text())
        model = data["model"]
        self.vocab: dict[str, int] = dict(model["vocab"])
        self.special: dict[str, int] = {}
        for item in data.get("added_tokens", []):
            self.vocab[item["content"]] = item["id"]
            if item.get("special"):
                self.special[item["content"]] = item["id"]
        self.id_to_tok = {v: k for k, v in self.vocab.items()}
        self.ranks: dict[tuple[str, str], int] = {}
        for idx, m in enumerate(model.get("merges", [])):
            pair = tuple(m.split(" ")) if isinstance(m, str) else (m[0], m[1])
            self.ranks[pair] = idx

    def display_bytes(self, tid: int) -> bytes:
        tok = self.id_to_tok.get(tid, "")
        if not tok or tok in self.special:
            return b""
        raw = bytes(_U2B[c] for c in tok if c in _U2B)
        return bytes(b for b in raw if b == 10 or 32 <= b <= 126)

    def encode_piece(self, text: str) -> list[int]:
        if not text:
            return []
        symbols = [_B2U[b] for b in text.encode("utf-8")]
        while len(symbols) >= 2:
            best_rank = 10**9
            best_pair = None
            for i in range(len(symbols) - 1):
                pair = (symbols[i], symbols[i + 1])
                r = self.ranks.get(pair)
                if r is not None and r < best_rank:
                    best_rank = r
                    best_pair = pair
            if best_pair is None:
                break
            merged = best_pair[0] + best_pair[1]
            out = []
            i = 0
            while i < len(symbols):
                if i + 1 < len(symbols) and symbols[i] == best_pair[0] and symbols[i + 1] == best_pair[1]:
                    out.append(merged)
                    i += 2
                else:
                    out.append(symbols[i])
                    i += 1
            symbols = out
        return [self.vocab[s] for s in symbols if s in self.vocab]

    def encode_chat(self, user_prompt: str, system_prompt: str = "") -> list[int]:
        im_start = self.special.get("<|im_start|>", 1)
        im_end = self.special.get("<|im_end|>", 2)
        toks: list[int] = []
        if system_prompt:
            toks += [im_start] + self.encode_piece(f"system\n{system_prompt}") + [im_end] + self.encode_piece("\n")
        toks += [im_start] + self.encode_piece(f"user\n{user_prompt}") + [im_end] + self.encode_piece("\n")
        toks += [im_start] + self.encode_piece("assistant\n")
        return toks


def convert_hf_dir(hf_dir: Path, out_path: Path, name: str | None, seq_override: int | None):
    cfg = json.loads((hf_dir / "config.json").read_text())
    dim = cfg["hidden_size"]
    hidden = cfg["intermediate_size"]
    layers = cfg["num_hidden_layers"]
    heads = cfg["num_attention_heads"]
    kv_heads = cfg.get("num_key_value_heads", heads)
    vocab = cfg["vocab_size"]
    rms_eps = cfg.get("rms_norm_eps", 1e-5)
    rope_theta = cfg.get("rope_theta")
    if rope_theta is None:
        rope_theta = cfg.get("rope_parameters", {}).get("rope_theta", 10000.0)
    tied = bool(cfg.get("tie_word_embeddings", True))
    seq_len = min(seq_override or 256, 256)
    gs = 64 if (dim % 64 == 0 and hidden % 64 == 0) else 32
    head_dim = dim // heads
    kv_dim = kv_heads * head_dim

    st_path = hf_dir / "model.safetensors"
    with st_path.open("rb") as f:
        hdr_len = struct.unpack("<Q", f.read(8))[0]
        meta = json.loads(f.read(hdr_len))
        data_base = 8 + hdr_len

        def read_tensor(tname: str) -> tuple[bytes, int, int]:
            info = meta[tname]
            dt_map = {"F32": 0, "BF16": 1, "F16": 2}
            dtype = dt_map[info["dtype"]]
            start, end = info["data_offsets"]
            n_elems = 1
            for d in info["shape"]:
                n_elems *= d
            f.seek(data_base + start)
            return f.read(end - start), n_elems, dtype

        def quant_stacked(pattern: str) -> bytes:
            out = bytearray()
            for l in range(layers):
                raw, n, dt = read_tensor(pattern.format(l=l))
                out.extend(quantize_bytes_q4(raw, n, gs, dt))
            return bytes(out)

        print("Quantizing SmolLM/Llama safetensors to BPLM Q4...")
        tok_raw, tok_n, tok_dt = read_tensor("model.embed_tokens.weight")
        tok_emb_q4 = quantize_bytes_q4(tok_raw, tok_n, gs, tok_dt)
        lm_head_q4 = None
        if not tied and "lm_head.weight" in meta:
            lm_raw, lm_n, lm_dt = read_tensor("lm_head.weight")
            lm_head_q4 = quantize_bytes_q4(lm_raw, lm_n, gs, lm_dt)

        attn_norms = b"".join(to_f32_bytes(*read_tensor(f"model.layers.{l}.input_layernorm.weight")) for l in range(layers))
        ffn_norms = b"".join(to_f32_bytes(*read_tensor(f"model.layers.{l}.post_attention_layernorm.weight")) for l in range(layers))
        final_norm = to_f32_bytes(*read_tensor("model.norm.weight"))
        has_qk_norm = (
            "model.layers.0.self_attn.q_norm.weight" in meta
            and "model.layers.0.self_attn.k_norm.weight" in meta
        )
        qk_norms = b""
        if has_qk_norm:
            q_norms = b"".join(to_f32_bytes(*read_tensor(f"model.layers.{l}.self_attn.q_norm.weight")) for l in range(layers))
            k_norms = b"".join(to_f32_bytes(*read_tensor(f"model.layers.{l}.self_attn.k_norm.weight")) for l in range(layers))
            qk_norms = q_norms + k_norms

        wq_q4 = quant_stacked("model.layers.{l}.self_attn.q_proj.weight")
        wk_q4 = quant_stacked("model.layers.{l}.self_attn.k_proj.weight")
        wv_q4 = quant_stacked("model.layers.{l}.self_attn.v_proj.weight")
        wo_q4 = quant_stacked("model.layers.{l}.self_attn.o_proj.weight")
        w1_q4 = quant_stacked("model.layers.{l}.mlp.gate_proj.weight")
        w3_q4 = quant_stacked("model.layers.{l}.mlp.up_proj.weight")
        w2_q4 = quant_stacked("model.layers.{l}.mlp.down_proj.weight")

    bpe = SimpleHFBPE(hf_dir / "tokenizer.json")
    vocab_strs = [bpe.display_bytes(i) for i in range(vocab)]
    im_start = bpe.special.get("<|im_start|>", cfg.get("bos_token_id", 1))
    im_end = bpe.special.get("<|im_end|>", cfg.get("eos_token_id", 2))
    chat_prefix = [im_start] + bpe.encode_piece("user\n")
    chat_suffix = [im_end] + bpe.encode_piece("\n") + [im_start] + bpe.encode_piece("assistant\n")

    presets = [
        ("WHAT IS IPOD", bpe.encode_chat("What is an iPod?")),
        ("IPOD HAIKU", bpe.encode_chat("Write a haiku about an iPod.")),
        ("SKY BLUE", bpe.encode_chat("Why is the sky blue?")),
    ]

    eos_id = cfg.get("eos_token_id", im_end)
    if isinstance(eos_id, list):
        eos_id = eos_id[0]
    flags = FLAG_ROPE_NEOX | FLAG_CHAT_MODE | (FLAG_TIED_EMB if tied else 0) | (FLAG_QK_NORM if has_qk_norm else 0)
    write_bplm(
        out_path,
        name=name or ("SUPRA2 100M Q4" if has_qk_norm else "SMOLLM2 135M Q4"),
        dim=dim, hidden=hidden, layers=layers, heads=heads, kv_heads=kv_heads,
        vocab=vocab, seq_len=seq_len, gs=gs, flags=flags,
        rms_eps=rms_eps, rope_theta=rope_theta, bos=im_start, eos=eos_id, eot=im_end,
        presets=presets, chat_prefix=chat_prefix, chat_suffix=chat_suffix,
        vocab_strs=vocab_strs,
        norms_f32=attn_norms + ffn_norms + final_norm + qk_norms,
        tok_emb_q4=tok_emb_q4, wq_q4=wq_q4, wk_q4=wk_q4, wv_q4=wv_q4,
        wo_q4=wo_q4, w1_q4=w1_q4, w3_q4=w3_q4, w2_q4=w2_q4, lm_head_q4=lm_head_q4,
    )


def build_synthetic(out_path: Path):
    dim, hidden, layers, heads, kv_heads, vocab, seq_len, gs = 32, 64, 2, 4, 2, 16, 16, 32
    kv_dim = kv_heads * (dim // heads)

    def fake_q4(rows: int, cols: int, seed: int) -> bytes:
        vals = [((((seed + r * 5 + c * 3) % 13) - 6) * 0.04) for r in range(rows) for c in range(cols)]
        return quantize_bytes_q4(struct.pack(f"<{len(vals)}f", *vals), len(vals), gs)

    vocab_strs = [b"", b"", b"", b"Blood", b"Pod", b" ", b"runs", b" ", b"local", b" ", b"AI", b"!", b"\n", b"ok", b".", b"?"]
    norms = struct.pack(f"<{(2 * layers + 1) * dim}f", *([1.0] * ((2 * layers + 1) * dim)))
    write_bplm(
        out_path, name="SYNTHETIC TEST", dim=dim, hidden=hidden, layers=layers,
        heads=heads, kv_heads=kv_heads, vocab=vocab, seq_len=seq_len, gs=gs,
        flags=FLAG_TIED_EMB, rms_eps=1e-5, rope_theta=10000.0, bos=1, eos=2, eot=2,
        presets=[("SYNTH TEST", [1, 3, 4])], chat_prefix=[], chat_suffix=[],
        vocab_strs=vocab_strs, norms_f32=norms,
        tok_emb_q4=fake_q4(vocab, dim, 1), wq_q4=fake_q4(layers * dim, dim, 11),
        wk_q4=fake_q4(layers * kv_dim, dim, 23), wv_q4=fake_q4(layers * kv_dim, dim, 37),
        wo_q4=fake_q4(layers * dim, dim, 41), w1_q4=fake_q4(layers * hidden, dim, 53),
        w3_q4=fake_q4(layers * hidden, dim, 67), w2_q4=fake_q4(layers * dim, hidden, 79),
        lm_head_q4=None,
    )


def pack_prompt_mailbox(bplm_path: Path, prompt: str, *, seq: int, temp: float, max_gen: int,
                        tokenizer_path: Path | None = None) -> bytes:
    """Encode prompt text into the 4 KiB Arena mailbox packet for TINY LLM."""
    raw = bplm_path.read_bytes()
    hdr = struct.unpack_from(f"<{HEADER_WORDS}I", raw, 0)
    if hdr[0] != BPLM_MAGIC or hdr[1] != BPLM_VERSION:
        sys.exit(f"{bplm_path} is not a valid BPLM v1 model")
    vocab, flags, bos = hdr[7], hdr[10], hdr[12]
    off_vocab, off_prefix, off_suffix = hdr[18], hdr[30], hdr[31]

    toks: list[int] = []
    if tokenizer_path and tokenizer_path.name.endswith(".json"):
        bpe = SimpleHFBPE(tokenizer_path)
        if flags & FLAG_CHAT_MODE:
            if off_prefix:
                pc = struct.unpack_from("<I", raw, off_prefix * 4)[0]
                toks.extend(struct.unpack_from(f"<{pc}I", raw, (off_prefix + 1) * 4))
            toks.extend(bpe.encode_piece(prompt))
            if off_suffix:
                sc = struct.unpack_from("<I", raw, off_suffix * 4)[0]
                toks.extend(struct.unpack_from(f"<{sc}I", raw, (off_suffix + 1) * 4))
        else:
            toks = [bos] + bpe.encode_piece(prompt)
    elif tokenizer_path and tokenizer_path.name.endswith(".bin"):
        raw_toks, scores, lookup = load_llama2c_tokenizer(tokenizer_path, vocab)
        toks = encode_llama2c_bpe(prompt, raw_toks, scores, lookup, bos)
    else:
        # Fallback: greedy longest-match directly against the BPLM embedded vocab table.
        entries = struct.unpack_from(f"<{vocab}I", raw, off_vocab * 4)
        pool_off = (off_vocab + vocab) * 4
        vmap: dict[bytes, int] = {}
        max_len = 1
        for tid, e in enumerate(entries):
            bo, bl = e >> 8, e & 255
            if bl > 0:
                piece = raw[pool_off + bo : pool_off + bo + bl]
                if piece not in vmap:
                    vmap[piece] = tid
                if bl > max_len:
                    max_len = bl
        if off_prefix:
            pc = struct.unpack_from("<I", raw, off_prefix * 4)[0]
            toks.extend(struct.unpack_from(f"<{pc}I", raw, (off_prefix + 1) * 4))
        else:
            toks.append(bos)
        pbytes = prompt.encode("ascii", "ignore")
        i = 0
        while i < len(pbytes):
            matched = False
            for l in range(min(max_len, len(pbytes) - i), 0, -1):
                sub = pbytes[i : i + l]
                if sub in vmap:
                    toks.append(vmap[sub])
                    i += l
                    matched = True
                    break
            if not matched:
                i += 1
        if off_suffix:
            sc = struct.unpack_from("<I", raw, off_suffix * 4)[0]
            toks.extend(struct.unpack_from(f"<{sc}I", raw, (off_suffix + 1) * 4))

    toks = toks[:128]
    echo = prompt.encode("ascii", "replace")[:252]
    buf = bytearray(1024 * 4)
    temp_bits = struct.unpack("<I", struct.pack("<f", temp))[0]
    struct.pack_into("<5I", buf, 0, MAILBOX_MAGIC, seq, temp_bits, max_gen, len(toks))
    struct.pack_into(f"<{len(toks)}I", buf, 20, *toks)
    struct.pack_into("<I", buf, 135 * 4, len(echo))
    buf[136 * 4 : 136 * 4 + len(echo)] = echo
    return bytes(buf)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--synthetic", action="store_true", help="write a tiny synthetic test model")
    mode.add_argument("--llama2c", type=Path, help="Karpathy llama2.c .bin checkpoint")
    mode.add_argument("--hf-dir", type=Path, help="HuggingFace model directory (config.json, model.safetensors, tokenizer.json)")
    p.add_argument("--tokenizer", type=Path, help="llama2.c tokenizer.bin path")
    p.add_argument("--name", help="16-char model display name")
    p.add_argument("--seq-len", type=int, help="override max context seq_len (<=256)")
    p.add_argument("-o", "--output", type=Path, required=True, help="output .bplm path")
    args = p.parse_args()
    if args.synthetic:
        build_synthetic(args.output)
    elif args.llama2c:
        if not args.tokenizer:
            sys.exit("--llama2c requires --tokenizer <tokenizer.bin>")
        convert_llama2c(args.llama2c, args.tokenizer, args.output, args.name, args.seq_len)
    else:
        convert_hf_dir(args.hf_dir, args.output, args.name, args.seq_len)


if __name__ == "__main__":
    main()
