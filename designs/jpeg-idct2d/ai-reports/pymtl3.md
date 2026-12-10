# jpeg-idct2d in PyMTL3

## What was built

`designs/jpeg-idct2d/pymtl3/` has three files. `jpeg_idct2d.py` holds the top component `JpegIdct2d` and the block
buffer. `jpeg_idct.py` is the jpeg-idct design's 1-D IDCT, copied. `adapter.sv` gives the translated
`JpegIdct2d_noparam` the name `jpeg_idct` and the ports `clk_i`/`rst_i`, because PyMTL3 always names them `clk`/`reset`.
`build.sh` runs both `.py` files, but only `jpeg_idct2d.py` has a `__main__`. It translates the whole hierarchy into
one file.

- **`BlockBuffer(width, blocks, sparse=False)`** is one `Component` used as both the input buffer (16 bits, 4 blocks,
  unwritten values read as 0) and the transpose buffer (32 bits, 2 blocks). Its `construct()` parameters specialize
  it at elaboration, and translation emits one module per parameterization.
  - The four banks are the stdlib's `RegisterFile` (one array each, read combinationally). A register after each bank
    is loaded only while a block is being read. This gives the SV's synchronous read with a hold.
  - The read-out state machine (IDLE/SETUP/ACTIVE), the pointers and the read address follow the SV reference.
  - The sparse variant's written bits are generated only when `sparse` is set (an elaboration-time `if`).
- **Top.** The top instantiates the two buffers and two `JpegIdct`s. The id FIFO is inline, as in the SV: 8 entries,
  with 4-bit wrap-bit pointers.

## Reuse

The 1-D IDCT is `designs/jpeg-idct/pymtl3/jpeg_idct.py`'s `JpegIdct(in_width, out_shift, transposed)`. Its copy has
two changes, both noted in its header:
- no `__main__`, which specialized it into `JpegIdct_x`/`JpegIdct_y`;
- moved markers, because its class header and ports are stitching here.

Both instances use `transposed=True`:
- **Columns:** the output index is column-major, as in the original.
- **Rows:** the results are written into the transpose buffer at transposed positions, so the buffer's ordinary row
  read-out yields columns.

That makes the buffer's read-direction parameter unnecessary (see Deviations).

## Stitching

Stitching is 725 of 3,558 core tokens (20%), against SV's 691 of 2,705. It consists of:
- the `BlockBuffer` class header and port declarations;
- the 1-D IDCT's header and ports;
- the `RegisterFile` instantiations and their structural connections;
- the top's four instantiations and their connections.

**Why it costs what it does:**
- **No implicit connections.** PyMTL3 has nothing like SV's `.clk_i` or `.*`, so every port connection is one `//=`
  line (`clk`/`reset` are implicit, though).
- **Python loops make up some of the difference.** The two buffer-to-IDCT links are one loop over
  `(s.blocks, s.rows), (s.transpose, s.cols)`. The banks are a list comprehension with a loop of connections.
- **Some connections are logic instead.** The banks' write enables are driven straight from an update block
  (`s.banks[k].wen[0] @= ...`), so they count as core logic rather than as a connecting wire.
- **The IDCT's flat data ports are clumsy.** `inport_data0_i`..`3_i` (from jpeg-idct's drop-in interface) need
  `connect(getattr(...), ...)`, because `getattr(...) //=` is a Python syntax error.

The core is larger than SV's mostly because of the 1-D IDCT: about 1,750 tokens in PyMTL3 (jpeg-idct) against
about 1,080 in SV. Its case statements become `if`/`elif` chains with one operand per line.

## Deviations from the SV reference

- **No read-direction parameter on the transpose buffer.** The row IDCT writes column-major instead (above). The
  hardware is the same, apart from the order of address bits within a bank.
- **The completion and written-coefficient flags are bit vectors** (4 + 256 bits for the input buffer), each updated
  as a whole word through one-hot set and clear masks. The SV writes per element.
  - **The idiomatic choice, a list of signals, cost area.** A list translates to an unpacked array, and with
    `memories = true` yosys-slang infers it as a memory whose reset loop becomes extra write ports. That version
    synthesized to about 3,000 µm² more and 6 more flops.
  - **The vectors match the SV.** After Yosys memory mapping, the reset flops are 335 bits in both.
- **Inherited from jpeg-idct:**
  - **The IDCT's register lists (`a`, `b`, `prod`, `mul`, `out`) are inferred as memories.** They map back to flops,
    so the flow's RTL flop count, taken before memory mapping, shows 1,310 bits against SV's 2,706. After mapping the
    total is 11,555 against 11,675.
  - **The IDCT is slightly larger.** On its own it synthesizes to 83,690 µm² against SV's 81,820 (×2 instances).
  - **No synthesis-time problem with memories on.** The jpeg-idct synthesis timeout came from
    `--no-implicit-memories`, which `memories = true` turns off. The flow's sky130 synthesis command, run by hand,
    took 20 s: 460,390 µm², 9,579 flops (SV: 457,304 µm², 9,577 flops).

## Memories and library code

- **RAMs (standard library).** Each `BlockBuffer`'s four banks are the stdlib's `RegisterFile(mk_bits(width),
  blocks * 16)`: storage, per-bank write enable and a combinational read, with no reset of its contents (unlike
  `RegisterFileRst`). A register after each bank, loaded only while `state != IDLE`, makes the read synchronous with
  SV's read-ahead and hold (`rd_data` reads the next position in SETUP and ACTIVE). That register is the same line as
  SV's `rd_data <= ...`, not library code. Organization (four banks of block, row and pair) is SV's. Already aligned.
- **FIFO (hand-built).** The id FIFO is inline, as in SV: a list of eight `Wire(32)` (an unpacked array, which
  PyMTL3 offers as its memory primitive), wrap-bit pointers, pushes dropped when full, the head shown when empty, no
  content reset.
- **Library code marked:** the id FIFO (178 tokens; SV's 166), as in SV. The banks' `RegisterFile` instantiations
  and connections are stitching (as before); the written-coefficient bits, addressing and read-out control are
  design logic, as in SV.
- **Differences kept.** The FIFO isn't the stdlib's `NormalQueueRTL`, though its structure (pointers and a count,
  head shown when empty) would serve: an image start must flush it, and a child's `reset` is always its parent's
  (overriding it is a `MultiWriterError`), and the queue has no clear port.
- **Parameterization.** `RegisterFile` takes a type and depth, so it fits both buffers; the stdlib queues are
  parameterized by type and depth too, so only the missing flush keeps the FIFO hand-written.

`bin/compare jpeg-idct2d pymtl3 --sim-only --no-record`: Sim=PASS; markers and a comment only (core tokens
unchanged).

## Difficulties and tool problems

The first `--sim-only` run passed: Sim=PASS, 0.4 s build, 1,014 generated lines.
- **Measuring flops:** checking the Yosys flop structure against the SV's showed the list-as-memory effect above,
  and led to the bit-vector rewrite.
- **Toolchain gotchas** are in `toolchains/pymtl3/README.md`:
  - lists become memories;
  - a child's `reset` can't be overridden, so a flush needs a port;
  - the `getattr` connection syntax;
  - bitstruct ports.

## Recorded results

`bin/compare jpeg-idct2d pymtl3` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | pymtl3 | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,558 / 725 / 178 / 3,794 / 4,004 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 460,390 / 9,579 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 56.1303 / 17.2411 | 55.2358 / 16.7777 |
