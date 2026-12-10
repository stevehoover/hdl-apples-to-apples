<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## jpeg-input and jpeg-input-glue: amaranth, myhdl, pymtl3, rohd

All eight implementations pass the full `--no-record` flow: Sim, Gate sim and the clock-gated gate sim all PASS. They're in `designs/jpeg-input{,-glue}/<hdl>/` under /home/steve/repos/hdl-apples-to-apples. No specs, testbenches, hosts or flow files were changed. I did not touch git, so I wrote no SQUASH_MSG draft, which the user's global instructions would normally ask for.

### Results (from `result.json`)

| HDL | Shell total tokens | Module core | Module total | Adapter? | Area µm² / flops |
|---|---|---|---|---|---|
| amaranth | 388 | 1439 | 1865 | no | 5330 / 121 |
| myhdl | 464 | 1557 | 1918 | no | 5433 / 125 |
| pymtl3 | 739 (includes adapter.sv) | 1718 | 2316 | yes | 5425 / 125 |
| rohd | 783 | 1651 | 2262 | no | 5344 / 125 |

### Design, common to all four
- I restructured the 18-state FSM into 6 states (IDLE, MARKERS, LEN_HI, LEN_LO, BODY, SCAN) plus a segment-kind register (SKIP/DQT/DHT/SOF/SOS).
- The original's quirks are reproduced exactly:
  - The segment length is only the low length byte minus 2, wrapping in 16 bits.
  - The 6-bit SOF byte index wraps.
  - SOF capture is not gated by valid, and the SOF height/width high byte zeroes the low byte.
  - A SOF0 marker anywhere clears the header fields; SOS anywhere clears `img_start`.
  - In IMG_DATA, EOI moves to IDLE even when the byte isn't accepted.
  - The mode is decoded only when a SOF segment ends without `inport_last_i`.
  - Scan bytes are delayed one byte, so EOI can mark the last.
- The dead write of the high length byte and the unused precision register are dropped.

### Amaranth
- **Interface:** a `wiring.Component` with flat signature members gives the exact port names. `verilog.convert(..., name="jpeg_input")` names the module. To get `clk_i`/`rst_i`, I made them `In(1)` members and drove a locally defined domain: `m.domains.sync = ClockDomain()` and `m.d.comb += [ClockSignal().eq(self.clk_i), ResetSignal().eq(self.rst_i)]`. No adapter was needed.
- **Shell vs module glue:** undriven `Out` members are tied to their `init` automatically, so the shell has no tie code at all. The module adds only one wiring line (`img_mode_o` from an internal Mode enum register, and the two table data outputs) plus imports.
- **Build output:** `gen/jpeg_input.v`, one Verilog-2001 module in Yosys `write_verilog` style (1009 lines, src attributes, internal clk/rst wires). Port order is not the signature's.
- **Toolchain issue:**
  - The current yosys-slang (OSS CAD Suite 2026-11-27) asserts ("count_id(id) == 0") when the Amaranth module is the top, which is the case for every drop-in design. Amaranth's anonymous `\$1`, `\$2`, … nets, written with `write_verilog -norename`, collide with yosys-slang's own internal names.
  - The existing `uart.v` reproduces it when read as top; ring/uart only escaped because their adapters are the top.
  - Workaround: `toolchains/amaranth/build.sh` now renames these nets to `_N_`, as `write_verilog` does without `-norename`. I checked that uart still passes `--sim-only` and now reads as a top.
  - Side effect: Amaranth's recorded "generated chars" for ring/uart will shift slightly when they're next recorded. This is probably worth reporting upstream to yosys-slang.
- **Easy/hard:**
  - `m.next` is only allowed inside a state, so the "word with last returns to IDLE from any state" override forced an enum state plus `m.Switch` instead of `m.FSM`.
  - Unsigned subtraction is signed, so `byte - 2` wraps correctly with no extra code.
  - `Case` with string patterns (`"11010---"`, `"1110----"`) handles the RSTn/APPn marker ranges neatly.

