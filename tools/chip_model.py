#!/usr/bin/env python3
"""Whole-chip performance model: Qwen2.5-0.5B on the D-026 chip (step 5).

Plain language: the chip is about 500 copies of the 32x32 engine (the one
laid out in docs/RESULTS.md, 2026-11-28), each in a tile with its vector
unit and local memory, joined by the on-chip network (D-028) to HBM memory
controllers on the chip's edges (D-029, D-030). This program estimates how
fast that chip would run a real model, Qwen2.5-0.5B: how long a prompt
takes to read (prefill), how many words per second it writes (decode), and
which part of the chip sets each figure.

Where each number comes from (every assumption is labelled ASSUMED below):
  measured   engine clock (layout), engine tick rule (simulation of the v5
             engine, checked by --validate), HBM share of peak (simulation of
             the controller with many tiles), vector-unit instruction counts
             (the real programs), engine power (layout power reports)
  counted    the network's busiest link, from the mesh size and XY routing
  ASSUMED    tile count and mesh shape, HBM size and speed (an HBM3 class
             memory), word size, latencies the design has not measured yet

The model is a "roofline" for throughput (each step takes as long as its
slowest part, the others overlapping fully) plus a dependency chain for
latency (one layer's steps wait for each other). It is optimistic: real
chips lose time to imperfect overlap and to software.

Usage:
  python3 tools/chip_model.py              # print the study, write results/chip_model.*
  python3 tools/chip_model.py --validate   # engine tick rule vs the v5 simulation
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys
from dataclasses import asdict, dataclass

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
BITS = {"fp8": 8, "fp4": 4, "bf16": 16, "fp32": 32}
LANES = {"fp8": 1, "fp4": 2}          # multiplies per cell per tick (both sides FP4: 2)


def _block_power():
    """Measured power of one engine block (16 cells) at 1.333 GHz, typical
    corner, from results/power_blocks.json (tools/power_measure.sh): real
    Qwen data, FP8 and FP4 weights, and a block with nothing to do. Before
    that measurement: the layout report at an assumed 20% input activity."""
    p = os.path.join(ROOT, "results", "power_blocks.json")
    if os.path.exists(p):
        d = json.load(open(p))
        return (d["sets"]["qwen_fp8"]["mean"], d["sets"]["qwen_fp4"]["mean"], d["idle"]["total"],
                d["leakage"], "measured (real Qwen data on the block's gates)")
    return 58.835, 58.835, 58.835, 0.0075, "layout report, 20% input activity ASSUMED"


BLK = _block_power()


# ------------------------------------------------------------------ the model
@dataclass
class Model:
    name: str
    layers: int
    d: int
    ffn: int
    heads: int
    kv_heads: int
    vocab: int
    tied: bool          # output layer shares the embedding table

    @property
    def hd(self):
        return self.d // self.heads

    def linears(self):
        """(K, Nout) of each weight matrix multiply in one layer."""
        kv = self.kv_heads * self.hd
        return [("q", self.d, self.d), ("k", self.d, kv), ("v", self.d, kv), ("o", self.d, self.d),
                ("gate", self.d, self.ffn), ("up", self.d, self.ffn), ("down", self.ffn, self.d)]

    def layer_params(self):
        return sum(k * n for _, k, n in self.linears())


# Public configuration of Qwen/Qwen2.5-0.5B (config.json)
QWEN05 = Model("Qwen2.5-0.5B", layers=24, d=896, ffn=4864, heads=14, kv_heads=2,
               vocab=151936, tied=True)


# ------------------------------------------------------------------ the chip
@dataclass
class Chip:
    name: str
    mesh_w: int = 24             # ASSUMED (D-030 sizing): 24 x 21 tiles
    mesh_h: int = 21
    N: int = 32
    clock_ghz: float = 0.85      # measured: 32x32 engine, typical corner, finished layout
    word_bytes: int = 64         # ASSUMED (D-030 recommendation)
    hop_ticks: int = 2           # design: queue, then output register (D-028)
    hbm_channels: int = 160      # ASSUMED: 5 HBM3 stacks x 32 pseudo-channels
    channel_gbps: float = 25.6   # ASSUMED: HBM3 pseudo-channel peak
    hbm_gb: float = 80           # ASSUMED
    hbm_share: float = 0.61      # measured: 11 tiles streaming on 8 channels (make test-fabric)
    hbm_trip_ticks: int = 132    # measured: answer time with many tiles streaming
    tile_kb: int = 256           # ASSUMED (D-030): local memory per tile
    shared_mb: int = 50          # ASSUMED (D-030): shared on-chip memory
    routing: str = "inward"      # answer-mesh routing (see _network_limit; D-032)
    placement: str = "interleaved"   # where each tile's weights live in HBM (see _demand)
    vu: int = 2                  # vector unit version (v2: one-instruction 2^x and 1/x)
    hbm_pj_bit: float = 4.0      # ASSUMED: HBM3-class energy per bit read, published range 3-5
    # power (the power model, W4); block figures at the block's own 1.333 GHz
    blk_mw_fp8: float = BLK[0]   # measured: one 16-cell block computing, FP8 weights
    blk_mw_fp4: float = BLK[1]   # measured: the same with FP4 weights
    blk_mw_idle: float = BLK[2]  # measured: a block with nothing to do (clock still running)
    blk_mw_leak: float = BLK[3]  # measured: leakage per block, 25 C
    noc_pj_bit_hop: float = 0.3  # ASSUMED: one network hop (router + about 1 mm of wire), 7 nm class
    sram_pj_bit: float = 0.15    # ASSUMED: tile memory read or write, 7 nm class
    vu_mw: float = 100.0         # ASSUMED: a busy vector unit (32 FP32 lanes, not yet laid out)
    sram_leak_mw_mb: float = 5.0  # ASSUMED: memory leakage at operating temperature
    clock_gating: bool = False   # design: engines have no clock gating yet

    @property
    def tiles(self):
        return self.mesh_w * self.mesh_h

    @property
    def f(self):
        return self.clock_ghz * 1e9

    def mults_per_s(self, fmt="fp8"):
        return self.tiles * self.N ** 2 * LANES[fmt] * self.f

    @property
    def score(self):
        """Owner's 0-10 scale (D-026): 10 = H100, about 1,000 trillion 8-bit
        multiplications per second. FP8 x FP8 counts one product per cell."""
        return 10 * self.mults_per_s("fp8") / 1e15

    def engine_mw_at(self, state="fp8"):
        """One engine's power: its 64 blocks (state "fp8" or "fp4": computing,
        "idle": nothing to do) plus the engine's own logic (38.9 mW at
        0.909 GHz, layout report at an ASSUMED 20% input activity); all
        scaled to this clock (same supply, 0.7 V). With clock gating an idle
        engine draws only its leakage."""
        if state == "idle" and self.clock_gating:
            return 64 * self.blk_mw_leak
        blk = {"fp8": self.blk_mw_fp8, "fp4": self.blk_mw_fp4, "idle": self.blk_mw_idle}[state]
        return 64 * blk * self.clock_ghz / (1 / 0.75) + 38.912 * self.clock_ghz / (1 / 1.1)

    @property
    def engine_mw(self):
        return self.engine_mw_at("fp8")

    @property
    def hbm_peak(self):
        return self.hbm_channels * self.channel_gbps * 1e9


def engine_ticks(job_beats, N):
    """Ticks for one v5 engine (DRAIN = 1) to run back-to-back jobs.

    Design rules (rtl/systolic_v5.v, proven in formal/fv_systolic_v5.v): a job
    of b beats takes max(b, N) beat slots; measured in simulation (--validate):
    the last result row leaves 3N + 8 ticks after the last beat (row r leaves
    N + 9 + r ticks after it, plus N ticks of hand-down, D-031)."""
    return sum(max(b, N) for b in job_beats) + 3 * N + 8


# ------------------------------------------------------------------ network
_NET = {}


def network_limit(chip):
    key = (chip.mesh_w, chip.mesh_h, chip.hbm_channels, chip.routing, chip.placement,
           chip.word_bytes, chip.clock_ghz, chip.hbm_share, chip.channel_gbps)
    if key not in _NET:
        _NET[key] = _network_limit(chip)
    return _NET[key]


def _ports(chip):
    """Controller ports just outside the mesh, one per edge router (2W + 2H),
    with the 160 channels spread over them as evenly as possible."""
    W, H = chip.mesh_w, chip.mesh_h
    ports = ([("W", 0, y) for y in range(H)] + [("E", W - 1, y) for y in range(H)] +
             [("S", x, 0) for x in range(W)] + [("N", x, H - 1) for x in range(W)])
    share = [chip.hbm_channels // len(ports)] * len(ports)
    extra = chip.hbm_channels - sum(share)
    for i in range(extra):
        share[(i * len(ports)) // extra] += 1
    return ports, share


def _demand(chip, ports, share, tiles):
    """Share of all HBM traffic going from each port to each tile.
    interleaved: a tile's weights are spread over all channels (the usual
                 address interleaving), so it reads every port by its channels.
    straight:    a tile's weights are kept in the channels of the four ports in
                 its own row and column (a software placement choice), so every
                 answer travels in a straight line from the edge."""
    d = {}
    for t in tiles:
        if chip.placement == "interleaved":
            mine = list(range(len(ports)))
        else:
            mine = [i for i, (side, px, py) in enumerate(ports)
                    if (side in "WE" and py == t[1]) or (side in "SN" and px == t[0])]
        tot = sum(share[i] for i in mine)
        for i in mine:
            d[(i, t)] = share[i] / tot / len(tiles)
    return d


def _network_limit(chip):
    """Highest total rate (words per tick) at which HBM answers can reach the
    tiles, counted link by link on the answer mesh, and what sets it.

    Each controller port and each mesh link carries one word per tick, and a
    port's channels deliver at most their measured share of peak. Routing:
    xy      X first, then Y, for every answer (one lane, D-028)
    inward  answers from the left and right edges go X first, from the top
            and bottom edges Y first: the two-lane router (D-032,
            rtl/noc_router_vc.v), lane 1 for the top and bottom controllers"""
    W, H = chip.mesh_w, chip.mesh_h
    ports, share = _ports(chip)
    tiles = [(x, y) for x in range(W) for y in range(H)]
    d = _demand(chip, ports, share, tiles)
    link, pload = {}, [0.0] * len(ports)
    for (i, (tx, ty)), r in d.items():
        side, x, y = ports[i]
        pload[i] += r
        order = "xy" if chip.routing == "xy" or side in "WE" else "yx"
        for axis in order:
            while (x if axis == "x" else y) != (tx if axis == "x" else ty):
                if axis == "x":
                    nx, ny = x + (1 if tx > x else -1), y
                else:
                    nx, ny = x, y + (1 if ty > y else -1)
                link[(x, y, nx, ny)] = link.get((x, y, nx, ny), 0) + r
                x, y = nx, ny
    ch_words = chip.channel_gbps * 1e9 * chip.hbm_share / (chip.word_bytes * chip.f)
    limits = {"a mesh link": 1 / max(link.values()),
              "a controller port": 1 / max(pload),
              "a tile's own port": len(tiles),
              "HBM": min(share[i] * ch_words / pload[i] for i in range(len(ports)) if pload[i] > 0)}
    where = min(limits, key=limits.get)
    return limits[where], where


def hbm_rate(chip):
    """Bytes per second the tiles can stream from HBM, and what sets it: HBM
    itself (peak x measured share, channel by channel) or the network."""
    words, where = network_limit(chip)
    rate = words * chip.word_bytes * chip.f
    return rate, ("HBM" if where == "HBM" else f"network ({where})")


# ------------------------------------------------------------------ one step
def gemm(chip, M, K, Nout, fmt, count=1):
    """Engine time for `count` independent (M x K) x (K x Nout) multiplies
    spread over all tiles. Each 32 x 32 piece of the answer is one job; when
    there are fewer pieces than tiles, the long sum over K is split across
    tiles ("split-K") and the parts added afterwards. Returns (seconds,
    share of the engines' time doing useful multiplies, split)."""
    N, E, L = chip.N, chip.tiles, LANES[fmt]
    pieces = count * math.ceil(M / N) * math.ceil(Nout / N)
    split = max(1, min(E // pieces, K // (4 * N * L)))
    beats = math.ceil(K / split / L)
    jobs = pieces * split
    ticks = engine_ticks([beats] * math.ceil(jobs / E), N)
    useful = count * M * K * Nout / L / (E * N * N)
    return ticks / chip.f, useful / ticks, split


def act_traffic(chip, M, K, Nout, a_bytes=1):
    """Seconds to move one weight multiply's activations over the network.

    Tiles are arranged P x Q: each holds a K/P x Nout/Q piece of the weights,
    receives its M x K/P slice of the input (broadcast along its mesh column,
    reads joined in flight, D-022) and sends M x Nout/Q FP32 partial sums to
    be added along its row. The busiest tile port sets the time; the best
    P x Q is chosen. Placing each layer this way is ASSUMED (software)."""
    E, best = chip.tiles, None
    for P in range(1, E + 1):
        Q = max(1, min(E // P, math.ceil(Nout / chip.N)))
        if P > math.ceil(K / chip.N):
            break
        per_tile = M * K / P * a_bytes + (M * Nout / Q * 4 if P > 1 else M * Nout / Q * a_bytes)
        if best is None or per_tile < best:
            best = per_tile
    return best / (chip.word_bytes * chip.f)


def vector_time(chip, model, M, ctx):
    """Vector-unit seconds for M token positions (one per tile, 32 lanes, one
    instruction per tick; instruction counts from the real programs)."""
    from vu_budget import measured_costs
    c = measured_costs(chip.vu)
    numbers = dict(silu=model.ffn, gate_mul=model.ffn, rmsnorm=2 * model.d,
                   softmax=model.heads * ctx, rope=(model.heads + model.kv_heads) * model.hd,
                   residual=2 * model.d)
    instr = sum(numbers[k] / chip.N * c[k] for k in numbers) * M
    return model.layers * instr / chip.tiles / chip.f


def chain_time(chip, model, ctx, w_fmt):
    """Seconds one token needs from start to end of the model when nothing else
    is waiting to run (the dependency chain; decode at small batch).

    Per layer: 6 dependent multiply steps (q/k/v, scores, weighted values, o,
    gate/up, down) and 5 vector steps (two norms, rotary code, softmax, SiLU).
    Each multiply step: its job (K / split beats), the engine's 3N + 8 ticks,
    the input broadcast and the partial-sum add across the mesh (ASSUMED one
    mesh crossing each, 2 ticks per hop). Each vector step: its instructions
    for one vector plus one mesh crossing for the norm and softmax totals.
    Weights are prefetched (not on the chain). ASSUMED: no software gaps."""
    N, L = chip.N, 1
    cross = (chip.mesh_w + chip.mesh_h) * chip.hop_ticks
    steps = [(model.d, model.d), (model.hd, ctx), (ctx, model.hd), (model.d, model.d),
             (model.d, model.ffn), (model.ffn, model.d)]
    ticks = 0
    for K, Nout in steps:
        _, _, split = gemm(chip, 1, K, Nout, "fp8")
        ticks += max(math.ceil(K / split / L), N) + 3 * N + 8 + 2 * cross
    from vu_budget import measured_costs
    c = measured_costs(chip.vu)
    vec = (2 * c["rmsnorm"] * math.ceil(model.d / N / chip.tiles) + c["rope"] +
           c["softmax"] * math.ceil(model.heads * ctx / N / chip.tiles) +
           c["silu"] + c["gate_mul"])
    ticks += vec + 3 * cross
    per_layer = ticks
    head = engine_ticks([max(math.ceil(model.d / L), N)], N) + 2 * cross
    return (model.layers * per_layer + head) / chip.f


def step(chip, model, tokens, ctx, batch, w_fmt, a_fmt, prefill):
    """One forward step: `tokens` new tokens for each of `batch` sequences,
    each with `ctx` tokens of history. Returns times in seconds and what
    limits the step."""
    M = tokens * batch
    fmt = "fp4" if (w_fmt == "fp4" and a_fmt == "fp4") else "fp8"  # FP4 x FP8 runs at FP8 speed
    comp, net, utils = 0.0, 0.0, []
    for _, K, Nout in model.linears():
        t, u, _ = gemm(chip, M, K, Nout, fmt)
        comp += t
        utils.append(u)
        net += act_traffic(chip, M, K, Nout)
    # attention: query heads sharing a key/value head are stacked (grouped-
    # query attention); prefill is causal, so on average half the history
    group, kvh = model.heads // model.kv_heads, model.kv_heads
    c_eff = max(1, ctx // 2) if prefill else ctx
    t1, _, _ = gemm(chip, tokens * group, model.hd, c_eff, "fp8", count=kvh * batch)
    t2, _, _ = gemm(chip, tokens * group, c_eff, model.hd, "fp8", count=kvh * batch)
    comp = (comp + t1 + t2) * model.layers
    net *= model.layers
    # output layer: only the last position of a prompt, every new token in decode
    out_rows = batch
    t_head, _, _ = gemm(chip, out_rows, model.d, model.vocab, fmt)
    comp += t_head
    vu = vector_time(chip, model, M, c_eff)

    wbytes = model.layers * model.layer_params() * (BITS[w_fmt] + 8 / 32) / 8   # + one scale per 32
    head_bytes = model.vocab * model.d * (BITS[w_fmt] + 8 / 32) / 8
    kv_per_tok = 2 * model.layers * model.kv_heads * model.hd * 1               # FP8 cache
    kv = kv_per_tok * batch * (tokens if prefill else ctx)                       # write / read
    rate, mem_limit = hbm_rate(chip)
    mem = (wbytes + head_bytes + kv) / rate
    chain = chain_time(chip, model, ctx, w_fmt) if not prefill else 0.0
    parts = dict(compute=comp, vector=vu, memory=mem, network=net, chain=chain)
    total = max(parts.values())
    bound = max(parts, key=parts.get)
    if bound == "memory":
        bound = f"memory: {mem_limit}"
    return dict(parts, total=total, bound=bound, engine_use=sum(utils) / len(utils),
                weights_gb=(wbytes + head_bytes) / 1e9, kv_gb=kv_per_tok * batch * ctx / 1e9,
                hbm_bytes=wbytes + head_bytes + kv)


def edge_hops(chip):
    """Average hops from a memory controller's edge port to a tile, over all
    ports (weighted by their channels) and all tiles."""
    ports, share = _ports(chip)
    tiles = [(x, y) for x in range(chip.mesh_w) for y in range(chip.mesh_h)]
    tot = sum(c * sum(abs(px - x) + abs(py - y) + 1 for x, y in tiles)
              for (_, px, py), c in zip(ports, share))
    return tot / (sum(share) * len(tiles))


def energy(chip, model, r, tokens, batch, w_fmt):
    """Joules of one step (r from step()), by part. Engines: computing
    for the compute time, idle (clock running, measured) for the rest of the
    step. HBM: every byte read. Network: weights and cache from the edge to
    the tiles (average hops), activations one hop per tile they reach. Tile
    memory: weights written once and read once per 32 tokens, activations
    written and read once. Vector units busy for their time. Leakage: blocks
    (measured) and memory (ASSUMED) for the whole step."""
    T, comp = r["total"], r["compute"]
    state = "fp4" if w_fmt == "fp4" else "fp8"
    e = {}
    e["engines computing"] = chip.tiles * chip.engine_mw_at(state) * 1e-3 * comp
    e["engines idle"] = chip.tiles * chip.engine_mw_at("idle") * 1e-3 * (T - comp)
    e["vector units"] = chip.tiles * chip.vu_mw * 1e-3 * r["vector"]
    e["HBM"] = r["hbm_bytes"] * 8 * chip.hbm_pj_bit * 1e-12
    act_bytes = r["network"] * chip.word_bytes * chip.f * chip.tiles
    e["network"] = (r["hbm_bytes"] * edge_hops(chip) + act_bytes) * 8 * chip.noc_pj_bit_hop * 1e-12
    reads = math.ceil(tokens * batch / chip.N)
    e["tile memory"] = (r["hbm_bytes"] * (1 + reads) + 2 * act_bytes) * 8 * chip.sram_pj_bit * 1e-12
    mb = (chip.tiles * chip.tile_kb) / 1024 + chip.shared_mb
    e["leakage"] = (chip.tiles * 64 * chip.blk_mw_leak + mb * chip.sram_leak_mw_mb) * 1e-3 * T
    return e


# ------------------------------------------------------------------ study
H100 = dict(name="H100 SXM (same roofline, published peaks)", fp8_mults=990e12,
            hbm=3.35e12, hbm_share=0.8, watts=700)   # published board power limit


def h100_step(model, tokens, ctx, batch, w_fmt, prefill):
    """The same roofline for an H100 with published figures (989 dense FP8
    TFLOPS = about 990 trillion multiplications, 3.35 TB/s), ASSUMED 80% of
    peak bandwidth; no engine shape rule, so it flatters the H100's compute."""
    M = tokens * batch
    c_eff = max(1, ctx // 2) if prefill else ctx
    mults = model.layers * (M * model.layer_params() +
                            2 * M * model.heads * model.hd * c_eff) + batch * model.vocab * model.d
    comp = mults / H100["fp8_mults"]
    wbytes = (model.layers * model.layer_params() + model.vocab * model.d) * (BITS[w_fmt] + 0.25) / 8
    kv = 2 * model.layers * model.kv_heads * model.hd * batch * (tokens if prefill else ctx)
    mem = (wbytes + kv) / (H100["hbm"] * H100["hbm_share"])
    return max(comp, mem)


def study(chip):
    model = QWEN05
    rows = []
    for w, a in (("fp4", "fp8"), ("fp8", "fp8")):
        for prompt in (512, 2048, 8192, 32768):
            r = step(chip, model, prompt, prompt, 1, w, a, prefill=True)
            h = h100_step(model, prompt, prompt, 1, w, True)
            rows.append(dict(phase="prefill", weights=w, acts=a, batch=1, ctx=prompt,
                             ms=1e3 * r["total"], tokens_s=prompt / r["total"],
                             per_user=None, bound=r["bound"], engine_use=r["engine_use"],
                             h100_tokens_s=prompt / h, parts=_ms(r),
                             **_power(chip, model, r, prompt, 1, w, prompt / h)))
        for batch, ctx in ((1, 2048), (1, 32768), (16, 2048), (64, 2048), (256, 2048), (64, 32768)):
            r = step(chip, model, 1, ctx, batch, w, a, prefill=False)
            fits = r["weights_gb"] + r["kv_gb"] <= chip.hbm_gb
            h = h100_step(model, 1, ctx, batch, w, False)
            rows.append(dict(phase="decode", weights=w, acts=a, batch=batch, ctx=ctx,
                             ms=1e3 * r["total"], tokens_s=batch / r["total"],
                             per_user=1 / r["total"], bound=r["bound"],
                             engine_use=r["engine_use"], fits=fits,
                             h100_tokens_s=batch / h, parts=_ms(r),
                             **_power(chip, model, r, 1, batch, w, batch / h)))
    return rows


def _power(chip, model, r, tokens, batch, w, h100_tokens_s):
    e = energy(chip, model, r, tokens, batch, w)
    J = sum(e.values())
    g = Chip("gated", **{k: v for k, v in asdict(chip).items() if k not in ("name", "clock_gating")},
             clock_gating=True)
    Jg = sum(energy(g, model, r, tokens, batch, w).values())
    return dict(watts=J / r["total"], joules=J, energy={k: round(v / r["total"], 2) for k, v in e.items()},
                tokens_j=tokens * batch / J, h100_tokens_j=h100_tokens_s / H100["watts"],
                watts_gated=Jg / r["total"], tokens_j_gated=tokens * batch / Jg)


def _ms(r):
    return {k: round(1e3 * r[k], 4) for k in ("compute", "vector", "memory", "network", "chain")}


def onchip_weights(chip, model, w_fmt):
    """Local memory per tile needed to keep all weights on the chip (no HBM
    reads for weights in decode)."""
    total = (model.layers * model.layer_params() + model.vocab * model.d) * (BITS[w_fmt] + 0.25) / 8
    have = chip.tiles * chip.tile_kb * 1024 + chip.shared_mb * 2 ** 20
    need_tile = (total - chip.shared_mb * 2 ** 20) / chip.tiles / 1024
    return total / 2 ** 20, have / 2 ** 20, need_tile


def write_report(chip, rows, out_md, out_json):
    model = QWEN05
    words, where = network_limit(chip)
    rate, lim = hbm_rate(chip)
    L = []
    L.append("# Whole-chip performance model: Qwen2.5-0.5B - generated by tools/chip_model.py\n")
    L.append("Roofline for throughput plus a dependency chain for latency: optimistic.\n")
    L.append("## The chip\n")
    L.append("| Item | Value | Source |\n|---|---|---|")
    L.append(f"| Tiles (32x32 engine + vector unit + {chip.tile_kb} KB) | {chip.tiles} ({chip.mesh_w} x {chip.mesh_h} mesh) | assumed (D-030 sizing) |")
    L.append(f"| Clock | {chip.clock_ghz * 1e3:.0f} MHz | measured, engine layout (typical) |")
    L.append(f"| Peak 8-bit multiplications | {chip.mults_per_s('fp8') / 1e12:,.0f} trillion/s (score {chip.score:.2f}) | counted |")
    L.append(f"| HBM | {chip.hbm_channels} channels, {chip.hbm_peak / 1e12:.2f} TB/s peak, {chip.hbm_gb} GB | assumed (HBM3 class) |")
    L.append(f"| HBM share of peak when many tiles stream | {100 * chip.hbm_share:.0f}% | measured (make test-fabric) |")
    L.append(f"| Network word, delivery limit from HBM | {chip.word_bytes} B; {words:.1f} words/tick at the busiest place ({where}) = {words * chip.word_bytes * chip.f / 1e12:.2f} TB/s | counted (XY routing) |")
    L.append(f"| Weight streaming rate used | {rate / 1e12:.2f} TB/s, set by {lim} | |")
    L.append(f"| Engine power, computing (FP8 weights) | {chip.tiles * chip.engine_mw_at('fp8') / 1e3:,.0f} W ({chip.engine_mw_at('fp8') / 1e3:.2f} W per engine) | {BLK[4]} |")
    L.append(f"| Engine power, nothing to do | {chip.tiles * chip.engine_mw_at('idle') / 1e3:,.0f} W ({chip.engine_mw_at('idle') / 1e3:.2f} W per engine) | {BLK[4]}{'; clock gated' if chip.clock_gating else '; no clock gating yet'} |")
    L.append("")
    L.append("## Network: how fast HBM answers reach the tiles\n")
    L.append("| Routing of answers | Where weights live | Rate | Set by |\n|---|---|---|---|")
    for rt, pl in (("xy", "interleaved"), ("inward", "interleaved"), ("xy", "straight"), ("inward", "straight")):
        c = Chip("variant", **{k: v for k, v in asdict(chip).items() if k not in ("name", "routing", "placement")},
                 routing=rt, placement=pl)
        r_, w_ = hbm_rate(c)
        L.append(f"| {rt} | {pl} | {r_ / 1e12:.2f} TB/s | {w_} |")
    L.append("")
    L.append("## Results\n")
    L.append("| Phase | W/A | Batch | Context | Time per step | Tokens/s (all users) | Tokens/s per user | Limited by | Engine use (weight layers) | Tokens/s, XY only (before D-032) | H100, same model of it |")
    L.append("|---|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        pu = "-" if r["per_user"] is None else f"{r['per_user']:,.0f}"
        note = "" if r.get("fits", True) else " (does not fit in HBM)"
        L.append(f"| {r['phase']} | {r['weights']}/{r['acts']} | {r['batch']} | {r['ctx']:,} | "
                 f"{r['ms']:.3f} ms | {r['tokens_s']:,.0f}{note} | {pu} | {r['bound']} | "
                 f"{100 * r['engine_use']:.0f}% | {r['xy_tokens_s']:,.0f} ({r['xy_bound']}) | "
                 f"{r['h100_tokens_s']:,.0f} |")
    L.append("")
    L.append("Time of each part per step (ms; the largest sets the step):\n")
    L.append("| Phase | W/A | Batch | Context | Compute | Vector unit | Memory | Network (activations) | Chain |")
    L.append("|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        p = r["parts"]
        L.append(f"| {r['phase']} | {r['weights']}/{r['acts']} | {r['batch']} | {r['ctx']:,} | "
                 f"{p['compute']} | {p['vector']} | {p['memory']} | {p['network']} | {p['chain']} |")
    L.append("")
    L.append("## Power\n")
    L.append("Engines: measured on the block's gates with real Qwen data (results/power_blocks.md);")
    L.append(f"zero-delay simulation, so glitches are not counted. HBM {chip.hbm_pj_bit} pJ/bit, network "
             f"{chip.noc_pj_bit_hop} pJ/bit per hop ({edge_hops(chip):.1f} hops from the edge on average), tile memory "
             f"{chip.sram_pj_bit} pJ/bit, vector unit {chip.vu_mw:.0f} mW busy, memory leakage "
             f"{chip.sram_leak_mw_mb} mW/MB: ASSUMED (7 nm class). Not counted: chip-wide clock wiring, "
             "control, PCIe and other I/O, power-supply losses. H100: its published 700 W limit; in "
             "memory-bound decode it may draw less, so its figure is a lower bound.\n")
    parts = list(rows[0]["energy"])
    L.append("| Phase | W/A | Batch | Context | Chip power | " + " | ".join(parts) +
             " | Tokens per joule | H100 tokens per joule | Imbewu / H100 | With clock gating: power, tokens per joule |")
    L.append("|---|---|---|---|---|" + "---|" * len(parts) + "---|---|---|---|")
    for r in rows:
        L.append(f"| {r['phase']} | {r['weights']}/{r['acts']} | {r['batch']} | {r['ctx']:,} | "
                 f"**{r['watts']:,.0f} W** | " + " | ".join(f"{r['energy'][k]:,.0f}" for k in parts) +
                 f" | {r['tokens_j']:,.1f} | {r['h100_tokens_j']:,.1f} | {r['tokens_j'] / r['h100_tokens_j']:.2f}x |"
                 f" {r['watts_gated']:,.0f} W, {r['tokens_j_gated']:,.1f} |")
    L.append("\n(Part columns in watts, averaged over the step.)\n")
    for w in ("fp4", "fp8"):
        tot, have, need = onchip_weights(chip, model, w)
        L.append(f"- All weights in {w.upper()}: {tot:.0f} MB; on-chip memory {have:.0f} MB; keeping them "
                 f"all on chip needs about {need:,.0f} KB per tile.")
    os.makedirs(os.path.dirname(out_md), exist_ok=True)
    with open(out_md, "w") as fh:
        fh.write("\n".join(L) + "\n")
    with open(out_json, "w") as fh:
        json.dump(dict(chip=asdict(chip), model=asdict(model), rows=rows), fh, indent=2)
    return "\n".join(L)


# ------------------------------------------------------------------ validation
def validate():
    """Run the v5 engine (DRAIN = 1) in simulation at N = 4, 8, 16 and check
    that the last result leaves exactly 3N + 8 ticks after the last beat."""
    out = os.path.join(ROOT, "build", "chip_model_validate")
    os.makedirs(out, exist_ok=True)
    good = True
    for n in (4, 8, 16):
        jobs = "30" if n < 16 else "8"
        subprocess.run([sys.executable, os.path.join(ROOT, "tools", "gen_v4_vectors.py"), str(n), out, jobs, "16"],
                       check=True, capture_output=True)
        sim = os.path.join(out, f"tb_{n}")
        subprocess.run(["iverilog", "-g2012", f"-DGRID_N={n}", "-DV5", "-DGROUP=16", "-DDRAIN", "-o", sim]
                       + [os.path.join(ROOT, p) for p in ("rtl/mx_mul.v", "rtl/fp32_add_fx.v", "rtl/pe_v5.v",
                                                         "rtl/systolic_v5.v", "tests/tb_systolic_v4.v")],
                       check=True)
        for s in ("same", "mixed", "stress"):
            pre = os.path.join(out, f"v4_N{n}_{s}")
            log = subprocess.run(["vvp", "-n", sim, f"+PRE={pre}"], check=True, capture_output=True,
                                 text=True).stdout
            beats = int(open(pre + "_meta.hex").readline(), 16)
            ticks = int(re.search(r"in (\d+) ticks", log).group(1))
            ok = ticks == beats + 3 * n + 8 and "PASS" in log
            good &= ok
            print(f"N={n:2d} {s:6s}: {beats} beats, measured {ticks} ticks, rule {beats + 3 * n + 8}: "
                  f"{'exact' if ok else 'DIFFERENT'}")
    print("engine tick rule vs simulation:", "all exact" if good else "MISMATCH")
    return good


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--validate", action="store_true")
    ap.add_argument("--clock", type=float, default=None, help="clock in GHz (default: measured 0.85)")
    args = ap.parse_args()
    if args.validate:
        sys.exit(0 if validate() else 1)
    chip = Chip("Imbewu D-026 chip, as measured")
    if args.clock:
        chip.clock_ghz = args.clock
    rows = study(chip)
    xy = Chip("xy", **{k: v for k, v in asdict(chip).items() if k not in ("name", "routing")},
              routing="xy")
    for r, q in zip(rows, study(xy)):
        r["xy_tokens_s"], r["xy_bound"] = q["tokens_s"], q["bound"]
    suffix = "" if not args.clock else f"_{int(args.clock * 1000)}mhz"
    print(write_report(chip, rows, os.path.join(ROOT, "results", f"chip_model{suffix}.md"),
                       os.path.join(ROOT, "results", f"chip_model{suffix}.json")))


if __name__ == "__main__":
    main()
