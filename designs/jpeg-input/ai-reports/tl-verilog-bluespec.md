<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## Summary

All four builds pass Sim, Gate sim and Gate sim with tool-inserted clock gates. Each was run with `--no-record` (result.json is in `build/<design>/<hdl>/`). No spec or testbench problems found.

| | Shell total tokens (lines) | Module core tokens | Module total tokens (lines) | Module glue (total − core) | Area µm² / flops |
|---|---|---|---|---|---|
| tl-verilog | 480 (46) | 1261 | 1680 (118) | 419 | 5452.7 / 125 |
| bluespec | 643 (77) | 1219 | 1869 (178) | 650 | 5499.0 / 120 |

TL-Verilog phase 2 ran 86,708 cycles; both module testbenches report `images=5 pixels=7296 streams=69 cycles=86708`.

Files:
- `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input/tl-verilog/jpeg_input.tlv`
- `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input-glue/tl-verilog/jpeg_input.tlv`
- `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input/bluespec/JpegInput.bsv`
- `/home/steve/repos/hdl-apples-to-apples/designs/jpeg-input-glue/bluespec/JpegInput.bsv`
- `/home/steve/repos/hdl-apples-to-apples/toolchains/tl-verilog/build.sh` (generic change, explained below)
- `/home/steve/repos/hdl-apples-to-apples/toolchains/tl-verilog/README.md` and `toolchains/bluespec/README.md` (new gotchas in their "Use" sections)

Both implementations restructure the 18-state machine the same way, as a segment kind plus a length-byte counter:
- **Kind:** Idle, Active, Ecs (entropy-coded data), Skip, Dqt, Dht, Sof, Sos.
- **Counter:** `Hdr`, with 2, 1, 0 standing for LENH, LENL and body.

They also use one spec-sanctioned rewrite: marker detection is gated by `inport_valid_i`. They keep these quirks of the original:
- the segment length uses only its low byte;
- the 6-bit frame-header index wraps, and writing index 1 zeroes the height's low byte;
- at EOI with no downstream accept, the state changes but the byte isn't consumed;
- `data_last_o` comes a byte late.

## TL-Verilog

- **Status:** shell PASS/PASS; module PASS/PASS. Both passed on the first full run.
- **How the interface was produced:**
  - The `\SV` region declares `module jpeg_input` with the original's ports, Verilog-2001 style, around one `|parse @1` stage.
  - Outputs are TLV assignments (`*img_width_o = $Width;`); inputs are wired to pipesignals (`$valid = *inport_valid_i;`).
  - Combinational paths are just same-stage logic.
  - No adapter.
- **What couldn't be done natively:**
  - SandPiper's flip-flops are always clocked by `clk`, with no option to rename it, so the module declares `wire clk = clk_i;`.
  - Reset is just a signal (`$reset = *rst_i;`), so active-high synchronous reset is natural.
