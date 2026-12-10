# jpeg-decoder in Pyrope

## What was built

`designs/jpeg-decoder/pyrope/jpeg_core.prp`, one file: `pub mod jpeg_core` with the host's ports (`clk_i:Clock`,
`rst_i:Reset`, `[4]U8`/`[4]Bool` inputs flattened by lhd), so no adapter and no build changes. It's one file because
`build.sh` compiles each `.prp` on its own, as for jpeg-idct2d. The stages are `mod`s called by the top, as the SV's modules:

- `jpeg_core` (new): calls the six stages and closes each backward handshake (scan accept, bits popped, block space,
  IDCT accept, output accept) with a `wire` driven after the consumer's call. Its core is all stitching.
- New: `jpeg_bitbuffer`, `jpeg_dht` (with the `comb huffman<BITS, HUFFVAL>` table lookup), `jpeg_mcu_proc` (which
  calls `jpeg_mcu_id` and `jpeg_dht`), `jpeg_mcu_id` and `jpeg_dqt` (with a compile-time `ZIGZAG` ROM). The decoder's
  states are `enum Step:U3` (sequential, SV's encoding); the block kind and mode are the reused designs' `Kind` and
  `Mode` enums.
- Reused: `jpeg_input`, `jpeg_idct` (with `block_buffer` and `idct`) and `jpeg_output` (with `buffer` and `fifo`).

Calling `jpeg_dht` from `jpeg_mcu_proc` (SV instantiates it in `jpeg_core`) saves three feedback wires, since the
lookup's request is computed before the call and its result read after it. The new `mod`s declare `clk_i:Clock,
rst_i:Reset` like the reused ones, so every call passes them punned (`jpeg_dqt(clk_i, rst_i, ...)`). The top also
names the parser's shared outputs after the stages' parameters (`const (img_start_i=img_start_o, ...) = input`), so
those pun too. It destructures `jpeg_output`'s outputs straight into its own ports and the `output_accept` wire.

`bin/compare jpeg-decoder pyrope --sim-only --no-record`: Sim=PASS (143,877 cycles, as the original).

## Reuse

The three designs' logic is unchanged. Composition required these changes:

- Their `pub mod` became `mod`. Their headers, and jpeg_input's ten and jpeg_output's two output assignments, are
  now stitching inside the core, as in the SV reference.
- `Mode` (in jpeg-input and jpeg-output) and `Kind` (jpeg-output) are declared once at the top of the file.
- jpeg-idct2d's file-level `enum State:U2` is renamed `Read` and declared inside `block_buffer`, its only user.
  Enums are file-wide, and jpeg-input has its own `State`.

Comments were shortened where they described the old file. The sub-blocks' calls (`block_buffer<...>(clock=clk_i,
reset=rst_i, ...)`) are unchanged.

## Huffman tables

They're generated at compile time from T.81 Annex K's BITS (a tuple of 16 counts) and HUFFVAL (a hex literal,
the SV's compact listing: the AC tables' 16-bit codes' symbols are left out). `comb huffman<BITS, HUFFVAL>(code:U16)
-> (width:U5, symbol:U8)` works in two steps:

1. It counts the codes and appends the missing run/size symbols (sizes 1-10, not listed, in increasing order) to
   the listing, as comptime integer arithmetic.
2. It loops over the code lengths, assigning consecutive codes. For each code it emits a compare of the input's
   top `len` bits, which sets the width and symbol. Codes are prefix-free, and no match gives 0.

`jpeg_dht` calls it once per table and registers the requested table's result. The symbol list is one integer
rather than an array: a comptime array grown with `++=` evaluates, but fails to lower once hardware reads it
(toolchain README).

Checked exhaustively against the SV `jpeg_dht` with a scratch Verilator bench: all 4 x 65,536 inputs, comparing the
registered valid, width and symbol. 0 mismatches; one changed HUFFVAL symbol gave 3. The bench caught a first-draft
bug: the DC tables appended run/size symbols past their count, so it now stops at N, as SV does. The scratch is
deleted.

## Stitching

2,889 of 10,651 core tokens (27%; SV 3,873 of 11,975, 32%).

- **Top: 686 tokens (SV 1,216).** No port declarations, and no connecting-signal declarations except the five
  backward `wire`s. Punned arguments (`clk_i, rst_i, img_start_i, img_end_i, img_width_i, img_mode_i`) and field
  reads (`bits.outport_valid_o`) do the connecting.
- **New stages: 803 tokens (SV 956).** Their `mod` headers are long (the SV port names, typed one by one, with `@[0]`
  landing cycles). Against that, calls return tuples, so `jpeg_mcu_id`'s and `jpeg_dht`'s calls need no declared
  signals except the `wire start` that closes the id's loop. The four `huffman` calls and its header are marked as
  stitching, as SV's `jpeg_dht_table` instances are. A typed `comb` lowers to a module, so it's a sub-block
  whatever its call syntax.
- **Reused designs: 1,397 tokens.** As their reports describe: `clock=clk_i, reset=rst_i` on each of their sub-block
  calls, and the generic arguments by name.

Costs specific to Pyrope:

- A backward signal between sibling calls needs a forward `wire` declaration and a separate driving line (SV declares
  a net once and connects it anywhere).
- Ports with a cycle annotation each (`@[0]`, or `@[]` where a register written every cycle feeds an output).

## Memories and library code

No new library code; the reused designs' FIFOs stay marked as library (the idct's inline id FIFO, jpeg-output's
`fifo<T, DEPTH>`). The new RAMs are register arrays with `ordering="old"`, SV's timing:

- **DQT tables**: `reg tables:[256]U8`. It's written from the configuration stream, and read into `entry1` when a
  coefficient arrives (a synchronous read with enable).
- **Bit buffer**: `reg ram:[8]U8`, read at five addresses into a 40-bit window (a `cgen_memory_5rd_1wr` wrapper).
  Its write is under `if rst_i or img_start_i { ... } else { ... }` like SV's, so it isn't written during reset (lhd
  doesn't gate memory writes with the implicit reset).
- **DC predictors**: `reg dc_pred:[4]U16`, read whole (`const preds = dc_pred`) and written at constant indexes, so
  lhd emits plain registers rather than a memory wrapper. Four entries, because it's indexed by the 2-bit kind (a
  3-entry array fails lhd's bounds check). The fourth, an end-of-image block's, is never written, as in the
  original, and synthesis drops it.
- **Zig-zag order**: `comptime const ZIGZAG = zigzag()`, a `comb` returning `[64]U6` filled at constant indexes,
  read as a ROM.

## Deviations from the SV reference

None in the microarchitecture. A scratch Yosys run (`proc; flatten; opt; memory; opt`, each new module as top)
infers the same registers in the new blocks, with the same widths, types and enables:

| Module | Flop bits |
|---|---|
| `jpeg_bitbuffer` | 84 |
| `jpeg_dqt` | 2,178 (2,048 of them the tables) |
| `jpeg_dht` | 14 |
| `jpeg_mcu_id` | 70 |
| `jpeg_mcu_proc` (without the DHT) | 191 |

One difference: the 48 `dc_pred` bits are enabled flops (`$dffe`) where SV's are synchronously cleared (`$sdffe`).
lhd emits the image-start clear and the DC write as two writes, so Yosys doesn't fold the clear into a reset. The
bits and the behavior are the same.

Two smaller choices:

- `rest`'s shift amount `16 - width` may be negative by its types (lhd warns); widths never exceed 16.
- The DQT's and DHT's valid outputs are declared `@[]`. They're registers written every cycle, which lhd would
  otherwise require to be declared `@[1]` at the interface.

Whole design (same scratch run): 47,546 flop bits against SV's 47,731. The differences are the reused designs', as
their reports describe: `jpeg_input`'s one-hot state and segment enums (126 vs 121), and `jpeg_idct` (11,473 vs
11,666). `jpeg_output` is 33,480 vs 33,477.

## Difficulties and tool problems

The design compiled after a handful of small fixes:

- Calls must come after their `mod`'s declaration.
- Shifts mixed at one precedence level need parentheses.
- Names differing only in case collide: `lookup` and the `Lookup` state, `dqt` and `Segment.Dqt`. I renamed them.
  The reused designs' header fields `y`/`cb`/`cr` against `Kind.Y`/`Cb`/`Cr` still warn.

The first simulation mismatched at the first coefficient. The exhaustive DHT bench located the bug (the symbol
appending above), and the second run passed.

Tool problems:

- Comptime arrays don't lower once hardware reads them (worked around with integers).
- A register array indexed by a 2-bit value needs 4 entries, even if the index never reaches the fourth.
- lhd's netlist names (`and_416`) make waveforms hard to read; debugging used the original's signals beside the
  ports.

Compiling takes about 1 s. New gotchas are in `toolchains/pyrope/README.md`.

## Recorded results

`bin/compare jpeg-decoder pyrope` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pyrope | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 10,651 / 2,889 / 369 / 10,810 / 10,810 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,249,774 / 30,123 | 1,262,318 / 30,116 |
| Logic depth | 38 | 35 |
| Power / tool-gated power (mW) | 166.2161 / 35.5309 | 174.978 / 47.338 |