### MyHDL
- **Interface:** the `@block def jpeg_input(clk_i, rst_i, ...)` argument names become the ports and the function name the module. Port widths come only from the signals passed at conversion: the block is width-generic, so `__main__` lists all 27 ports' widths positionally. `ResetSignal(0, active=1, isasync=False)` gives the synchronous active-high `rst_i`. No adapter was needed.
- **Shell vs module glue:**
  - Port directions are inferred from use: an undriven output converts to an `input`.
  - A block returning no generators can't name its ports at all ("Port is not used or shadowed").
  - `@always_comb` with constants only fails ("sensitivity list is empty").
  - So the shell ties all 18 outputs to an undriven `zero` signal (converted to a constant `assign`). The module replaces this with a 3-output wiring `@always_comb`.
- **Build output:** `gen/jpeg_input.v`, one flat Verilog-2001 module, 321 lines, with a `` `timescale 1ns/10ps``.
- **Gotcha:** a signal named `byte` converts verbatim and fails as an SV keyword, so it's `in_byte`.

### PyMTL3
- **Interface:** port attributes keep their names (`s.inport_data_i = InPort(32)`). But every component always has `clk` and `reset` ports, and translation has no option to rename them; its metadata only sets the module and file names.
- **Adapter:** a hand-written `adapter.sv` (counted) declares the exact `jpeg_input` interface and instantiates the generated module with `.clk(clk_i), .reset(rst_i), .*`. It is identical in the shell and the module, and is the main reason PyMTL3's glue is the largest of the four.
- **Build output:** `gen/JpegInput_noparam__pickled.v` (SystemVerilog despite the `.v`), module `JpegInput_noparam` (the default name, so no metadata lines), 274 lines. Reset is explicit in `@update_ff`, so output ports can be registers with any reset value; `if s.reset | sof0:` clears the header.
- **Shell vs module glue:** the shell ties 18 outputs with `//= 0`; the module has 2 `//=` connections.
- **Gotcha:** `@update_ff` can't assign a slice (`UpdateFFNonTopLevelSignalError`), so I used `concat`.

### ROHD
- **Interface:**
  - `super(definitionName: 'jpeg_input')` names the module.
  - `addInput`/`addOutput` keep names exactly.
  - Clock and reset are ordinary inputs given to `Sequential` and `FiniteStateMachine`.
  - No adapter was needed. Inputs come from constructor parameters, so `main` builds a dummy `Logic(width:)` per input (widths stated twice).
- **Shell vs module glue:** undriven outputs must be tied explicitly. The shell has 18 `<= Const(0, width:)` lines; the module has 3 wiring lines.
- **Build output:** `gen/jpeg_input.sv`, 405 lines, one module. `LogicEnum` emits SV `typedef enum`s (Phase, Segment, Mode) inside it, and there's a timestamp header. Only `rohd` 0.7.6 is a dependency (no rohd_hcl); I added `pubspec.lock`, generated offline.
- **Easy/hard:**
  - The `FiniteStateMachine` reset can be any signal: `rst | take & inportLast` expresses the end-of-stream restart directly.
  - `LogicEnum` (new in 0.7.x) allows `kind.eq(Segment.sos)` and enum reset values.
  - Dart collection-for builds the marker-to-segment map and the per-component `CaseItem`s.

### Observations for comparing HDLs
- **Exact names:** amaranth, myhdl and rohd produce the exact interface natively; pymtl3 can't rename clock/reset.
- **Auto-tie vs explicit tie:** only Amaranth ties undriven outputs automatically, so its shell is the smallest. MyHDL can't even express an undriven output or a constant driver idiomatically.
- **Reset and widths:** reset naming is free everywhere except pymtl3. Widths are declared in the HDL for amaranth/pymtl3/rohd, but only at the call site for myhdl.
- **Combinational path:** `inport_accept_o` depending on the downstream accepts was a non-issue in all four.

### Toolchain READMEs
Concise gotchas were added to the existing Use/Gotchas sections of `toolchains/{amaranth,myhdl,pymtl3,rohd}/README.md`.

Files are in /home/steve/repos/hdl-apples-to-apples:
- designs/jpeg-input/{amaranth/jpeg_input.py, myhdl/jpeg_input.py, pymtl3/jpeg_input.py, pymtl3/adapter.sv, rohd/jpeg_input.dart (+ pubspec.yaml, pubspec.lock, analysis_options.yaml)}
- designs/jpeg-input-glue/: the same files for each HDL
- toolchains/amaranth/build.sh
- toolchains/{amaranth,myhdl,pymtl3,rohd}/README.md