- **Build integration:** SandPiper emits `gen/jpeg_input.sv` (module `jpeg_input`, with `` `line `` directives back to the `.tlv`), which includes `gen/include/jpeg_input_gen.sv` (declarations and flops). There are no extra modules and no macros.
- **Shell vs module glue:**
  - Same header, ports, `clk` wire and input wiring.
  - The module has 13 output wiring lines outside the core; its other 5 outputs are driven by logic inside the core.
  - The shell has 18 tie-to-0 lines instead.
- **Toolchain issues:**
  - A pipesignal inside the index of an SV signal (`*inport_strb_i[$ByteIdx]`) isn't translated: `$ByteIdx` is emitted verbatim and fails to parse. I assigned the ports to pipesignals first.
  - SandPiper exits with status 1 when it only has warnings, and that broke the shell build: its input pipesignals are unused, so SandPiper warns, the status is 1, and `build.sh` failed. I changed `build.sh` generically to accept status ≤ 1; errors exit higher (I saw 5). Both points are in the README.
- **Easy / hard:**
  - Easy: SV ports are written as plain Verilog, and the logic ported almost one-to-one into expressions.
  - Idioms used: when-conditions (`?$shift`, `?$field`) with `--clkAlways`, and a replicated `/comp[2:0]` scope for Y/Cb/Cr.
  - Nothing was hard.

## Bluespec (BSV)

- **Status:** shell PASS/PASS; module PASS/PASS.
- **How the interface was produced (all in-language, no adapter.sv):**
  - **Module name:** the `(* synthesize *)` module is named `jpeg_input` directly.
  - **Handshake ports:** `always_enabled` on the module removes every RDY and EN port.
  - **Port names:** subinterface names act as port prefixes. A reusable `ByteOut` interface (`valid_o`, `data_o`, `last_o`, `accept(Bool i)`), instantiated as `dqt_cfg`/`dht_cfg`/`data`, gives `dqt_cfg_valid_o` … `dqt_cfg_accept_i`. `ImageOut img` gives `img_*_o`. `WordIn inport` with `(* prefix = "" *) method Action put(Bool valid_i, …)` gives `inport_valid_i`, and so on.
  - **Clock and reset ports:** `default_clock_osc = "clk_i"` and `default_reset = "rst_i"`.
  - **Inputs to logic:** method arguments reach the rules through `mkBypassWire`s. A small `byteOut(...)` function builds each stream's interface.
  - **Combinational paths:** bsc schedules `put` before the value methods and reports the input-to-output paths itself.
- **What couldn't be done natively:**
  - **Reset polarity:** it is a Verilog compile-time macro (`BSV_POSITIVE_RESET`), not a bsc option, and the host build can't be changed. The workaround is a 4-line wrapper: `mkResetInverter` on the default reset, with the logic module instantiated `reset_by` it.
  - **Consequences of the workaround:** bsc warns G0046 for each of the 21 methods ("reset information lost at the module boundary"). The module would also get the wrong polarity if the host *did* define `BSV_POSITIVE_RESET`.
  - **Handshakes:** BSV's EN/RDY handshake can't express these AXI-style ones. EN must imply RDY, but the host raises valid before accept, and the original acts on `data_accept_i` even without valid. The stream handshakes are therefore explicit Bool methods, and BSV's handshake protocol goes unused.
- **Build integration:** bsc emits `gen/jpeg_input.v` (module `jpeg_input`, using the `BSV_*` macros, which it defines itself) plus the library primitive `ResetInverter.v`. That is one extra module, copied by the existing `build.sh`, which needed no change.
- **Shell vs module glue:**
  - Identical except the interface method bodies: 0 or `False` in the shell, versus names computed in the core.
  - `import Vector::*;` is kept in the shell because the module's glue has it (only the core uses it).
  - One wiring line carries a `pack(mode)`.
- **Easy / hard:**
  - Easy: the exact port names took no adapter, only attributes, plus the `_o`/`_i` suffixes folded into method and argument names (e.g. `end_o`). A reusable stream interface, enums, and `replicateM` registers fit naturally, and the implicit reset removes all `reset ||` terms from the logic.
  - Hard: always-firing rules must have an acyclic read/write order. Byte consumption and parser state each read the other's registers, so they share one rule (`parse`); the frame header, entropy data and image start/end are separate rules.
  - The reset polarity was the only real friction.

## Observations for comparing HDLs (factual)

- **Glue cost:**
  - TL-Verilog's glue is plain SV ports plus one `clk` alias and per-port TLV wiring.
  - BSV's glue is larger: 650 vs 419 tokens in the module, 643 vs 480 in the shell. It goes to interface declarations, method definitions, bypass wires and the reset-inverter wrapper.
- **Core size:** about the same (1219 BSV vs 1261 TLV tokens).
- **Combinational input-to-output paths:** native in both. bsc documents them in the generated header.
- **Extra generated artifacts:** BSV needs a library primitive (`ResetInverter.v`); TL-Verilog needs an include file.
- **Warnings:**
  - BSV: 21 benign G0046 warnings.
  - TL-Verilog: unused-signal warnings, only in the shell.

I left everything uncommitted and didn't touch git, as asked; that includes skipping the usual draft commit message in `SQUASH_MSG`.
