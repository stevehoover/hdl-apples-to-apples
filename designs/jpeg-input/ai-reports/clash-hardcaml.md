<!-- The final report of the AI agent (Claude Opus 5.5) that did this work, for jpeg-input and jpeg-input-glue, 2026-12-01, verbatim. Token counts in it predate the flow counting build settings files (designs/jpeg-input/SPEC.md "Measures"). Primary data for ANALYSIS.md "Working with an AI"; see METRICS.md. -->

## jpeg-input / jpeg-input-glue: Clash and Hardcaml

All four implementations pass every check: Sim, Gate sim and tool-gated gate sim (`gate_sim_cg`), from `--no-record` runs. None needs an `adapter.sv`, and neither toolchain's `build.sh` needed changing. I didn't record results or touch git.

### Clash
- **Files:** `designs/jpeg-input-glue/clash/JpegInput.hs` and `designs/jpeg-input/clash/JpegInput.hs`.
- **Status:** the shell passes Sim and Gate sim (0 flops). The module passes Sim and Gate sim, and passed the testbench on its first build.
- **Tokens:**
  - Shell: 443 total (35 lines).
  - Module: 1365 core (124 lines), 1798 total (158 lines).
  - Module synthesis: 589 sky130 cells, 5523 µm², 121 flops, 5.60 ns critical path, 0.577 mW. Build ~13–15 s.
- **How the interface is produced:**
  - Port names are written into the types with `:::`, both on arguments (`"clk_i" ::: Clock Dom`, `"rst_i" ::: Reset Dom`) and on record fields (`inValid :: "inport_valid_i" ::: Bool`).
  - `makeTopEntityWithName 'jpegInput "jpeg_input"` (from `Clash.Annotations.TH`) derives the `Synthesize` annotation from those names, so the names are never repeated in a hand-written port list.
  - A `Signal Dom In` argument and a `Signal Dom Out` result each split into one port per record field.
  - The three output streams share one record type, `Stream {valid :: "valid_o" ::: Bool, payload :: "data_o" ::: Byte, isLast :: "last_o" ::: Bool}`. A field `dqt :: "dqt_cfg" ::: Stream` prefixes its ports, giving `dqt_cfg_valid_o`, `data_data_o` and so on.
  - Clock and reset: `createDomain vSystem{vName="Dom", vResetKind=Synchronous}` (active-high is the default), with `withClockResetEnable clk rst enableGen`, so there is no enable port.
  - `img_mode_o` is a `BitVector 2` port; internally the mode is a `Mode` type, packed onto the port.
  - Nothing had to be done outside the language.
- **The logic:** `mealy step initial`. State is a record holding a `Phase` type (`Idle | Active | LenH Segment | LenL Segment | Body Segment (Unsigned 16) | Entropy`), so the segment's remaining length lives inside the `Body` state. Markers are a `Marker` type, the frame header is a `Header` record with `Vec 3` fields, and the held entropy byte is a `Maybe Byte`. The combinational `inport_accept_o` falls out naturally, since a Mealy machine's output is a function of its inputs.
- **What the build emits:** one file, `jpeg_input.v`, holding one module, `jpeg_input`, with no extra modules. It is Verilog-2001 with `` `default_nettype none `` (reset to `wire` at the end of the file) and `` `timescale 100fs/100fs ``.
- **How the shell's glue differs from the module's:**
  - The shell adds `deriving (Generic, BitPack)` on `Stream` and `Out`, so it can write zero outputs as `const (pure (unpack 0))`.
  - The module adds `{-# LANGUAGE RecordWildCards #-}` and `import Data.Maybe (isJust)`, which only the logic uses. I left these out of the shell as logic-dependent, which is a judgement call.
- **Easy:** all the port naming, which takes no adapter and no hand-written port list. Records and data types make the state machine compact.
- **Hard:** Clash names Verilog nets after Haskell bindings without escaping SystemVerilog keywords. A binding called `byte` produced `wire [7:0] byte;`, which yosys-slang rejected, so the flow failed with "ports unreadable". I renamed it to `octet` and added a comment explaining why.
- **Toolchain notes:** I added two concise gotchas to `toolchains/clash/README.md` (Use section): `:::` with `makeTopEntity` for exact ports, and the SystemVerilog-keyword net names.

