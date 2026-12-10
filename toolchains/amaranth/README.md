# Amaranth

[Amaranth](https://amaranth-lang.org) (BSD-2) is a Python-embedded HDL (successor to nMigen): Python code builds
the circuit (`Module`, `m.d.comb`/`m.d.sync` domains, `lib.wiring` components and signatures, `lib.data`
layouts, `lib.stream`).

## Install

`install.sh` pip-installs `amaranth[builtin-yosys]` (~15 MB) into `tools/venv`. The `builtin-yosys` extra
provides `amaranth-yosys` (Yosys compiled to WebAssembly, run via wasmtime), which `amaranth.back.verilog` uses to
turn its RTLIL into Verilog; without it, Amaranth needs a system Yosys.

## Use

```bash
python designs/ring/amaranth/ring.py out/gen   # the design's __main__ writes gen/ring.v
```

- Gotchas:
  - A `stream.Signature(..., always_ready=True)` member can't be a top-level port: its `ready` is a constant,
    and conversion fails with "Only signals and IO ports may be added as ports, not (const 1'd1)". The outputs
    use a plain `wiring.Signature({"valid": Out(1), "data": Out(w)})`.
  - Every `sync` signal is reset by default; datapath registers need `reset_less=True` to avoid reset muxes.
    Signature members (`In`/`Out`) take no `reset_less`, so a data register driving a port is its own
    `reset_less` `Signal`, wired to the port.
  - `ResetInserter(flush)(sub)` (e.g. a buffer emptied by an image start) resets the submodule's resettable signals,
    but memory writes go on, as they do during the domain's reset: a `SyncFIFO` still writes its storage during
    either, so mask its `w_en` where a hand-written FIFO's writes would be (SV's are under `if (rst_i) ... else`).
    A register the domain's reset clears but the flush mustn't: `reset_less=True` and `with m.If(ResetSignal())`.
  - `build.sh` runs every `*.py` of the implementation, so a copied-in component (jpeg-idct2d's `jpeg_idct.py`) has
    no `__main__` (it's imported by the top's file, from the same directory).
    A drop-in design copied in as a submodule (jpeg-decoder's jpeg-input, -idct2d and -output) loses its `clk_i`/`rst_i`
    members and local domain (the parent's `sync` domain clocks it), and its uses of `rst_i` become `ResetSignal()`.
  - Signals created by tuple unpacking (`a, b = Signal(6), Signal(6)`) get no inferred name: `$signal` in the
    Verilog. Pass `name=` where the netlist will be read.
  - Writing one bit at a run-time index, `x.bit_select(i, 1).eq(b)`, gives each bit its own enable (and clock
    gate), unlike Verilog's `x[i] <= b`; `x.eq(x | (b << i))` (x cleared beforehand) keeps one word-wide enable.
  - `lib.memory.Memory` read ports with `domain="comb"` are asynchronous and have no transparency option (only
    synchronous ports take `transparent_for`), so a write-through register file needs an explicit bypass `Mux`.
  - `+`, `-` and `*` widen (no overflow), so a datapath that must wrap like Verilog's 32-bit arithmetic (jpeg-idct)
    truncates explicitly: `(a + b)[:32].as_signed()`.
  - Unsigned subtraction has a signed shape (`byte - 2` is `signed(9)`), so assigning it to a wider signal
    sign-extends (as Verilog's wrap-around would). `byte << 8` is 23 bits wide (the shift amount is a 4-bit `Const`).
  - `m.next` is only allowed inside an `m.State`: a transition common to all states (e.g. a restart) needs an enum
    state `Signal` with `m.Switch` instead of `m.FSM`.
  - yosys-slang (OSS CAD Suite 2026-11-27) asserts ("count_id(id) == 0") reading a top module with wires named
    `\$1`, `\$2`, ... (Amaranth's anonymous nets; it writes Verilog with `write_verilog -norename`): they collide
    with its own internal names. It only bites when the Amaranth module is the top (a drop-in module), so
    `build.sh` renames them `_1_`, `_2_`, ..., as `write_verilog` does without `-norename`.
- Ports: `inp__0__valid`, `inp__0__payload` (the whole `StructLayout`, first field in the LSBs), `clk`, `rst`
  (synchronous). `verilog.convert(c, name=...)` names the module; flat signature members keep their names
  (`inport_valid_i`), and undriven `Out` members are tied to their `init`. To name the clock and reset (e.g. a
  drop-in module's `clk_i`, `rst_i`), make them `In(1)` members and drive a locally defined domain:
  `m.domains.sync = ClockDomain()`, `m.d.comb += [ClockSignal().eq(self.clk_i), ResetSignal().eq(self.rst_i)]`.
  Port order isn't the signature's. Output is Yosys `write_verilog` style: correct but verbose (~270 lines here).
- ~1 s per build.
- The `@generic` variant (`designs/ring/amaranth@generic/`) takes the payload's shape as a constructor argument
  (`Ring(unsigned(16))`; any shape-castable, e.g. a `StructLayout` or `Enum`) and nests it in the packet layout,
  as `stream.Signature(shape)` does. Ports and netlist are identical to the base (only `src` attributes differ).
- Clock gating: `EnableInserter(en)(elaboratable)` makes a module's `sync` domain a clock-enable domain (register
  enables, which synthesis may turn into gates); there's no clock-gate primitive, and the guide warns against
  logic on `ClockSignal()`. The `@low-power` variant (`designs/ring/amaranth@low-power/`) wraps each stop's packet
  register in its own `Module` under `EnableInserter`: its netlist matches `systemverilog@low-power`. Make the
  enable a `Signal` (not an expression), or its logic is copied into each submodule as extra ports.
  `elaborate` may return `EnableInserter(en)(m)` with `en` computed inside `m` (riscv-change's whole-pipeline hold):
  every `sync` register gets the enable, the domain's reset still overrides it, and `Memory` write ports are gated too.

## Makerchip integration notes

- Compiling runs arbitrary user Python: sandboxing needed server-side. Footprint is small (Python plus ~15 MB).
- Could run in the browser: Amaranth is pure Python and amaranth-yosys is WebAssembly (Pyodide), which suits
  Makerchip's web IDE.
- Error tracebacks point at the Python source. Generated Verilog carries `src` attributes (file:line) unless
  stripped, usable for mapping back.
