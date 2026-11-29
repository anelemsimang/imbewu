#!/usr/bin/env python3
"""Real-data jobs for measuring the engine's power (the power model, W4).

Plain language: power depends on how often the chip's wires switch between 0
and 1, and that depends on the numbers going through it. The layout reports
so far assumed 20% of input wires switch every tick. This writes jobs for
the 32x32 engine (rtl/systolic_v5.v) from a real language model, so a
simulation can measure the switching instead:
  qwen_fp8   Qwen2.5-0.5B layer 12, gate_proj: 32 real tokens x 32 outputs per
             job, K = 896 (28 MX blocks), activations and weights MXFP8;
  qwen_fp4   the same with the weights in MXFP4 (two weights per byte, as in
             memory: the engine uses the low half, D-020);
  random     random FP8 codes with ordinary scales (the existing test data),
             a worst case for comparison.
The files have the format of tools/gen_v4_vectors.py, with expected answers,
so tests/tb_systolic_v4.v checks every result while it records activity.

The tensors come from build/power/qwen_l12.npz: the input of layer 12's
gate_proj for the first 64 tokens of a WikiText-2 test article, and its
weights (--capture makes it; needs transformers and datasets).

Usage: python3 tools/power_vectors.py OUT_DIR [JOBS]
       python3 tools/power_vectors.py --capture
"""
import os
import random
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
import gen_v4_vectors as g                           # noqa: E402
from real_model_on_chip import block_codes           # noqa: E402

N, BLOCK = 32, 32


def real_job(x, w, t0, o0, wfmt):
    """Tokens t0..t0+31 times outputs o0..o0+31 over all of K."""
    K = x.shape[1]
    fb = g.FP8 if wfmt == "mxfp8" else g.FP4
    blocks = []
    for k0 in range(0, K, BLOCK):
        A, sa = [], []
        for i in range(N):
            c, s = block_codes(x[t0 + i, k0:k0 + BLOCK], "mxfp8")
            A.append(c); sa.append(s)
        cols, sb = [], []
        for j in range(N):
            c, s = block_codes(w[o0 + j, k0:k0 + BLOCK], wfmt)
            if fb == g.FP4:
                # the byte as stored: this weight in the low half, the weight
                # half a row further on in the high half
                k1 = (k0 + K // 2) % K
                hi, _ = block_codes(w[o0 + j, k1:k1 + BLOCK], wfmt)
                c = [lo | (h << 4) for lo, h in zip(c, hi)]
            cols.append(c); sb.append(s)
        B = [[cols[j][k] for j in range(N)] for k in range(BLOCK)]
        blocks.append(dict(K=BLOCK, A=A, B=B, sa=sa, sb=sb))
    return dict(fa=g.FP8, fb=fb, pair=False, blocks=blocks)


def random_job(K):
    blocks = []
    for _ in range(K // BLOCK):
        blocks.append(dict(K=BLOCK,
                           A=[[g.rand_code(g.FP8, "normal") for _ in range(BLOCK)] for _ in range(N)],
                           B=[[g.rand_code(g.FP8, "normal") for _ in range(N)] for _ in range(BLOCK)],
                           sa=[random.randrange(110, 145) for _ in range(N)],
                           sb=[random.randrange(110, 145) for _ in range(N)]))
    return dict(fa=g.FP8, fb=g.FP8, pair=False, blocks=blocks)


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NPZ = os.path.join(ROOT, "build/power/qwen_l12.npz")


def capture():
    import torch
    from datasets import load_dataset
    from transformers import AutoModelForCausalLM, AutoTokenizer
    mid = "Qwen/Qwen2.5-0.5B"
    tok = AutoTokenizer.from_pretrained(mid)
    model = AutoModelForCausalLM.from_pretrained(mid, torch_dtype=torch.float32).eval()
    lines = [t for t in load_dataset("Salesforce/wikitext", "wikitext-2-raw-v1",
                                     split="test")["text"] if len(t) > 200]
    ids = tok(lines[0], return_tensors="pt").input_ids[:, :64]
    mlp, got = model.model.layers[12].mlp, {}
    mlp.gate_proj.register_forward_hook(lambda m, i, o: got.__setitem__("x", i[0][0].numpy()))
    with torch.no_grad():
        model(ids)
    os.makedirs(os.path.dirname(NPZ), exist_ok=True)
    np.savez_compressed(NPZ, x=got["x"], w=mlp.gate_proj.weight.detach().numpy())


def main():
    if sys.argv[1] == "--capture":
        return capture()
    out = sys.argv[1]
    jobs = int(sys.argv[2]) if len(sys.argv) > 2 else 2
    os.makedirs(out, exist_ok=True)
    g.lane = lambda fmt, code: code          # keep the stored byte as it is (no junk)
    d = np.load(NPZ)
    x, w = d["x"], d["w"]
    random.seed(77)
    for name, make in (("qwen_fp8", lambda n: real_job(x, w, 32 * (n % 2), 32 * n, "mxfp8")),
                       ("qwen_fp4", lambda n: real_job(x, w, 32 * (n % 2), 32 * n, "mxfp4")),
                       ("random", lambda n: random_job(x.shape[1]))):
        g.write_vectors(N, [make(n) for n in range(jobs)], os.path.join(out, name))
        print(f"{name}: {jobs} jobs of {x.shape[1] // BLOCK} blocks")


if __name__ == "__main__":
    main()
