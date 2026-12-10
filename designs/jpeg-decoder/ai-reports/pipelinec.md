# jpeg-decoder in PipelineC

## What was built

`designs/jpeg-decoder/pipelinec/`: the whole decoder, `jpeg_core`, as one PipelineC build (one `.c` file, the top,
including a header per stage), converted to Verilog by GHDL; `pipelinec.args` names the top (`--top jpeg_core`). No
adapter, no build changes.

- `jpeg_core.c`: the drop-in module. Its ports are `DECL_INPUT`/`DECL_OUTPUT` globals named as the original's (the
  clock by `CLK_MHZ`), declared after the stages' headers so that the stages' same-named parameters don't collide;
  its `MAIN` (one cycle per call, written clock by clock) calls the seven stages and copies the last one's outputs to
  the ports: pure stitching, so component and total are nearly the same, as for SV.
- Every stage is a function: its `static` locals are its registers (every call is an instance), it takes its inputs
  as parameters (named as the SV ports) and returns a struct of its outputs, computed from its registers before it
  updates them. New: `jpeg_bitbuffer.h`, `jpeg_dht.h`, `jpeg_mcu_proc.h` (with `jpeg_mcu_id`, called from
  `jpeg_mcu_proc` as SV instantiates it there) and `jpeg_dqt.h`. Copied: `jpeg_input.h` (jpeg-input), `jpeg_idct.h`
  and `idct_1d.h` (jpeg-idct2d, jpeg-idct), `jpeg_output.h` (jpeg-output).
- The stages are called in data-flow order (input, bit buffer, MCU decoding, DHT, DQT, IDCT, output). The signals
  that flow back (the bit buffer's accept, the bits consumed, the DHT's lookup result, the DQT's block space, the
  IDCT's and the output stage's accepts) are six locals marked `#pragma FEEDBACK`: read before the call that assigns
  them, they're wires carrying the value assigned later in the cycle. None is combinational from its own reader, so
  there's no loop. `jpeg_mcu_proc` uses one more for `jpeg_mcu_id`'s end-of-image flag, which decides the block
  start that `jpeg_mcu_id` takes.
