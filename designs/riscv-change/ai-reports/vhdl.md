# RISC-V change study: VHDL

Starting point: `designs/riscv/vhdl/riscv.vhd`, one entity in the two-process (Gaisler) style. All pipeline
registers are one nested record (`state_t` of `id_t`, `ex_t`, `mem_t`, `wb_t`, with valid bits), computed in a
combinational process as `v := r; ...; rin <= v` and registered by a one-line clocked process. Decode, ALU and branch
comparison are pure functions, and write-through and forwarding are impure process-local functions. Every step
passed its testbench on its first simulation. Step 2 got a readability rewrite of its count operations before it was
recorded.

## Step 1: RV32E (size parameter)

- **Change:** a `generic (NREGS : positive := 32)` on the entity, now `riscv_core`. `REG_BITS` comes from
  `ieee.math_real` (`ceil(log2(real(NREGS)))`) and narrows `reg_idx_t`. The register file is `array (1 to NREGS - 1)`,
  and decode slices the register fields at `REG_BITS` (`i(14 + REG_BITS downto 15)`). Inside the core that's 4 hunks,
  all in declarations and `decode`. Because `reg_idx_t` is a subtype, every record field, function argument and
  comparison that uses it narrowed with no edit.
- **Hard:** the delivery. GHDL synthesizes a top entity's generics at their defaults, and the shared `build.sh`
  passes no `-g`. So a default of 32 and a delivered 16 needed a new `riscv_dut` wrapper entity that instantiates
  `riscv_core` with `generic map (NREGS => 16)`. VHDL has no `.*`-style port connection, so the wrapper repeats the
  port list and spells out an 8-port map. That makes most of the step's total size (386 added tokens in all, 123 in
  the core). I also checked the core at `NREGS => 32` against step 1's testbench, and it passed.

## Step 2: Zba and Zbb (added logic)

- **Change:**
  - a `zb_op_t` enumeration, and a `zb` field in `ex_t`;
  - a `case?` in `decode` that matches each full instruction encoding against don't-care bit strings
    (`B"0110000_00000_-----_001_-----_0010011"` for `clz`), one line per instruction;
  - a `case zb` at the top of the `alu` function, which returns the Zb result ahead of the base `funct3` case.
    `ZB_NONE` falls through to the base case.
  - the one `alu` call site gains an argument.

  `rori` and the unary instructions are `OP_IMM`, so the existing `reads_rs1`/`reads_rs2` (by opcode) already gave the
  stall rule its sources. Forwarding needed no change. The step added 7 hunks, all in the declarations, `decode` and
  `alu`, so it stayed local.
- **Easy:**
  - VHDL-2008's matching `case?` turned the encodings into a readable decode table, field-separated with underscores.
  - numeric_std has `maximum`/`minimum` for `signed` and `unsigned`, and `rotate_left`/`rotate_right`.
  - The unary `or` reduction gave `orc.b`.
  - `clz`, `ctz` and `cpop` are `for` loops over `a'range` with conditional variable assignments
    (`n := k when a(k);`).
- **Hard:** `rol`, `ror` and `xnor` are reserved words (VHDL operators), so the enumeration literals carry a `ZB_`
  prefix throughout.

## Step 3: no forwarding from MEM (removed logic)

- **Change:** I deleted the MEM branch of the `forward` function and dropped `r.ex.op = LOAD` from the stall
  condition: 2 hunks. Nothing else used only the MEM forwarding, because `r.mem.rd` and `r.mem.result` still feed WB.
  So no other logic died.
- **Easy:** forwarding and the stall were each in one place, so the removal was trivially local.

## Step 4: branches resolved in MEM (pipeline depth)

- **Change:**
  - `mem_t` gains `redirect` and `target`. The decision is computed in EX, as before, and goes into the `v.mem`
    aggregate. The target loads only under `if redirect` and holds otherwise.
  - The fetch-advance `if` now tests `r.mem.redirect`, takes `r.mem.target`, and also squashes the instruction moving
    into MEM (`v.mem.valid` and `v.mem.redirect` false).
  - Reset clears `mem.redirect` as control state.
  - The `target` variable became unnecessary and was removed.

  That's 8 small hunks, all in the combinational process and the `mem_t` record. Nothing outside them needed
  threading, because the record already carried the stage.
- **Easy:** the record-of-stages style makes "carry it one stage further" a field addition.
- **Hard:** a record aggregate must name every field. The `v.mem` aggregate therefore grew `redirect => redirect,
  target => r.mem.target` (the hold value, then overwritten), which is the price of the hold path in this style.

## Step 5: data-memory wait states (interface change)

- **Change:**
  - a `dmem_ready` port on both entities, plus the wrapper's port map;
  - in the core, a single `if r.mem.valid and (r.mem.op = LOAD or r.mem.op = STORE) and dmem_ready = '0' then
    v := r; end if;` after the stall/redirect logic and before reset.

  WB's register-file write repeats with the held `r.wb`, as the spec allows. In the core that's 1 hunk and 35 tokens.
  The rest of the step is port declarations: two entities and the port map, because of step 1's wrapper.
- **Easy:** this is where the two-process style pays off most. "Hold everything" is `v := r`, a hold path for every
  register at once, and a later assignment overrides it, so the hold takes precedence over the stall and the redirect
  without touching them.

## Overall

- **Absorbed well:**
  - Steps 3 to 5. Forwarding, the stall and the advance were each in one place, and the whole pipeline state is one
    record variable, so removing a path, deepening a stage and holding the pipeline were each local edits.
  - Step 2 also stayed local, with `case?` as a natural decode construct.
- **Absorbed poorly:** step 1's delivery. The parameter itself was a clean generic and subtype change. But the build
  takes generics at their defaults, and VHDL has no implicit port connection, so the delivered entity is a wrapper
  that repeats the interface. That cost step 5 an extra port declaration and port-map entry.
- **Deviations:** none from the designer choices. The `mem.target` hold costs a `target => r.mem.target` in the record
  aggregate, because aggregates must be complete.
- **Tool problems:** none. GHDL accepted everything first time. I added the wrapper and `case?`/`maximum` notes to
  `toolchains/vhdl/README.md`.

## Recorded results

`bin/compare riscv-change vhdl` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | vhdl | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 3,146 / None / None / 3,588 / 3,588 | 2,906 / None / None / 3,018 / 3,125 |
| sky130 area (µm²) / flops | 59,540 / 877 | 60,524 / 882 |
| Logic depth | 36 | 28 |
| Power / tool-gated power (mW) | 6.8019 / 4.2569 | 6.9217 / 4.5026 |
