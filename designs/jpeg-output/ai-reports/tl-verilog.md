# jpeg-output in tl-verilog

(Written by the orchestrator: the agent completed and recorded this design but hit a usage limit before writing its report. What follows is the implementation's own header comment, from `jpeg_output.tlv`.)

core_jpeg's jpeg_output (../SPEC.md) in TL-Verilog: the decoder's output stage, as a macro (one |out stage)
instantiated in a drop-in module with the original's ports. The 2-D IDCT's samples (each block's 64 in column order,
with the block's id: its kind and position) are written by position into three block buffers, /luma, /cb and /cr (the
buffer macro: a RAM, a level count and a one-sample output stage), and each Y block's id into a FIFO, /ids (the UART
design's, fifo.tlv). Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per
cycle in raster order (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as the
output, with their coordinates from the id. The sub-blocks are scopes of the stage, made by macros whose arguments
name the stage's signals. Behavior is the original's, quirks included (noted "Original:"); reset clears only control
state. (--clkAlways: when-conditions don't gate clocks here.)

## Recorded results

`bin/compare jpeg-output tl-verilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | tl-verilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 1,818 / 310 / 274 / 1,839 / 2,195 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,278,728 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 41 | 41 |
| Power / tool-gated power (mW) | 237.7513 / 43.6711 | 237.7357 / 42.1674 |

## Memories and library code

- **RAMs (hand-built, marked library).** TL-Verilog has no memory primitive. Each of the three block buffers' RAMs
  is a replicated scope of registers, `/entry[N]$Value`, each entry decoding its own write
  (`$write = /_buf$push && /_buf$wr_addr == #entry`), read by indexing the scope into a register every cycle
  (`$RdData <= /entry[$rd_addr]$Value`). Those lines are library code. The addressing, level, pointers and skid
  stage are design logic, as in SV.
- **FIFO (hand-built, marked library).** The block-id FIFO is the `fifo` macro (`fifo.tlv`): all of it is library
  code, its interface (the macro's parameter list) included, where it was stitching before; its instantiation is
  stitching, as SV's generic `jpeg_output_fifo` module and its instantiation are. Library: 274 of 1,818 core tokens
  (SV: 232 of 1,967). Stitching is now 310 tokens (334 in the recorded results below).
- **Aligned (a hardware change).** SV's FIFO counts its entries (three-bit pointers and a four-bit count), while
  the UART's macro, copied here, gave its pointers a wrap bit. This copy now counts, as SV does. Behavior is the
  same: it drops pushes when full and reads its head even when empty. The recorded results below predate the change
  (two more flip-flops). Sim PASS. The RAMs already matched SV's: 8 (Y) or 4 (chroma) blocks of 64 32-bit samples,
  written with every pushed sample (a flush doesn't stop it), read every cycle into a register with no read enable,
  contents never reset.
- **Differences kept.**
  - The RAMs are hand-built (no memory primitive). The TL-X flow library's RAM macro, `array1r1w`
    (`tlv_flow_lib`, `arrays.tlv`), has fitting semantics. But it opens its own read pipeline and stage, needs the
    flow library's `$accepted` signals and sizes its entries with an M5 `define_hier` outside any pipeline, while
    these RAMs are scopes inside `|out`'s stage. Using it would restructure each buffer into top-level scopes with
    pipelines of their own. An SV array in `\SV_plus` would work outside TL-Verilog's pipesignal model.
  - SV's FIFO is generic in its entry type and depth (`T`, `DEPTH`). The macro takes a width (text, substituted into
    ranges) and has a fixed depth of eight; a depth parameter would also need its pointer widths computed in M5 or
    passed in. TL-Verilog's counterpart of a type parameter is a transaction scope carrying `$ANY`, as the flow
    library's FIFOs do; a 32-bit id doesn't need one.
