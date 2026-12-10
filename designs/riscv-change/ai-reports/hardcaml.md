# RISC-V change study: Hardcaml

Starting point: `designs/riscv/hardcaml/riscv.ml`, a single OCaml generator. Each pipeline register's contents is a
`ppx_hardcaml` interface record (`Fetched`, `Decoded`, `Executed`, `Written`) wrapped in `With_valid.Wrap.Make`. The
register outputs are declared up front as `Of_signal.wires ()` and assigned at the end. Decode is flag-based (a
one-hot `Kind` record built from an opcode table with `Kind.map`), and the ALU and branch compare are `mux funct3
[...]` tables. Four of the five steps passed their testbench on the first simulation. Step 3 needed a second.

## Step 1: RV32E (size parameter)

- **Change:** the register-index widths are interface field widths (`rd : 'a [@bits 5]` in three records), and
  `ppx_hardcaml` widths must be static within a module. So the parameter is an OCaml functor,
  `Make (Config : sig val nregs : int end)`. It wraps the three width-dependent records, the stage modules and
  `create`, and `let reg_bits = Int.ceil_log2 Config.nregs` sizes the fields (`[@bits reg_bits]`). In `create`,
  decode's register fields come from a new `field lo` helper (`instr.:[lo + reg_bits - 1, lo]`), used by `reg_if` and
  the register-file reads. `multiport_memory 32` became `multiport_memory Config.nregs`. The main applies
  `Make (struct let nregs = 16 end)`. The step was 10 hunks in the core, all small, plus re-indenting the functor body
  (formatting, not counted). `Kind`, `Fetched` and the I/O interfaces don't depend on the width and stayed outside
  the functor.
- **Easy:** after the functor, the width flows everywhere by itself. Signals carry their widths, so the stall,
  forwarding and write-port comparisons needed no edit. `zero reg_bits` in `reg_if` was the only other literal.
- **Hard / deviation:** a functor argument has no default, so "defaulting to 32" is the documented value (the comment
  says 32 for RV32I), not a language default. Hardcaml has no notion of elaborating the same core at 32 unless a
  caller applies it. I checked `nregs = 32` by hand: I generated it and ran the base riscv (RV32I) testbench, which
  passed (bench 6170 cycles). A labeled `create ~nregs` argument would have a default, but it can't size the
  records' `[@bits]` fields, so the functor is the natural form.

## Step 2: Zba and Zbb (added logic)

- **Change:**
  - A new one-hot `Funct7` record next to `Kind`, built the same way: a table of funct7 codes (`alt`, `shadd`,
    `minmax`, `zext`, `rot`, `orc`, `rev8`) and `Funct7.map` in ID, qualified by "has a funct7" (OP, and OP-IMM's
    shift encodings, funct3 001/101).
  - It replaces `Decoded`'s single `alt` bit (instr[30]), so it's one field change in the record.
  - The `mux funct3` ALU table keeps its rows, and each row gains a `mux2 ... @@` chain over the funct7 flags, in the
    same style as the existing immediate chain.
  - andn, orn and xnor are the existing and/or/xor with an inverted operand (`logic_b`).
  - The unary ops select on the immediate's low bits (the rs2 field). Hardcaml's library supplied `leading_zeros`,
    `trailing_zeros`, `popcount`, `rotl`/`rotr` (through `log_shift`) and `split_msb ~part_width:8` (orc.b and
    rev8).
  - 8 hunks, all in decode (ID) and the ALU (EX). The pipeline, the hazard logic and forwarding were untouched,
    because the new ops are just more ALU results.
- **Easy:** the library's count and rotate operators made each operation one expression. `Funct7` reused the
  `Kind` record-of-flags idiom unchanged, so decode stayed data-driven.
- **Hard:** nothing in the language. The funct3-major table is the encoding's own structure, but rows like funct3
  101 (`minu`/`ror(i)`/`orc.b`/`rev8`/`sra`/`srl`) become five-deep `mux2` chains. That's readable, but a bigger
  extension would want a decoded operation enum, and Hardcaml's `Enum` encodes by declaration order (see the base
  report). The generated Verilog roughly doubled (1192 to 2325 lines), mostly from the count trees.

## Step 3: No forwarding from MEM (removed logic)

