# jpeg-decoder in Veryl

## What was built

`designs/jpeg-decoder/veryl/`: the whole decoder, `jpeg_core`, as Veryl modules in ten files, one per SV module file,
and `Veryl.toml` (no project prefix, `sync_high` reset, and a bundle target, `target/jpeg_core.sv`, so the standard
library's FIFOs used by jpeg_idct and jpeg_output are emitted with the design). No adapter, no build changes.

- `jpeg_core.veryl`: the drop-in module, so component and total are the same code, as for SV. It declares the
  connecting signals and instantiates the seven stages: pure stitching.
- New: `jpeg_bitbuffer`, `jpeg_dht` (with `jpeg_dht_table`), `jpeg_mcu_proc` (which instantiates `jpeg_mcu_id`, as
  the SV) and `jpeg_dqt`. Enums for the decoder state (`State: logic<3>`, in SV's order) and for the mode and block
  kind in `jpeg_mcu_id` (as jpeg-output's), `case` expressions for the table select and next kind, a function for
  EXTEND.
- Copied: `jpeg_input` (jpeg-input), `jpeg_idct` and `idct_1d` (jpeg-idct2d, jpeg-idct), `jpeg_output` (jpeg-output).

Sim PASS on the first run (`bin/compare jpeg-decoder veryl --sim-only`).

## Reuse

The four copied files differ only in their header notes and markers: as sub-blocks, `jpeg_input`'s, `jpeg_idct`'s and
`jpeg_output`'s module headers move into the core as stitching, and so do jpeg_input's four output assignments
(`dqt_cfg_data_o = cur`, ...) and jpeg_output's two (`outport_width_o = img_width_i`), as in the SV reference.
`idct_1d` was already marked as a sub-block. No logic changed.

## Huffman tables

Generated at elaboration from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing (the AC tables' HUFFVAL
without the 16-bit codes' symbols). As in SV, `jpeg_dht_table` is a module with value parameters (`BITS: logic<16,
8>`, a 128-bit hex literal per table, and `HUFFVAL`, a hex literal or concatenation); its `count()` and `build()`
functions (loops over a packed `Entry<N>` struct array) become SV constant functions for `const N` and
`const TABLE`, and a lookup loop compares the next 16 bits with every code. One difference: SV takes the listing's
length from `$bits(HUFFVAL)` of an untyped parameter; Veryl parameters are typed, so `HUFFVAL` is a fixed field of
162 bytes (every baseline AC symbol) and the listed count is derived instead, as all codes but the 16-bit ones
(`N - BITS[0]`). Veryl's checker evaluates `N` with the default parameters, so `BITS` defaults to 1, not 0 (a zero
size is an error). Checked exhaustively against the SV `jpeg_dht` (4 x 65,536 inputs, a scratch Verilator bench
comparing registered widths and symbols: 0 mismatches; one HUFFVAL symbol changed gave mismatches), scratch since
deleted.

## Stitching

4,333 of 12,335 core tokens (35%; SV 3,873 of 11,975, 32%). The top is 1,282 (SV 1,216): one `var` per connecting
signal and seven instances with named connections, one per line (`veryl fmt`); `name,` connects a same-named signal
(the clock and reset, the top's own ports), and `_` leaves jpeg_input's three DHT outputs open. The new blocks'
stitching is 1,018 (SV 956): their port lists (Veryl declares `clock`/`reset` and each port's direction and type per
line, where SV groups `input logic a, b`), jpeg_dht's four table instances and jpeg_mcu_proc's jpeg_mcu_id instance.
The rest of the difference is the reused designs' (their reports explain it; jpeg_idct's and jpeg_output's FIFOs are
`$std::fifo` instances, stitching, where SV's are inline, library code). The new blocks' core is 4,296 tokens (SV
4,156): separate `always_ff` blocks for reset and unreset registers, and `if_reset` and image-start clears written
twice, as `if_reset` can't be combined with another condition.

## Memories and library code

No library code. The RAMs are arrays with SV's timing:

- **DQT tables**: `logic<8> [256]`, written from the configuration stream and read into `entry1` when a coefficient
  arrives (synchronous read with enable).
- **Bit buffer**: `logic<8> [8]`, read combinationally at five addresses into a packed 40-bit window. Its write is in
  the reset's `else` with the pointers (not during a reset or image start), as SV's, with
  `#[allow(missing_reset_statement)]` since the RAM itself isn't reset.
- **Zig-zag order**: a `logic<64, 6>` constant built by a function, as SV's.
- The reused designs' block buffers and `$std::fifo`s, unchanged.

## Deviations from the SV reference

None in the new blocks. Yosys's flops after `synth -nofsm -flatten -run begin:fine` (cell type and width per
register) match SV's for every new register (3,469 flop bits against SV's 3,467, the same twelve memories). The
differences are the reused designs', as their reports describe: jpeg_idct's `$std::fifo` keeps a word counter (two
bits more than SV's wrap-bit pointers), and jpeg_input's segment register (three bits either way) is a plain enabled
flop where SV's has a synchronous clear (its encoding has a "no segment" value). Data registers SV loads in the same
`always_ff` as reset registers are in their own blocks, as `veryl check` expects; the hardware is the same.

(An ad hoc Yosys script, `memory -nomap` straight after `proc`, showed `jpeg_dqt`'s `idx1` without an enable in the
Veryl version only: a descending packed constant indexed by it becomes a ROM before `opt_dff` sees the hold mux. The
flow's `synth` runs `opt_dff` first, and gives it the enable, as SV's.)

## Difficulties and tool problems

Few: the design built after two small fixes and passed on the first simulation.

- Veryl's checker evaluated the table size from the default parameters (`zero_size`), hence the nonzero default.
- `for` loops take no type annotation, and an unused loop variable fails `veryl check` (named `_j`).
- Width semantics follow SV, so expressions were written as SV's to keep its widths where they matter (e.g.
  `(img_width_i + 16'd7) >> 3` wraps at 16 bits, as the original's).

Recorded in `toolchains/veryl/README.md`.

## Recorded results

`bin/compare jpeg-decoder veryl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | veryl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 12,335 / 4,333 / None / 12,509 / 12,571 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,325,798 / 30,118 | 1,323,307 / 30,116 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 154.276 / 24.661 | 154.1794 / 24.6805 |
