# jpeg-idct2d in tl-verilog

(Written by the orchestrator: the agent completed and recorded this design but hit a usage limit before writing its report. What follows is the implementation's own header comment, from `jpeg_idct.tlv`.)

core_jpeg's 2-D IDCT, jpeg_idct (../SPEC.md), in TL-Verilog: a macro composing sub-blocks, each in a scope of its
own, instantiated in a drop-in module with the original's ports:  coefficients -> /blocks (block_buffer, 4 blocks) ->
/rows (jpeg_idct, idct_1d.tlv) -> /trans (block_buffer, 2 blocks, by column) -> /cols (jpeg_idct) -> results ends of
blocks -> |ids/fifo (fifo.tlv), popped with each block's last result -> the results' id  The 1-D IDCT and the FIFO
are this repo's jpeg-idct and UART macros, included as libraries. Sub-blocks connect by naming each other's
pipesignals in the arguments (aligned to the stage that produces them, >>N). Macro arguments are text, and SandPiper
puts a macro's \SV_plus declarations in the module, so instantiating the 1-D IDCT twice in one module needs
--fmtFullHdlHier (a generate block per scope, scoping its declarations). (--clkAlways: when-conditions don't gate
clocks here.)

## Recorded results

`bin/compare jpeg-idct2d tl-verilog` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | tl-verilog | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,028 / 595 / 290 / 3,063 / 3,380 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 451,750 / 9,576 | 457,304 / 9,577 |
| Logic depth | 34 | 35 |
| Power / tool-gated power (mW) | 55.3304 / 18.4547 | 55.2358 / 16.7777 |

## Memories and library code

- **RAMs (hand-built, marked library).** TL-Verilog has no memory primitive. Each block buffer's four banks are a
  replicated scope of registers, `/bank[3:0]/entry[N]$Value`, each entry decoding its own write
  (`$write = |buf$write && |buf$bank == #bank && |buf$addr == #entry`, which SV's `mem[bank][addr] <= d` gets from
  the array), read by indexing the scope (`/entry[|buf$rd_addr]$Value`) into a register. The entry scope, its write
  and the registered read are library code. The written-coefficient bits share the entry scope but are design logic
  (cleared per block at read-out, as SV's `written` vectors, which SV doesn't mark), so they split the library region
  in two.
- **FIFO (hand-built, marked library).** The block-id FIFO is the UART design's `fifo` macro (`fifo.tlv`): all of it
  is library code, its interface (the macro's parameter list) included, where it was stitching before; its
  instantiation (`m5+fifo(...)`) is stitching. Library: 290 of 3,028 core tokens (SV: 166 of 2,705, its inline FIFO).
  Stitching is now 595 tokens (619 in the recorded results below, which include the FIFO's interface).
- **Aligned: nothing needed.** The banks already match SV's: four banks of BLOCKS x 16 entries with the same
  addressing, written only with an accepted coefficient, read a cycle ahead only while a block is read (holding
  otherwise), contents never reset. So does the FIFO: eight entries, write and read pointers with a wrap bit, drops
  pushes when full, its head read even when empty, reset and image start clearing only the pointers. Only markers and
  comments changed (Sim PASS).
- **Differences kept.**
  - The RAMs are hand-built (no memory primitive). The TL-X flow library (`tlv_flow_lib`, `arrays.tlv`) does have a
    RAM macro, `array1r1w`, whose semantics fit (one write port with an enable, a read enable as a when-condition).
    But it opens its own read pipeline and stage, needs the flow library's `$accepted` signals in both pipelines and
    sizes its entries with an M5 `define_hier` outside any pipeline. These banks are in a replicated scope inside
    `|buf`'s stage, so using it would mean restructuring the buffer around it. An SV array in `\SV_plus` (TL-Verilog
    accepts SV) would work outside TL-Verilog's pipesignal model, with an SV `always` block naming generated signals.
    That's what `array1r1w` does for its write, but it isn't how TL-Verilog code is written.
  - The written bits are kept per bank entry, beside the value they flag and read at its address, rather than as
    SV's 64-bit vector per block. They're the same bits and logic, and they're not a memory.
  - The FIFO's depth is fixed at eight. Its macro takes a width (text, substituted into ranges), but a depth
    parameter would also need its pointer width (a log2) computed in M5 or passed in. It's fixed in SV's inline
    FIFO too.
