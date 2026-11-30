# Decision log

Every major decision, with the reason. Newest at the bottom.

### D-001 - Open-source foundations, starting from the ET-SoC-1 family of ideas
The strongest open-source AI chip is the Esperanto ET-SoC-1 (1,024 RISC-V
cores, ~40 W), released under Apache 2.0 by Ainekko's AI Foundry. We study it
and other open designs (Vortex, XiangShan) as public references.

### D-002 - Stage 4 (data-centre AI chip) is the primary focus
Founder's decision. South Africa's ambition to build its own AI models makes
a data-centre design the strongest case for government backing. We design and
prove it in simulation first; manufacturing comes with funding and engineers.

### D-003 - Clean design: public and legitimate sources only
No leaked or confidential designs or documents, even for study. A design
shaped by someone else's trade secrets is legally contaminated, which would
fail investor and government due diligence and invite lawsuits. We use papers,
patents, conference talks, teardown analyses and open-source designs under
their licences. This record of clean origin is itself an asset in the pitch.

### D-004 - Free, open-source tools for all simulation and testing
Icarus Verilog for simulation, Yosys for converting designs into gates, and
later OpenROAD/OpenLane with open process kits (SkyWater 130 nm, GF180) for
layout. Cost: R0.

### D-005 - Continuity through this repository
Claude's memory between chats is limited. This repository is the permanent
record. Each work session starts by reading ROADMAP.md and DECISIONS.md and
ends by updating them.

### D-006 - Systolic array for the compute core
The matrix-multiply engine is a systolic array: a grid of simple cells that
pass numbers to their neighbours. It's a well-published, proven approach
(Kung & Leiserson 1978; Google's TPU papers), uses little power because data
is reused instead of fetched repeatedly from memory, and scales by making the
grid larger. First version: 4x4, INT8 inputs, INT32 results.

### D-007 - Sole focus on the data-centre chip (Stage 4)
Founder's decision. Stages 1-3 (edge chips, inference cards, model-support
products) are removed from the plan. All work goes to the data-centre AI
accelerator and its simulation-based pitch package. Replaces the "ladder"
in earlier versions of VISION.md.

### D-008 - Five design goals
Founder's definition of what the data-centre chip must achieve: massive
parallel computation with flexible precision (G1), high-speed chip-to-chip
communication (G2), ultra-fast memory bandwidth (G3), low-latency,
high-throughput inference (G4) and performance per watt (G5). Each roadmap
item is tagged with the goals it serves.

### D-009 - Open standards for precision and chip-to-chip links
Low-precision formats follow the open OCP Microscaling (MX) specification
(MXFP8, MXFP4 and others) rather than a private format. Chip-to-chip links
build on open industry standards (UALink, Ultra Ethernet) rather than
copying NVLink. Both keep the design clean (D-003) and compatible with
the wider industry.

### D-010 - Streaming engine with tagged data
Version 2 of the matrix engine tags each number with "valid" and "last"
instead of using a central controller to start and stop jobs. Jobs run back
to back, utilisation rises from ~33% to 99.5%, and the shared dimension K
can vary per job. Cost: ~7% more logic. Version 1 (`rtl/systolic_array.v`)
stays in the repository as the simple reference design.

### D-011 - Multi-format engine with exact fixed-point accumulation
Version 3 supports INT8, FP8 E4M3 and FP4 E2M1 (OCP MX v1.0) in one cell,
selected per job by a tag that travels with the data. Products are summed
exactly in a 48-bit fixed-point total (smallest step 2^-18) instead of a
rounding floating-point adder: simpler, exactly verifiable, no rounding error
within a block. MX block scales are applied on the way out as an exponent.
Cost: the cell is 2.2x the INT8-only cell; reduction plans are in
docs/RESULTS.md. FP4 packs two numbers per lane for 2x speed.

### D-012 - Independent Python reference model for verification
Expected answers for the multi-format engine come from tools/gen_mx_vectors.py,
which decodes numbers with the public ml_dtypes library, not with logic copied
from the design, so a shared mistake in design and test is unlikely.

