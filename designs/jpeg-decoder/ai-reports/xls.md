# jpeg-decoder in XLS (DSLX): report

## What I built

`designs/jpeg-decoder/xls/`: the whole decoder. `jpeg_core.x` defines the top proc `jpeg_core`, compiled by
`toolchains/xls/build.sh` with `codegen.flags` (one pipeline stage, no I/O flops, reset `rst_i`) into
`jpeg_core_xls`. `adapter.sv`, named `jpeg_core`, gives it the original's ports (XLS can't name the clock or a
channel's ports), as for jpeg-input and jpeg-output. Its two channels are always valid: a struct of the inputs and
jpeg-output's struct of the outputs (with the parser's `inport_accept` put in).

One file per SV module: `jpeg_bitbuffer.x`, `jpeg_dht.x`, `jpeg_mcu_id.x`, `jpeg_mcu_proc.x`, `jpeg_dqt.x` (new),
`jpeg_input.x`, `jpeg_idct.x` + `idct.x`, `jpeg_output.x` (reused). Each stage is a state struct, a step function
(`*_next`: next state from state and inputs) and functions of the state alone for the outputs another stage needs
before that stage steps (`accepting`, `valid`, `next_bits`, `pop`, `coefficient`, `blk_space`, `inport_accept`,
`result`). The top proc holds one struct per stage and only calls these functions: its core is all stitching, as
in the SV.

