# jpeg-decoder in Kanagawa

## What was built

`designs/jpeg-decoder/kanagawa/`: one `.k` file per SV module file, each an importable module (`module jpeg_dqt
{ Dqt }`), and `adapter.sv` (the `jpeg_core` wrapper). Only `jpeg_core.k` exports a class, so `build.sh` compiles just
that file (the directory is an import directory), and it needed no change.

As in every Kanagawa design here, the cycle-exact timing is RTL in Kanagawa syntax (toolchains/kanagawa/README.md).
Each stage is a class with an inline `cycle` method: its arguments are the inputs, its returned struct the outputs,
its members the registers. `JpegCore.cycle` calls the six stages in dataflow order, and an exported
`[[latency(0)]]` wrapper calls it every cycle with `rst_i` as an argument (Kanagawa's own reset is tied low).

- New: `jpeg_bitbuffer.k` (`BitBuffer`), `jpeg_dht.k` (`Dht` and the `huffman` table template), `jpeg_mcu_proc.k`
  (`McuProc`, which owns `McuId` from `jpeg_mcu_id.k` and `Dht`), `jpeg_dqt.k` (`Dqt`) and the top, `jpeg_core.k`.
  The stages use the SV's registers, state encodings, hold paths and reset choices.
- Copied: `jpeg_input.k` (jpeg-input), `jpeg_idct.k` and `idct_1d.k` (jpeg-idct2d), `jpeg_output.k` (jpeg-output).
- Shared types: `jpeg_output.k` exports `Mode`, `Kind`, `BlockId` and `Pixel`, which the new stages import. The block
  id is a `BlockId` struct from `McuId` to the output stage. The IDCT carries it as its `uint32`, converted with
  `reinterpret_cast` at the two calls.

## Reuse

Each copied file drops its host wrapper (`*Module` and its `export`) and gains a module declaration. As in the SV
reference, its interface (`Outputs`, the class and `cycle` headers) and its outputs' wiring move into the core as
stitching. `idct_1d.k` is unchanged.

One change for composition, in `JpegIdct` and `JpegOutput`: the input accept is also an accessor method,
`inport_accept()`, backed by `BlockBuffer.in_accept()` and `Buffer.level()`. The stage before needs the accept before
this stage's `cycle` runs (below). In `JpegOutput` the expression moved from `cycle` into the accessor. In
`BlockBuffer` it's repeated (one expression). No other logic changed.

## Composition: forward calls, backward accessors

The reused designs compose by calling sub-blocks in dataflow order, which works when each sub-block's outputs are its
registers' values. The decoder also has ready signals that flow back, each needed by the stage that's called first:

- the bit buffer's accept (by `JpegInput`);
- the dequantizer's block space and the IDCT's accept (by `McuProc` and `Dqt`);
- the output stage's accept (by the IDCT);
- `McuProc`'s pop count (by the bit buffer, whose bits `McuProc` needs);
- `McuId`'s end of image and id (by `McuProc`, to decide the block start that `McuId.cycle` takes).

So each of these is an inline accessor that reads the stage's registers, called **before** that stage's `cycle`:

```
const auto in = _input.cycle(reset, ..., _bits.accept());
const auto bits = _bits.cycle(reset, in.img_start, in.data_valid, in.data_data, in.data_last, _mcu.pop());
```

Called after, an accessor would silently read the registers' next values. That's Kanagawa's sequential semantics,
and the order of the calls is the only safeguard.

The DHT is a sub-block of `McuProc`, where the original and the SV have it beside it in the top. Its request comes
from `McuProc`'s state, so owning it needs no accessor, as `McuId` would without its feedback.

## Huffman tables

Built at compile time from T.81 Annex K's BITS and HUFFVAL, with the SV's compact listing: the AC tables' HUFFVAL
omits the 16-bit codes' symbols, which are every other run/size symbol in order. `huffman<Bits>(input, huffval)` is a
function template. BITS is a template argument, a 128-bit constant with a byte per length, and HUFFVAL a `const uint8`
array.

Kanagawa evaluates expressions of constants at compile time, but not functions (a `const` from a function call can't
bound a `static for`) or `const` arrays' elements. So only the loop bounds are compile-time (`(Bits >> (8 * (15 -
len))) & 0xFF`, a BITS byte). The rest is ordinary logic over constants: Annex C's running code and symbol index,
the listed-symbol check, the compare per code. The compiler folds it to the SV's structure: a comparison of the
input with each constant code, selecting its constant width and symbol (the generated SystemVerilog has e.g.
`data_in_1 == 16'hFF82`).

