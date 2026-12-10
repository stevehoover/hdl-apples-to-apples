<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, 2026-11-28, verbatim. Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

MyHDL and PyMTL3 both work: `bin/compare ring <hdl> --no-record` gives Sim=PASS for each. Neither needed an @generic variant, because each base ring already counts as generic over its payload. Nothing is committed and no shared files were edited.

## MyHDL 0.11.52
- **Metrics:** `myhdl: Core lines=24, Core tokens=247, Total lines=58, Total tokens=812, Total chars=2073, Build (s)=0.22, Sim=PASS, Generated lines=173, sky130 cells=167, sky130 area (µm²)=2434.8352, Flops=76, iCE40 LUTs=88, Crit. path (ns)=1.47, Power (mW)=0.4901`. A later run showed 0.46 s, so build times are noisy on the shared machine.
- **Install:** pure Python (about 1 MB, no dependencies) into the shared `tools/venv`, taking about 1 s.
- **Design:** one `stop` block per stop, with interfaces (objects whose attributes are signals) for each stop's ports. The ring copies each signal type from its inputs (`Signal(p.payload.val)`), which is why the base qualifies as generic. A flat-ported `ring_dut` block wraps it, so there is no `adapter.sv`.
- **Gotchas:**
  - The top-level ports must be plain signals; it fails with "List of signals as a port is not supported".
  - Slicing with a loop variable inside a generator turns into `in_data[(16*(i+1))-1:(16*i)]`. That is not legal Verilog, and Verilator and slang both reject it. A block per stop with fixed slices avoids it.
  - Tuple assignment isn't supported in convertible code, and there are no record types (payloads are plain bit vectors).
  - `@always_seq(reset=...)` resets every signal it drives, so the registers that skip reset need a separate `@always(clk.posedge)`.
  - `convert()` also writes a testbench file unless `testbench=False`.
  - Conversion silently truncates widths, though MyHDL's own simulator raises on overflow.
  - The output is one flattened module of about 220 lines.

## PyMTL3 3.1.17
- **Metrics:** `pymtl3: Core lines=25, Core tokens=338, Total lines=44, Total tokens=556, Total chars=1394, Build (s)=0.33, Sim=PASS, Generated lines=50, sky130 cells=167, sky130 area (µm²)=2434.8352, Flops=76, iCE40 LUTs=88, Crit. path (ns)=1.47, Power (mW)=0.4883`. A later run showed 1.07 s, again noise.
- **Install:** into the shared venv, about 21 MB including its dependencies, which PyMTL3 leaves unpinned (pytest, hypothesis, cffi, greenlet, py). It took about 8 s, works on Python 3.12, and doesn't conflict with Amaranth.
- **Design:** `Ring(PayloadType, n)` uses the standard library's valid/ready input interfaces, a packet struct built with `mk_bitstruct`, and `@update`/`@update_ff` loops. It has an `adapter.sv`, because lists of ports come out as unpacked-array ports and packet structs as packed structs.
- **Gotchas:**
  - Width checking is strict, even for indices. `s.ring_val[(i+n-1)%n]` fails with "expects a 2-bit index but the given index has more (3) bits!", so the upstream links are wired at elaboration time (`s.up_val[i] //= s.ring_val[i-1]`).
  - The translator writes into the current directory and always uses a `.v` extension, even though the contents are SystemVerilog.
  - `s.reset` exists on every component but does nothing unless the code tests it.
  - There is no `pymtl3.__version__`; the version is in `pymtl3.version`.
  - On the plus side, error messages give file, line, column and a caret, and the generated SV includes each update block's Python source with file:line.

## Feature levels
| Feature | MyHDL | PyMTL3 |
|---|---|---|
| payload-generic | 2 (inferred from the connected signal's type; payloads must be bit vectors) | 1 (explicit `PayloadType` parameter; a struct payload also translates) |
| timing-abstraction | 0 | 0 |
| flow-control | 0 | 1 (standard-library valid/ready interfaces) |
| declarations | 0 | 0 |
| metaprogramming | 2 | 2 |
| type-safety | 1 (simulation checks ranges; conversion truncates) | 2 |
| implicit-clock | 0 | 1 (implicit clk/reset; reset logic is written explicitly) |
| native-sim | 2 | 2 |

Both are rated as embedded in Python, with paradigms `rtl` and `generator` and replication `host-loop`.

## Requested shared changes
- Add MyHDL and PyMTL3 rows to the HDL table in `README.md` (ring sources `designs/ring/myhdl/ring.py` and `designs/ring/pymtl3/ring.py`), and remove both from the "More HDLs" next step.
- `flow/metrics.py` needs nothing, since `.py` is already listed.
- I didn't write a draft commit message in `SQUASH_MSG`, because several agents share this repo and one draft would overwrite the others. That's left to you.

Files are in /home/steve/repos/hdl-apples-to-apples:
- toolchains/myhdl/{install.sh, build.sh, README.md, features.toml}
- toolchains/pymtl3/{install.sh, build.sh, README.md, features.toml}
- designs/ring/myhdl/ring.py
- designs/ring/pymtl3/{ring.py, adapter.sv}
