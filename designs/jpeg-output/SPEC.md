# JPEG output: a drop-in subtree of RAMs, a FIFO and their composition

Modularity in a real design: [core_jpeg](../../hosts/core_jpeg/README.md)'s output stage, `jpeg_output`, replaced
with its whole subtree (three RAM block buffers and a FIFO) as one synthesis unit, under the module's name and ports,
so that the unmodified decoder works as before. Inside, the language composes the stage as it naturally would
(modules, sub-blocks, memories, a FIFO), and implementations mark that composition as stitching, measuring what a
language's modularity costs in code. As in [jpeg-input](../jpeg-input/SPEC.md), the original is the specification.

## The module

`jpeg_output` converts the 2-D IDCT's output to RGB pixels. Its inputs come from the host's `jpeg_idct`: blocks of
64 samples (`inport_data_i`, the IDCT's 32-bit results), each block's in column order (`inport_idx_i`, the sample's
position in the block, row-major), with the block's id (`inport_id_i`: its kind in bits 31:30, Y, Cb, Cr or
end-of-image, and its position in blocks, y in 29:16 and x in 15:0); and the image parameters from `jpeg_input`
(`img_start_i`, `img_mode_i`: monochrome, 4:4:4, 4:2:0 or unsupported; width and height). Its outputs are
`jpeg_core`'s pixel outputs. The subtree ([hosts/core_jpeg/src_v](../../hosts/core_jpeg/src_v)):

| Module | Role |
|---|---|
| `jpeg_output` | Routes each sample to its kind's buffer (an end-of-image block's to all three) and each Y block's id to the FIFO; starts a block's read-out once it's buffered (4:2:0: a whole MCU of four Y blocks and one of each chroma); converts YCbCr to RGB, saturated; registers the output pixel and its coordinates; `idle_o`; `inport_accept_o` (room for more blocks). |
| `jpeg_output_y_ram` | The Y buffer: a 512 x 32-bit RAM (`jpeg_output_y_ram_ram_dp_512_9`, eight blocks), samples written at their positions in the block the write count has reached, read in order through a registered read and a skid register, with a level count. |
| `jpeg_output_cx_ram` | Each chroma buffer (Cb, Cr): the same with a 256 x 32-bit RAM (`jpeg_output_cx_ram_ram_dp_256_8`, four blocks), and in 4:2:0 a read order that gives each chroma sample to a 2x2 of pixels (a 256-entry address table) and a level counting pixels (four per sample). |
| `jpeg_output_fifo` | The block ids, eight deep. |

Its behavior, quirks included, is the original's ([jpeg_output.v](../../hosts/core_jpeg/src_v/jpeg_output.v) and
the files above; the SystemVerilog implementation's comments note the quirks, marked "Original:"). Among them: an
end-of-image block's pixels are read out but not output (`outport_valid_o` 0); after an image's end, more such blocks
keep coming and are taken whatever the levels (`idle_o` forces `inport_accept_o`), so the buffers can overflow and a
4:2:0 chroma level grows without bound; the 4:2:0 read address survives an image start; the FIFO's head is read
(for the end-of-image check and the coordinates) even when it's empty; and a block's read-out pops all three buffers
whether or not they hold a sample, so the output can show a RAM's last read.

## Drop-in rules

As for [jpeg-input](../jpeg-input/SPEC.md) ("Drop-in rules"), for `jpeg_output`: its name and ports exactly the
original's (the flow checks them), clock `clk_i`, synchronous active-high `rst_i`, Verilog from the language's
toolchain compiled with the host's files, and an `adapter.sv` only where the language can't produce the module
itself (counted). Further:

- **One synthesis unit**: the implementation replaces the subtree. `design.toml`'s `replaces` leaves the other three
  files out of the host; only `jpeg_output`'s name and ports are fixed, and the implementation provides every module
  it uses. Its internal hierarchy is the language's: modules, sub-blocks, RAMs and FIFOs as the language composes
  them, under names that don't collide with the host's other modules.
