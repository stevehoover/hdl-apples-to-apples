# TL-Verilog

[TL-Verilog](https://tl-x.org) (Redwood EDA) extends SystemVerilog with transaction-level constructs: pipelines
and stages (`|pipe`, `@1`), hierarchy/replication (`/port[3:0]`), `$ANY`, and timing-abstract references
(`>>1$sig`). [SandPiper](https://www.redwoodeda.com) compiles it to SV. Macro preprocessing is M5 (or legacy
M4). Makerchip's native language.

## Install

`install.sh` pip-installs [`sandpiper-saas`](https://pypi.org/project/sandpiper-saas/) (36 KB) into `tools/venv`:
a client that runs SandPiper as a cloud service (makerchip.com terms; needs network access). No other
dependencies.

## Use

```bash
sandpiper-saas -i ring.tlv -o ring.sv --outdir out   # Also: --sphelp (SandPiper options), --default_includes
```

- Output: `ring.sv` (the translation, with `` `line `` directives back to the `.tlv`) plus `ring_gen.sv` (generated
  declarations and flip-flops), which `ring.sv` `` `include``s; `build.sh` puts it in `gen/include/`.
  `--default_includes` also returns SandPiper's include files (`sandpiper.vh`, `sp_default.vh`, ...), needed by
  designs using `m4_makerchip_module`/`m5_makerchip_module` or the default project's macros (not this ring).
- Build latency is dominated by the service round trip (~2 s).
- Gotcha: `#port` (the replication index) isn't substituted inside the index of a SystemVerilog signal reference
  (`*in_valid[#port]` is emitted verbatim and fails to parse); use the generate variable, `*in_valid[port]`. Nor is a
  pipesignal (`*data[$idx]` emits `$idx`): assign the port to a pipesignal first (`$data[31:0] = *data;`).
- The generated flip-flops are clocked by `clk`, with no option to rename it: a module with another clock port
  (e.g. a drop-in with `clk_i`) declares `wire clk = clk_i;`. Reset is just a signal (`$reset = *rst_i;`).
- SandPiper exits with its worst message's severity: 1 for warnings only (e.g. unused signals, as in a shell whose
  inputs are unused), which `build.sh` accepts; errors are higher.
- The header line (`\m5_TLV_version 1d: tl-x.org`) selects the language version and preprocessing (M5). SandPiper
  options on it (e.g. `--clkGate`) are ignored unless SandPiper gets `--iArgs` ("arguments given in input file are
  ignored"); `build.sh` passes it (sandpiper-saas forwards options it doesn't know). The `[N]` range shorthand
  (`/port[4]`) isn't supported by this SandPiper (RANGE error); write `[m5_calc(N-1):0]`.
- Generic transport needs no variant: the base ring's logic never names the payload (`$ANY` carries whatever
  fields `/in` defines), so it qualifies as is.
- Components are `\TLV` macros (`\TLV ring(#_n, $_reset)`), and the module the testbench instantiates is an `\SV`
  module that instantiates one (`m5+ring(4, *reset)`) and wires its ports. Arguments are substituted as text, so
  inputs are naturally arguments (`$_reset`, given `*reset`); outputs are the pipesignals the macro defines, read
  where the module wires its ports. A transaction input is a scope the module extends from outside the macro
  (`/port[*]|ring@1/in`, whose `$ANY` the ring carries). `\SV_plus` in a macro declares types (jpeg-input's enums);
  a macro call can span lines. Arguments are substituted in the macro's comments too.
- **One module per file**: SandPiper translates a file as one design (one signal namespace; the generated
  declarations are included once, in the first module), so two modules from one macro (jpeg-idct) are two files
  that include a macro library: a `.tlv` without a module, `m4_include_lib(['./jpeg_idct.tlv'])` (M5's
  `m5_include_lib` isn't defined), sent along with `sandpiper-saas -f`. `build.sh` compiles only the files with a
  module and sends the others with each.
- Composing macros in one module (jpeg-idct2d, jpeg-output): a macro's `\SV_plus` declarations land at module
  level, so a macro instantiated twice (the 1-D IDCT, for rows and columns, each in its own scope) declares its
  constants and functions twice; `--fmtFullHdlHier` on the version line makes every scope a generate block, scoping
  them. A reference to a sibling scope names it from an ancestor (`/top/blocks|buf$x`: "could not be found as a child
  or ancestor"), and a reference into another pipeline needs an explicit alignment (`>>0$x`; else NO-ALIGN, zero
  assumed): from @1, `>>3$out` reads the other pipeline's @4 value in the same cycle.
- M5 functions (`m5_calc`, `m5_if`) in a macro body are emitted verbatim unless the file has `\m5` `use(m5-1.0)`
  (as the ring and UART do); `m5+if`/`m5+ifelse` (TLV-block conditionals) aren't defined without a library, so a
  conditional line is `m5_if(#_sparse, ['$Written <= ...;'])`. `m4_include_lib` still works with it.
- `` `line`` directives into an included library name it without underscores (`idct1d.tlv` for `idct_1d.tlv`).
- Composing a whole design of such macros (jpeg-decoder): an included library's `\SV` text isn't emitted (only its
  macros are), so module-level SV comes from a macro's `\SV_plus` instantiated outside any scope. Constant functions
  (table builders) must be module-level: in a scope's generate block, slang refuses them in constant expressions.
  Name clashes between macros' `\SV_plus` declarations (types, enum values) are avoided by instantiating them in
  scopes. A pipesignal argument is read at whatever stage the macro uses it, so one a macro reads at two stages
  (jpeg-idct2d's `$_start`) is passed as an SV signal (declared in `\SV_plus`, assigned `*img_start = $Start;`).
  Alignment counts stages: from @4, `<<3$x` reads another pipeline's @1 value in the same cycle (`>>3` would be @7).
- A macro definition's parameter list must be on one line ("Undefined macro" otherwise); calls may span lines.
- A replicated scope named after an SV keyword (`/byte`, `/table`) emits its index (`#byte`) as that keyword. A
  one-letter word in an identifier (`/y_dc`) is malformed. A when-condition must be a pipesignal (`?$Valid1`
  isn't). An index concatenation loses its braces (`/entry[{$a, $b}]` emits `[a, b]`): assign it to a pipesignal.
- Identifiers need two characters (`|p`, `$a`: "Malformed identifier"), and a state signal a lowercase letter after
  its capital (`$T0 <=`: "'<=' is for assignment to state signals only"; `$Ot0` works). `$signed(x)` in TLV code is
  read as a pipesignal: write `\$signed(x)` (in `\SV_plus` too: `\$bits(x)`).
- A state signal assigned at @N (`$Acc <= ...`) and read at @N+1 is retimed, so it's the value before this
  transaction's update; the next stage of a design that reads the register a cycle later (jpeg-idct's butterflies)
  reads it at @N, with the previous transaction's control (`>>1$idx`). (`<<1$Acc = ...` at @N is the same register.)
  A register loaded at @N and read, with this transaction's value, at @N+1 (jpeg-idct's multiplier operands) is a
  recirculating pipesignal: `$op = $load ? ... : >>1$op;` at @N reads `>>1$op` from its @N+1 staging flip-flop, the
  one register. Staging flip-flops have no reset, so a design that drops the transactions in flight at reset does it
  explicitly (`$live = $valid && ! ($reset || >>1$reset || ...)`, with `$reset` assigned at the stage that uses it).
- Clock gating (`@low-power`): logic under a when-condition (`?$valid`) is gated with `--clkGate`, which instantiates
  a `clk_gate` module the design supplies (sky130's `dlclkp` under `SYNTHESIS`). `$valid` alone is *not* an
  implicit when-condition. The granularity follows the when-conditions: `?$valid` over the stop gates idle stops;
  a `/continue` scope under `?$continue` gates the copy forwarded to the next stop.
- State signals (`$Count[3:0] <= ...`) under a when-condition hold their value while it's false (with
  `--clkAlways`, SandPiper muxes the old value back in), so a when-condition that must also let reset through
  includes it (the UART's `$step = $tick || $reset`). Retiming (`>>2$rxd`) makes plain, unreset flip-flops: the UART's
  synchronizer forces its input to 1 during reset instead.
- The flow library's FIFOs (`flop_fifo_v2`, `simple_bypass_fifo_v2` in `tlv_flow_lib`) bypass when empty (an entry
  can leave in the cycle it arrives) and accept when full if the output drains, so the UART (whose spec forbids both)
  has its own `\TLV fifo(...)` macro (a `/entry[7:0]` scope and wrap-bit write and read pointers), instantiated twice.
- A macro parameter can be optional with a default: `m5_var(NRegs, m5_if_eq(['#_nregs'], [''], 32, #_nregs))`. A
  width derived from it is an M5 variable (`m5_var(RegBits, \$clog2(m5_NRegs))`, unquoted: quoted, `m5_get` is
  emitted verbatim), used as `$rd[m5_RegBits-1:0]`; not a `\SV_plus` localparam, which lands after the generated
  declarations that would use it. A streaming concatenation (`{<<{$x}}`, bit reversal) needs its own pipesignal
  (Verilator rejects it as a `?:` operand).
- `$ANY` sizes each signal it carries by its *ranged* uses only, so a signal used both whole and in part
  (`$result` and `$result[1:0]`) is silently truncated to the part: give one whole use an explicit range
  (`$result[31:0]`). A pipeline-wide hold is a scope per stage whose instruction recirculates
  (`/mem` at @2: `$ANY = |cpu>>1$hold ? >>1$ANY : |cpu/ex$ANY;`); inside the scope, the pipeline's hold is
  `|cpu$hold` (`$hold` would be the scope's own, which `$ANY` then supplies).
- No memory primitive: a RAM is a replicated scope of state signals, each entry decoding its write
  (`$write = $wr && $addr == #entry; ?$write $Value <= ...`), read by indexing the scope (`/entry[$rd_addr]$Value`)
  into a register (library code, METRICS.md "Code tiers"). The flow library's `array1r1w` (`arrays.tlv`) opens its
  own read pipeline and stage, needs flow-library `$accepted` signals and an M5 `define_hier` size outside any
  pipeline, so it can't replace a RAM that is a scope within a pipeline stage (the JPEG designs' buffers).

## Makerchip integration notes

Native. SandPiper's output is SV, so other HDLs can share the TL-Verilog-to-Verilator path from SV onward.
