# jpeg-output in PyMTL3

## What was built

`designs/jpeg-output/pymtl3/` has two files:
- `jpeg_output.py` holds the top component `JpegOutput`, its two sub-blocks and the `BlockId` bitstruct.
- `adapter.sv` renames `clk`/`reset` to `clk_i`/`rst_i` around the translated `JpegOutput_noparam` (PyMTL3 always
  names them `clk`/`reset`).

The components:
- **`OutputBuffer(blocks, chroma=False)`** is specialized for Y (8 blocks) and for each chroma buffer (4 blocks,
  `chroma=True`).
  - The RAM is the stdlib's `RegisterFile(Bits32, blocks * 64)`, with its read registered every cycle in the buffer.
  - Around it are the 32-bit level, the write and read pointers, and the skid output stage, as in the SV.
  - `chroma` is a Python parameter. At elaboration it adds the `upsample_i` port and generates the 4:2:0 read order
    (`pix`, `mcu`, `up_addr`), the level step of 4 and the `level > 1` read condition. The Y buffer gets
    `wr_ptr != rd_ptr` and none of the upsampling hardware.
- **`Fifo(Type, depth)`** is generic over its entry type, like the SV's `parameter type T`. It is instantiated with
  `BlockId`, a `@bitstruct` with fields kind, y and x. It drops pushes when full, is flushed by a port and shows its
  head even when empty.
- **Top.** `JpegOutput` holds the control, color conversion and output, as in the SV:
  - `inport_id_i` is itself a `BlockId` port, translated to a packed struct, so the logic reads
    `s.inport_id_i.kind` and `s.id.x` directly.
  - Mode and kind are Python integer constants.

## Reuse

This design has no reused component. `OutputBuffer` is one definition specialized twice, and `Fifo` is a generic
component. I couldn't use the stdlib's `NormalQueueRTL`: it can't be flushed by an image start, because a child's
reset is always its parent's and the queue has no clear port.

## Stitching

Stitching is 322 of 2,201 core tokens (15%), against SV's 490 of 1,967. It consists of:
- `OutputBuffer`'s class header and port declarations (`Fifo`'s are library code);
- the `RegisterFile` instance and its connections, including the write address assembled from two slice
  connections;
- the top's four instantiations, the `id` wire, and the connections.

**Why it costs less than SV:**
- **One loop connects the three buffers.** `for buf in s.y, s.cb, s.cr:` connects their flush, index, data and pop.
- **Computed inputs are driven from the routing logic.** The top's update block assigns the buffers' and FIFO's
  `push_i`, `upsample_i` and `pop_i` directly (`s.y.push_i @= ...`). That needs no separate wire or connection; SV
  declares each `push_*` wire and then connects it.
- **Outputs are read straight off the sub-blocks** (`s.y.level_o`, `s.cb.data_o`), with no connecting wires.

**What costs more:** each port is one statement (`s.x = InPort(n)`), and each connection is one `//=` line.

## Deviations from the SV reference

- **The Y buffer has no upsampling logic at all.** The `chroma` parameter selects it at elaboration, where SV ties
  `upsample_i` to 0 and lets synthesis remove it. After optimization the result is the same: Yosys's flops, by
  register, are identical to the SV's (33,480 bits after memory mapping, with the same reset and enable types).
- **Signed arithmetic is done unsigned.** PyMTL3's translatable subset has no signed operations, so:
  - the products keep their low 32 bits, which equal the signed products' low bits;
  - `>>> 12` is `sext(p[12:32], 32)`;
  - saturation tests the sign bit, then bits 8–30.
- **Arrays aren't a problem here.** The only list written in `@update_ff` is the FIFO's storage, a true memory as in
  the SV. The RGB lists are combinational.
- **Synthesis matches the SV.** I ran the flow's sky130 synthesis command by hand (no gate-level simulation): 33 s,
  1,275,567 µm², 33,190 flops (SV: 1,278,110 µm², 33,190 flops).

## Memories and library code

- **RAMs (standard library).** Each `OutputBuffer`'s RAM is the stdlib's `RegisterFile(Bits32, blocks * 64)`, as
  SV's `ram[BLOCKS * 64]`: written on every push at `{wr_ptr[6:], push_idx_i}` (a flush doesn't stop it), contents
  not reset, its combinational read registered every cycle with no enable (`rd_data <<= s.ram.rdata[0]`), as SV's
  `rd_data <= ram[rd_addr]`. The register is design code, as in SV. Already aligned.
- **FIFO (hand-built).** `Fifo(Type, depth)` is SV's `jpeg_output_fifo`: a list of `Wire(Type)` (an unpacked array,
  PyMTL3's memory primitive), pointers and a count, pushes dropped when full, the head shown when empty, no content
  reset. Already aligned.
- **Library code marked:** the whole `Fifo` class, interface included (274 tokens; SV's 232), as SV marks its
  module. Its header and ports were stitching, so stitching drops from 379 to 322 tokens; its instantiation stays
  stitching. The `RegisterFile` instantiation is stitching; levels, the skid stage and 4:2:0 addressing are design
  logic, as in SV.
- **Differences kept.** The stdlib's `NormalQueueRTL` has the same structure and semantics (head shown when empty,
  pushes refused when full) but can't be flushed by an image start: a child's `reset` is always its parent's
  (overriding it is a `MultiWriterError`) and the queue has no clear port.
- **Parameterization.** `Fifo` is generic over its entry type like SV's (`BlockId` passes through as a bitstruct);
  `NormalQueueRTL` is too, so only the flush keeps it hand-written.

`bin/compare jpeg-output pymtl3 --sim-only --no-record`: Sim=PASS; markers and a comment only (core tokens
unchanged).

## Difficulties and tool problems

It passed `--sim-only` after two build fixes:
- An update block named `output` was rejected as a SystemVerilog keyword (renamed `pixel`).
- Wires that the stitching connects must be declared before it, because attributes must exist when `//=` runs.

Gotchas are in `toolchains/pymtl3/README.md`: a child's reset can't be overridden, and bitstruct ports connect to
plain vectors in the adapter.

## Recorded results

`bin/compare jpeg-output pymtl3` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pymtl3 | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,201 / 322 / 274 / 2,499 / 2,744 | 1,967 / 433 / 232 / 2,160 / 2,160 |
| sky130 area (µm²) / flops | 1,275,567 / 33,190 | 1,278,110 / 33,190 |
| Logic depth | 42 | 41 |
| Power / tool-gated power (mW) | 222.3227 / 44.9768 | 237.7357 / 42.1674 |
