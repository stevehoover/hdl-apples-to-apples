# Ring: specification

The ring interconnect from the DAC 2020 invited session *Transcending RTL* (Steve Hoover, Jan Kuper, Jose Renau),
which compared TL-Verilog, Clash and Pyrope on it ([code comparison](https://docs.google.com/document/d/e/2PACX-1vQSaUIZcN3R6mYC8B-tz6H1W8V7Vjgx8gvPI8PPTXQYHVlyeP5TJg0FzF5sixDsvVPeSuMUn3HqhlaS/pub),
[session video](https://www.youtube.com/watch?v=cIDGAQ6aQUw)). The session's three implementations differed in
behavior (backpressure, direction, drop-on-return); this spec pins one behavior, that of the TL-Verilog version, so
every implementation here is cycle-for-cycle equivalent and checked by the same testbench.

## Behavior

`N` = 4 stops, numbered 0..N-1, connected in a unidirectional ring: stop `i` forwards to stop `(i+1) % N`. Packets
carry a destination stop (`dest`, `log2(N)` = 2 bits) and a payload (`data`, `W` = 16 bits). One register stage per
hop; no buffering, no stalls within the ring.

Each cycle, at each stop `i`:

1. **Upstream**: the ring register written by stop `(i-1) % N` in the previous cycle (`up_valid`, `up_dest`,
   `up_data`).
2. **Arbitrate**: the ring has priority. The local input is accepted iff it is valid and `up_valid` is 0, so
   `in_ready[i] = !up_valid` (a function of state only).
3. **Select**: the packet at the stop is the upstream packet if `up_valid`, else the local input packet. It is
   valid if `up_valid || in_valid[i]`.
4. **Exit**: a valid packet with `dest == i` exits here this cycle: `out_valid[i] = 1`, `out_data[i] = data`
   (`out_data` is don't-care when `out_valid` is 0). A local input for its own stop exits in the same cycle.
5. **Continue**: otherwise a valid packet is registered for stop `(i+1) % N` (sets its `up_*` next cycle).

`reset` is synchronous, active high, and empties the ring (clears the ring registers' valid bits). Outputs during
reset cycles are unspecified (the testbench doesn't drive or check them). Only valid bits need reset.

A packet accepted at stop `s` with destination `d` exits at stop `d` exactly `(d - s) mod N` cycles later.

## Interface

Implementations deliver this module, with the testbench's flattened interface (stop `i` uses bits `[i]`,
`[2i+1:2i]`, `[16i+15:16i]`). Their native component may use the language's natural interface (bundles, records,
per-stop ports, other clock/reset names and polarities); what makes it this module is counted as the module tier,
in the language where it can, else in an `adapter.sv` (`../../METRICS.md` "Code tiers"):

```systemverilog
module ring_dut (
   input  logic        clk, reset,
   input  logic [3:0]  in_valid,  input  logic [7:0] in_dest,  input logic [63:0] in_data,
   output logic [3:0]  in_ready,
   output logic [3:0]  out_valid, output logic [63:0] out_data
);
```

## Implementation guidance

- Write the design as a fluent user of the language would, using its idioms, not as a transliteration of another
  implementation. Parameterize `N` and `W` if the language makes it natural; instantiate with N=4, W=16.
- Mark the core (`BEGIN-CORE`/`END-CORE`) and the component (`BEGIN-COMPONENT`/`END-COMPONENT`), following
  `../../METRICS.md` ("Code tiers", "Core regions").

## Variants

An HDL may have variant implementations in `<hdl>@<variant>/`, with the same behavior and testbench:

- **`@generic`**: the ring as a reusable unit that's independent of the payload. The ring's definition may refer to
  the destination (whose type may depend on N) but not to the payload's type or fields, except through a type
  parameter or the language's equivalent; adding a payload field must not require editing the ring. Instantiate
  it with the spec's 16-bit data. Write it the way the language would naturally express a reusable component; the
  mechanism (type parameters, inference, duck typing, structural `$ANY`-style flow) is what the variant shows (it's
  the evidence for the `payload-generic` feature in `../../features.toml`). Omit the variant if the base
  implementation already qualifies (say so in the HDL's `features.toml`) or if the language can't express it.
- **`@low-power`**: packet registers are clocked (or loaded) only when they must capture a packet, using the
  language's power features: clock gating derived from validity, explicit gated clocks or clock-gate primitives, or,
  failing those, register enables (which the flow's "tool-gated" synthesis turns into clock gates). Clock gates the
  code itself creates should map to sky130's `sky130_fd_sc_hd__dlclkp_1` under `` `ifdef SYNTHESIS`` (see
  `tl-verilog@low-power/ring.tlv`) and behave equivalently otherwise. It's the evidence for the `clock-gating`
  feature; omit it for languages with only enables (`systemverilog@low-power` represents that approach).
- Alternative syntaxes of the same language: `bluespec@classic` (Bluespec Haskell, vs BSV).
- Other variants test a specific question (e.g. `@valid-bit`: a separate valid bit instead of an option type);
  explain the question in a header comment.