### D-013 - Workstreams answering the limits of an AI-led design team
An external review (another AI tool, shared by the founder) listed six
limits of a founder-plus-AI team: specification, complexity, verification,
physical design, software stack and industry gatekeepers. All six are real;
none blocks the simulation-based pitch, and our plan already requires human
engineers before money is spent on manufacturing. In response the roadmap
adds five workstreams: W1 verification depth (formal proofs, coverage,
lint), W2 real physical numbers (open layout flow), W3 software stack
(PyTorch to Imbewu), W4 an early performance model, W5 people and partners
(external review, advisor, design house, export-control advice). The
software stack was the largest gap in the earlier plan.

### D-014 - Honest scope statement in all pitch material
Every pitch document states plainly that simulation proves the architecture
works, not that the chip is ready to manufacture, and names what is needed
to get there (engineers, licensed blocks, a design house, funding).

### D-015 - INT8/FP8 are the main inference formats; add a mixed FP4 x FP8 mode
The accuracy check (docs/RESULTS.md, 2026-11-22) showed MXINT8 and MXFP8
lose under 4% on three public models, while plain MXFP4 for both weights and
activations loses 51-140%. FP4 weights with FP8 activations loses 14-45%.
So: INT8 and FP8 are the default inference formats; FP4 is offered for
weights, paired with FP8 activations. The engine will gain a mode where the
two inputs of a job use different formats. FP4 accuracy techniques (smaller
blocks, rotations) will be evaluated in software before adding hardware.

### D-016 - Cross-block sums inside the engine are the next hardware priority
The performance model (docs/RESULTS.md, 2026-11-22) shows today's engine
cannot use FP4's double speed on grids larger than 16x16, because one MX
block of FP4 (16 beats) is shorter than the minimum job length (N beats).
Summing many blocks inside the engine (precision v2) removes the limit:
1.76x faster prompt processing in FP4 on the concept chip. It also removes
the need to add partial sums outside the engine. Done before tiling.

### D-017 - Share and pipeline the FP32 adders in the version 4 engine
Version 4 is correct (docs/RESULTS.md, 2026-11-22) but each cell is 4.3x
larger than version 3, three quarters of it the FP32 adder, and the whole
multiply-and-add happens in one tick. Since cells in a row finish a block
one tick apart, one adder can serve many cells in turn (one per 16 cells
for FP4, per 32 for FP8), and it can be split over several ticks. This is
the next hardware step, judged by the same tests and proofs.

### D-018 - Version 5 is the reference engine; blocks of at least 16 beats
Version 5 (shared two-tick FP32 adders, groups of 16 cells) gives the same
bit-exact answers as version 4 at less than half the size, and is formally
proven never to double-book an adder provided every MX block has at least
min(16, N) beats. Standard MX blocks always meet this; software pads a
short final block with zeros. Versions 3 and 4 stay in the repository as
the record of how the design got here.

### D-019 - Physical estimates first on open libraries, then with a partner
Area and clock speed are measured on open cell libraries (SKY130 and an
open 45 nm library) with free tools. They show the design is buildable and
where its slow paths are, but a data-centre chip needs a 3-5 nm process
whose libraries are licensed under NDA. Real numbers for the pitch's target
chip will come from a foundry or design-house partner (W5); until then all
advanced-node figures are labelled as assumptions.

### D-020 - Pack FP4 weights two per lane in mixed jobs
The first compiled model layer (docs/RESULTS.md, 2026-11-23) showed that
FP8 x FP4 jobs move FP4 weights one per 8-bit lane, the same memory
traffic as FP8, so the decode speed-up FP4 weights promise is not yet
real. The engine and data layout will carry two FP4 weights per lane in
mixed jobs (the activation side then supplies two FP8 numbers per beat),
before any FP4 speed claim is made in pitch material.

