# Clash: timing abstraction (experiments)

**Classification: (A) for code written in `DSignal` style with `delayI` throughout; otherwise (E).** It's
library-level (clash-prelude `Clash.Signal.Delayed`, Clash 1.10.4, GHC 9.10.3), checked by the type checker. A
`DSignal dom n a` carries its stage `n` in its type. If every cross-stage use goes through `delayI`, which infers
how many registers to insert from the types, then a statement's type annotation *is* its stage. Changing that one
annotation moves it, consumers are untouched, and illegal moves are type errors. Two things are left to the
designer. "Previous transaction" feedback is an idiom (`antiDelay d1 . delayI`, marked EXPERIMENTAL), and reset is
per cycle, so feedback registers keep their behavior across moves only if reset is carried down the pipe as a value.
Plain `Signal`/`register` code (the usual Clash style) has no stage notion at all.

Testbed (/tmp/a2a-ta/clash/gen.py writes src/<variant>/Pipe.hs). The output is `DSignal dom 3`. Only the
`{SS}/{SE}/{SA}` stage literals differ between variants:
```haskell
prev z x = antiDelay d1 (delayI z x)                  -- previous transaction's x, at x's own stage
prevR x  = mux (delayI False rst0) 0 (prev 0 x)       -- rst0 :: DSignal dom 0 Bool, delayed with the data
c :: DSignal dom {SS} (Unsigned 16)                   -- S
c = (\x -> resize x * 3 + 1) <$> delayI 0 a
e :: DSignal dom {SE} (Unsigned 16)
e = xor <$> delayI 0 c <*> prevR (delayI 0 c)
acc :: DSignal dom {SA} (Unsigned 16)
acc = (+) <$> prevR acc <*> delayI 0 c
pipe a = (,,) <$> delayI 0 c <*> delayI 0 e <*> delayI 0 acc
```
Each variant is simulated with Verilator on the shared stimulus and diffed. The base matches SpinalHDL/ROHD exactly.

1. **Later** (`c :: DSignal dom 2`): compiles with no other edit. The consumers' `delayI` now inserts 0 registers
   and the input's `delayI` inserts 2. Outputs are identical in every cycle after reset (they differ only during
   reset, from the reset-less `delayI` flops).
2. **Earlier** (`c :: DSignal dom 0`; also S, E and A all at 0): the same.
3. **Past a consumer** (c at 3, E at 2) or **before an input** (E at 1, c at 2): type errors, e.g.
   `Couldn't match type '2 + d0' with '1' ... In the expression: delayI 0 c`. Dropping the stage annotation on `c`
   is also an error (ambiguous `n0 + d1`), so stages can't be left implicit.
4. **Feedback.**
   - With the node-relative `prevR` and the delayed reset, moving E and A 2->1 or 2->3 gives IDENTICAL outputs.
   - With `antiDelay d1 (delayedI 0 x)` (a register on the clock domain's reset), the same moves change behavior: a
     transient on E, and ACC off by a constant forever. Reset is per cycle, not per transaction.
   - An "absolute" reference (`antiDelay d1 c2`, with `c2 :: DSignal dom 2`) moved to stage 0 is a type error
     (`Couldn't match type '2' with '1'`), not a silent change.
   - The escape hatches `forward`, `antiDelay` (EXPERIMENTAL) and `unsafeFromSignal` aren't checked.
   - With an `Enable` or stalls, `delayI` registers all hold together, but bubbles (valid bits) are the designer's.
5. **Depth / interface**: the latency is part of the interface type (`-> DSignal dom 3 ...`). Changing the outputs to
   `DSignal dom 4` delays every output by exactly 1 cycle. A caller that keeps the `DSignal` type must change
   (a type error); my top erased the latency with `toSignal`, so it compiled. Latency-insensitive interfaces would be
   hand-built (or clash-protocols).

Caveats: this is opt-in, and needs a type annotation per statement. Most Clash designs (this repo's included) use
`Signal` plus `register`/`delay`, where moving logic across a register is a manual, unchecked edit.

Docs: clash-prelude 1.10.4 `Clash.Signal.Delayed`: `delayedI`/`delayI` "Delay a 'DSignal' for d periods, where d
is derived from the context". `antiDelay` is "EXPERIMENTAL ... Access a delayed signal from the future in the present.
Often required When writing a circuit that requires feedback from itself". `forward` "violates the delay invariant of
'DSignal'" (src/Clash/Signal/Delayed/Internal.hs).
