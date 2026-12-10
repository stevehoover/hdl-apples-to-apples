<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All six implementations pass Sim, Gate sim and Gate sim with clock gating in `bin/compare --no-record`. No ports were flagged, and none of the three toolchains' `build.sh` needed changing.

## Results (from `build/<design>/<hdl>/result.json`)

| HDL | Shell (glue) total tokens | Module core tokens | Module total tokens | sky130 area (µm²) | Flops | Crit. path (ns) |
|---|---|---|---|---|---|---|
| systemverilog | 316 | 1354 | 1606 | 5443 | 125 | 4.95 |
| vhdl | 490 | 1726 | 2097 | 5477 | 125 | 5.28 |
| veryl | 355 | 1470 | 1763 | 5386 | 125 | 3.72 |

`Veryl.toml` is not counted, because `.toml` isn't one of the file types the metrics count. SPEC.md says design-specific build settings count toward the total, so this is a gap in the flow, which I didn't change.

## Files
- `designs/jpeg-input/systemverilog/jpeg_input.sv` and `designs/jpeg-input-glue/systemverilog/jpeg_input.sv`
- `designs/jpeg-input/vhdl/jpeg_input.vhd` and `designs/jpeg-input-glue/vhdl/jpeg_input.vhd`
- `designs/jpeg-input/veryl/{Veryl.toml,src/jpeg_input.veryl}` and `designs/jpeg-input-glue/veryl/{Veryl.toml,src/jpeg_input.veryl}`
- README gotchas added to the "Use" sections of `toolchains/{systemverilog,vhdl,veryl}/README.md`.

## Design (the same in all three)
I split the original's 18-state machine into a 6-state phase (Idle, Active, LenHi, LenLo, Payload, Scan) and a separate segment-kind register. The segment-kind register, the length and field counters, and `data_data` have no reset; none of these is observable before it is written. The precision register is unobservable, so I dropped it.

These original quirks are kept because the host can observe them:
- **Segment length:** only the length's low byte is used (`len = lo - 2`, 16 bits).
- **Field index:** the 6-bit SOF field index wraps at 64, so fields are captured again.
- **SOF capture:** it isn't gated by valid (the current byte reads as 0 when the input isn't valid).
- **SOF0 clear:** an `FF C0` anywhere clears the header fields.
- **EOI in Scan:** EOI leaves the Scan state without being accepted.
- **Data out:** the output byte is registered one byte behind the input.
- **Image mode:** it is only set when the SOF segment ends without `last`.

## How the exact interface was produced
None of the three needed an adapter or wrapper.
- **SystemVerilog:** native ANSI ports with `output logic`; registered outputs are driven straight from `always_ff`. Nothing in the language gets in the way.
- **VHDL:** the entity's ports, with `std_logic_vector(n downto 0)` for buses. GHDL `--synth` emits `module jpeg_input` with identical, lowercased port names and `[n:0]` widths. The existing `build.sh` takes the top entity from the first `.vhd` file's name, which works here. VHDL-2008 lets the architecture read its own `out` ports.
- **Veryl:**
  - `omit_project_prefix = true` in `Veryl.toml` removes the default `<project>_` prefix, giving `module jpeg_input`.
  - The ports are typed `clock`/`reset` but named `clk_i` and `rst_i`; `reset_type = "sync_high"` and `clock_type = "posedge"` set the polarity.
  - Ports come out as `input var logic [N-1:0]`, which the Verilog-2001 host instantiates unchanged.
- **Combinational accept path:** `inport_accept_o` depends on the downstream accepts in the same cycle. All three express this directly (`assign`, a concurrent assignment, `assign`/`let`).

## What the toolchains emit for the host
- **SystemVerilog:** the source, copied as is.
- **VHDL:** one netlist-like `jpeg_input.v` (1,127 lines, mostly unreadable `nNNN` nets, `(* src=... *)` attributes with absolute paths) and no extra modules.
- **Veryl:** one readable `jpeg_input.sv` (279 lines) and a `.sv.map` source map. Enums become `typedef enum`s inside the module (`State_Idle`, ...), with no package and no std-library modules.

## Shell vs module glue
The shell is the module's header and ports unchanged, with the core replaced by ties: one concatenated `assign {...} = '0`/`0` in SystemVerilog and Veryl, and 18 separate assignments in VHDL. The one difference: the module drives four outputs outside the core, because by the METRICS rule pure wiring isn't core (`dqt/dht_cfg_data_o = cur`, `dqt/dht_cfg_last_o = seg_last`), whereas the shell ties all 18 outputs, these four included.

## Easy and hard
- **SystemVerilog:** easy. `case inside` with ranges handles the marker classes, and `[i*8 +: 8]` selects the byte.
- **VHDL:**
  - VHDL is case-insensitive, so a constant `SOI` collided with a signal `soi`.
  - `body` is a reserved word, so `BODY` couldn't be a state name (I used `PAYLOAD` in all three).
  - Converting between boolean and `std_logic` takes a `when ... else` on each output.
  - On the plus side, `case to_integer(code)` with ranges and alternatives reads well, and an aggregate compare (`factors = (x"22", x"11", x"11")`) is neat.
- **Veryl:**
  - `if_reset` can't be combined with another condition, so the header's clear (on reset and on an SOF0 marker) is written twice.
  - Case arms accept ranges (`8'hd0..=8'hd7`); `x[i step 8]` and assignable concatenations worked first time.
  - `veryl check` gave no warnings. Registers without a reset live in a separate `always_ff` without `if_reset`, which avoids the `missing_reset_statement` warning.
  - `veryl fmt` joins the shell's multi-line concatenation into one ~280-character line, so I kept the shell's manual line wrapping. The module is as `veryl fmt` formats it.

## Toolchain issues
None blocking. The VHDL build takes about 0.05 s, Veryl about 0.25 s, and SystemVerilog is a copy.

## Observations for comparing HDLs
- **Glue size:** SystemVerilog 316 tokens, Veryl 355, VHDL 490. VHDL's extra cost is the library/use clauses, the entity/architecture split, and one tie line per output.
- **Core size:** VHDL's core is about 27% larger than SystemVerilog's (boolean/`std_logic` conversions, `end if`/`end case`, type conversions on the outputs). Veryl's is about 9% larger, mostly from the duplicated reset clear and the formatter's layout.
- **Hardware:** the three are within about 2% in area and identical in flops (125), as expected for the same structure.
- **Name control:** all three produce the drop-in name and ports natively. Veryl needs one project setting for the name; VHDL depends on GHDL keeping names, which it does, lowercased.

I didn't touch git (no commit, and no draft commit message in `SQUASH_MSG`), as instructed. The repo also has no commits yet.
