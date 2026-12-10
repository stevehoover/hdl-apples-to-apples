# JPEG decoder: the whole of core_jpeg

The full design behind [jpeg-input](../jpeg-input/SPEC.md) and [jpeg-idct](../jpeg-idct/SPEC.md): an
implementation replaces [core_jpeg](../../hosts/core_jpeg/README.md)'s top module, `jpeg_core`, under its name and
ports, with the whole baseline JPEG decoder written in the language: a stream of JPEG file bytes in, RGB pixels with
their coordinates out. It measures a language on a complete, multi-module design: composition and reuse of its own
modules (including its jpeg-input and jpeg-idct implementations), memories, tables, and stream protocols.

## The design

The original is the specification, as for the other drop-in designs: an implementation reproduces `jpeg_core`'s
cycle behavior at its ports ("Equivalence"). Its modules (in [hosts/core_jpeg/src_v](../../hosts/core_jpeg/src_v)):

| Module | Role |
|---|---|
| `jpeg_core` | Top: wires the modules below. |
| `jpeg_input` | Marker parser ([jpeg-input](../jpeg-input/SPEC.md)). |
| `jpeg_dqt` | Quantization tables: stores the DQT tables, dequantizes coefficients (with zig-zag reordering). |
| `jpeg_dht` | Huffman decoding tables; with `SUPPORT_WRITABLE_DHT = 0` (the host's configuration) only the standard tables, `jpeg_dht_std_{y,cx}_{dc,ac}` (DHT segments are accepted and ignored). |
| `jpeg_bitbuffer` | Bit buffer over the entropy-coded bytes. |
| `jpeg_mcu_proc`, `jpeg_mcu_id` | Huffman decoding of each block's coefficients (DC prediction, AC run lengths), sequenced by MCU and component. |
| `jpeg_idct` | 2-D IDCT: `jpeg_idct_ram` (block buffer), `jpeg_idct_x` and `jpeg_idct_y` ([jpeg-idct](../jpeg-idct/SPEC.md)), `jpeg_idct_transpose`, `jpeg_idct_fifo`. |
| `jpeg_output` | Color conversion (YCbCr to RGB, chroma upsampling for 4:2:0) and pixel output, with Y and chroma RAMs and an output FIFO. |

Only `jpeg_core`'s interface is fixed: how the logic is divided into modules, and their names, are the language's
(mirroring the original's structure is natural, and makes reuse of the jpeg-input and jpeg-idct implementations
direct). Implement the host's configuration (`SUPPORT_WRITABLE_DHT = 0`): the writable-DHT path is not required.

## Drop-in rules

As for [jpeg-input](../jpeg-input/SPEC.md) ("Drop-in rules"), for `jpeg_core`: its name and ports exactly the
original's (the flow checks them), clock `clk_i`, synchronous active-high `rst_i`, Verilog from the language's
toolchain, and an `adapter.sv` only where the language can't produce the module itself (counted). The implementation
replaces the whole host (`design.toml`: `whole = true`): none of core_jpeg's files are compiled with it, so it
provides every module it uses.

- **Reuse**: start from your language's implementations of [jpeg-input](../jpeg-input/),
  [jpeg-idct2d](../jpeg-idct2d/) (which reuses [jpeg-idct](../jpeg-idct/)) and [jpeg-output](../jpeg-output/)
  (copied into this directory and adapted as needed), as a team would reuse its own modules. What remains new is
  the entropy decoding: `jpeg_dqt`, `jpeg_dht`, `jpeg_bitbuffer`, `jpeg_mcu_proc` and `jpeg_mcu_id`.
- **Memories**: the original's RAMs (block buffers, transpose and output RAMs) are synchronous-read arrays; use the
  language's memories or arrays with the same read timing. (They synthesize to flip-flops: the flow has no SRAM
  macros.)
- **Huffman tables**: the original's standard tables are 1,800 lines of generated case statements. Generate them
  from the JPEG standard's definitions (ITU T.81 Annex K, tables K.3-K.6: the number of codes of each length,
  "BITS", and the symbols in code order, "HUFFVAL") at elaboration, wherever the language can compute tables at
  elaboration or compile time; transcribe them only where it can't (say why in a comment). Either way, each lookup
  must give the original's outputs (code width and symbol) for every 16-bit input.

## Equivalence

After reset, at every cycle's end, `outport_valid_o` and `idle_o` must equal the original's; `inport_accept_o` too
whenever `inport_valid_i` is 1; and the pixel outputs (`outport_width_o`, `outport_height_o`, `outport_pixel_x_o`,
`outport_pixel_y_o`, `outport_pixel_{r,g,b}_o`) whenever `outport_valid_o` is 1. The inputs follow AXI-Stream as in
jpeg-input (a word held until accepted; data, strobes and last 0 while not valid); `outport_accept_i` may change in
any cycle.

## Testbench

`tb/jpeg_decoder_tb.sv` runs the implementation and the original (renamed: `tb/jpeg_core_ref.v`, every module
prefixed `ref_`) side by side on the same inputs and compares their outputs every cycle, in three phases:

1. **Images**: the five test images of [jpeg-input](../jpeg-input/SPEC.md) (`tb/images/`), one after another, with
   random input gaps and output back-pressure; each image's pixels must also match the original's recorded decode
   (`tb/images/list.txt`).
2. **Malformed streams**, each followed by a reset: each image with an `FF C0` inside its frame header (two
   positions), each truncated at a random byte (ending with `inport_last_i`), the progressive image (which the
   decoder can't decode), and 20 random byte streams rich in markers. A stream the decoder stops accepting (as the
   original may) is abandoned after 5,000 cycles.
3. **Power workload**: the images again, at full rate (no input gaps or back-pressure), about 23,000 cycles.

It ends with `PASS` and the images, pixels, streams (and abandoned ones) and cycles. The original passes it (143,877
cycles); three broken versions fail it (`jpeg_idct_x`'s shift 12, a color-conversion coefficient off by one, one
symbol of the chroma AC table changed).

## Measures

As for every design (`../../METRICS.md` "Code tiers"): the core (the decoder's logic, tables included), the component
(the decoder as a component of the language, with its natural interface) and the total (with everything that gives
it `jpeg_core`'s name and ports). For scale, the original is about 6,300 lines of Verilog-2001 without comments or blank
lines, 1,800 of them the generated tables (and some the unused writable-DHT path).

## Implementation guidance

- Write the decoder as a fluent user of the language would, to the same cycle behavior, reusing your jpeg-input and
  jpeg-idct implementations. Follow the SystemVerilog implementation's microarchitectural choices wherever they're
  the designer's, not the language's (`../../METRICS.md` "Interpreting synthesis differences"; e.g. hold registers
  whose values won't be used, write updates with a hold path, reset control state only).
- The decoder is one synthesis unit: its internal hierarchy is whatever is most natural in the language.
- Mark the core (`BEGIN-CORE`/`END-CORE`), the component (`BEGIN-COMPONENT`/`END-COMPONENT`), stitching
  (`BEGIN-STITCH`/`END-STITCH`) and library code (`BEGIN-LIBRARY`/`END-LIBRARY`) as `../../METRICS.md` "Code tiers"
  defines them, consistently with the reused designs; what gives the decoder `jpeg_core`'s name and ports is module
  tier.
