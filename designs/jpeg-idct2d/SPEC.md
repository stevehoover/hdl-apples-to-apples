# JPEG 2-D IDCT: a drop-in subtree of sub-blocks

Composition, memories and reuse in an existing design: an implementation replaces
[core_jpeg](../../hosts/core_jpeg/README.md)'s 2-D inverse DCT, `jpeg_idct`, and its whole subtree of seven modules
(block buffer RAMs, the two 1-D IDCTs of [jpeg-idct](../jpeg-idct/SPEC.md), a transpose buffer, a FIFO), under
`jpeg_idct`'s name and ports, so the unmodified decoder works as before. Only the top's interface is fixed: how the
logic divides into sub-blocks is the language's, and implementations mark the code that only composes them
(stitching), to measure what a language's modularity costs.

## The module

`jpeg_idct` ([original](../../hosts/core_jpeg/src_v/jpeg_idct.v)) sits between the decoder's dequantizer
(`jpeg_dqt`), which delivers each 8x8 block's coefficients one at a time (`inport_data_i`, by row-major position
`inport_idx_i`) and then its end (`inport_eob_i`, with the block's id, `inport_id_i`), and its color converter
(`jpeg_output`), which takes each block's 64 results (`outport_data_o`, `outport_idx_o`) with its id
(`outport_id_o`). Its subtree:

| Module | Role |
|---|---|
| `jpeg_idct` | Top: wires the modules below. |
| `jpeg_idct_ram` (four `jpeg_idct_ram_dp`) | Input buffer: four blocks of 16-bit coefficients in four dual-port RAM banks (bank k holds columns 2k and 2k+1), with a bit per coefficient so that those not written read as 0. A complete block is read out a row every eight cycles, four coefficients per cycle in `jpeg_idct_x`'s input order, starting two cycles after it's complete and the consumer has space (`outport_accept_i`, checked only then), for 64 cycles. |
| `jpeg_idct_x` | 1-D IDCT of each row ([jpeg-idct](../jpeg-idct/SPEC.md)). |
| `jpeg_idct_transpose` (four `jpeg_idct_transpose_ram`) | Transpose buffer: two blocks of 32-bit row results (bank k holds rows 2k and 2k+1), read out a column every eight cycles, likewise, as soon as a block is complete. |
| `jpeg_idct_y` | 1-D IDCT of each column, with the output index transposed back to row-major. |
| `jpeg_idct_fifo` | The block ids: a FIFO of eight, pushed at each end of block, popped with each block's last result, emptied by an image start. |

A lone block's results leave 91 to 154 cycles after its end of block. Nothing after the input buffer stalls: the
consumer's space is checked only when a read-out starts. `img_start_i` (held through each image's header) empties
the buffers and the FIFO; `img_end_i` is unused.

The original is the specification: an implementation reproduces its cycle behavior where the host can observe it
("Equivalence"), including its quirks:

- An end of block is pushed into the id FIFO whether or not the input buffer accepts it (it doesn't while all four
  blocks are full), and dropped only when the FIFO is full. The decoder makes use of this: after an image's last
  block, its end-of-image blocks arrive every cycle until the next image starts.
- An image start empties the buffers and the FIFO but not the 1-D IDCTs' pipelines: rows already in them finish,
  and their results enter the transpose buffer at the restarted index (if the image start is shorter than the
  pipelines), misaligning the next blocks; results can then leave while the FIFO is empty, and `outport_id_o` is
  whatever its storage holds at the read pointer (its entries aren't cleared).
- The arithmetic of the 1-D IDCTs, as in [jpeg-idct](../jpeg-idct/SPEC.md) ("Equivalence").

## Drop-in rules

As for [jpeg-input](../jpeg-input/SPEC.md) ("Drop-in rules"), for `jpeg_idct`: its name and ports exactly the
original's (the flow checks them), clock `clk_i`, synchronous active-high `rst_i` (the original's FIFO resets
asynchronously; nothing the host observes differs), Verilog from the language's toolchain compiled with the host's
other files, and an `adapter.sv` only where the language can't produce the module itself (counted).