- **Memories**: the buffers' RAMs are synchronous-read arrays (the read registered) with the original's timing; use
  the language's memories or arrays. They synthesize to flip-flops (the flow has no SRAM macros; `memories = true`
  keeps them as memories through Yosys, `flow/compare.py` `SLANG_MEM`): about 33,000 flip-flop bits.

## Equivalence

After reset, at every cycle's end, `inport_accept_o`, `outport_valid_o` and `idle_o` must equal the original's, and
the pixel outputs (`outport_width_o`, `outport_height_o`, `outport_pixel_x_o`, `outport_pixel_y_o`,
`outport_pixel_{r,g,b}_o`) too whenever `outport_valid_o` is 1. (`jpeg_idct` reads `inport_accept_o` whenever it
could start a block, so it's compared always.) `outport_accept_i` may change in any cycle. The other inputs are
what the host can produce:

- **Samples** come from `jpeg_idct`: a block's 64 on consecutive cycles in column order (`inport_idx_i` 0, 8, ...,
  56, 1, 9, ...), within ±2^16 (its last stage shifts a 32-bit sum right by 15), with the block's id, which stays
  until the block's last sample. A block's read-out from the IDCT's input buffer starts only in a cycle with
  `inport_accept_o` 1, and its samples arrive 90 cycles later, so up to two more blocks can arrive after
  `inport_accept_o` falls. An image start cuts a block short; then the IDCT's id FIFO, flushed, offers stale ids.
- **Block kinds** follow the mode (monochrome Y; 4:4:4 Y Cb Cr; 4:2:0 Y Y Y Y Cb Cr; unsupported Y), with
  end-of-image blocks after an image's last MCU, continually, until the next image.
- **Image parameters** come from `jpeg_input`: `img_start_i` is held from an image's SOI to its SOS (one cycle or
  more); `img_mode_i`, width and height are reset (to unsupported, 0, 0) by a frame header (SOF0) and set at its end,
  within `img_start_i`, or keep the last image's if there is none; a frame-header marker inside a corrupt image's
  data resets and sets them mid-image. `img_end_i` (unused) is high from an image's end to the next image's start.

## Testbench

`tb/jpeg_output_tb.sv` binds a checker (`tb/jpeg_output_check.sv`) to every `jpeg_output` instance; it runs the
original subtree (renamed `ref_*`, `tb/jpeg_output_ref.v`, generated as its header says) on the same inputs and
compares as above, every cycle. Two phases:

1. **In the host**: the unmodified decoder decodes the five test images of [jpeg-input](../jpeg-input/SPEC.md)
   (`tb/images/`, monochrome, 4:4:4 and 4:2:0) with random input gaps and output back-pressure, and each image's
   pixels must match the original decoder's (`tb/images/list.txt`).
2. **Standalone** (`dut`): fed by an instance of the host's own `jpeg_idct` (so the samples' timing, their ids and an
   image start's effects are exactly the host's), which the testbench drives as `jpeg_mcu_proc` and `jpeg_dqt` do:
   blocks of random coefficients, each started when the IDCT has a free buffer, with ids whose kinds follow the mode,
   then end-of-image blocks every cycle; and image parameters as above. 50,000 cycles of random traffic: images of 1-6
   MCUs (monochrome 1-24) in all four modes, back to back (the next starting while the last is still draining) or
   after idle time; oddities (35% of images each): truncated (the next image starting mid-image), a 1-4-cycle header
   without a frame header, a frame-header marker in the data (fields reset, then set, mid-image), the consumer pausing
   for 1,000-3,000 cycles at an image's end (so blocks overflow the buffers while idle), and an unsupported mode
   (about 12%: the original stops taking blocks, and the testbench resets a decoder stuck for 2,500 cycles, as a
   system would). The consumer's accept rate changes every 1,000 cycles (20-100%), with occasional stalls of up to
   1,550 cycles. A reset comes a third of the way through, with a block arriving. Then the power workload: 10,000
   cycles of steady decoding (images of up to 24 MCUs, no oddities, the consumer accepting 90% of cycles).