### Hardcaml
- **Files:** `designs/jpeg-input-glue/hardcaml/{jpeg_input.ml,dune,dune-project}` and `designs/jpeg-input/hardcaml/{jpeg_input.ml,dune,dune-project}`.
- **Status:** the shell passes Sim and Gate sim (0 flops). The module passes Sim and Gate sim, also first time.
- **Tokens:**
  - Shell: 383 total (45 lines).
  - Module: 1628 core (131 lines), 2007 total (177 lines).
  - Module synthesis: 644 cells, 5598 µm², 125 flops, 4.13 ns critical path, 0.588 mW. Build ~2.4 s.
- **How the interface is produced:**
  - Each interface's field names are the ports. `I` derives with `[@@deriving hardcaml ~rtlsuffix:"_i"]`, so fields `clk`, `rst`, `inport_valid`… become `clk_i`, `rst_i`, `inport_valid_i`….
  - `O` derives with `~rtlsuffix:"_o" ~rtlmangle:true`. A nested `Stream` interface (`valid`, `data`, `last`) used as fields `dqt_cfg`, `dht_cfg` and `data` gives `dqt_cfg_valid_o`, `data_data_o` and so on.
  - The module name comes from `Circuit.create_exn ~name:"jpeg_input"`.
  - Clock and reset: `Reg_spec.create ~clock:i.clk ~clear:i.rst ()`. In Hardcaml, `clear` is the synchronous active-high reset; `reset` would be asynchronous.
  - Unused inputs keep their ports. Ports come out in a different order from the original's, which doesn't matter.
  - Nothing had to be done outside the language.
- **The logic:** the Always DSL.
  - Two `State_machine`s: a 6-state phase (`Idle | Active | Length_high | Length_low | Body | Entropy`) and a `Segment` register (`Dqt | Dht | Sof | Sos | Skip`). This replaces the original's 18 states.
  - The frame-header capture is a table of offset-to-assignment pairs fed to `switch`.
  - `inport_accept_o` is a plain combinational expression.
- **What the build emits:** `jpeg_input.v`, holding one module, `jpeg_input`, printed by the generator executable. `build.sh` names the output after the executable in the `dune` file, so the executable is called `jpeg_input`.
- **How the shell's glue differs from the module's:** the module adds `open Signal` (used only by the logic) and names its input argument `(i : _ I.t)` rather than `_`. The shell's body is `O.Of_signal.of_int 0`.
- **Easy:** the port names, through the deriver options. Whole-interface constants such as `Of_signal.of_int 0` make the shell tiny.
- **Hard:** one precedence trap. `<--.` parses as a comparison operator, so `v <--. 0 :: rest` is read as `v <--. (0 :: rest)`, a confusing type error.
- **Toolchain notes:** I added two concise gotchas to `toolchains/hardcaml/README.md` (Use section): the `~rtlsuffix`/`~rtlmangle` port naming, and the `<--.` precedence.

### Observations for comparing HDLs
- **Both languages produce the exact interface natively.** Neither needs an adapter or a hand-written port list, and both name nested streams by prefixing. Clash puts the names in the types (`:::`) and uses Template Haskell to make the annotation; Hardcaml uses the record field names plus deriver options.
- **Glue size:** Clash 443 tokens, Hardcaml 383.
- **Core size:** Clash 1365 tokens, Hardcaml 1628, against 4,070 for the original Verilog.
- **Generated Verilog:** Clash produced 10,896 tokens, Hardcaml 7,352.
- **Speed and quality:**
  - Build time: Clash ~13–15 s (mostly GHC), Hardcaml ~2.4 s.
  - Area: Clash 5523 µm², Hardcaml 5598 µm², roughly equal.
  - Critical path: Clash 5.60 ns, Hardcaml 4.13 ns.
- **Pitfall unique to Clash:** source names leak into the generated net names, so a SystemVerilog keyword used as a Haskell name breaks the output. Hardcaml numbers its internal nets, so it can't hit this.

### Spec issues
I found no problems with the specs or testbenches.

I listed `build/jpeg-input/*/gen/*.v` once and so saw other HDLs' generated file names and module counts. I didn't read their contents or any other HDL's implementation.
