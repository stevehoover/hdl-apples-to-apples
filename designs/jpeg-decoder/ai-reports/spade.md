# jpeg-decoder in Spade

## What was built

`designs/jpeg-decoder/spade/`: the whole decoder, a swim project (`swim.toml`, nine `src/*.spade` files) whose top,
`#[no_mangle(all)] entity jpeg_core` in `main.spade`, has the host's exact name and ports (`inv` outputs driven with
`set`), so there's no adapter and no build change. One file per stage, as the SV has one per module:

- `main.spade` (new): `mod` declarations and `jpeg_core`, which only connects the stages: its core is all stitching,
  as the SV's.
- `bits.spade` (`bitbuffer`), `huffman.spade` (`dht` and the table construction), `mcu.spade` (`mcu_proc`, with
  `mcu_id` and the `Coeffs` stream struct), `quant.spade` (`dqt`): new. Each is an entity returning its outputs (a
  tuple, or the `Coeffs` struct for the coefficient stream: valid, data, index, block id, end of block). `mcu_proc`
  instantiates `mcu_id` and `dht` itself, as the SV's instantiates `jpeg_mcu_id`, which saves the lookup's wires in
  the top.
- `input.spade`, `idct.spade` + `idct_1d.spade`, `output.spade`: the jpeg-input, jpeg-idct2d and jpeg-output designs.

## Reuse

The reused designs keep their logic and their drop-in interfaces (`inv` output ports). Changes, noted in each header:
`pub` instead of `#[no_mangle(all)]`, code-tier markers (their entity headers and trailing `set`s are now stitching
inside the core, as in the SV reference), and two type changes for composition. jpeg_input's mode output is the
`Mode` enum (moved there from jpeg-output, same encoding) instead of `uint<2>`, since `mcu_id` and jpeg_output take
it typed. `jpeg_idct` is generic in its block id (`<Id>`, the id FIFO a `Memory<Id, 8>`) instead of `uint<32>`, so the
decoder's `BlockId` struct (jpeg-output's, now `pub`) passes through unchanged. `idct_1d.spade` is verbatim (its
`mod` moved to `main.spade`). File names differ from the entities' (`quant.spade` for `dqt`): a module named like an
item imported beside it is a name clash.

## Huffman tables

Spade evaluates nothing but literals and operators at compile time (it removed its `$comptime` system; function
calls are runtime), so the tables can't be elaboration constants. They're built in the language anyway, as
ordinary functions of the T.81 K.3-K.6 constants (BITS, and HUFFVAL in the SV's compact form, the AC tables' 16-bit
codes' symbols left out), whose logic Verilator and Yosys fold to constants. `huffman` walks the codes in code order
with a `fold` over HUFFVAL, then over the 160 run/size symbols, skipping the listed ones; its state (`Walk`) is the
next code's width and value, the codes of that width left, and the match so far. Each step compares the input
with the code (`input >> (16 - width) == code`, as SV), then moves to the next code (the next value, or doubled up
to the next width with codes, from a 17-entry table of next widths). So the hardware is SV's: a comparison with each
constant code and a priority chain (last match wins; the codes are prefix-free). Checked exhaustively against SV's
`jpeg_dht` (all 4 x 65,536 inputs, scratch Verilator bench: 0 mismatches; a one-symbol mutation gave 3); scratch
deleted.

The first version computed each code independently (a fold over the 17 code lengths per code). It was correct and
folded to 1,144 cells (SV 1,073), but Spade's array combinators are costly as logic: `fold`/`unfold` copy the rest of
the array at every step, every lambda call is a module instance with its captures as ports, and every expression
is a named wire that Yosys keeps. Its 22.5M wire bits took 13 minutes of `synth` for the DHT alone, and the
decoder's Verilator C++ build took 5.5 minutes. The walk makes 3.2M (2 minutes, 1,172 cells). Generated Verilog is
still large: 44,004 lines, mostly the tables and the reused jpeg-idct2d's sparse-bits logic.

## Stitching

2,498 of 12,165 core tokens (21%; SV 3,873 of 11,975, 32%):

- The top, 669 (SV 1,216): Spade connects by position, so an instantiation lists its arguments without port names.
  The reused stages' `inv` outputs each need a `let (x, x_o) = port();` pair, 20 of them, with the forward half used
  and the `inv` half passed, so each name appears twice. jpeg_output's outputs are jpeg_core's own `inv` ports,
  passed straight through. The new stages return tuples/structs, destructured at the instance, and their three
  backward signals are `decl`ared ahead.
- The new stages, 372 (SV 956): their entity headers, the `Coeffs` struct, and the `mcu_id` and `dht` instances.
  Typed tuples and the struct replace SV's per-signal ports. The four tables are `huffman(...)` calls, a `fn` (not
  stitching, as the reused designs' `fn`s aren't), where SV instantiates a `jpeg_dht_table` module four times
  (stitching).
