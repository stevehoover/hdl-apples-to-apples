<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## Summary

All four implementations pass both RTL sim and gate sim in the `--no-record` flow. This includes the tool-gated gate sim (`gate_sim_cg`). Each was run on its own, one `bin/compare` at a time. Nothing is committed.

| | Shell (glue) total tokens | Module core tokens | Module total tokens | Sim / Gate sim |
|---|---|---|---|---|
| PipelineC | 493 | 1,540 | 1,983 | PASS / PASS (both) |
| Filament | 865 (209 of it the adapter) | 3,622 | 4,430 (209 of it the adapter) | PASS / PASS (both) |

Other module results:
- **PipelineC:** 121 flops, 550 sky130 cells, 5,354 µm², 4.77 ns, 0.58 mW. Build takes 16 s.
- **Filament:** 126 flops, 638 cells, 5,436 µm², 4.44 ns, 0.59 mW. Build takes 1.2 s.

I found no problems with the specs or testbenches.

## Files
- `designs/jpeg-input/pipelinec/jpeg_input.c` and `pipelinec.args`
- `designs/jpeg-input-glue/pipelinec/jpeg_input.c` and `pipelinec.args`
- `designs/jpeg-input/filament/jpeg_input.fil` and `adapter.sv`
- `designs/jpeg-input-glue/filament/jpeg_input.fil` and `adapter.sv`
- `toolchains/pipelinec/build.sh` and `README.md`
- `toolchains/filament/build.sh` (header comment only) and `README.md`

## PipelineC

**How the exact interface was produced:** entirely with the language's own features, no adapter.
- **Ports:** each port is a global wire declared with `DECL_INPUT` or `DECL_OUTPUT`, using the exact name and a `uintN_t` of the right width.
- **Clock:** `DECL_INPUT(uint1_t, clk_i)` plus `CLK_MHZ(clk_i, 100.0)`, matching `MAIN_MHZ(jpeg_input, 100.0)`. PipelineC documents this as the way to override its default clock name, `clk_100p0` (in the pico-ice example).
- **Logic:** a `MAIN` function with no arguments and a `void` return adds no ports. Its body runs once per cycle: `static` locals are registers, and inputs reach outputs combinationally, so `inport_accept_o` depends on the downstream accepts in the same cycle.
- **Reset:** the C front end has no reset concept, so `rst_i` is ordinary logic (`if (rst_i) {...}`).
- **Module name:** the top entity is named by the compiler flag `--top jpeg_input`.

**Build integration (generic `build.sh` extension):**
- `build.sh` now reads optional extra pipelinec arguments from `<impl>/pipelinec.args`.
- It hands the `--top` value to GHDL's elaborate step (`-e`) and writes `gen/<top>.v`. The default is still `top`; ring still passes `--sim-only`.
- PipelineC's own pico-ice Makefile passes `--top` the same way.
- `pipelinec.args` is a build setting of about 5 tokens. The metrics don't count it, because its extension isn't a known language (the same is true of `Veryl.toml` and similar files).

**What the toolchain emits:** one Verilog file holding `module jpeg_input` plus 47 helper modules. These are `jpeg_input_0clk_<hash>_Barch` and operator modules with generic names such as `bin_op_minus_int9_t_int9_t_0clk_<hash>_Barch`.
- Two PipelineC modules in one Verilog build could clash on those operator names. The `--module_prefix` option exists to avoid this.
- The output is 6.7k lines of Verilog.

**Shell vs. module glue:** they are identical except for what the logic attaches to.
- Every output is set to `= 0` in the shell, because PipelineC requires each `DECL_OUTPUT` to be written ("Looks like variable x is never written?").
- The shell keeps the `arrays.h` include so that it matches the module.

**How the logic is written:**
- The state is a phase enum (idle, active, length high, length low, body, scan) plus a segment-kind enum, instead of the original's 18 states.
- The frame header is a struct holding factor and table arrays, filled by an unrolled loop.
- It does not capture the length's high byte, which the original also ignores in the end.

**What was easy or hard, and gotchas:**
- Getting the interface right was easy, and sim passed on the first run.
- **Gotcha:** with C's sequential semantics, outputs of registers have to be assigned before the body updates those registers. This splits the core region around the wiring.
- An output global can be read back within the same function.
- Enum constants need prefixes, because VHDL is case-insensitive and `BODY` is a reserved word in VHDL.

**Observations for comparing HDLs:**
- The language produces the interface with zero glue beyond port declarations.
- The cost is that the ports are module-level globals rather than function parameters.

## Filament

**How the exact interface was produced:** with the language's own features where it can, plus an adapter for the clock and reset.
- `#[toplevel] comp JpegInput` keeps its name (`module JpegInput`) and keeps its ports' names and widths exactly. Every port is `['G, 'G+1]` and the invocation recurs every cycle.
- **What it can't do:** the compiler adds ports named `clk` and `reset` to every non-extern component, and those names are fixed (`INTERFACE_PORTS` in `crates/filament/src/ir_passes/lower/utils.rs`). It has no option or attribute to rename them.
- So `adapter.sv` is a counted 18-line wrapper, `module jpeg_input`, that restates all 27 ports and instantiates `JpegInput filament (.clk(clk_i), .reset(rst_i), .*)`.
- **Reset:** the primitives' own synchronous active-high `reset` is used (wired to `rst_i`). `ContPrev[W, 1]` resets to 0, and no register can reset to 1, so eof is held as its complement (`opened`) and so is the mode (`mode_n`, which reads as 3 after reset).
- **Warning:** `#[toplevel]` on a component with plain (non-interface) ports prints "Cannot wrap it in `main`". It is harmless.

**What the toolchain emits:** one `.sv` file containing `JpegInput`, 50 monomorphized `compN` modules and every primitive in the library (`Add`, `Mux`, `Register`, ...).
- All of these are global names, so two Filament designs in one build would clash, as would a host module named like a primitive.
- The output is 4.7k lines.
- No `build.sh` change was needed; I only updated its header comment to mention `#[toplevel]`.

**Shell vs. module glue:** they are the same (signature, output connections, the identical adapter). The only addition in the shell is four `Const` tie-off instances.

**How the logic is written:** as a netlist of primitives, every operator an instance.
- I wrote helpers `Is`, `Within`, `Reg` (a register with enable) and `Field` (a frame header field).
- The phase is encoded so that every forward transition is phase+1.
- The segment's marker byte is stored as state.
- Bundles and loops cover the dimensions and the per-component fields.

**What was easy or hard:**
- It compiled and passed on the first try.
- It costs about 2.4x PipelineC's core tokens, because every operator is a line.
- The marker set (nine compares and an OR tree) is especially long.
- Only decimal literals are allowed (0xFF has to be written 255).
- The timeline types check widths only, as in the repo's other Filament designs.

**Observations for comparing HDLs:**
- Filament's glue is the largest of the two, mostly from the adapter needed for the fixed `clk`/`reset` names.
- PipelineC's glue is mostly the port declarations, and its generated Verilog is much larger (operator modules).

## Notes
- I added a concise "Drop-in modules" bullet to the "Use" section of each toolchain README.
- I did not record results with plain `bin/compare`.
