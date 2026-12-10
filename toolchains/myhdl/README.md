# MyHDL

[MyHDL](https://www.myhdl.org) ([repo](https://github.com/myhdl/myhdl); LGPL-2.1) is a Python-embedded HDL, one of
the oldest (2003): hardware is Python generator functions (`@always_seq`, `@always_comb`, `@always`) over `Signal`s
of `bool`/`intbv`, grouped by `@block` functions. Python elaboration builds the hierarchy; a *convertible subset* of
the generator code is translated to Verilog or VHDL, and the same code runs in MyHDL's own event-driven simulator.
Maintained by a small community (0.11.x releases continue).

## Install

`install.sh` pip-installs `myhdl` (pure Python, ~1 MB, no dependencies) into `tools/venv`; seconds. The converter
writes Verilog itself: no external tools.

## Use

```bash
python designs/ring/myhdl/ring.py out/gen   # the design's __main__ calls .convert(), writing gen/ring_dut.v
```

- The top-level block's ports must be `Signal`s ("List of signals as a port is not supported"). So the ring's
  block takes per-stop interfaces (objects with signal attributes, which MyHDL calls interfaces), and a
  flat-ported `ring_dut` block builds them from shadow slices of the input vectors (`in_data(hi, lo)`, read-only)
  and `ConcatSignal`s for the outputs. The top block's name and argument names are the module's and ports' (widths
  from the signals it's converted with), so no `adapter.sv` is needed.
- Gotchas hit:
  - Slicing with a loop variable inside a generator (`in_data[w*(i+1):w*i]` in a `for` loop) converts to
    `in_data[(16*(i+1))-1:(16*i)]`, which isn't legal Verilog (Verilator and slang reject the non-constant
    part-select; MyHDL emits no `+:`). Elaboration-time structure (a block per stop, shadow slices) avoids it.
  - The convertible subset is narrow and found by trial: no tuple assignment (`a.next, b.next = x, y`: "Not
    supported: tuple assignment"), and no records (bit vectors only; interfaces only group signals).
  - `@always_seq(clk.posedge, reset=reset)` resets every signal it drives, so the valid registers and the
    reset-less packet registers are in separate generators (`@always(clk.posedge)` for the latter). Or, where
    control and data share the logic (the uart's FSMs), an `@always(clk.posedge)` generator with an explicit
    `if reset:` branch resets only the signals that branch assigns. A `ResetSignal(..., isasync=False)` makes the
    reset synchronous.
  - `convert()` writes a `tb_<name>.v` test harness too unless `testbench=False`.
  - Port directions are inferred from use: an output no generator drives converts to an `input`, and a block that
    returns no generators can't name its ports ("Port is not used or shadowed by internal signal"). So a constant
    output needs a generator, but `@always_comb` with nothing to read fails ("sensitivity list is empty"): the
    jpeg-input shell reads an undriven `Signal`, which converts to a constant `assign`. Unused inputs only warn.
  - Generators must come from `@block` functions: a plain helper returning `@always` generators fails at
    elaboration ("subblock ... should be encapsulated in a block decorator"). Make the helper a block (the riscv
    pipeline registers are a `dff` block per interface field).
  - Signal names aren't checked against (System)Verilog keywords: the uart's `bit` signal (and jpeg-input's `byte`)
    converted verbatim and failed in Verilator (as did a generator named `sequence`, an always-block label; `table`, a
    Verilog keyword, is safe only inside a sub-block, whose names get its prefix). `modbv(0, max=8)` needs `min=0`
    (else "modbv object should have full bit vector range"), and `intbv(0, max=n)` likewise (else "Signal has
    undefined bit width").
  - A conditional expression inside an operation (`(p + 255 if p < 0 else p) >> 8`) crashes conversion
    (`AttributeError: 'IfExp' object has no attribute 'signed'`); as a whole right-hand side
    (`(p + 255) >> 8 if p < 0 else p >> 8`) it converts to `?:`.
  - Arithmetic on signals is on Python ints (unbounded) in simulation, while conversion sizes it Verilog's way. A
    wrapping datapath uses `modbv(0, min=-2**31, max=2**31)` signals (wrapping on assignment; `reg signed [31:0]`),
    with a signal for any wrapped intermediate (jpeg-idct's products by 181 and output sums).
  - A signal used only inside sub-blocks is named after the sub-block's port, not its interface attribute (the
    riscv's `dec.rs1_val` becomes `register1_dff9_d`).
  - A `ConcatSignal` given another `ConcatSignal` as a part converts that part as a constant (its initial value),
    with only a "Signal is not driven" warning: pass the parts flat (`ConcatSignal(blk, *parts)`).
  - Convertible functions called from generators become Verilog functions that return by `disable`, which
    yosys-slang rejects ("unsupported language feature"); returning a signal's slice (`v[8:]`) also fails ("Return
    type mismatch") against an `intbv` return. Use a small `@block` instead (jpeg-output's `saturate`).
  - A `@block` defined inside another, closing over its signals, is a portless generate loop
    (`banks = [bank(k) for k in range(4)]`, jpeg-idct2d). Python `True`/`False` passed for a sub-block's input
    convert to `1'b1`/`1'b0`.
  - Docstrings are string literals, so the metrics count them as code (jpeg-idct2d and jpeg-output use `#`
    comments).
  - A tuple of ints (MyHDL's ROM) converts only as a whole right-hand side (`x.next = T[i]` becomes a `case`); inside
    an expression `T[i]` is emitted verbatim, undeclared. In a loop over a table, copy it into a local `intbv` first
    (`entry[:] = T[i]`: jpeg-decoder's Huffman lookup).
  - A generator's free signals must exist when it's decorated: one assigned after the generator's definition converts
    as a garbled constant (`00000000 = ...`) with no error.
  - Bit selects indexed by a loop variable (`v[k // 8] = 1`, `v[k] = n[k // 8]`) convert fine, unlike slices: the
    riscv-change's `orc.b` loops over bits. Generator variables (`n = intbv(0, min=0, max=33)`) become local `reg`s,
    so `clz`/`ctz`/`cpop` are plain `for` loops.
  - A list of signals each driven by a different sub-block, if a generator indexes it, converts to one array written
    from several `always` blocks: keep such outputs separate (or select them in the sub-blocks' own logic).
- A drop-in module (`designs/jpeg-input*/myhdl`): the top block's name and argument names are the module's and its
  ports' (or `convert(name=...)`); widths come from the signals it's converted with (the block itself is
  width-generic), so `__main__` lists every port's width, in order. `ResetSignal(0, active=1, isasync=False)` makes
  a synchronous active-high reset of any name. A block's non-signal arguments (ints, bools) are elaboration
  parameters, so converting one block twice, with different signals and parameters and `convert(name=...)`, gives
  two specialized modules (`designs/jpeg-idct/myhdl`).
- Output: one flat Verilog-2001 module (hierarchy is always flattened), with signals named by hierarchy path
  (`ring0_stop1_dn_valid`), a `` `timescale 1ns/10ps``, and docstrings copied as comments. Readable but verbose
  (~220 lines for the ring).
- Conversion errors (`ConversionError`) give the Python file and line. Simulation checks `intbv` ranges (assigning
  300 to an 8-bit signal raises), but conversion truncates/extends silently.
- ~0.15 s per build.
- Clock gating: none; enables are ordinary `if`s, and a gated clock would be hand-written logic on a `Signal`, so
  there's no `@low-power` variant.

## Makerchip integration notes

- Compiling runs arbitrary user Python: server-side compilation needs sandboxing. Footprint is tiny (Python plus
  ~1 MB, no native code), so running it in the browser under Pyodide looks feasible (untested).
- Latency is dominated by Python startup (~0.15 s); no network needed.
- Errors point at Python source lines, but generated Verilog has no source locators, and names are flattened
  hierarchy paths, so waveforms map back by name only.
- Multi-file/library: ordinary Python modules and packages. MyHDL can also emit VHDL, and co-simulate with
  Verilog simulators via VPI.
