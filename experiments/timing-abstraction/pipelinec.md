# PipelineC — classification: D for pure auto-pipelined functions; E for clock-by-clock MAINs (state)

Version: PipelineC (C front end, "legacy", in the PypelineC repo) commit 3354a75 (2026-11-27); delay model
`--syn_tool device_models` (sky130 liberty via yosys+ghdl; this yosys build rejects the model's `abc -fast`, so a
scratch wrapper dropped `-fast`). GHDL→Verilog, Verilator sim. Scratch: /tmp/a2a-ta/pipelinec/.

**Semantics** (tools/pipelinec docs, toolchains/pipelinec/README.md): a `MAIN` body runs once per clock with C
sequential semantics; `static` locals are registers, other locals wires. A *pure* MAIN (or a pure function called
with `#pragma AUTOPIPELINE [N]`) is auto-pipelined: the compiler cuts it into stages to meet `MAIN_MHZ`, balancing
all paths inside the pipelined region. The designer has no construct to put a statement in a stage: only the
clock target, or a fixed register count N for a tagged call (`#pragma AUTOPIPELINE N`; for it "Callers align other
paths with the declared N cycles", docs/pipelinec_to_pypeline.md#FUNC_LATENCY). Stateful functions are never
auto-pipelined (toolchains/pipelinec/README.md).

**Pure MAIN** `y = x*x+3; w = y*7+x; z = w^(w>>3); return z^y;` built three ways (no source edits):
`--comb` (latency 0), `MAIN_MHZ 50` (sweep: `main_latency=1 pipeline_stages=2 ... met`), `MAIN_MHZ 65`
(`main_latency=2 pipeline_stages=3 ... met`); `MAIN_MHZ 150`: "TIMING NOT MET ... limited by
BIN_OP_INFERRED_MULT (1ll_atomic ...)". Simulation: the 50/65 MHz outputs are exactly the comb sequence delayed
by 1 / 2 cycles (`000000cc c2448cf1 3be6904e ...`). Function preserved (all internal paths, including `y` reused
at the end, are balanced), cycle timing changes; the ports have no valid/ready, so latency shows at the interface.

**Stateful MAIN** (`static uint32_t acc; y = x*x+3; #pragma AUTOPIPELINE N  z = core(y, x); acc += z; return
acc ^ y;`): N=0 → `000000cc c2448b81 97ac8c24 ...` (same as XLS/Kanagawa references); N=1 builds with no error
or warning ("AUTO_PIPELINE core (latency=1): 1 clk(s) built") and gives `0000001c 518d7f77 ...`: not a shift, a
different function (none of the 41 values in common), because `y` (outside the region) and the `acc` feedback are
not re-aligned. N=2 or 3: "cannot build the requested latency -- realized 1 clock(s)" (too few register
positions in `core`).

1/2. Moving a computation to a later/earlier stage: not expressible inside a pipelined region (the tool decides);
changing the target clock moves operations and preserves function, but not cycle timing.
3. Moving a statement past its consumer (`uint32_t y; w = y*7+x; y = x*x+3;`): compiles, no warning; `y` reads 0
(`00000019` at x=5). Silent behavior change.
4. Feedback (`static` state) can't be inside an auto-pipelined region; adding latency to a call that feeds it
(or feeds a path that bypasses it) silently changes behavior; the designer re-aligns by hand (statics/FIFOs, as in
examples/autopipelined_submodules.c with a MAX_IN_FLIGHT FIFO). No relative/previous-transaction references beyond
hand-made `static` registers.
5. Pipeline depth comes from the clock target; interface latency changes with it (no LI protocol unless the
designer wraps one, as in that example).

**Classification:** D at the function level (scheduler moves ops, function kept, latency changes, fixed-latency
interface, nothing keeps a system's cycle behavior; consumers must be re-aligned by hand); E for clock-by-clock
MAINs (registers are hand-written `static`s). Library-level LI wrapping exists (streams/FIFOs) but not by
construction.