- **One synthesis unit**: the implementation replaces the subtree as a whole (`design.toml`: `dropin` is
  `jpeg_idct.v`, `replaces` lists the subtree's other files, which are left out of the host). Only `jpeg_idct`'s
  name and ports are fixed, and its cycle behavior only at those ports. Its internal hierarchy is the language's:
  modules, components, functions, sub-blocks, memories and FIFOs, as the language composes them, under any names
  that don't collide with the host's remaining modules.
- **Memories**: the buffers are synchronous-read memories (the flow maps them to flip-flops; it has no SRAM macros).
  Use the language's memories or arrays with the same read timing.

## Equivalence

After reset, at every cycle's end, `inport_accept_o` and `outport_valid_o` must equal the original's (the host reads
both every cycle), and `outport_data_o`, `outport_idx_o` and `outport_id_o` too whenever `outport_valid_o` is 1.

The inputs are what the host can produce (from `jpeg_mcu_proc` through `jpeg_dqt`'s two register stages):

- **Blocks**: a block's coefficients come at distinct positions, in zig-zag order (each position is the
  natural index of the next zig-zag position, after a run of zeros), starting with position 0, at least three
  cycles apart; then its end of block, for one cycle: the cycle after its last coefficient if that was at
  position 63, else at least four cycles after. A block starts (its first coefficient at least six cycles later)
  only when `inport_accept_o` is 1 and no end of block is on its way (`jpeg_dqt`'s `inport_blk_space_o`), so the
  buffer accepts its coefficients and its end.
- **End of image**: after an image's last block, an end-of-image block: every cycle a coefficient at position 0
  (`inport_data_i` held) with an end of block, accepted or not, until the next image start.
- `inport_id_i` is the id of the latest coefficient, and doesn't change between a block's first coefficient and its
  end; `inport_data_i` and `inport_idx_i` are arbitrary while `inport_valid_i` is 0 (they change, as the host's do).
- **Image starts** (`img_start_i`) last at least two cycles (usually the length of an image's header) and may come
  with blocks in flight. A coefficient can arrive in an image start's first cycle, and an end of block on its way
  in its first two cycles or just after it.
- `outport_accept_i` may change in any cycle. A reset may come at any time; after it, blocks start only after an
  image start.

## Testbench

`tb/jpeg_idct2d_tb.sv` binds a checker (`tb/jpeg_idct_check.sv`) to every `jpeg_idct` instance; it runs the original
subtree (renamed `ref_*`, `tb/jpeg_idct_ref.v`, generated by the script in its header) on the same inputs and
compares as above, every cycle. Two phases:

1. **In the host**: the unmodified decoder decodes the five test images of [jpeg-input](../jpeg-input/SPEC.md)
   (`tb/images/`), one after another, with random input gaps and output back-pressure, and each image's pixels must
   match the original decoder's (`tb/images/list.txt`).
2. **Standalone** (`dut`): fed by a model of the host's producer (the constraints above): 50,000 cycles of images
   of 1-30 random blocks (sparse or full, coefficients small or full-range), each image ending in end-of-image
   blocks or (one in five) cut off after a random time, image starts of 2-71 cycles (a quarter of them 2-11) with
   blocks in flight, per-image rates of starting blocks, continuing them and accepting outputs, and a reset
   mid-traffic. It reaches the quirks above: ends of blocks not accepted, a full FIFO, results leaving with the FIFO
   empty. Its last 15,000 cycles are the power workload.

It ends with `PASS` and the images, pixels, phase-2 blocks and cycles. The original subtree passes it (run as the
implementation); six broken versions fail it (coefficients not written read stale rather than 0; coefficients
written without their valid; a read-out started without the consumer's space; the id FIFO not emptied by an image
start; an id FIFO of four; the transpose buffer not emptied by an image start, which only phase 2 catches). The
SystemVerilog design passes it, with choices that differ from the original's where the host can't see them (one
parameterized buffer for both, memories read only while reading a block, FIFO pointers with a wrap bit instead of a
count): 2,844 LLM tokens (691 of them stitching) against the original's 12,937, for the same logic depth and area
within 1%.

## Measures

As for every design (`../../METRICS.md` "Code tiers"): the core (all the subtree's logic, the 1-D IDCT included),
within it the stitching (the sub-blocks' interfaces, their connecting signals and instantiations), the component (the
2-D IDCT with its natural interface) and the total (with everything that gives it `jpeg_idct`'s name and ports).

For scale, the original subtree is 1,533 lines and 12,937 LLM tokens without comments (6,584 of them the two 1-D
IDCTs measured by jpeg-idct), of which about 2,800 tokens compose its eight modules (`jpeg_idct.v`'s wiring, the
submodules' headers, the eight RAM instantiations); hardware about 454,000 µm² of sky130 cells with 9,600 flops,
mostly the buffers' 8,192 bits of memory.

## Implementation guidance

- **Reuse your jpeg-idct**: the 1-D IDCTs are your language's [jpeg-idct](../jpeg-idct/) implementation, copied
  into this directory and used for rows and columns as a team reuses its own modules: instantiate (or specialize)
  its reusable definition directly where the language allows, dropping the host wrappers `jpeg_idct_x` and
  `jpeg_idct_y` it no longer needs, and adapt nothing else unless you must (say so in the copy's header). Its
  interface is stitching here.
- **Compose as the language does**: sub-blocks, memories, FIFOs and their connections as a fluent user would write
  them (a library memory or FIFO where its timing matches).
- **Follow the SystemVerilog design's microarchitectural choices** where they're the designer's
  (`../../METRICS.md` "Interpreting synthesis differences"): one block buffer for both the input and the transpose
  (parameterized by width, block count, read direction and whether unwritten values read as 0), four banks per
  buffer, memories read a cycle ahead and only while a block is being read (hold otherwise), a written bit per
  input-buffer coefficient (cleared at the block's read-out), an eight-entry id FIFO with wrap-bit pointers, and
  reset of control state only (states, pointers, valids and written bits; not memories or read registers).
- Mark the core (`BEGIN-CORE`/`END-CORE`), the stitching within it (`BEGIN-STITCH`/`END-STITCH`) and the component
  (`BEGIN-COMPONENT`/`END-COMPONENT`).
