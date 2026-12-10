# jpeg-decoder in Hardcaml

## What was built

`designs/jpeg-decoder/hardcaml/`: the whole decoder, `jpeg_core`, one dune executable whose main (`jpeg_core.ml`)
prints one flat Verilog module; no adapter, no build changes. Nine OCaml files, one per stage as in the SV:

- `jpeg_core.ml` (new): the `I` interface (the host's inputs, `~rtlsuffix:"_i"`), `O = Jpeg_output.O` (the output
  stage's ports are the decoder's, `inport_accept` then being the parser's), and `create`, which only connects the
  stages: its core is all stitching, as the SV's.
- `jpeg_bitbuffer.ml`, `jpeg_dht.ml`, `jpeg_mcu_proc.ml` (with `block_ids`, the SV's `jpeg_mcu_id`), `jpeg_dqt.ml`
  (new): each stage an OCaml function, labeled arguments in (`~clock ~rst ~img ...`) and a record or tuple out, that
  builds its logic where it's called, as the reused jpeg-idct2d's and jpeg-output's sub-blocks are.
- `jpeg_input.ml`, `jpeg_idct2d.ml` + `idct_1d.ml`, `jpeg_output.ml`: the jpeg-input, jpeg-idct2d and jpeg-output
  designs, copied; called as `X.create { clk; rst; ... }` with their interface records.

Interfaces between the new stages are plain OCaml records: the bit buffer returns `{ accept; valid; bits }`, the
coefficient stream (Huffman decoder to DQT, DQT to IDCT) is one `coeffs` record type, and the stages take the
parser's whole output record (`~img : Jpeg_input.O.t`: image start/end, header fields, the DQT stream) rather than
its fields one by one. The DHT is called inside the Huffman decoder (like `block_ids`), which saves the lookup's two
feedback wires. Each remaining backward handshake signal (scan accept, bits popped, block space, IDCT accept, output
accept) is a `wire` assigned with `<==` once its consumer exists: five in the top, one (`start`) between
`block_ids` and the decoder's state machine.

## Reuse

The reused designs' logic is unchanged. Changes, the same in each (noted in each header): their mains are gone (every
module of the executable runs its top-level effects, so each would print its own Verilog), and the code-tier markers
moved: their `I`/`O` interfaces and `create` headers, and jpeg-output's width/height pass-through, are now stitching
inside the core, as in the SV reference. `idct_1d.ml` is verbatim (already marked as a sub-block). The new code reuses
jpeg-input's mode constants and `Stream` interface, and jpeg-output's block-kind constants and `Block_id` interface
(`block_ids` builds a `Block_id.t`, `Of_signal.pack`ed into the coefficient stream; the DQT `unpack`s its kind).

## Huffman tables

Generated at elaboration from T.81 Annex K's BITS (int lists) and HUFFVAL (hex strings, the SV's compact listing:
the AC tables' 16-bit codes' symbols left out, appended as every other run/size symbol of size 1-10 in increasing
order). `Jpeg_dht.table` is eight lines of list code: `List.folding_mapi` over BITS assigns the codes (each length's
first is the previous length's next, doubled), paired with the symbols. The lookup compares the input's top `len`
bits with every code, ORing `{width, symbol}` or 0 per code (prefix-free, so at most one matches, and no match gives
0), and registers the selected table's result when requested. Checked exhaustively against the SV `jpeg_dht` (all
4 x 65,536 inputs, scratch Verilator bench on a scratch Hardcaml circuit: 0 mismatches; a one-symbol mutation gave
3), scratch deleted.

## Stitching

