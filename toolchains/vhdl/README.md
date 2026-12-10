# VHDL

VHDL (IEEE 1076; VHDL-2008 here), compiled to Verilog with [GHDL](https://github.com/ghdl/ghdl)'s synthesis
(`--synth`), from the [OSS CAD Suite](../oss-cad-suite/README.md).

## Install

`install.sh` just installs the OSS CAD Suite (which includes GHDL and the ghdl-yosys-plugin).

## Use

```bash
ghdl --synth --std=08 --out=verilog ring.vhd -e > ring.v   # -e without a unit: GHDL finds the top
```

- Output is a netlist-like Verilog (~330 lines here): synthesized operators and muxes, with some VHDL names, not
  readable RTL.
- `--synth` only accepts the synthesizable subset; VHDL testbenches need GHDL's simulator instead.
- VHDL-2008 conveniences used: `when cond else` with a `std_logic` condition (implicit `??`), `if reset then`.
- Per-element drivers from generate-loop processes (`ring_valid(i) <= ...`) are fine because the index is
  static.
- VHDL-2008 has conditional *assignments* (`v := a when c else b;`, also inside processes) but no conditional
  *expressions*: `return a when c else b` and `when` inside an aggregate are VHDL-2019, rejected with `--std=08`.
- Concatenations and bit-string literals inside a type conversion are ambiguous (`std_logic_vector(x(7 downto 0) &
  x(7 downto 0))`: "can't resolve overload for operator &", as `&` exists for every `std_ulogic` array type;
  `shift_left("0001", n)` likewise between `signed` and `unsigned`): assign to a typed variable first, or qualify
  (`unsigned'(...)`).
- An array signal written in a clocked process and read combinationally (the riscv register file) is reported as
  a RAM (`found RAM "regs"`) and emitted as a Verilog memory array, which Yosys maps to flops.
- An array of arrays written at a run-time outer index (`mem(bank)(addr) <= d`, banks of RAM) isn't inferred as
  a RAM (`memory "mem" uses different depth`) but emitted as discrete flops and muxes; declare one array signal per
  bank in a `for ... generate` instead (each "found RAM").
- A record-typed port of a sub-entity (e.g. a FIFO generic in its element `type`, holding a record) becomes
  escaped nets `\head[data]`, which crash OpenSTA's VCD reader ("Error: stoi": it parses `[data]` as a bit
  index); `build.sh` renames them `\head.data` (as PipelineC's does).
- VHDL-2008 generic types (`generic (type element_t)`) synthesize in GHDL. A pure function can't read
  signals (pass the configuration in); `for` loops need constant bounds (`for i in d'range` with `if i < n`).
- The top entity becomes a Verilog module of the same name with the same port names (lowercased: VHDL is
  case-insensitive), `std_logic_vector(n downto 0)` as `[n:0]` and generics at their defaults, so an entity named
  `ring_dut` or `jpeg_input` (drop-in) is the testbench's module, with no adapter. `build.sh` synthesizes the
  entity nothing instantiates (or each of several, below). Case-insensitivity also means a constant `SOI` and a
  signal `soi` collide (likewise an enumeration literal `CB` and a signal `cb`, or a generate label `sparse` and a
  generic `SPARSE`), and `body` is reserved (an FSM state can't be named `BODY`). VHDL-2008 lets the
  architecture read its `out` ports.
- Several tops (`designs/jpeg-idct`: two drop-in entities wrapping one generic entity): `-e` alone fails ("no top
  unit found"), and `--synth` takes one top per run, so `build.sh` finds the entities nothing instantiates (by text:
  `entity <lib>.<name>`, `component <name>`), synthesizes each in turn and keeps shared modules once. A generic
  entity's instance becomes a module named for its architecture and generic values, e.g. `idct_1d_Brtl_16_11_<hash>`
  (a boolean generic's value comes out as a hash), so specializations don't collide. Running `ghdl -a` first and
  then `--synth <top>` crashes GHDL's code generator on some designs (generic packages), so each run re-reads the
  files.
- Type conversions on an `out` port's actual must be written on the formal side (`std_logic_vector(q) => q`;
  `signed(q)` as the actual is "can't use an in conversion for an out/buffer interface"). A VHDL-2008 array of
  unconstrained `signed`, constrained at the port (`signed_array(0 to 3)(W - 1 downto 0)`), makes a generic-width
  vector port.
- `resize` of a `signed` to fewer bits keeps the sign bit (not plain truncation): to wrap a product to 32 bits as
  Verilog does, slice it (`p(31 downto 0)`).
- VHDL-2008's matching relationals (`?=`, `?/=`, `?>`, `?>=`, numeric_std's with a natural) synthesize and return
  `std_ulogic`, so they combine with `and`/`or` where a `boolean` can't, e.g. in a port map's actual
  (`in_last_i => x_valid and (x_idx ?= 63)`) or a flag (`full <= wr ?= (rd xor "1000")`).
- A one-bit write at run-time indexes (`written(blk)(idx) <= '1'`, 256 bits) becomes a per-bit decoder in the
  Verilog (about 2,900 lines of it): long generated output, though Yosys infers the same flops and enables as
  SystemVerilog's.
- `ieee.math_real` works in constants for synthesis (e.g. a FIFO's pointer width,
  `integer(ceil(log2(real(DEPTH))))`, VHDL's `$clog2`).
- Labels share the namespace too: a process labeled `lookup` collides with a state `LOOKUP`. VHDL-2008 reserves
  PSL's keywords, so `sequence` (or `property`) can't label a process.
- `--synth` with every file on one command line resolves direct entity instantiation (`entity work.x`) whatever the
  file order (packages still come first: `build.sh` passes files alphabetically).
- numeric_std's `shift_left`/`shift_right` return a descending vector whatever the argument's direction, so slice
  the result descending (`shift_left(unsigned(w), n)(39 downto 8)`).
- Functions evaluated for constants at elaboration may loop with bounds from their arguments and build arrays of
  records (jpeg-decoder's Huffman tables, from BITS/HUFFVAL). A constant array indexed at run time is reported as a
  ROM ("found ROM") and emitted as an initialized Verilog memory.
- A top whose generic differs from its default (riscv-change's `NREGS`: 32 by default, 16 delivered) needs a
  wrapper entity: `build.sh` passes no `-g`.
- VHDL-2008's matching `case?` with don't-care bit strings (`when B"0110000_00000_-----_001_-----_0010011"`, an
  instruction encoding) and numeric_std-2008's `maximum`/`minimum` on `signed`/`unsigned` synthesize.
- ~0.05 s per build.

## Makerchip integration notes

- GHDL is a native binary in the OSS CAD Suite; no code execution concerns.
- Verilator doesn't read VHDL, so the path is GHDL synthesis to Verilog (or the Yosys plugin), which loses
  structure and most names for waveform debug; a mixed-language simulator (e.g. GHDL with VHPI/cocotb, or NVC)
  would preserve them at much greater integration cost.
