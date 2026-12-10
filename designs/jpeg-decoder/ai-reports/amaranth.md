# jpeg-decoder in Amaranth

## What was built

`designs/jpeg-decoder/amaranth/`: the whole decoder, `jpeg_core`, converted by `jpeg_core.py`'s `__main__` to one
`gen/jpeg_core.v` (submodules as Yosys modules); no adapter, no build changes. Seven Python files:

- `jpeg_core.py`: `JpegCore`, a `wiring.Component` with flat members for the host's ports, `clk_i`/`rst_i` driving
  a locally defined `sync` domain (outside the component tier, as in the reused designs). It instantiates the seven
  stages and connects them: pure stitching.
- `jpeg_huffman.py` (new): `BitBuffer` (jpeg_bitbuffer), `Dht` (jpeg_dht, the standard tables), `McuId` and
  `McuProc` (jpeg_mcu_id, jpeg_mcu_proc), and the three `wiring.Signature`s between them and the dequantizer:
  `Bits` (valid, 32 bits, `pop` back), `Lookup` (request, table, input; valid, width, value back) and `Coeffs`
  (valid, data, zig-zag index, `BlockId`, eob; `space` back).
- `jpeg_dqt.py` (new): `Dqt` (jpeg_dqt), the tables in a `lib.memory.Memory` and the two-stage dequantize/de-zig-zag
  pipeline, with the zig-zag order computed by a Python comprehension.
- `jpeg_input.py`, `jpeg_idct2d.py` + `jpeg_idct.py`, `jpeg_output.py`: the jpeg-input, jpeg-idct2d and jpeg-output
  designs' components, copied.

The hierarchy mirrors the SV reference's (McuId inside McuProc, Dht beside it), as Python classes rather than modules
per file; the new blocks share one file because they share their signatures.

## Reuse