- The MCU state machine is a C enum (3 bits in declaration order, as SV's); modes and block kinds are `#define`s
  (comparing a PipelineC enum with an integer crashes the compiler).

## Reuse

Each reused design's `MAIN`, which read and wrote port globals, became a function taking the inputs (same names, so
the body is unchanged) and returning the outputs as a struct (fields named as the ports without `_o`): the outputs'
assignments became `o.field = ...`, and the interface (the struct and the function header) and the outputs' wiring
are marked stitching, as SV marks a sub-block's module header. The 2-D IDCT's function is `jpeg_idct2d` (its result
type would otherwise clash with the 1-D IDCT's `jpeg_idct_out_t`). One logic change, in jpeg-output's buffer: its
RAM is a flat array (`ram[64 << B]`, the address `{block, position}` concatenated, as SV's `ram[BLOCKS * 64]`) where
jpeg-output's is 2-D (`ram[1 << B][64]`); the 2-D form tripped a Verilator miscompile here (below). Same registers.
`idct_1d.h` is unchanged but for a header note.

## Huffman tables

Computed at compile time from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (the AC tables' HUFFVAL
without the 16-bit codes' symbols, every other run/size symbol in order). C has no compile-time functions, but
PipelineC folds every operator whose inputs are constants, through scalar locals, and evaluates a `for` or `while`
condition at elaboration (it must be constant then). So `DECL_HUFF_TABLE(name, BITS, HUFFVAL, LISTED)` declares a
lookup function whose body walks the table in loops over scalar constants: BITS is a 128-bit literal (a byte per
length), HUFFVAL a wide hex literal, the listed-symbol set a `uint256_t` bitmap, and per symbol a `while` advances
the code length and another finds the next unlisted run/size symbol; what remains in hardware is, per symbol,
`if ((input >> (16 - len)) == code) { width = len; symbol = s; }` with constant `len`, `code` and `s`, SV's
compare-with-every-code. A gotcha cost one attempt: the constant evaluation ignores C's widths (an assignment or
cast to `uint8_t` doesn't truncate), so sums and shifts need explicit masks (`& 0xFF`). The four tables add about
25 s to the build. Checked exhaustively against the SV `jpeg_dht` (4 x 65,536 inputs, a scratch Verilator bench:
0 mismatches), scratch since deleted. The zig-zag order is built the same way (a local array filled by loops at
constant indexes, then indexed: a ROM).

## Stitching

2,886 of 11,781 core tokens (24%; SV 3,873 of 11,975, 32%). The top is 591 (SV 1,216): six FEEDBACK declarations,
seven positional calls whose results are struct locals (`jpeg_mcu_proc_out_t mcu = jpeg_mcu_proc(...)`), the six
assignments closing the feedback loops, and ten port copies. Cheaper than SV because a call is positional and an
output struct needs no per-signal declarations: a stage's outputs are `mcu.outport_valid`, with nothing declared to
connect them. The cost is elsewhere: each stage's interface is a struct typedef plus a function header (and in the
reused stages, the output wiring into the struct: 318 tokens in jpeg_input, 511 in jpeg_output, SV 251 and 625),
positional arguments (nothing names them at the call), and the feedback locals, which SV's declared wires don't
need. The new blocks' stitching (903 tokens; SV 956) is their interfaces, the four `DECL_HUFF_TABLE`
specializations and their calls, and `jpeg_mcu_id`'s call. The core is 2% smaller than SV's: the DHT is 901 tokens
(SV 1,264: one macro, no separate table module and instances), the MCU decoding 1,814 (SV 1,726: `if` chains where
SV has `case` and `?:`, the reset loop for the DC predictions), the reused stages as their reports explain.

## Memories and library code

- **DQT tables**: a `static uint8_t dqt[4][64]` used through PipelineC's built-in RAM, `dqt_RAM_DP_RF_0(table, idx,
  write table, write idx, data, enable)` (an address per dimension, unregistered read) and `entry1`, loaded when a
  coefficient arrives: SV's registered read with enable. The tables are written only in an image's header, when no
  coefficients are read, so the RAM's Verilog race on a same-address read and write (toolchains README "Memories")
  can't matter.
- **Bit buffer**: `static uint8_t ram[8]`, read at five addresses for the 40-bit window, as SV's.
- Reused: jpeg-idct2d's banks (built-in RAMs) and inline id FIFO; jpeg-output's plain-array RAMs (now flat) and id
  FIFO.
- **Library code**: only the reused FIFOs' (367 tokens; SV 398). The new blocks need none.

## Deviations from the SV reference

None in the microarchitecture. RTL flops as Yosys infers them (`proc; flatten; opt`): the four new stages together
have exactly SV's flops (355 bits plus the 2,112 of their RAMs, which GHDL's Verilog gives Yosys as flops), reset bits
(163) and enable bits (349 plus the RAMs'). Whole design: 47,651 flop bits against SV's 47,731 (memories counted as
flops), the 80 fewer in the reused 1-D IDCTs (jpeg-idct's register widths); 975 reset bits against 809 and 46,582
enable bits against 46,678, both differences inherited (jpeg-idct2d's +160 and -96, jpeg-input's +6 resets, as their
results show). The new stages' enables needed care (C order, below). Other differences in form:

- Blocks across the image is `(img_width_i + 7) >> 3` with a 17-bit sum, as the original's (SV's sum wraps at 16 bits,
  which only matters for widths above 65,528).
- The DC predictions are indexed by the block kind (0-3) in an array of three, as in SV; the EOI kind never reads or
  writes them.

## Difficulties and tool problems

- **C order, twice.** With C's sequential semantics, a register read after its update in the body sees the new
  value. The first full simulation failed from the second image's Cr block: the MCU state machine tested
  `coeff_idx >= 63` after the index's update, so a block ended a code early (fixed by reading it first). Later, the
  RTL flop count showed 24 bits without enables (`dc`, `symbol`): each was read after its update (in an exclusive
  state, so the values were right), so the next-state mux was shared and Yosys inferred no enable; moving each update
  after its last read restored SV's enables.
- **A Verilator miscompile.** Then the full design lost samples in jpeg-output's Y buffer (pixels from the third row
  of the first block on), though jpeg-output and jpeg-idct2d each pass alone. Bisecting with hybrids (each
  PipelineC stage built as its own module inside the SV design) showed the PipelineC IDCT and output stage failing
  only together, with the IDCT's outputs identical to SV's every cycle; probes showed the buffer's write logic (a
  comparator per array element, from PipelineC's 2-D array write) computing a wrong result from correct inputs, and
  the design passed with `-O0`, `-fno-dfg` or `-fno-gate`: Verilator 5.055 (devel) miscompiles it at its default
  optimizations, and probing the comparator hid the bug. Making the buffer's array flat avoids it (and matches SV's
  form). The whole-design PASS therefore depends on the simulator's optimizer not tripping on other code; recorded
  in the toolchain README.
- **Build and simulation size.** The build takes about 5 minutes (316 s timed), nearly all PipelineC elaborating the
  output stage's plain-array RAMs (registers with an array-wide mux per access, as in jpeg-output) and the Huffman
  tables; the Verilog is 108,399 lines. The flow's `sim.vcd` (top-level signals of the power workload) was 19.8 GB:
  the full flow's disk needs are large.
- Iterating used direct builds and Verilator runs without a VCD; `bin/compare jpeg-decoder pipelinec --sim-only
  --no-record` passes (143,877 cycles).

## Recorded results

`bin/compare jpeg-decoder pipelinec` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pipelinec | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 11,781 / 2,886 / 367 / 12,219 / 12,227 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,326,367 / 30,109 | 1,262,318 / 30,116 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 154.1588 / 24.5709 | 174.978 / 47.338 |