The symbols in code order are a `uint2048` vector, OR-ed in a byte at a time. As a `uint8[256]` array written at the
running index, the compile took 85 s and 3.8 GB (the rest of the design: 12 s). As a vector, 20 s.

Checked exhaustively against the SV `jpeg_dht`: all four tables, all 65,536 inputs, in a scratch Verilator bench
comparing the SV's registered width and symbol with the four `huffman` results. 0 mismatches, 261,982 matching codes;
scratch since deleted.

## Stitching

1,776 of 10,363 core tokens (17%; SV 3,873 of 11,975, 32%). The top is 315 tokens, all stitching: six member
declarations and six calls, with no connecting-signal declarations (SV: 1,216, 41 connecting signals declared then
bound by name).

The new stages' stitching (428 tokens; SV 956) is:

- their class and `cycle` headers;
- the `Coefficient` and `Lookup` structs;
- `McuProc`'s two sub-block members and calls, and `Dht`'s four `huffman` calls;
- the accessors' headers.

The accessors are Kanagawa's own stitching cost: nine of them, with 80 tokens of stitching, counting the reused
stages'. The saving comes from the one-line instantiation (a member and a call), as in jpeg-idct2d and jpeg-output.

## Memories and library code

- **DQT tables**: `uint8[256]`, read into `_entry1` when a coefficient arrives (so the read holds otherwise, as the
  SV's) before the configuration write. A synchronous RAM reads the old value, and a member read after a write sees
  the new one.
- **Bit buffer**: `uint8[8]`, read combinationally at five addresses into a 40-bit window, as the SV's `ram[8]`.
- **Zig-zag order**: `zigzag()` builds a `uint6[64]` by the SV's loop, folded to constants; indexed by the stage-1
  index, it's a ROM.
- Reused unchanged: jpeg-idct2d's banks and inline id FIFO, jpeg-output's buffers and `Fifo`. All memories are register
  arrays: a `[[latency(0)]]` method can't access Kanagawa's `memory`. So there are no `$mem` cells: each element is a
  register (90,657 generated lines).
- **Library code**: only the reused FIFOs' (378 tokens; SV 398). The new stages need none.

## Deviations from the SV reference

Flop bits as Yosys infers them with memories mapped (yosys-slang, `proc; flatten; opt; memory; opt`): 47,493, against
SV's 47,746.

- **New stages:** exactly the SV's registers and widths. The bit buffer has 84, `Dqt` 2,178 with its RAM, `McuProc`
  121 plus `McuId` 70, and `Dht` 14.
- **The difference** is in the reused IDCT: jpeg-idct multiplies each coefficient by its constant cosine on arrival
  instead of registering the operands (its report).

Forced by the language:

- **Register style.** As throughout Kanagawa, every register is written when the calling thread passes. So every
  flop has an enable (9 have none: the runtime's reset sequencer), and a control register's reset is a data mux
  rather than a synchronous reset.
- **The dequantizer's product** `data1 * entry1` is a shift-and-add (`times`, eight conditional adds, 16 bits). A
  product of two variables maps to the device's DSP, which takes cycles and can't be in a `[[latency(0)]]` method.
  The function is the same, but synthesis gets adders rather than a `$mul`.

Arithmetic follows the SV's widths explicitly where Kanagawa's widening would differ, e.g. `cast<uint16>(img_width +
7) >> 3` (16-bit wraparound, as the SV's) and `cast<uint16>` around `extend`'s subtraction.

## Difficulties and tool problems

Sim PASS (`--sim-only`) on the first complete build; the design was written against the SV module by module.

- The jpeg-input frontend bug (comparing a local copy of an enum member in call arguments: "Invalid conversion from
  `unresolved` to `bool`") hit `McuProc`'s calls of its sub-blocks: bound to `const bool`s first.
- Compile time and memory of the compile-time tables (above). The build is 20 s, ~12 s of it for the stages other
  than the tables (a Kanagawa compile is ~2-4 s even for small designs). Generated Verilog is 90,657 lines,
  from the register arrays.

Recorded in `toolchains/kanagawa/README.md` ("The jpeg-decoder"): the accessor ordering rule, what's compile-time
(expressions yes, function results and `const` array elements no), the slow array writes, and `reinterpret_cast`
between a struct and an integer.

## Recorded results

`bin/compare jpeg-decoder kanagawa` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | kanagawa | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 10,363 / 1,776 / 378 / 10,476 / 11,079 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,359,456 / 30,236 | 1,262,318 / 30,116 |
| Logic depth | 36 | 35 |
| Power / tool-gated power (mW) | 157.1798 / 27.5977 | 174.978 / 47.338 |