### D-021 - Attention scores (Q x K^T) get a 16-bit path (MXINT16)
Running a whole model on Imbewu's arithmetic (docs/RESULTS.md, 2026-11-23)
showed that 8-bit MX blocks are fine for the linear layers, the output
layer and probabilities x V, but not for Q x K^T: it alone took the loss
from about +6% to +13% (INT8 no better, so the cause is the shared block
scale). With Q x K^T in BF16 the loss returns to +6.4%; with MXINT16
(16-bit whole numbers sharing one power-of-two scale per block of 32) to
+6.25%, the same as FP32; smaller 8-bit blocks do not help (+10% to +15%).
MXINT16 is chosen over BF16: same accuracy, and it keeps the engine's exact
block sums (BF16 gives every number its own exponent, needing much wider
adders). Pitch material quotes this configuration and states the
requirement.

Update (same day): only K needs the extra precision (Q 8-bit x K 16-bit:
+6.28%). So the requirement is met on today's engine, with no new
hardware: the compiler splits each block of K (14-bit MX whole numbers)
into a high and a low MXINT8 block and repeats Q's block; the engine's
exact block sums do the rest. Whole model: +6.54% (FP8 weights). Cost:
half speed for Q x K^T only (a few per cent of total time up to 4k tokens
of context). Dedicated MXINT16 hardware is kept as an option for very long
contexts.

### D-022 - Tiles share activation reads (broadcast by joining reads in flight)
The multi-tile simulation (docs/RESULTS.md, 2026-11-24) showed that when
memory is the limit, extra tiles add nothing, and that two thirds of the
reads were the same activations fetched by each tile. The cluster now
merges identical reads: a tile asking for an address already being read
(this tick or a few reads earlier, answer not yet returned) joins that
read. Chosen over a separate broadcast bus driven by a scheduler because it
needs no change to the tiles' programs and works even when tiles drift a
few words apart. Commands get a weight-address field (w_at) so many
commands can share one copy of their activations. Measured: 1.4x (2 tiles)
and 1.8x (4 tiles) faster on one memory channel; memory reads halved in
every multi-tile case.

### D-023 - Post-processing stage in the tile (vector unit + MX rounding + transpose)
The vector unit (version 1) worked on its own. To run layers back to back
without software in between, the tile gets a post-processing stage
between the engine and main memory: per command, store FP32 answers,
round them into MX blocks, or run a vector-unit program and then round;
results are written in the engine's own input layout, and a "wait" flag
lets the next command read them. Rounding in hardware follows exactly the
compiler's rule (so the whole-model accuracy results still hold). For now
results pass through main memory, the simplest correct design; keeping
them on chip is a later optimisation. Measured: bit exact on 18 chained
runs; the vector unit becomes the slowest step for SiLU, so its speed is
the next performance question.

### D-024 - One-instruction 2^x and 1/x in the vector unit
Measured (`tools/vu_budget.py`): with software exp and 1/x the vector unit
would take longer than the engine for small models and long contexts.
Version 2 adds 2^x and 1/x as single instructions (defined exactly in
`tools/vu_asm.py`, tables generated from the definition) and constant
operands. SiLU 50 -> 7 and softmax 41 -> 11 instructions per vector.
Accuracy below 2^-21 relative; whole-model perplexity +6.88% vs +6.54%
before (FP8 weights). Chosen over fused multiply-add alone (smaller gain)
and over more lanes (more area, same instruction count). The same 1:N
ratio of vector lanes to engine multiply-adds as TPUv2 at N = 16.

### D-025 - Layout flow: OpenROAD from litex-hub, no `dc2` in logic synthesis
The layout tools come from the litex-hub conda channel, with Anaconda's
main channel added for the older libraries OpenROAD 2.0-12381 needs (the
channel's own build cannot be solved without it; Anaconda's terms apply
to that channel). Chosen over building OpenROAD from source (hours per
fresh session) and over the "openroad" PyPI package (no author, no build
record). In logic synthesis ABC's `dc2` step is dropped: it rebuilt the
Kogge-Stone adders of D-019 as ripple chains and halved the clock (about
52 MHz instead of 106 MHz on the first layout). Slow and fast corner
libraries come from litex-hub's open_pdks.sky130a package, checked against
its published SHA-256.