The three reused designs' components are copied with one kind of change, the same in each (noted in each header):
as submodules they take their clock and reset from the parent's `sync` domain, so their `clk_i`/`rst_i` members,
their local `ClockDomain` and their `__main__` are gone, and the two places that read `self.rst_i` (jpeg-idct2d's
and jpeg-output's FIFO write masks) read `ResetSignal()`. Their logic is unchanged; markers changed as in the SV
reference (their interfaces and output wiring are now stitching inside the core). The new blocks import jpeg-output's
`Mode`, `Kind` and `BlockId` types rather than redefining them, so `BlockId` is the coefficient stream's id type from
McuId through Dqt (it's 32 plain bits through JpegIdct2d, whose ports are the host's).

## Huffman tables

Generated at elaboration from T.81 Annex K's BITS and HUFFVAL, as the SV does, with its compact listing (the AC
tables' HUFFVAL without the 16-bit codes' symbols, which are every other run/size symbol in order; `bytes.fromhex`
strings). `codes()` is a 10-line Python generator applying Annex C's code assignment. `Dht` turns every table into
`m.Case` arms of one `m.Switch` on `Cat(input, table)`: each code is a wildcard pattern
(`"01 1101----------"`: table, code bits, don't-cares), since the codes are prefix-free. That's Amaranth's native
idiom for this (SV compares every code in a loop and muxes the four tables' results); the function is the same.
Checked exhaustively against the SV `jpeg_dht` (all 4 x 65,536 inputs, in a scratch Verilator bench comparing
registered widths and symbols: 0 mismatches; a one-symbol mutation gave 16,503), scratch since deleted.

## Stitching

3,034 of 10,674 core tokens (28%; SV 3,873 of 11,975, 32%). The top is 721 (SV's `jpeg_core` 1,216): seven
`m.submodules` lines, three `wiring.connect` calls (bit buffer to McuProc, McuProc to Dht, McuProc to Dqt: 15 signals
in three lines), and 51 `.eq` connections, nearly all to or from the reused components, whose interfaces are the
hosts' flat ports (and the top's own ports, which need one `.eq` each: `connect` can't join a component's own
members to a submodule's). Where SV pays for port lists twice (declaration and named connections), Amaranth pays once
for a `.eq` per signal but nothing for clocks and resets (the domain is implicit), and once per signature where both
ends are new. The new blocks' stitching (606 tokens) is their signatures and class headers, McuId's instantiation
under a `ResetInserter`, and a few lines of language-forced wiring: signature members can't be `reset_less`, so
Dht's and Dqt's registered outputs are their own `reset_less` Signals, wired to the members. Redesigning the reused
components with signatures would make most of the top's remaining connections `connect` calls, but that would change
their interfaces beyond what composition requires.

## Memories and library code

- **DQT tables**: `lib.memory.Memory(shape=8, depth=256)`, one write port and a synchronous, non-transparent read
  port enabled by an incoming coefficient: SV's `entry1 <= dqt[...]` exactly (Yosys's read register is SV's
  `entry1`).
- **Bit buffer**: eight `reset_less` byte Signals in an `Array`, written at the write pointer and read
  asynchronously at five addresses (SV's `ram[8]`, which yosys-slang keeps as a memory; here they're flops from the
  start, the same flops after synthesis).
- Reused: jpeg-idct2d's block buffers (Memories) and id FIFO (`lib.fifo.SyncFIFO`), jpeg-output's RAMs (Memories)
  and id FIFO (`SyncFIFO`), unchanged.
- **Library code marked: none**, as in the reused designs: memories and FIFOs come from Amaranth's standard library
  (SV marks its two inline FIFOs as library, 398 tokens).

## Deviations from the SV reference

The new blocks follow SV's microarchitecture register for register: Yosys (`proc; flatten; opt`) gives the same flops
for bit buffer, Dht, McuProc/McuId and Dqt as for SV's modules (widths, enables, and which are reset: 20, 1, 89 and
18 reset bits in both). Specifics:

- Image starts: McuId is reset by `ResetInserter(img_start)`, which clears exactly its state, as SV's
  `rst_i || img_start_i`. McuProc and Dqt clear explicitly what SV clears (state, coefficient index, DC predictions;
  valids gated), since a `ResetInserter` would also reset `first` and `push`, which SV resets only on `rst_i`. The bit
  buffer clears its pointers under `flush | ResetSignal()`, so that, as in SV, neither writes its RAM (`reset_less`
  writes go on during a domain reset).
- Data registers are `reset_less`, written under hold paths, as SV's.
- The zig-zag table, an `Array` of constants indexed by a signal, becomes a Yosys ROM (`proc_rom`) where SV's
  constant-array index is a `$shiftx`: no flops either way, both mapped to logic in synthesis.
- Whole design: 4,063 RTL flop bits against SV's 3,635, 856 with reset against 809. The differences are the bit
  buffer's RAM (flops, as above) and inherited from the reused designs: jpeg-idct2d's (17 more reset bits, as its
  report describes; its 1-D IDCT's result registers are flops where yosys-slang makes SV's a memory) and
  jpeg-input's (30 more reset bits: its segment length and byte index counters are reset where SV's aren't, and its
  scan-byte register drives `data_data_o` directly, so it's reset too). Left as they are: the copies change only
  what composition requires.

## Difficulties and tool problems

None blocking: the first build passed the testbench. Shift amounts can't be signed, so SV's `x >> (16 - w)` became
`(x << w)[16:32]` (and the EXTEND sign test reads the code's top bit directly). Signals created by tuple unpacking get
no name in the Verilog (`$signal`), which made the netlist harder to read (noted in the toolchain README, with the
copied-component adaptation).

## Recorded results

`bin/compare jpeg-decoder amaranth` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | amaranth | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 10,674 / 3,034 / None / 11,266 / 11,381 | 11,975 / 3,873 / 398 / 12,123 / 12,123 |
| sky130 area (µm²) / flops | 1,306,948 / 30,092 | 1,262,318 / 30,116 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 153.1715 / 23.5746 | 174.978 / 47.338 |