It ends with `PASS` and the images, pixels, phase-2 images and pixels, resets and cycles (`+seed=<n>` reseeds it, for
validating it). The original subtree passes it (at 40 seeds), and so does the SystemVerilog implementation (2,160 LLM
tokens, against the original's 8,519; gate-level too). Six broken versions of the original fail it at the default
seed: a color coefficient off by one (5742 for 5743), chroma read with one sample buffered (`level > 0`, not `> 1`),
the 4:2:0 read address cleared at an image start, the accept threshold `< 384`, `idle_o` not forcing
`inport_accept_o`, and the 4:2:0 MCU counter not cleared at an image start. Some rewrites of the SystemVerilog
implementation differ only in rarer host traffic: loading each RAM's read register only when a read is taken (which
the output can show, above) fails at the default seed and 27 of 40 others; gating RAM writes during an image start
fails at 2 of 40 seeds; 12-bit levels passed at 40 seeds (they differed once, at one of 30 seeds of an earlier version
of the stimulus); and a read stage marked valid by any readable sample rather than by a read taken (the original's
form) is equivalent, and passes at all of them.

## Measures

As for every design (`../../METRICS.md` "Code tiers"): the core (the logic, including the sub-blocks'), within it
the stitching (the sub-blocks' interfaces, the signals that only connect them and their instantiations), the
component (the stage as a component of the language) and the total (the module, with everything that gives it the
original's name and ports). For scale, the original subtree is 841 lines and 8,519 LLM tokens without comments
(4,861 of them the chroma buffer, mostly its 256-entry address table); synthesized as one unit it's about
1,276,000 µm² of sky130 cells with 33,187 flip-flops, 98.7% of them the RAMs' 1,024 words.

The full flow (`bin/compare jpeg-output <hdl>`) took 47 minutes for SystemVerilog, almost all of it the gate-level
testbench, twice (as written and tool-gated): its netlist of about 80,000 cells becomes 680 MB of C++ that took 18
minutes to build with 10 parallel make jobs, set through Verilator's `MAKE` variable (with the flow's one job, about 3
hours, past its 30-minute limit per step), and 5 minutes to simulate. Synthesis takes about half a minute; the RTL
testbench, seconds. The critical path is meaningless here (3.7 µs: a RAM read address bit drives about 4,000
unbuffered pins; `METRICS.md` "Timing and power"); compare logic depth.

## Implementation guidance

- Write the stage as a fluent user of the language would, to the same cycle behavior, and follow the SystemVerilog
  implementation's microarchitecture wherever the choice is the designer's (`../../METRICS.md` "Interpreting
  synthesis differences"): one block-buffer definition specialized for Y (eight blocks) and chroma (four, read while
  more than one sample is counted, with the 4:2:0 read order computed, not tabulated), an id FIFO, and the control,
  conversion and output in the top; RAM reads registered every cycle (the output can show them, above) and skid and
  pixel registers loaded only when they take a value (hold paths); reset of control state only; 32-bit samples and
  levels (as the ports and the original: narrower levels differ after overflow).
- Compose the sub-blocks with the language's own means (modules, components, classes, functions); a library RAM,
  FIFO or skid buffer may replace one where its cycle behavior matches (a FIFO here drops pushes when full, is
  flushed by an image start and shows its head even when empty), with any difference documented.
- Mark the core (`BEGIN-CORE`/`END-CORE`), within it the stitching (`BEGIN-STITCH`/`END-STITCH`: a sub-block's
  header and port declarations, or the language's equivalent, the declarations of signals that only connect
  sub-blocks, and the instantiations with their connections), and the component (`BEGIN-COMPONENT`/`END-COMPONENT`).