### D-026 - New target: an H100-class design on paper
Decided 2026-11-26 by the project owner. The target is a complete chip
design, not manufactured, whose estimated peak is in the same league as
NVIDIA's H100: about 500 engines of 32x32 (about 512,000 multiplier
cells, two 4-bit products per cell), a clock of about 1.2-1.6 GHz, on-chip
memory, a network between engines, and a memory interface modelled at
HBM speed (about 3 TB/s, 80 GB) within a power budget of about 700 W.
Modern-process numbers come from the open ASAP7 predictive 7 nm kit and
published scaling data, labelled as estimates; the design (RTL) is kept
separate from the process so it can be redone later on a real 4 nm kit.
Whole-chip results come from exact checks of one engine and tile (gate
level, formal proofs) plus a performance model, not from a gate-level
simulation of every engine.

How the limits are handled (owner's discussion, 2026-11-26):
- Simulation: the 500 engines are identical, so one engine (and one tile)
  is proven equal to its design at gate level; the whole chip is simulated
  at design level (Verilator, several threads); throughput, memory traffic
  and energy for a real model (Qwen2.5-0.5B) come from a performance
  model; timing is computed per tile (static timing), not simulated.
- Computing power: this session's machine has 4 cores and a fixed size.
  For larger layouts, a rented cloud machine (64-192 cores); for running
  the real design fast, cloud FPGAs (a few engines each); hardware
  emulators (as NVIDIA uses) only much later.
- ASAP7 gaps: no memory generator (on-chip memories are stand-in blocks
  with estimated size and speed), no interface circuits (the HBM
  interface is modelled, not laid out), and its numbers are predictions
  that could be off by a noticeable margin. ASAP7 is 7 nm; 4 nm figures
  come from scaling with published data.
- Expectation: if all of it works, about 60-80% of an H100's peak 8-bit
  rate on paper; a fair overall judgement lower (real use rarely reaches
  peak, estimates are not silicon, and the network, power delivery and
  verification of a chip that size are the main risks). Manufacturing, a
  licensed HBM interface and a software stack are outside this target.

The owner's 0-10 scale (how progress is reported to the owner):
- 10 = NVIDIA H100. The score is 10 x (this design's peak 8-bit
  multiplications per second / the H100's, about 1,000 trillion per
  second; NVIDIA's "2,000 trillion" counts each multiply-add as two).
- Peak = multiplier cells x multiplications per cell per tick x ticks per
  second, using the slowest-path clock measured or estimated so far.
- 2026-11-26 (start of the D-026 work): 4x4 engine, SKY130, 109 MHz, 16
  cells: about 1.7 billion per second, so about 0.00001.
- Target: about 4-8 on paper; a fair overall score about 3-5 (real use
  rarely reaches peak; estimates are not silicon).
- After every step that changes the cell count or the clock, the session
  tells the owner the new score and what moved it, in plain language, and
  logs it in docs/RESULTS.md. Other scores the owner has seen (basic ideas
  6-7, checked to be correct 7-8, ready to manufacture 2, software 2-3)
  are judgements, not formulas; update them only with a reason.

### D-027 - Two-tick multiply in the engine cell; one layout flow for SKY130 and ASAP7
The third SKY130 layout showed the cell's one-tick multiply (decode, 9 x 9
multiply, shift into place, sum of the two FP4 products) was the slowest
path at every corner. The multiply now takes two ticks: `mx_mul_s1` decodes
and multiplies the significands, a register holds the two 18-bit products
and their 5-bit shifts, and `mx_mul_s2` shifts and adds. `mx_mul` is the two
halves joined, so the exhaustive multiplier test (every input) checks the
split. Cost: about 60 more flip-flops per cell, and output rows leave one
tick later (N + 9 + r ticks after a job's last beat). The adder rules are
unchanged (an MX block still needs max(min(G, N), 7) beats), because the
extra tick delays a cell's requests and answers alike. Cutting after the
multiply was chosen over cutting after the decode: it splits the path into
two halves of similar depth with fewer flip-flops.

The layout scripts now take the process as a setting (`PDK=sky130hd` or
`PDK=asap7`, `tools/w2_pdk.tcl`). ASAP7 files come from OpenROAD-flow-
scripts at a pinned commit, checked against `tools/w2_asap7.sha256`. ASAP7
is timed at its typical corner (TT: 25 C, 0.70 V), slow (SS: 100 C, 0.63 V)
and fast (FF: 0 C, 0.77 V). Many published ASAP7 results quote the fast
corner (the flow's default); ours quote typical and slow, as for SKY130.

### D-028 - On-chip network: a mesh of credit-based routers, XY routing
Chosen for the about-500-tile target (D-026), replacing the central
arbiter of `cluster.v`, which cannot reach hundreds of tiles in one tick.
Each tile has a router (`rtl/noc_router.v`) wired to its four neighbours
(`rtl/noc_mesh.v`): one flit (one word plus its destination) per link per
tick, a small queue per input, credit-based flow control (send only when
the next queue has room), round-robin choice per output, all outputs
registered (one hop per link per tick, so the network's speed does not
depend on its size). Routing is XY (east/west first, then north/south),
which cannot deadlock; requests and answers will use two separate meshes,
so answers can never be stuck behind requests (the usual cause of protocol
deadlock). Memory controllers sit on the left and right edges. Single-flit
packets: a flit carries one whole word, so there is no packet reassembly.
Proven for one router at queue depths 2 and 4 (`formal/fv_noc_router.v`):
no queue overflow, no lost or invented credits, the right turn for every
flit, no flit lost or invented, and fairness (a waiting flit is passed
over at most 4 times). Whole meshes are checked by random traffic
(`make test-noc`). Not chosen: a ring (too slow for 500 stops),
wormhole routing with multi-flit packets (more complex, and our words are
already wide), adaptive routing (needs extra deadlock rules). Open: flit
width for the chip (256 or 512 bits per word), and whether 2 ticks per hop
(queue, then output register) must become 1 (bypass when the queue is empty).

### D-029 - HBM memory controller: one per pseudo-channel, first ready, first come
`rtl/hbm_ctrl.v` drives one HBM pseudo-channel (16 banks in 4 groups).
Every tick it issues a read or write for the oldest request whose row is
already open, and an open or close for the oldest request whose bank can
take one now ("FR-FCFS", the usual policy); it never closes a row a queued
request still hits, keeps requests to the same word in order (a read
after a write sees the new data), and refreshes on time. Row and column
commands use separate buses, as in HBM. Address map {row, column high,
bank, column low 2 bits}: a stream of words keeps all 16 banks busy.
Every request gets one tagged answer (read data or write acknowledgement),
possibly out of order, which suits the network (D-028). Timing parameters
are HBM3-like values in ticks at about 1.2 GHz (estimates, not a datasheet).
Checked against a DRAM model that tests every timing rule and the data
(`make test-hbm`): 0 errors; data bus busy 89-91% when streaming, 33% on
random reads (the four-activates-per-window rule caps random reads at
40%), 35% on mixed random reads and writes. The HBM interface circuit
(PHY) and the DRAM itself are licensed parts and are modelled, not built.
A chip like the target has about 160 pseudo-channels (5 stacks x 32).

### D-030 - On-chip memory blocks, and the memory system wired together
Shared on-chip memory (like a GPU's "L2") is a set of blocks spread over
the mesh, each a network node (`rtl/sram_node.v`: one access per tick,
answer L ticks later, stand-in array). HBM controllers are nodes too
(`rtl/mc_node.v`: a small queue, then `hbm_ctrl.v`). Requests and answers
travel on two separate meshes. Each answer is addressed to its tile by
the request's source coordinates and tag, so answers may come back in any
order. Bank hashing is on in `hbm_ctrl.v` (bank XOR low row bits): with
many tiles streaming at once it doubled the share of HBM bandwidth used
(27% -> 58-61% in `make test-fabric`).

Size and speed estimates for on-chip memory (ASAP7 has no memory
generator): ASAP7's stand-in block in OpenROAD-flow-scripts
(`fakeram7_256x32`: 1 KB, 344 µm², data 0.22 ns after the clock) gives
about 24 Mbit per mm², the same as published 7 nm high-density SRAM
(bit cell 0.027 µm², about 0.042 µm² per bit with the block's own
circuits). Published 5 nm cells are 0.021 µm² (about 31 Mbit/mm² as
blocks). So 50 MB of shared memory (an H100's L2) is about 13 mm² of
blocks at 4-5 nm, plus wiring; 256 KB per tile x 500 tiles (128 MB) about
33 mm². Large blocks are slower than the 1 KB stand-in: L = 2 ticks is
optimistic for big blocks, and the performance model uses more.

Sizing finding for the full chip: 5 HBM3 stacks have 160 pseudo-channels
of about 25.6 GB/s each, i.e. 0.67 words of 32 bytes per tick at
1.2 GHz. A router port carries 1 word per tick, and a 24 x 21 mesh has
only 42 nodes on its left and right edges, so (a) controllers go on all
four edges (90 nodes) and (b) words become 64 bytes, or edge routers get
two local ports. The middle of the mesh (21 links each way) is also
close to full when every tile streams weights from HBM at once: the
performance model (step 5) checks this before the design is fixed.

### D-031 - The 32x32 engine as one block repeated 64 times; results handed down the columns
A flat 32x32 engine (about 3.5 million gates) is too big for one layout run
on the 4-core, 15 GB machine (the 4x4 engine's detailed routing alone
took 70 minutes and 10.7 GB). So the engine is built from one block laid
out once and repeated, as real chips are: `v5_blk` in `rtl/systolic_v5.v`,
16 cells of a row and the FP32 adder they share (`v5_grp`, now a module
of its own; nothing else changed). A 32x32 engine is 32 rows x 2 blocks.
Each block's pins sit where its neighbours' pins are
(`tools/w2_blk_pins.tcl`), so all wires between blocks are short.

The mux read-out (one 32-way choice of a 1,024-bit row every tick) would
bring all 32,768 result wires to one place, which does not scale. Option
`DRAIN = 1` instead hands results down each column: each block keeps its
row's results in the tick the mux would have read them (a row's first
result can change again one tick later, so it must be caught then),
puts them on the column's hand-down register two ticks per row later,
and they reach the bottom in order. Every output (valid, row number,
row) comes exactly N ticks later than the mux version's; jobs can still
run back to back (row r enters the hand-down registers at tick
2r + 1 and passes row k at r + k + 1, so two rows never meet in one register; worked out by hand and checked by the test, not yet by a proof).
Cost: 1,024 extra flip-flops per block (17% of its 5,849); latency + N
ticks at the end of each job (32 ns at 1 GHz, small against jobs of
thousands of ticks). `DRAIN = 0` stays the default, so all existing tests
and proofs apply unchanged; `make test-drain` checks `DRAIN = 1`
against it tick for tick at 4x4, 8x8 and 16x16.

Assembly (2026-11-28): each block meets hold at its own edges for a
neighbour whose clock is up to 0.03 ns off (`BLK_SKEW`). The engine adds
no buffers to the wires between blocks, because the router cannot reach
cells in the 2-3 µm gaps. The engine routes over the blocks on M8/M9,
which the blocks leave free. Detailed routing of the whole engine needs
more than 15 GB of memory (stopped at 14 GB), so it waits for a bigger
machine or simpler block outlines.

### D-032 - Two lanes on the network: XY and YX, memory answers routed inward
Decided 2026-11-28 by the project owner, after the whole-chip model (step
5) found that XY routing lets HBM answers reach the tiles at only
0.73 TB/s: answers from controllers on the top and bottom edges all go
sideways first, along the edge rows. `rtl/noc_router_vc.v` gives every
link two lanes, each with its own queues and credits. Lane 0 goes east or
west first (XY); lane 1 goes north or south first (YX). The sender picks a
flit's lane and it never changes lane. Controllers on the top and bottom
edges answer in lane 1, the rest in lane 0 ("inward").

It cannot deadlock: each lane on its own turns only one way (X to Y, or Y
to X), so neither has a circle of waits, and a flit never waits for the
other lane. Each lane has its own credits, and an output only offers a
turn to flits whose lane has room downstream.

`noc_mesh.v` takes `V = 2` for the two-lane router; `V = 1` stays the
original router, so the existing fabric tests are unchanged. Cost: twice
the queue storage per router, a lane bit per link, and a 10-way round
robin instead of 5-way. Not chosen: a third mesh for memory answers (twice
the wires), or keeping XY and placing each tile's weights only in the
channels in line with it (2.1 TB/s, but it ties the software's data layout
to the floorplan).

Checked: the network tests at full load, and a formal proof of the
router. The proof covers no overflow, no lost credit, the right exit and
lane, no flit lost, and fairness, for any traffic. It is split into six
parts (`formal/run.sh 2 nocvc`, about 6 minutes).

### D-033 - The chip tile: tiles joined only by their edge links
Decided 2026-11-29, after the owner chose to build the tile next so the
score can grow by repetition (copying a proven tile), not by perfecting one
engine. The tile (`rtl/chip_tile.v`) is the existing tile (`tile_v4.v`:
engine, vector unit, local memory, data mover) plus a network interface
(`rtl/tile_ni.v`) and its two routers (`rtl/node_routers.v`: requests one
lane, answers two lanes, D-032). Its only connections are the clock,
reset, its grid position and the network links on its four sides. So
copies placed edge to edge make a chip, with no wiring between tiles
(abutment). HBM controllers sit in the grid the same way
(`rtl/chip_mc.v`), on the top and bottom rows.

How the interface works:
- Main memory: a tile's words are spread over 2^lch channels in turn.
  Chip address = the tile's base address + its own address; the channel
  is its low bits, and the channel's grid place comes from a table.
- Order: read answers come back from many channels in any order. A
  reorder buffer (128 entries; a memory block) hands them to the tile in
  the order it asked, which is what the tile expects.
- Writes: the controller confirms every write. The tile reports "done"
  only when all its writes are confirmed, so a host never reads answers
  that are still on the way.
- Set-up over the network: requests addressed to the tile itself write
  its commands, vector-unit program and data, base address and channel
  table; start it; or read its status. A host anywhere on the network
  runs the chip, and the tile needs no other wires.

Choices:
- Each tile's base address lets every tile run the same program in its
  own window of memory.
- The engine inside the tile is the laid-out hand-down engine (DRAIN = 1,
  D-031); `tile_v4` and `matmul_unit` take DRAIN as a setting (default 0,
  so earlier tests are unchanged).
- For the layout, every large memory in the tile must be a memory block
  with one read and one write per tick. The transpose buffer was read one
  byte from each of N token rows at once, so it is split into one bank per
  token: same behaviour, all tile tests pass.

Not chosen: a separate set-up bus or scan chain (extra wires along every
tile, and a second network to check); controllers outside the grid (they
need addresses outside it; a row of controllers inside the grid is the
same at one hop more).

Checked: `make test-chip`. A 4x4 grid (8 tiles, 7 controllers, a host)
runs three real three-layer jobs (SiLU, RMSNorm, softmax; FP8, FP4 and
INT8 middle formats). All 8 tiles run each job at once, and every
intermediate and final word of every tile is checked in the HBM models:
0 errors.

### D-034 - Aim for the highest score within one H100-class chip; budget for the bigger machine
Decided 2026-11-30 by the owner: take whichever design choices give the
highest D-026 score, on paper. The limits that keep the score fair are
those of one real chip of the H100's class: one piece of silicon no
larger than the largest a factory can print in one exposure (about
830 mm^2, the H100 is 814) and about 700 W. Within them the levers are,
in order of risk: more tiles (copies of the proven tile), a faster clock,
then more multiplications per cell per tick. The choice is made with the
tile's measured size and power, scaled to 4 nm, once it is laid out.

Computing power: the tile's routing needs about 64 GB (the vector unit
alone reached 14 GB of this machine's 15). The owner rents a larger
machine; budget about R1,000 (about $55) in all. Long runs go there;
synthesis, placement checks and tests stay on the cloud session. Report
spending against the budget, and say before a run would pass it.
