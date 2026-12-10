# PyMTL3

[PyMTL3](https://github.com/pymtl/pymtl3) (Cornell's Batten group; BSD-3) is a Python-embedded framework for
multi-level hardware modeling (function, cycle and register-transfer level) and testing. RTL components subclass
`Component` and, in `construct()`, declare ports/wires and *update blocks*: `@update` (combinational, `@=`) and
`@update_ff` (clocked, `<<=`), in a restricted Python subset that the Verilog translation pass converts to
SystemVerilog. Python elaboration composes components (`//=` connects); the same model runs in PyMTL3's Python
simulator, or as imported Verilog via Verilator. Research-grade but actively released (3.1.x).

## Install

`install.sh` pip-installs `pymtl3` into `tools/venv`: ~7 MB itself plus its dependencies (unpinned by PyMTL3:
pytest, hypothesis, cffi, greenlet, py; ~21 MB total); ~10 s. Translation needs no external tools (only the
Verilog import pass, not used here, needs Verilator and a C++ compiler). It works on Python 3.12.

## Use

```bash
python designs/ring/pymtl3/ring.py out/gen   # the design's __main__ runs VerilogTranslationPass into gen/
```

- Translation writes to the current directory (the design's `__main__` `chdir`s to the output directory), as
  `<Component>__<params>__pickled.v` unless `explicit_file_name`/`explicit_module_name` metadata are set. The
  extension is always `.v`, though the contents are SystemVerilog (packed struct typedefs, `always_comb`,
  `logic`).
- Gotchas hit:
  - Widths are checked strictly, including indices: `s.ring_val[(i + n - 1) % n]` in a `for` loop fails
    translation with "expects a 2-bit index but the given index has more (3) bits!". The upstream wiring is done
    structurally at elaboration instead (`s.up_val[i] //= s.ring_val[i - 1]`). Integer literals compared with
    `Bits` are sized automatically (`s.pkt[i].dest == i` is fine).
  - `mk_bitstruct` needs a name; the translated typedef is named after it and its fields
    (`RingPacket__dest_2__payload_16`).
  - `s.reset` (synchronous, active high) is implicit but has no implicit effect: update blocks test it.
  - `pymtl3` has no `__version__`; it's in `pymtl3.version`.
  - The translatable subset has no signed operations (no `.int()`, no arithmetic shift) and no `and`/`or`/`not`
    (use `&`, `|`, `~`, and parenthesize comparisons: `&` binds tighter than `==`). The riscv compares signed
    values by flipping their sign bits, and shifts right arithmetically with
    `trunc(sext(a, 64) >> zext(n, 64), 32)`, or by a constant `n` with `sext(a[n:32], 32)` (jpeg-idct). `Bits`
    arithmetic keeps the operands' width (wrapping), and `sext(x, n)` of an `n`-bit `x` is a plain copy, so a
    width parameter needs no special case.
  - Update blocks can't slice an expression (`(p + 255 if p[31] else p)[8:32]` fails with a bare `AssertionError`
    in `AstHelper`) or alias a list of signals (`m = s.mul`: "rhs of assignment should be signal/const"): assign
    a temporary (translated to a `__tmpvar__` signal) and slice that.
  - Update block names that are SystemVerilog keywords (`def sequence()`) are rejected at translation.
  - An update block's name becomes its `always_comb begin : <name>` label, so a block named like a wire it drives
    (`def alu()` writing `s.alu`) fails in Verilator ("Block has the same name as variable").
  - In `@update_ff`, only whole signals can be assigned (`s.x[0:8] <<= ...` raises
    `UpdateFFNonTopLevelSignalError`): assign `concat(s.x[8:16], ...)`.
  - The stdlib `RegisterFile` reads combinationally without write-through, and `const_zero=True` only suppresses
    writes to entry 0 (still an uninitialized register): reads of `x0` need masking.
- Ports: lists of ports become unpacked-array ports (`input logic [0:0] recv__val [0:3]`, interface members joined
  with `__`), and bitstructs become packed-struct types, so a wrapper component with flat ports (`RingDut`) connects
  them structurally: `//=` takes bitstruct fields and port slices (`s.ring.recv[i].msg.dest //= s.in_dest[2*i:2*i+2]`).
  `clk`/`reset` are added to every component, with no option to rename them (translation metadata only
  names the module and file), so a drop-in module with other names (`designs/jpeg-input*/pymtl3`: `clk_i`, `rst_i`)
  needs an SV wrapper, `adapter.sv`, around the translated module (by default `<Class>_noparam` for a component
  without parameters, in `<Class>_noparam__pickled.v`): one per module, where a parameterized component is
  translated once per parameterization (jpeg-idct, naming each with `explicit_module_name`). Other ports keep their attribute names (`s.x = InPort(32)`
  is `input logic [31:0] x`), and `s.out //= 0` ties an output to a constant.
- Output is compact, readable SV (~90 lines for the ring) that keeps the `for` loops and embeds each update block's
  Python source (with file:line) as comments.
- Errors (`PyMTLTypeError`) quote the Python file, line and column with a caret, and the cause.
- ~0.2 s per build, mostly Python import.
- Clock gating: none; enables are ordinary logic (stdlib `RegEn`) and `update_ff` always uses the implicit `clk`, so
  there's no `@low-power` variant.
- **Synthesis of loop-written arrays can stall** (jpeg-idct): its translation of `for k in range(5): s.prod[k] <<=
  s.a[k] * s.b[k]` (an `always_ff` loop over unpacked arrays) makes the flow's Yosys run (yosys-slang with
  `--no-implicit-memories`, as for every design) spend over 30 minutes in ABC, so its synthesis times out; the same
  module synthesizes in seconds without that flag. RTL simulation is unaffected.
