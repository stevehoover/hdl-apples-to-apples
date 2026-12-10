# JPEG input: a drop-in module for existing Verilog

How each HDL plugs into an existing Verilog codebase: an implementation replaces one module of an open-source JPEG
decoder, [core_jpeg](../../hosts/core_jpeg/README.md), under the module's name and ports, so the unmodified decoder
works as before. As in every design, the implementation delivers a module with a fixed boundary; here an existing
design dictates it, down to the names, reset style and cycle behavior.

## The module

`jpeg_input` ([original](../../hosts/core_jpeg/src_v/jpeg_input.v), 570 lines of Verilog-2001) is the decoder's
front end. It takes the JPEG file as a 32-bit AXI-Stream, one byte per cycle (least significant byte first; a word
is accepted with its last byte), and:

- recognizes markers (`FF xx`) and segment lengths in an 18-state machine, skipping segments it doesn't use (APPn,
  comments, and the unsupported SOF2, DRI and RSTn);
- routes quantization tables (DQT) and Huffman tables (DHT) to two byte streams and the entropy-coded data after
  SOS to a third, each with valid/accept handshaking (the upstream accept depends combinationally on the downstream
  ones), removing the stuffed `00` after each `FF` data byte and ending the data at EOI;
- extracts the frame header (SOF0): width, height, the chroma subsampling mode (monochrome, 4:4:4, 4:2:0 or
  unsupported) and each component's quantization-table index, and signals the start and end of each image.

The original is the specification: an implementation must reproduce its cycle behavior, including its quirks (e.g.
a word with `inport_last_i` ends at its first byte), where the host can observe it ("Equivalence").

## Drop-in rules

- **Name and ports**: a module named `jpeg_input` whose ports are the original's exactly (names, directions and
  widths; the flow checks them), with no others.
- **Clock and reset**: rising edges of `clk_i`; `rst_i` is synchronous and active high, as in the original.
- **Build**: the language's toolchain generates Verilog/SystemVerilog that the host's build compiles with its own
  files (in this repo, `toolchains/<hdl>/build.sh` writes it to `build/<design>/<hdl>/gen`, and the testbench
  compiles it with `hosts/core_jpeg/src_v`).
- **The language's own means first**: produce the exact interface with the language's features for it (port naming,
  clock and reset configuration, attributes, raw/blackbox modules), as a team adopting the language for new modules
  in a Verilog codebase would. Where it can't, a hand-written wrapper (`adapter.sv`) is allowed, and counted, as in
  every design (`../../METRICS.md` "Code tiers").

## Equivalence

After reset, at every cycle's end, each output must equal the original's wherever the host reads it:

- always: `img_start_o`, `img_end_o`, `img_width_o`, `img_height_o`, `img_mode_o`, `img_dqt_table_*_o`, the three
  `*_valid_o`, and `data_last_o` (the host reads it on its own);
- `inport_accept_o` when `inport_valid_i` is 1;
- `dqt_cfg_data_o` and `dqt_cfg_last_o` when `dqt_cfg_valid_o` is 1, and likewise for `dht_cfg_*` and
  `data_data_o`.

The inputs follow AXI-Stream: a word is held until it's accepted; while `inport_valid_i` is 0, `inport_data_i`,
`inport_strb_i` and `inport_last_i` are 0; the three downstream accepts may change in any cycle.

## Testbench

`tb/jpeg_input_tb.sv` binds a checker (`tb/jpeg_input_check.sv`) to every `jpeg_input` instance; it runs the
original (renamed, `tb/jpeg_input_ref.v`) on the same inputs and compares as above, every cycle. Two phases:

1. **In the host**: the unmodified decoder (`jpeg_core`) decodes five test images (`tb/images/`: monochrome, 4:4:4
   and 4:2:0, qualities 30-95, with and without APP0 and COM segments; made with ImageMagick), one after another,
   with random input gaps and output back-pressure. Each image's pixels must match the original decoder's
   (`tb/images/list.txt`; the original's decodes are within 35-51 dB PSNR of ImageMagick's).
2. **Standalone**: the images (and a progressive one, whose segments the module skips) at three back-pressure
   rates, each with an `FF C0` inside its frame header (which the original takes as a new SOF0 while still counting
   the header's bytes), each truncated at a random byte, and 40 random byte streams rich in markers, with random back-pressure on
   each output stream. This phase is the power workload.

It ends with `PASS` and the images, pixels, streams and phase-2 cycles. The original passes it; four broken
versions fail it (a registered `inport_accept_o`, byte stuffing not removed, a DQT length off by one, an ungated
`data_last_o`), and two legitimate rewrites pass (marker detection gated by `inport_valid_i`; table data zeroed
when not valid).

## Measures

As for every design (`../../METRICS.md` "Code tiers"): the core (the logic), the component (the logic as an
instantiable component of the language, with its natural interface) and the total (the module, with everything
that gives it the original's name, ports, clock and reset). For scale, the original is 407 lines and 4,070 LLM tokens without comments.

## Implementation guidance

- Write the module as a fluent user of the language would, to the same cycle behavior. Its logic is a state machine
  over a byte stream, header-field registers and handshake logic; restructure it as the language suggests, within
  the equivalence above.
- Mark the core (`BEGIN-CORE`/`END-CORE`) and the component (`BEGIN-COMPONENT`/`END-COMPONENT`).