2,465 of 11,279 core tokens (22%; SV 3,873 of 11,975, 32%). The top is 400 (SV's `jpeg_core` 1,216): record
punning (`{ clk; rst; inport_valid; ... }` from the destructured inputs and the parser's destructured outputs) and
labeled-argument punning (`~clock ~rst ~img ~bits ~space`) connect most signals by name for free, and the stages
take the parser's record whole. The new stages' own stitching is 268 tokens (SV 956): their function headers, the
`Jpeg_bitbuffer.t` and `coeffs` record types, and the `block_ids` and DHT calls; there are no port declarations to
repeat, since a function's labeled arguments are its interface and OCaml infers their widths' types. What remains
costly is the reused designs' stitching (1,797 tokens: their `I`/`O` modules, a field per port as the hosts' flat
ports require, and their own sub-blocks' headers and calls) and the wires for backward signals, which an SV module gets free (a net is declared once, used in
both instantiations regardless of order).

## Memories and library code

- **DQT tables**: `ram_rbw 256` with `read_enable` = an incoming coefficient: SV's `entry1 <= dqt[...]` exactly.
- **Bit buffer**: `multiport_memory 8` with one write port and five asynchronous read addresses (SV's `ram[8]`; both
  stay a Yosys `$mem` with five read ports).
- Reused: jpeg-idct2d's banks (`ram_rbw`) and id FIFO, jpeg-output's RAMs (`ram_rbw`) and id FIFO, unchanged. The
  two FIFOs are hand-built from `memory` and pointers and marked library (458 tokens; SV 398), as in the reused
  designs, since Hardcaml's `Fifo` clears its head register and can't show an emptied FIFO's stale entry.

## Deviations from the SV reference

None in the new stages. Yosys (`proc; flatten; opt`) on a scratch circuit of just the new stages (bit buffer,
Huffman decoder with DHT and block ids, DQT) and on the SV's same four modules gives identical flops: 355 bits, 163
with reset, 349 with enable; 2,467 / 163 / 2,461 after `memory_map`. Whole design: 3,951 RTL flop bits against SV's
3,635 (915 reset vs 809, 3,180 enable vs 2,582); the differences are exactly the reused designs' standalone ones
(jpeg-idct2d: +316 flops, +76 reset, +598 enable, its 1-D IDCT's result registers; jpeg-input: +30 reset), left as
they are. After `memory_map`, 47,544 against 47,746: jpeg-idct2d's standalone -196 and 6 bits I didn't trace (the new
stages match in isolation). Details kept to stay aligned:

- Reset and image start: the state machine, coefficient index, block-id state and bit-buffer pointers use a spec
  cleared by `rst |: img_start`; `first` (clear-to-1) and `push` only by `rst`; the DC predictions are cleared by an
  explicit `when_ img_start` (data, no reset); data registers use a spec without clear.
- Updates under hold paths (`when_`), as SV's: the bit count under `push |: popped`, the coefficient index and DC
  per state; each DC prediction is its own register under its own condition (a word per update).
- The bit buffer's RAM write is gated with `~:clear`, as SV's sits in the reset's `else`.
- The DHT's registered result is one 13-bit register (`{width, symbol}`) where SV has two; same bits and enable.

## Difficulties and tool problems

None blocking: the first build that compiled passed the testbench. OCaml type errors were the only iteration (one:
`open Signal` shadows Base's `equal`). Operator precedence needs care (`(id.kind <>:. 0) @: ~:first` needs its
parentheses: `@:` binds tighter than the comparison), and `Always.if_ ... @@ elif ... @@ [...]` reads acceptably for
SV's `else if` chains. Variable shifts (`x >> (16 - w)`) are `log_shift srl x amount`, and `1 << n` is
`binary_to_onehot n`. The generated Verilog's numbered nets made the flop comparison possible only by totals, so the
new stages were checked in a scratch circuit of their own. Gotchas noted in the toolchain README (multi-file
executables and dropped mains, feedback wires, `equal`).

## Recorded results

`bin/compare jpeg-decoder hardcaml` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | hardcaml | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 11,279 / 2,465 / 458 / 11,525 / 11,597 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,307,852 / 30,112 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 153.7033 / 23.8814 | 174.978 / 47.338 |