- **Lists of signals are unpacked arrays**, so with `memories = true` (jpeg-idct2d, jpeg-output) yosys-slang infers
  every list written in `@update_ff` as a memory, including flag registers with a reset loop (written through extra
  write ports, then mapped back to flops; the flow's RTL flop counts, taken before memory mapping, miss them). It
  synthesizes quickly, but jpeg-idct2d's per-block flags (`complete`, the written-coefficient bits) are bit vectors
  updated through one-hot masks instead (`s.x <<= s.x & ~clear | set`): 0.6% less area, and SystemVerilog's
  flops. The stdlib `RegisterFile` (combinational read, one array per instance) is a clean memory; a register after
  it makes the read synchronous.
- A child's `clk` and `reset` are always the parent's (`Component._construct` connects them; `s.child.reset //= ...` is
  a `MultiWriterError`), so a synchronous clear such as an image start needs its own port; the stdlib queues have none
  (jpeg-idct2d and jpeg-output write their own FIFOs).
- A bitstruct port (`InPort(BlockId)`) translates to a packed-struct port, which `adapter.sv`'s `.*` connects to a
  plain vector port. Parent update blocks can drive child input ports (`s.y.push_i @= ...`). `getattr(c, name) //= x`
  is a Python syntax error: use `connect(getattr(c, name), x)`. `output` is also a rejected update-block name.
- More from jpeg-decoder:
  - SystemVerilog keywords are rejected as any name, not just update blocks': signals (`table`) and sub-component
    instances (`s.input`, `s.output`).
  - Update blocks take Python constants (ints, `Bits`) but not lists of them (translation crashes: `'Array' object has
    no attribute 'get_dtype'`), nor `range(len(...))` (assign `n = len(...)` outside the block). A constant table is
    a list of wires tied to constants (`w //= Code(...)`, a bitstruct each), which an update block loops over.
  - `//=` between a bitstruct and a `Bits` of the same width is a "Bitwidth mismatch"; a lambda connection
    (`x //= lambda: s.c.y`) converts. Lambdas must name signals through `s.`, not local aliases ("is not a
    sub-component of s").
  - A list written in `@update_ff` is inferred as a memory (below) even with constant indexes (a per-entry `for`
    loop), so jpeg-decoder's three DC predictors are three wires.
  - An `Interface` subclass can take its direction as a `construct()` parameter (`OutPort, InPort` swapped), so one
    class serves both ends of a link, connected with one `//=`.
- More from riscv-change:
  - `sext`/`zext` of an expression (`sext(reduce_or(s.a[0:8]), 8)`) translates to invalid SV (`( | a[7:0] )[0]`),
    which Verilator rejects: apply them to signals, or use a conditional (`Bits8(0xff) if reduce_or(...) else
    Bits8(0)`).
  - An integer expression of a loop variable is sized to its value (`s.n @= 31 - i` into a `Bits6` is a 5-bit
    mismatch): size it (`Bits6(31 - i)`).
  - A record whose field widths depend on a parameter is a `@bitstruct` class defined in a function taking the field
    type (`def records(Reg): ...`, called in `construct()` with `mk_bits(clog2(n))`); its typedef's name includes the
    field widths. Several update blocks may write different fields of one bitstruct wire.

## Makerchip integration notes

- Compiling runs arbitrary user Python: server-side compilation needs sandboxing. Footprint is small (Python plus
  ~21 MB); greenlet and cffi are native extensions, but Pyodide ships both, so a browser build may be possible
  (untested).
- Latency ~0.2 s, no network.
- Error messages are good and point at the Python source. Generated SV keeps the source's names (`ring_val`,
  `pkt`) and quotes each update block's source with its file:line, which helps map waveforms and errors back.
- Multi-file/library: ordinary Python packages; PyMTL3's stdlib (stream val/rdy interfaces, queues, arbiters) and
  pymtl3-net are reusable components. Testing is pytest-based (its simulator and test harnesses are part of the
  framework), which a Makerchip integration could also expose.
