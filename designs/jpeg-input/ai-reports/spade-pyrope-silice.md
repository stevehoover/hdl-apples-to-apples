<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

All six implementations pass both RTL Sim and Gate sim in `--no-record` runs (results in `build/<design>/<hdl>/result.json`). Spade and Pyrope produce the exact `jpeg_input` interface natively with no adapter. Silice needs a hand-written host framework file, which is Silice's own board mechanism and is counted in the size. Nothing was committed and no specs or testbenches were changed; I found nothing wrong with them.

## Results

| HDL | Shell total tokens | Module core tokens | Module total tokens | sky130 area (µm²) | Flops |
|---|---|---|---|---|---|
| Spade | 407 | 1,671 | 2,028 | 5,500 | 121 |
| Pyrope | 388 | 1,365 | 1,699 | 5,431 | 125 |
| Silice | 609 | 1,378 | 1,918 | 5,395 | 125 |

## Spade
- **Interface:** `#[no_mangle(all)] entity jpeg_input(clk_i: clock, rst_i: bool, ..., x_o: inv uint<8>)`, with outputs driven by `set`. This gives exact names, widths and directions. (Spade rejects `no_mangle(all)` on an entity with a return value, so outputs have to be `inv` ports.)
- **Clock and reset:** `reg(clk_i) r reset(rst_i: v)` gives a synchronous active-high reset on `posedge clk_i`. `inport_data_i: [uint<8>; 4]` stays a flat `[31:0]` with byte 0 in the low bits.
- **What the host gets:** one `spade.sv` containing module `jpeg_input`, plus helper functions as escaped modules (`\jpeg_input::segment` and similar), stdlib operator modules (`\core::ops::impl#77::wrapping_add[...]`) and the `COCOTB_CODE` macro. It needs `swim.toml`; build.sh was unchanged.
- **Logic:** the parser state is an enum whose body variant carries the bytes left and the byte index; the scan byte is held in an `Option<uint<8>>`.
- **Glue difference:** none. The module's interface is the shell's; it only replaces the zero `set`s with logic and wiring.
- **Easy/hard:** it built and passed on the second compile. The only snags were that a `decl`ared name must be defined with `let`/`reg` (not `set`), and `x + 1` widens, so you write `+.`.
- **Toolchain:** swim's per-build setup takes about 1.5 s; the compiler itself is fast.

## Pyrope (LiveHD)
- **Interface:** `pub mod jpeg_input(clk_i:Clock, rst_i:Reset, ...) -> (inport_accept_o:Bool@[0], ...)` in `jpeg_input.prp`. Clock and reset are recognised by type, so they keep the Verilog names instead of the default `clock`/`reset`, and the reset is synchronous active-high. `[4]U8` and `[4]Bool` ports come out flat.
- **What the host gets:** a single `module jpeg_input`, ports in declared order, no extra modules (helper functions are inlined). It also emits `assert ... $error("array index out of range")` blocks in `always_comb` for `inport_data_i[lane]`, even though the index type covers the array. build.sh was unchanged; it already uses the file name as the top.
- **Logic:** one-hot enums for state and segment, with the frame header as one tuple register.
- **Glue difference:** none in the interface; the module also uses `rst_i` in its logic (see the reset workaround below).
- **Toolchain issues:**
  - A tuple register's reset value has to be a literal. A `comptime const` or a comptime function result is rejected as "not a compile-time constant", so I used `reg header:Header = nil` plus `if rst_i or <SOF0 marker> { header = cleared }`.
  - Passing a tuple-typed value to a `comb` input fails with "unknown argument `h`", so I passed the fields.
  - `Unsigned(t.mode)` on an enum field fails; `t.mode#[..]` works.
  - Enum entries that differ from variables only by case (`Body`/`body`) produce warnings.
- **Easy/hard:** the interface was the easiest of the three; the snags above were all in the logic.

## Silice
- **Interface:** plain `--export` can't do it, because it always produces `M_<unit>` with `in_`/`out_` port prefixes plus `in_run`/`out_done`/`out_clock`. The design is therefore a `main` unit plus `jpeg_input.framework.v`, a Silice host framework (the same mechanism Silice uses for boards):
  - `$$pin.<name> = <width>` lines declare the 25 pins, repeating names and widths from `main`'s port list.
  - `module %TOP_NAME% (%TOP_SIGNATURE% input clk_i, input rst_i); %WIRE_DECL% M_main main(.clock(clk_i), .reset(rst_i), %MAIN_GLUE% .in_run(1'b1), ...);`
  - Ports come out in alphabetical order, with directions taken from `main`. Reset is synchronous active-high.
- **What couldn't be done natively:** the clock and reset names must be written literally in the framework (`$x$` splices aren't expanded there), and the pin widths are declared twice.
- **What the host gets:** module `jpeg_input` plus `M_main`, so two Silice drop-ins in one host would clash on `M_main`.
- **build.sh change (generic):** if `<top>.framework.v` exists in the implementation directory, build.sh compiles unit `main` into it with `--top <top>` instead of using the bare framework. Existing designs take the old path unchanged (uart still passes `--sim-only`).
- **Logic:** one always block. Registers that feed outputs directly are registered `output`s with reset initialisers; combinational outputs are `output!`. State names are Lua constants (`$$Idle, ... = 0, ...`). With sequential semantics, every flag has to be computed from current values before any update.
- **Glue difference:** the framework is identical. The port lists differ only in initialisers: `img_mode_o = 3` vs `0`, and `data_data_o = uninitialized` vs `0`.
- **Easy/hard:** `pad` is a keyword. A pin missing from the framework is silently left out of the module (only the CL0006 warning says so).

## Observations for comparing HDLs
- **Native exact interface:** Spade and Pyrope produce the drop-in from a single source file. Silice needs about 13 extra lines of Verilog/Lua framework, which is why its shell is 609 tokens against roughly 400.
- **Combinational accept path:** expressing it was trivial in all three (`set` in Spade, `@[0]` in Pyrope, `output!` in Silice).
- **Generated size:** Spade emits by far the most generated code (1,588 lines including stdlib modules, vs 705 for Pyrope and 419 for Silice).
- **Hardware:** all three end up close in sky130 area (5,395–5,500 µm²), all at logic depth 9.

## Files
- `designs/jpeg-input-glue/spade/` and `designs/jpeg-input/spade/` (`swim.toml`, `src/main.spade`)
- `designs/jpeg-input-glue/pyrope/jpeg_input.prp`, `designs/jpeg-input/pyrope/jpeg_input.prp`
- `designs/jpeg-input-glue/silice/` and `designs/jpeg-input/silice/` (`jpeg_input.si`, `jpeg_input.framework.v`)
- `toolchains/silice/build.sh` (framework support)
- Short gotcha notes added to the existing sections of `toolchains/spade/README.md`, `toolchains/pyrope/README.md` and `toolchains/silice/README.md`

All paths are under `/home/steve/repos/hdl-apples-to-apples/`.
