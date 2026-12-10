# Diagnostics: how each toolchain reports the same bugs

Each HDL's ring implementation (`designs/ring/<hdl>/`) gets the same six bugs, one at a time, in a scratch copy.
For each, we record what its toolchain reports and where, in `diagnostics/<hdl>.toml`. This measures error-message
quality and source mapping directly, independent of any model's opinion of the language.

## Bugs

Each bug goes in the core logic (between `BEGIN-CORE` and `END-CORE`), in a line that a designer could plausibly
mistype. Choose the most direct equivalent in the language, and describe the edit in `mutation`.

1. **`undefined`: a misspelled name.** One *use* (not the definition) of a signal or variable that the stop logic
   reads, misspelled (e.g. `vaild` for `valid`).
2. **`width`: a width/type mismatch.** The 16-bit data used where the 2-bit destination is expected: the packet
   forwarded to the next stop gets its destination from the data (e.g. `pkt.dest = data`), or, where packets are
   built whole, the equivalent field mix-up. A language may accept this by design (silent truncation, as in
   Verilog); then also check what Verilator's lint reports on the generated Verilog (`verilator --lint-only -Wall`,
   with the adapter, as the flow runs it) and whether that warning cites the HDL source.
3. **`syntax`: an unclosed block.** One closing delimiter (`end`, `}`, `endcase`, ...) removed from a block in
   the core; for languages scoped by indentation (Python DSLs, TL-Verilog), one statement over-indented instead.
   (Languages scoped by indentation can't have this bug as such; an over-indent is the nearest mistake, so compare
   this column with that in mind.)
4. **`paren`: an unbalanced parenthesis.** In a parenthesized expression in the core (add harmless parentheses
   around a subexpression if there are none), the closing `)` deleted. Every language has this mistake in the same
   form.
5. **`multiple`: conflicting assignments.** A signal the core assigns (e.g. `in_ready`, or a packet's validity)
   assigned a second time, to a different expression, in the same cycle and scope, as if a line were duplicated and
   edited. A language may define this as legal (last assignment wins in a sequential block); then note it, and
   check Verilator's lint and Yosys as for `width`.
6. **`loop`: a combinational loop.** Where a stop reads the upstream stop's registered (previous-cycle) value,
   read the upstream stop's current-cycle value instead, so the stops depend on each other combinationally around
   the ring (e.g. TL-Verilog `>>1$ANY` -> `$ANY` from the upstream stop at the same stage; SystemVerilog, the
   upstream stop's next-state expression instead of its register). Record what the compiler reports, else
   Verilator's lint (`UNOPTFLAT`) and Yosys (`yosys -m slang -p "read_slang ...; proc; check -assert"` reports
   logic loops), whichever comes first in the flow.

## Recording

Build with the HDL's toolchain as the flow does (`toolchains/<hdl>/build.sh <scratch_dir> <out_dir>`), and for
`width`, if it builds, lint the generated code. In `diagnostics/<hdl>.toml`, one table per bug:

```toml
[undefined]
mutation = "Ring.scala line 31: `up.valid` -> `up.vaild`"
bug_line = 31            # The line edited, in the implementation's source file
stage = "compiler"       # Who reported it first: "compiler" (incl. elaboration), "lint" (Verilator or Yosys on the output), or "none"
cites = "source"         # What the first report locates: "source" (the HDL file and line), "generated" (generated Verilog), "other" (a stack trace, a tool's own source, or no location), or "none"
reported_line = 31       # The source line it cites (if any)
level = 3                # See below
message = """
The first report, verbatim, trimmed to at most 8 lines (the error line and the lines that locate it).
"""
note = "Anything notable: misleading text, a cascade of follow-on errors, a crash, how long it took."
```

Levels:

- **3: Pinpointed and explained.** At the bug's line (within 2 lines), naming the problem in source terms (e.g.
  "`vaild` not found; did you mean `valid`?", "expected 2 bits, got 16").
- **2: Located.** At the bug's line, but terse or confusing; or explained, but located only in the generated
  Verilog, or more than 2 lines away.
- **1: Reported, unlocated.** An error or warning that doesn't point to the bug's line in the source or the
  generated code (a stack trace, an internal error, a far-away cascade).
- **0: Not reported.** Built without errors, and (for `width`) linted without a relevant warning; or the tool
  crashed without saying anything usable.

For `width`, `multiple` and `loop`, when the compiler accepts the code, it's caught (if at all) only downstream,
so the downstream report rates at most 2: 2 if it cites the HDL source line (via `` `line `` directives), 1 if it cites only the generated
Verilog. Note whether the language's semantics make the truncation legal (as Verilog's do).

## Who does what

The bugs are applied to scratch copies (never to `designs/`); only `diagnostics/<hdl>.toml` is committed. The
report's Tools and ecosystem section shows the levels, with each message on hover.