- The reused designs, 1,457 (SV 1,701): their entity headers and trailing `set`s, and their own sub-blocks'.

## Memories and library code

- **Bit buffer**: `clocked_memory` of eight bytes, written while not cleared (SV writes in its reset's `else`), read
  asynchronously at five addresses (`read_memory`), as SV's `ram[8]` window.
- **DQT tables**: `clocked_memory` of 256 bytes, read synchronously with an enable (`reg(clk) stage1 = if
  input.valid { (..., inst read_memory(dqt, addr)) } else { stage1 }`), as SV's `entry1 <= dqt[...]`.
- Reused: jpeg-idct2d's banks and id FIFO and jpeg-output's RAMs and id FIFO, unchanged. The two FIFOs are
  hand-built on `clocked_memory` and marked library (408 tokens; SV 398), as in the reused designs, since
  `std::mem::fifo` is dual-clock and full one entry early. The new stages have no library code.

## Deviations from the SV reference

None in behavior or registers. RTL flops (`proc; flatten; opt`, as the flow counts them): 4,037 bits, 806 with
reset, 3,242 with enable, against SV's 3,635 / 809 / 2,582. The differences are exactly the reused designs'
standalone ones (jpeg-idct2d +402 bits and +660 enables, jpeg-input -3 resets), so the new stages' totals equal
SV's. Details kept aligned:

- Reset clears control state only. The state, coefficient index, block-id state and bit-buffer pointers reset on
  `rst || img_start` (`reset(rst || img_start || end_block: 0)` for the coefficient index, as SV's `if`); `first`
  and `push` only on `rst`. The DC predictions are cleared by `img_start` in their update (data, no reset).
- Every register has a hold path. Each DC prediction updates as a word (`map` over the three with `c ==
  component`).
- Registers loaded together are one tuple register (the DHT's `(width, symbol)`, `mcu_proc`'s `(width, symbol,
  rest)`, the DQT's stage registers): same bits and enables as SV's separate ones.
- `Option` is used only where the payload is meaningless without the valid (the bit buffer's 32 bits, the DHT's
  request and result). The coefficient stream is a struct with a `valid` field because the IDCT takes the block id at
  a block's end, which may carry no coefficient, so the id must hold when not valid.

## Difficulties and tool problems

The first build that compiled passed the testbench. What took time was the table logic's size (above). Smaller
issues: the module/item name clash; a lambda nested in a lambda capturing the outer one's parameter fails type
inference ("Type of expression is not fully known"; the inner `map` moved into a `fn`); `l.1` on an un-annotated
lambda parameter and a bare `1` in a fold's lambda need types; `!` isn't bitwise on `uint` (`~`). Simulation:
Verilator builds the generated 44,004 lines in about 2 minutes (SV: 20 s), and the testbench runs in 7 s (SV:
0.6 s).
Gotchas noted in the toolchain README (files and name clashes, `port()` and `decl` composition, table logic cost,
type-inference cases).

## Recorded results

`bin/compare jpeg-decoder spade` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | spade | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 12,165 / 2,498 / 408 / 12,576 / 12,617 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,264,346 / 30,116 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 181.3186 / 50.5334 | 174.978 / 47.338 |
