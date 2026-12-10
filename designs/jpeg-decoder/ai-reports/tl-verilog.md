# jpeg-decoder in TL-Verilog

## What was built

`designs/jpeg-decoder/tl-verilog/`: the whole decoder as TL-Verilog macros, a file per stage, and `jpeg_core.tlv`,
whose `\TLV jpeg_decoder(...)` macro composes them (the component) and whose drop-in `jpeg_core` module instantiates
it and wires its ports (the total). Only `jpeg_core.tlv` has a module; `build.sh` sends the other files as macro
libraries (`m4_include_lib`). No adapter, no build changes.

- New: `jpeg_bitbuffer.tlv` (`|bits`), `jpeg_dht.tlv` (`|dht`, the tables), `jpeg_mcu.tlv` (`/mcu|mcu`: jpeg_mcu_proc
  and jpeg_mcu_id in one stage) and `jpeg_dqt.tlv` (`|dqt`). Each is one `@1` stage of state signals, like the
  reused jpeg-input and jpeg-output macros, holding exactly the SV reference's registers (same widths, resets, hold
  conditions and RAM timing); the SV's two-stage DQT pipeline is its two register sets, since an image start drops
  the coefficients in flight and the block-space output looks at both stages, which a TL-Verilog pipeline's staging
  flops would make awkward (`<<1` references to the current cycle's start).
- Copied: `jpeg_input.tlv` (jpeg-input), `jpeg_idct.tlv`, `idct_1d.tlv`, `fifo.tlv` (jpeg-idct2d) and
  `jpeg_output.tlv`, `output_fifo.tlv` (jpeg-output).
- jpeg_mcu_id isn't a sub-block: its registers are in the decoding stage beside the state machine, which they read
  and which reads them (the block's kind) directly, with no interface. That's the natural TL-Verilog structure for
  logic of one stage; it saves the SV's 77-token module header and its instantiation.

Sim PASS (`bin/compare jpeg-decoder tl-verilog --sim-only`: 5 images, 7,296 pixels, 46 streams, 143,877 cycles).

## Reuse

Logic unchanged in every copied macro. Changes: each file's header; the drop-in modules removed; code-tier markers (as
sub-blocks, jpeg_input's, jpeg_idct2d's and jpeg_output's macro parameter lists, and jpeg_input's reading of them into
pipesignals, are stitching, as idct_1d's already were); and jpeg-output's FIFO macro renamed `output_fifo`, as
jpeg-idct2d's differently built FIFO (wrap-bit pointers, where jpeg-output's counts entries, as SV's two FIFOs differ
too) is also `fifo`, and macros share one namespace.

Composition needed three things from the top rather than the components:

- **Placement.** jpeg_idct2d's scopes name each other from the top (`/top/blocks|buf`), so it's instantiated at the
  top. jpeg_input, jpeg_mcu and jpeg_output declare types in `\SV_plus` whose names clash (`mode_t`, `kind_t`,
  `IDLE`), so each is in a scope (`/input`, `/mcu`, `/output`; `--fmtFullHdlHier` makes each a generate block).
  jpeg_dht and jpeg_dqt are at the top because their `\SV_plus` constant functions must be module-level (below).
- **Signals read at two stages.** A macro argument is text, read at whatever stage the macro uses it. jpeg_idct2d
  reads its image start at `@1` (the buffers) and `@4` (the 1-D IDCTs' output sequencing, the id FIFO), and its end of
  block at `@1` and `@4`; in the standalone design they were module ports. Here they're SV signals,
  `logic img_start, coeff_eob` in the top's `\SV_plus`, assigned from their pipesignals (`*img_start = $Start;`). The
  block id, read only at `@4`, is passed aligned: `/top|dqt<<3$OutId`.
- **Alignment.** Every other connection is `@1` to `@1` (`>>0`), except the output stage reading the column IDCT's
  `@4` results (`>>3`).

## Huffman tables

Generated at elaboration from T.81 Annex K's BITS and HUFFVAL, the SV's compact listing included (the AC tables
without the 16-bit codes' symbols). TL-Verilog's elaboration-time computation is SystemVerilog's (constant functions
in `\SV_plus`; M5 could compute them at preprocessing, but as text, not as typed tables), so `jpeg_dht`'s
`\SV_plus` holds the BITS/HUFFVAL constants, an entry struct, and `build()`, which returns a table's codes in code
order (fixed at 256 entries, width 0 for none). `TABLES` holds the four, and a replicated scope looks a code up in
each, `/huff[3:0]$found = lookup(#huff, |dht$input)`, and the request's table is selected by indexing it,
`/huff[$table]$found`, into the registered result. The SV builds each table in a parameterized module with
`N`-entry tables; TL-Verilog can't call a function declared in a generate block (a scope) in a constant expression
(slang refuses it), so `build()` is generic, takes the table's data as arguments, and is declared at module level,
with jpeg_dht instantiated at the top. The lookup loops over 256 entries, skipping empty ones; synthesis folds them
away. Checked exhaustively against the SV's `jpeg_dht_table` (4 x 65,536 inputs, a scratch Verilator bench: 0
mismatches), scratch since deleted. DQT's zig-zag table is likewise an SV constant function, as in the SV.

## Stitching

2,050 of 10,646 core tokens (19%; SV 3,873 of 11,975, 32%).

- The top, 593 (SV 1,216): no signal declarations, as TL-Verilog connects stages by naming each other's pipesignals
  in the arguments (`/top/mcu|mcu>>0$out_valid`), and no output wiring. What it costs instead is long hierarchical
  references, and the two SV signals above with their assignments.
- The new blocks' interfaces, 413 (SV 956): each macro's parameter list and the lines reading the parameters into
  pipesignals; no instances inside them (jpeg_dht's four tables are a replicated scope, jpeg_mcu_id's logic is in the
  stage). Outputs aren't declared at all: a consumer names the pipesignal.
- The reused macros', 1,044 (their reports explain them).

## Memories and library code

TL-Verilog has no memory primitive, so each RAM is a replicated scope of state signals, each entry decoding its write,
read by indexing the scope; those lines are library code, as in the reused designs (678 tokens, SV 398: the FIFOs and
the RAMs' register-built storage):

- **Bit buffer**: `/entry[7:0]$Value`, written with a scan byte (not during a reset or image start, as SV's write in
  the reset's `else`), read combinationally at five addresses into a 40-bit window.
- **DQT tables**: `/entry[255:0]$Value`, written from DQT bodies, read into `$Entry1` when a coefficient arrives
  (synchronous read with the coefficient's enable, as SV).
- The DC predictors, `/mcu|mcu/pred[2:0]$Dc`, are design logic (cleared by an image start, written at a block's end).
- Reused: the IDCT's block buffers and id FIFO, the output stage's three buffers and FIFO.

Yosys (`proc; flatten; opt`, as `bin/compare`) infers 3,679 flop bits (567 with a reset, 2,881 with an enable) to SV's
3,635 (809, 2,582). The new stages' registers match SV's register for register. The differences are in what Yosys
counts as memory before mapping it to flops: SandPiper emits a replicated scope's state as an SV array, so the IDCT
input buffer's written-coefficient bits (256 reset flops in SV) and the DC predictors (48) count as memory here; the
other way, the reused buffers' registered reads (about 290 bits) merge into SV's memories but are separate registers
here. Both map to the same flops in synthesis, as the reused designs' recorded results show.

## Deviations from the SV reference

- The DQT pipeline is written as one stage's registers (above), not as a TL-Verilog pipeline; jpeg_mcu_id is part of
  the decoding stage rather than a sub-block.
- Huffman tables are built by a module-level function into fixed 256-entry tables rather than per-table `N`-entry
  ones (constant functions can't be declared in a scope).
- SV signals for the IDCT's image start and end of block (a pipesignal argument names one stage's value).

## Difficulties and tool problems

All found by building, each a few minutes; recorded in `toolchains/tl-verilog/README.md`:

- A macro definition's parameter list must be on one line (calls may span lines): the two long ones exceed 120
  columns.
- An included library's `\SV` text isn't emitted, so there's no file-level place for shared SV; and constant functions
  in a scope's `\SV_plus` fail in slang (above).
- A replicated scope named `/byte` or `/table` emits its index as the SV keyword `byte`/`table`; `/y_dc` is a
  malformed identifier (a one-letter word); `$YCount` isn't a state signal (a capital after its capital); `?$Valid1`
  isn't a when-condition (a state signal); `/entry[{$a, $b}]` emits `[a, b]`; `$bits` must be `\$bits` even in
  `\SV_plus`.
- Alignment direction: the block id passed to the IDCT's `@4` FIFO as `>>3` read DQT's `@7` (three cycles late), so
  end-of-image blocks took the last chroma block's id and the first image never ended; `<<3` is the same cycle's
  `@1`. Found with a scratch bench dumping a VCD from the start (the testbench dumps only its third phase).

## Recorded results

`bin/compare jpeg-decoder tl-verilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | tl-verilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 10,646 / 2,050 / 678 / 10,820 / 11,325 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,302,269 / 30,116 | 1,323,307 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 153.3353 / 23.8457 | 154.1794 / 24.6805 |
