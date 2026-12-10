# Bluespec (BSV)

[Bluespec](https://github.com/B-Lang-org/bsc) (BSD-3, open-sourced in 2020) describes hardware as guarded atomic
rules and methods; the compiler (`bsc`) schedules them and generates the control logic (method `RDY`/`EN`
handshakes). Two syntaxes: Bluespec SystemVerilog (BSV, used here) and Bluespec Haskell (BH/Classic, in
`@classic`).

## Install

`install.sh` downloads the prebuilt release for Ubuntu 24.04 (26 MB, 99 MB unpacked; other distros/macOS builds
are on the releases page). Gotcha: the `bin/bsc` launcher finds its libraries relative to its unresolved path,
so symlinking it elsewhere fails ("Bluespec executable not found: .../core/bsc"); `bin/env` puts
`tools/bsc/bin` on PATH instead.

## Use

```bash
bsc -verilog -u -bdir work -info-dir work -vdir out/gen Ring.bsv   # (* synthesize *) modules -> ring_dut.v
```

- A `(* synthesize *)` module must have a non-polymorphic interface, hence `ring_dut` instantiating the
  parameterized `mkRing`.
- Interfaces become ports: `in_0_put`/`EN_in_0_put`/`RDY_in_0_put`, `out_0__read`/`RDY_out_0__read`, `CLK`,
  `RST_N` (active low; synchronous by default). Callers must assert `EN` only when `RDY`.
- **Exact Verilog interfaces** (every `<design>_dut`, and drop-ins): the `(* synthesize *)` module's name is the Verilog
  module's (`module jpeg_input`); `always_ready`/`always_enabled` on the module drop every `RDY`/`EN`; a value method's
  port is its name and an argument's `<method>_<arg>` (`(* prefix = "" *)`: just `<arg>`); a subinterface's name
  prefixes its methods' (`interface ByteOut dqt_cfg` with `valid_o` and `accept(Bool i)` gives `dqt_cfg_valid_o` and
  `dqt_cfg_accept_i`); `default_clock_osc = "clk_i"`, `default_reset = "rst_i"` name the clock and reset. Arguments
  reach rules through `mkBypassWire`s. A `Vector` packs element 0 in the LSBs, so `Vector#(4, Bit#(16))` is the ring's
  flat `out_data`. Arguments of a `(* synthesize *)` module become input ports named after them (the UART's
  configuration). AXI-style valid/ready can't be `EN`/`RDY`: `EN` must imply `RDY`, and an AXI sender raises valid
  before ready (and core_jpeg's module acts on a downstream ready without valid).
- **A guarded method as valid/ready** (the ring's `Put`s, the UART's): a rule that calls it fires when it's ready:
  `rule feed; ready.send; if (valid) ring.in[i].put(p); endrule` makes `ready` (a `PulseWire`) its `RDY`, but only
  with `-no-aggressive-conditions` (here the wrapper's `(* options = "-no-aggressive-conditions" *)`, undocumented
  for BSV; BH's `properties` pragma documents `options`): this release enables `-aggressive-conditions` by default,
  which guards the rule with `!valid || RDY`. `impCondOf(m)` (Prelude, warns that it's untested) gives a method's
  `RDY` for methods written in BSV, but silently `1` for a primitive's (e.g. a FIFO's `enq`). A value guarded by its
  method is read with a rule writing an `RWire` (`validValue(w.wget)` has no mux); `Get` can't show its value without
  dequeuing, so the UART's receive side is a `GetS` (`first`/`deq`; `fifoToGetS(fifofToFifo(fifo))`). Each
  always-enabled method is scheduled as one unit: the UART's `rxd` input is its own method, because the UART
  schedules `rx.deq` (enabled by the method carrying `rx_ready`) before `rxd`.
- Reset polarity is a Verilog macro (`BSV_POSITIVE_RESET`), not a bsc option. An active-high reset without changing
  the host's build: invert the default reset (`mkResetInverter`, `ResetInverter.v`) and instantiate the logic
  `reset_by` it, in a wrapper module; bsc then warns (G0046) for each method that its reset is lost at the boundary
  (and G0083 for module arguments passed to the logic). BH: `changeSpecialWires Nothing (Just rst) Nothing mkFoo`.
  (Wrong if the host does define `BSV_POSITIVE_RESET`.)
- Rules that each read a register the other writes conflict, so always-firing rules need an acyclic read/write
  order: the jpeg-input parser's byte consumption and state (each reads the other's) share one rule.
- **Several modules from one definition** (jpeg-idct): a module polymorphic in a numeric type and taking elaboration
  parameters (`mkJpegIdct#(Integer outShift, function Bit#(6) order(Bit#(6) i))(JpegIdct#(w))`), instantiated by one
  `(* synthesize *)` module per specialization (`module jpeg_idct_x(JpegIdct#(16))`), in one file: bsc emits each
  as its own fully specialized Verilog module (no Verilog parameters, the generic module inlined). An unused method
  argument is still a port (bsc's port list says "unused"). `invertCurrentReset` (`Clocks`) is the one-line form of
  `exposeCurrentReset` plus `mkResetInverter`. Signed `/` by a power of two (`Int`) is emitted as negate, shift,
  negate: it truncates toward zero, like Verilog's. `Real` (`cos`, `pi`, `round`) computes constants at elaboration.
- Struct packing puts the first field in the MSBs.
- Method arguments reach rules through an `RWire`; bsc schedules `put` before the rule and the output method,
  giving the spec's combinational input-to-output path.
- Generated Verilog (~180 lines) uses `BSV_*` macros (`BSV_NO_INITIAL_BLOCKS`, `BSV_RESET_VALUE`,
  `BSV_POSITIVE_RESET`). bsc inlines registers and wires, but other library modules (`RegFile`, FIFOs,
  etc.) are instantiated from `tools/bsc/lib/Verilog/*.v`; `build.sh` copies those the output instantiates into
  `gen/`.
- `mkRegFileFull`'s `sub` must be scheduled before `upd`, so a pipeline that writes the register file in WB and
  reads it in ID, with write-through by a wire from WB (forcing WB before ID), conflicts: bsc warns (G0010) and
  makes one rule more urgent, so the other doesn't fire when both could. `mkRegFileWCF(lo, hi)` makes `sub` and
  `upd` conflict-free (`sub` reads the old value).
- A `Reg#(Maybe#(t))` pipeline register (`mkReg(tagged Invalid)`) resets its payload bits too, and writing
  `tagged Invalid` writes the payload as well (don't-care), so it doesn't hold. For a valid bit and a payload that
  holds (as SV's riscv): a `Reg#(Bool)` and a `mkRegU` payload written only when it should load.
- Enums can have explicit encodings (`typedef enum {Op = 7'b0110011, ...}`), so `unpack` maps an opcode field
  straight to the enum. There is no `{n{x}}` replication (concatenate, or `pack(replicate(x))`).
- **`@generic`**: `module mkRing(Ring#(n, t)) provisos (Bits#(t, tSz))` with `Packet#(n, t)` carrying a `t payload`;
  `ring_dut` instantiates `Ring#(4, Bit#(16))`. The proviso is required: without it bsc reports "The provisos for
  this expression are too general" and lists the missing `Bits#(Packet#(n, t), ...)`, deducible from `Bits#(t, _)`.
  Same netlist and token count as the base (whose `mkRing` was already polymorphic in the width, but not the type).
- ~1 s per build. `build.sh` compiles `*.bsv` and `*.bs`, and copies the implementation's `*.v` (modules it
  imports with `import "BVI"`) into `gen/`.
- **Clock gating** (`@low-power`): clocks are values (`Clock`: oscillator and gate). `mkGatedClockFromCC` (library
  `Clocks`) makes a gated clock in the current clock's family (registers on it are usable from ordinary rules, no
  synchronizers), but its gate condition is a register (`GatedClock.v`): `setGateCond` takes effect the next cycle,
  and rules using registers on the gated clock fire only while the gate is on. The ring decides each cycle whether a
  packet register captures, so the variant instead imports a clock-gate cell (`ClockGate.v`: sky130's `dlclkp_1`
  under `SYNTHESIS`, else a latch and AND) with `import "BVI"`: `output_clock new_clk(GCLK)` with
  `ancestor(new_clk, clk)`, and `mkRegU(clocked_by gate[i].new_clk)`. The gate isn't exported, so bsc treats the
  clock as always on (registers on it just miss the don't-care writes of gated cycles); exporting it would gate the
  writing rule and add enables. 4 ICGs, 2521.2 µm², 0.427 mW (base: 2434.8 µm², 0.488 mW).
- **Bluespec Classic (BH)** (`@classic`, `Ring.bs`): bsc's other syntax, Haskell-like (layout, `module`/`rules`/
  `interface` blocks, `when` guards, `:=` for register writes, `{-# properties ring_dut = { verilog, alwaysReady,
  alwaysEnabled, CLK = clk, RSTN = reset } #-}` for BSV's module attributes, and `{-# prefixs = "", arg_names =
  [in_valid, ...] #-}` on a method for its port names). Maintained: the Prelude and most standard libraries are written
  in BH and still edited (e.g. `src/Libraries/Base1`: 30 `.bs`, 11 `.bsv`), and the reference guide
  (`doc/BH_lang_ref_guide.pdf`) ships with each release. Same netlist as BSV, in 20 core lines/279 tokens vs 18/308
  (total 73/837 vs 76/942): fewer tokens (`readVReg`/`writeVReg` over a vector of stop indices instead of a `for` loop,
  no `end*` keywords), a few more core lines. Gotchas: `in` and `data` are reserved (hence `input`/`output` ports and a
  `payload` field); `.` is field selection, not composition; `._read` is implicit only on identifiers (`(ringValid !!
  i)._read`, or `readVReg`), and a field shared by several interfaces (`_read`, `wget`) needs a type (a typed helper
  function); an `interface` expression inside a lambda needs explicit braces, as does a `rules` block in a `let` (and an
  `action` inside it: otherwise the layout swallows what follows). Rules per index: `addRules (foldr1 (<+>) (map stop
  (genVector :: Vector 4 Integer)))`.
- **FIFOs** (UART): `mkSizedFIFOF(n)` (`SizedFIFO.v`) has the classic registered timing: `notFull`/`enq`'s ready is
  registered (no enqueue when full, even with a dequeue that cycle), `first` is a registered output valid the cycle
  after the enqueue, and `enq`/`deq` can fire together; `toPut`/`toGet` expose it with ready/valid as `RDY`. An
  implicit condition in one branch of an `if` guards the whole rule (with `-no-aggressive-conditions`; see above),
  so "enqueue unless full, else flag overrun" is two rules: one with `enq` (its implicit condition) and one guarded
  by `!notFull`. `mkDReg(False)` gives the one-cycle overrun pulse. Every bsc FIFO's `first` is a register (`D_OUT`):
  when empty, an unguarded one (`mkUG*`) shows the last value dequeued, not the next slot as a pointer-indexed
  array does. `clear` conflicts with `enq`/`deq` in the same rule (G0004) unless their conditions are exclusive
  (`if (start) q.clear; else ...`). Non-`parameter` arguments of a `(* synthesize *)`
  module become input ports (the UART's `Config` struct).
- **StmtFSM** (measured in Bluesim): a `for` loop spends a cycle on its initial assignment and one per iteration on
  its increment (each is a state); `while` (updating its variable inside an `action`), `if`, `await` and loop back
  edges cost none. The base UART uses rules guarded by the tick with a phase enum, as Bluespec's own RS232 library
  (bsc-contrib `Libraries/FPGA/Misc/RS232.bsv`) does; back-to-back frames are rule urgency
  (`descending_urgency = "txLoad, txStep"`: the load at the last stop bit's end wins over stepping to idle).
  `@sequential` is a StmtFSM per direction (`mkAutoFSM` of a `while (True)` loop, so its `$finish`, in
  `translate_off`, is unreachable) with every action guarded by `await(tick)`, so one tick each: it is cycle-exact
  (it passes the base testbench too). Gotchas:
  - **`repeat (n)` runs its body n-1 times when the body stalls 2+ cycles after the loop starts** (e.g.
    `repeat (15) await(tick)` at divisor ≥ 3; right at divisor 1 and 2; bsc 2026.07.1). Each constant `repeat` also
    gets its own one-hot counter, n flops (~130 in a first UART), and a variable count must be a 32-bit `Nat`. Count
    ticks in a register instead: `while (n != 0) action await(tick); n <= n - 1; endaction`.
  - An FSM action doing `if (q.notFull) q.enq(x); else ...` (one action, in a module with bsc's default
    `-aggressive-conditions`) conflicts with `fifoToGetS(fifofToFifo(q))`'s `deq`, so bsc blocks the action whenever
    `deq` fires: write the `GetS` directly (`first = q.first; deq = q.deq`).
  - `wait` and `before` (SystemVerilog keywords) can't be identifiers.
- **Composition** (jpeg-idct2d, jpeg-output): sub-blocks are polymorphic modules (`mkBlockBuffer#(Bool transpose,
  Bool sparse)(BlockBuffer#(n, w))`; a numeric type used only for sizing, such as a block count, still goes in the
  interface type, with provisos like `Log#(n, b)`), their Action methods writing `PulseWire`s/`RWire`s that the
  sub-block's rules read (an enable is a call: `if (pushY) yBuf.push(idx, v)`), and one parent rule calling them.
  `if (sparse) begin ... end` at module level instantiates state conditionally (and may reassign an outer variable).
  A module can't have a local variable or rule named like one of its methods (T0011), and `output` is reserved.
- **Composition by arguments** (jpeg-decoder): a module may take other modules' interfaces (and dynamic values, e.g.
  `mkDqt(img, parser.dqt_cfg, idct.inport_accept_o)`) as arguments and call their methods from its own rules, so a
  pipeline's stages connect themselves (`Empty mcu <- mkMcuProc(img, bits, dht, dqt.in)`) and need no connecting
  rule; bsc orders the rules through the methods' wires without warnings. There's no selective import, so packages
  defining the same type name (two `Mode`s) clash when both are imported and the name is used: an `export` list on
  one. A concatenation must have exactly its target's width (`zeroExtend({y[15:2], b})`; T0060 otherwise).
- **Synchronous-read RAM**: `BRAMCore`'s `mkBRAMCore2(size, False)` (`BRAM2.v`: an array, its output registered;
  port A `put(True, addr, d)` writes, port B `put(False, addr, ?)` reads, and the output holds when it isn't
  called); synthesis prunes its unused port-A read and pipeline registers. A rule reading `b.read` and another
  calling `b.put` with an address from registers the first writes form a cycle (G0010, then G0021: a rule that "can
  never fire"): one rule must do both.
- **Generated size**: bsc writes each register out as a declaration, `D_IN`/`EN` assigns, a reset branch and an
  initial value, and each dynamic read of a register vector as a `case`: jpeg-idct2d's 256 written bits (a `Vector`
  of `Reg#(Bool)`, written a bit at a time as in SystemVerilog) are about 6,000 of its 13,000 generated lines.
- **Changing a pipeline** (riscv-change): a size parameter that narrows types is a numeric type parameter
  (`typedef Bit#(TLog#(nregs)) RIdx#(numeric type nregs)`), threaded through every struct and function using the type
  (`ToEx#(nregs)`), with no default value; truncating a fixed 5-bit field to it needs `provisos (Add#(_, TLog#(nregs),
  5))` on each function and module doing so (T0065), and the module, now polymorphic, can't be `(* synthesize *)`. A
  stall condition computed at module level from a register a later-scheduled rule writes (`Bool hold = f(mem)`), used in
  several rules' guards, forces those rules before the writer: G0010, then G0021 ("can never fire"); compute it in the
  stage's own rule and send a `PulseWire`. A `case` expression's item can't begin with `(` (P0005 at the next operator:
  write `b + (a << s)`, or use a `case` statement with `return`s).

## Makerchip integration notes

- A native, self-contained binary; BSV elaboration is pure (no arbitrary I/O), so sandboxing needs are modest.
- Add `tools/bsc/lib/Verilog` to the Verilator file list for library primitives.
- Errors are good and point at BSV source; scheduling warnings (conflicts, urgency) are a distinctive part of the
  experience. Generated names follow rule/method names; `-keep-fires` keeps `WILL_FIRE_*`/`CAN_FIRE_*` signals for
  waveform debug.