- **Change:** `forward` became one `mux2` from WB, using the existing `wb_writes` term. The stall dropped its
  `e.kind.load` term. 3 hunks. Nothing else was used only by the MEM path: `mem.value.rd`/`result` still feed WB and
  `dmem_addr`.
- **Bug found by the testbench (second simulation):** the general stall can now coincide with a redirect: a JAL in EX
  whose wrong-path successor in ID reads the link register. The base enabled `pc` and ID's valid on `~:stall` alone,
  which was safe only because a load can't redirect. So the stall froze the PC and lost the jump (auipc: 34 cycles
  instead of 36). The fix gave the redirect priority (`~enable:(redirect |: ~:stall)` on the PC and ID's valid). This
  was a latent ordering assumption in the base, not a language issue, and no language would have flagged it.
- **Easy:** removal is pure deletion. The OCaml compiler (warnings as errors) would have flagged anything left
  unused.

## Step 4: Branches resolved in MEM (pipeline depth)

- **Change:**
  - `Executed` gained two fields: `jumps` (taken branch, JAL or JALR) and `target`.
  - EX's `redirect` became `jumps` (no valid), and MEM defines `redirect = mem.valid &: m.jumps`, so the redirect and
    the next PC come from flip-flops.
  - The PC takes `m.target`, and MEM's valid gains `&: ~:redirect`, so EX's instruction is squashed as well as IF's
    and ID's.
  - 5 hunks. The existing ID and EX squash and the stall override needed no edit, because they already referenced
    `redirect`, and moving its definition moved them.
  - The longer `Executed` record literal was re-wrapped one field per line.
- **Easy:** adding a field to an interface record adds it to the pipeline register (`Executed.Of_signal.reg`), the
  wires and the assignment together. The only mention needed is in the literal. Because a name is just an OCaml
  binding, redefining `redirect` in MEM re-pointed every consumer.
- **Hard:** nothing significant. Placing the definition after MEM's `m` is ordinary OCaml ordering, and the registers
  that read it are assigned at the end anyway.

## Step 5: Data-memory wait states (interface change)

- **Change:**
  - `dmem_ready` is a new `I` field. The delivered module comes straight from `I`/`O`, with no adapter.
  - `hold = mem.valid &: (load |: store) &: ~:dmem_ready`.
  - Both register specs get `Reg_spec.override ~global_enable:~:hold`. That ANDs the hold into every register's
    enable, including the pipeline registers made through the `pipe` helper and the interfaces' `Of_signal.reg`, and
    the PC's and ID's own `~enable`s. `clear` keeps priority.
  - The spec definitions moved below the wire declarations, because they now read `mem`.
  - 2 hunks in the core. The register-file write port ignores specs, so WB's write repeats during a hold, which the
    spec allows.
  - Stores keep presenting their address, strobe and data because MEM holds. Stalls, bubbles and squashes are
    suppressed because no register loads.
- **Easy:** this cross-cutting change stayed local. A Hardcaml register's clock enable is part of its `Reg_spec`, and
  every register already shared two specs, so a global enable on the specs threads the hold through the whole
  pipeline without touching any stage.
- **Hard:** nothing. It's the language's purpose-built mechanism. In languages without it, the same change would edit
  each register's enable.

## Overall

- **Absorbed well:** the interface change (step 5: 2 hunks, via the specs' global enable), the pipeline-depth change
  (step 4: record fields carry themselves through `reg`/`wires`/`assign`) and the removal (step 3). Added logic
  (step 2) stayed confined to decode and the ALU, helped by `Comb`'s count, rotate and split operators.
- **Absorbed less well:** the size parameter. It's one integer, but because it sizes interface records' `[@bits]` it
  had to become a functor wrapping half the file, and a functor argument has no default value. The diff stays small
  apart from indentation, but the structure changed more than the parameter warrants.
- **Deviations:** no language default for `nregs` (documented as 32 and checked at 32 by hand). The redirect-over-stall
  priority fix in step 3 corrects a latent base assumption that the new stall exposed. Pipeline payloads still load
  every cycle (no hold), as in the base. The new `jumps`/`target` fields follow the same convention.
- **Tool problems:** none. Builds took about 2-3 s. There's no `ocamlformat` in the switch, so the functor body was
  re-indented by hand. New gotchas are in `toolchains/hardcaml/README.md`: global enable for a pipeline-wide stall,
  functors for widths, and the `Comb` bit-manipulation helpers.