**Why one proc, not procs joined by channels** (the composition used in this HDL's jpeg-idct2d): every pair of
neighboring stages is coupled both ways in the same cycle (the bit buffer's accept to the parser, the bits consumed
to the bit buffer, the lookup's request and result, the dequantizer's block space, the IDCT's and output stage's
accepts). A proc's input readiness is its outputs' readiness, so procs in such a cycle form a combinational loop of
readies, even though the data never loop. jpeg-output already met this for its sub-blocks and used step functions;
the decoder has the coupling at every interface, so the whole design takes that form.

## Reuse

All four reused designs keep their logic. What changed is their form, because a DSLX proc can't be called or
embedded: jpeg-input's, jpeg-output's and jpeg-idct2d's procs became step functions. Members became struct fields,
`read(self.x)` a field of the argument, and conditional `write`s fields of the returned struct with hold paths.
jpeg-input and jpeg-output keep their `Inputs`/`Outputs` structs as their interfaces. Their interfaces and the
outputs' wiring are now stitching inside the core, as in the SV reference. Each file's header says what changed:

- **jpeg-idct2d**: each of its five procs became a struct and functions, and each depth-0 channel a call's argument.
  What the channels forced is gone: one image-start channel per proc, the transpose buffer's unreceived `last` and
  `ready` channels, and the zero data a non-blocking receive gave when nothing was sent (the IDCT now sees the
  buffer's registered read, as the SV does; results don't depend on it). One change was forced by an XLS bug: a
  buffer's `complete` flags are a bit vector (`uN[BLOCKS]`), not `bool[BLOCKS]` (see Difficulties).
- **jpeg-output**: `inport_accept` became a function of the state, because the IDCT needs it before the samples it
  sends are known.
- The same `idct.x` 1-D IDCT serves rows and columns (`idct_next<OUT_SHIFT>`, `result<TRANSPOSED>`).

A Yosys check (`proc; flatten; opt; memory; opt -full`) found the converted jpeg-idct2d with the same 11,746 /
11,666 (memory-mapped) flop bits as the proc version, and 254 fewer with enables.

## Huffman tables

Built at compile time from T.81 K.3-K.6, as the SV does, using the SV's compact HUFFVAL listing (the AC tables'
16-bit codes' symbols are left out and generated as every other run/size symbol in order). `table<N, LISTED>(counts,
huffval) -> Code[N]` is an ordinary DSLX function with `for` loops. Module constants are evaluated when the module
is typechecked, so `const Y_AC = table<{count(Y_AC_BITS)}>(Y_AC_BITS, ...)` is a constant array of (width, code,
symbol). `lookup` compares the next 16 bits with every code (`unroll_for!`), last match wins, as in the SV. I checked
it exhaustively against the SV's `jpeg_dht_table` (all 4 x 65,536 inputs, a scratch Verilator bench of a
combinational XLS build): 0 mismatches. The scratch files are deleted.

## Stitching

2,691 of 12,936 core tokens (21%; SV 3,873 of 11,975, 32%):

- **The top, 740** (SV 1,216): seven state members, their initializers, a `read` tuple, and a `write(self.x,
  stage_next(...))` per stage with its arguments. There are no signal declarations: a value passes as an argument
  or is read from the stage's state through a function. Each stage's interface appears twice in the top (member and
  initializer), plus its call.
- **The new stages, 539** (SV 956): the step and output functions' signatures, the `Coefficient` stream struct
  (valid, data, index, id, eob: shared by the Huffman decoder's and the dequantizer's outputs), `mcu_id` held and
  called inside `mcu_proc`, and the four table lookups.
- **The reused designs, 1,412** (SV 1,701): their `Inputs`/`Outputs` structs, function signatures, the `Outputs`
  constructions, and jpeg-idct2d's and jpeg-output's sub-block fields and calls.

Stitching is cheaper than in SV for the same reason as in jpeg-output: a function's "ports" are its signature and
an outputs struct, with no per-signal connections or wire declarations. The cost is the one-proc structure itself:
each stage's state must be named in the top (member, initializer, `read`, `write`), and outputs needed early are
split into extra functions.

## Memories and library code

- **Memories are state arrays**, the language's primitive: the bit buffer's `u8[8]` (read at five addresses),
  the DQT's `u8[256]` (read into `entry1` with a valid coefficient, as SV), and the reused designs' banks and RAMs.
  No library code for them.
- **Library**: the two reused id FIFOs (jpeg-idct2d's inline, jpeg-output's `Fifo<T>`), 405 tokens (SV 398). XLS
  has no FIFO to use instead: its FIFOs are channels, which can't be flushed or read without popping. The new
  stages have no library code.
- **All state resets**, memories included: XLS has no way to opt out. The decoder's testbench passes anyway (at its
  fixed seed), unlike jpeg-output's at some seeds.

## Deviations from the SV reference

- **All state resets** (a language restriction): all 47,727 memory-mapped flop bits have a reset; SV has 834.
- **Flops**, compared with Yosys `proc; flatten; opt; memory; opt -full` on both: 47,727 against SV's 47,531. The
  +196 is exactly the reused jpeg-idct2d's (11,666 against SV's `jpeg_idct` 11,470 in the same flow: its 1-D IDCT's
  registers). jpeg-output (33,477), jpeg-input (121) and the new stages are equal. The new stages alone (bit buffer,
  DHT, MCU decoder with ids, DQT in a scratch top against SV's four modules) have 2,463 bits in both, with 2,463
  enables against 2,457 (probably the scratch top's channel handshake, which the adapter ties off in the real
  design).
- Aligned: hold paths everywhere (`if c { x + 1 } else { x }`, `if last { true } else { drain }`). Data registers
  load only when the SV's do: the lookup's width/symbol/rest, the coefficient and DC, the DQT stages (`..if
  c.valid { c } else { first }` for stage 1), and the RAMs' words, written as a whole. The SV's state encodings are
  kept (mcu_proc's six states, mcu_id's kind and 4:2:0 index).
- Structurally different but equivalent: the DQT's two pipeline stages are `Coefficient` structs (valid, data,
  index, id, eob), so its `eob` shift register is those two structs' `eob` fields.

## Difficulties and tool problems

- **An XLS optimizer miscompile.** The first full build matched the original's timing but output wrong pixels. A
  scratch bench comparing internal streams with the SV reference's (Huffman output, DQT output, IDCT rows,
  transpose buffer) showed the transpose buffer reading zeros. In the optimized IR, its write enable
  `valid && !complete[wr_blk]` had become `valid && !complete[0]`, so writes to its second block were dropped
  while the first was being read out. Bisecting with `opt_main --passes_bisect_limit` and `--ir_dump_path` put it
  in `cond_spec(Bdd)`. A 20-line proc reproduces it: a `bool[2]` indexed by a `u1` state value in the enable of a
  two-index `update` whose index includes the same value. It doesn't occur with a `u2` index (the 4-block input
  buffer) or a one-index update. The jpeg-idct2d proc version didn't hit it, presumably because its write was a
  predicated state `write`, not a held array. Holding the flags as a bit vector avoids it. `build.sh` passes no `opt_main`
  flags, and I couldn't change it, so I didn't try skipping the pass. Recorded in the toolchain README.
- The constexpr evaluator rejects an out-of-range `update`, which IR treats as a no-op. The table builder needed
  guards for it.
- `bits` and `s1` are keywords, so a function `bits` and a `let s1` had to be renamed. A local named `idct`
  shadowed the imported module (`idct::Sample`: "Invalid colon reference"). A parametric expression needs braces
  (`table<{count(BITS)}>`).
- Speed: the build takes about 5 s. The generated Verilog is one 9,093-line file (5,076 counted lines).
- Only `--sim-only` was run (Sim PASS: 143,877 cycles, as the original).

## Recorded results

`bin/compare jpeg-decoder xls` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | xls | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 12,932 / 2,691 / 399 / 13,150 / 13,438 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,392,541 / 30,212 | 1,323,307 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 136.5245 / 38.6488 | 154.1794 / 24.6805 |

## Write enables (after the recorded results)

The recorded synthesis kept 47,092 flops (SystemVerilog 30,116), although before synthesis both have about 47,600
flop bits. SystemVerilog's synthesis merges bits always written equal: the IDCT results are 32-bit words of 17 or 21
significant bits, so their sign-extension bits share D and enable, in the IDCT's result registers, its transpose
buffer and the three output RAMs (16,384 + 8,192 + 7,936 bits there become 8,704 + 4,352 + 4,352). XLS's kept every
bit, because synthesis saw no write enables. `opt_main` turns a conditional array write, `if we { update(a, i, v) }
else { a }`, into an unconditional `update(a, i, if we { v } else { a[i] })` (in the Verilog,
`sel = push_y ? r_data : ram[wr_addr]`). That makes each bit's D depend on a second read of its own array, and adds a
full read multiplexer per RAM. The IDCT's `match` of result updates became an AND-OR one-hot select that hides the
hold paths. The fix, a designer's choice: each such write is now `update(a, !we ++ i, v)`, whose index is out of
range (a no-op) when not writing, and the IDCT writes each result with its own step's condition (`jpeg_core.x`
"Write enables"). A scratch synthesis with `flow/compare.py`'s commands gave 30,213 flops and 1,313,556 µm²
(SystemVerilog: 1,262,318). Sim PASS. jpeg-output's XLS design, whose RAM writes these came from, and jpeg-idct2d's
(its buffers' flags and its IDCT's results, as jpeg-idct's) have since had the same fix, as has this copy's SPARSE `written`
flags (`jpeg_idct.x`).
