# Filament: timing abstraction (experiments)

Filament 3c17db5 (main, 2026-07-23), z3 4.15.5. Scratch: /tmp/a2a-ta/filament.

**Classification: C (checked; the designer re-aligns by hand).** A statement is an invocation at an explicit event
(`c := new Xor[8]<'G+2>(b2.out, k.out)`), and its operands' and result's availability intervals are types. Moving it
means changing its event *and* the `Delay` chains on its inputs and its output; done consistently, consumers and
the interface are untouched and outputs identical. Every inconsistent move (event only, past a consumer, before an
input, an output landing elsewhere) is an SMT-checked type error, never a silent change. Cross-stage feedback can't
be typed. Latency-abstract interfaces (output parameters, `some L`) let consumers re-align automatically when a
sub-pipeline's depth changes, at the cost of the top's interface latency changing.

Pipeline under test (`#[toplevel] comp pp<'G: 1>(x: ['G,'G+1] 8, v) -> (y: ['G+5,'G+6] 8, acc_o: ['G+4,'G+5] 8)`):
```
a1 := Delay<'G>(x);  b := Add<'G+1>(a1.out, one.out);  b2 := Delay<'G+1>(b.out)
k := Const[8,90]<'G+2>();  c := Xor<'G+2>(b2.out, k.out);  c3 := Delay<'G+2>(c.out);  c4 := Delay<'G+3>(c3.out)
a2..a4, v2..v4 := Delay chains;  d := Add<'G+4>(c4.out, a4.out)          // consumer
acc := ContPrev[8,1]<'G+4>(acc_next.out); sum := Add<'G+4>(acc.prev, d.out); acc_next := Mux<'G+4>(v4.out, sum.out, acc.prev)
```
1. **Later**: S at `'G+3` (add `b3 := Delay<'G+2>(b2.out)`, drop `c3`) or at `'G+4` (no `c` delays): compile,
   identical. Changing only S's event (`<'G+3>`): `error: source port does not provide value for as long as
   destination requires ... source is available for ['G+2, 'G+3] / required for ['G+3, 'G+4]`.
2. **Earlier**: S at `'G+1` reading `b.out`, delays `c2..c4`, no `b2`: identical. Before its input (S at `'G+1`
   still reading `b2.out`): the same type error.
3. **Past the consumer** (c available at `'G+5`, `d` at `'G+4`): type error at `d`. Not silent.
4. **Feedback.** A same-event loop through `ContPrev` (the accumulator) types and works. A relative reference that
   moves with S, `pb := ContPrev[8,1]<'G+2>(b2.out); c := Xor<'G+2>(b2.out, pb.prev)` (previous invocation's b),
   moved to `'G+3` with its input: identical. Feeding a later value back to an earlier stage, `p :=
   ContPrev<'G+4>(d.out)` read by S at `'G+2`: `source is available for ['G+4, 'G+5] / required for ['G+2, 'G+3]`.
   There's no cast between invocations (README), so hazard-style feedback is not expressible in the types (the
   repo's designs hide such registers behind `ContPrev`/mux at one event, outside the type's view).
5. **Depth / interface.** Moving the accumulator to `'G+5`: `acc_o = acc.prev` is a type error (`['G+5,'G+6]` vs
   the declared `['G+4,'G+5]`); the signature must be edited. With output parameters (Lilac, ASPLOS'26): S's segment
   as `comp Core<'G:1>(b) -> (c: ['G+L,'G+L+1] 8) with { some L where L > 0; }`, the parent aligning with
   `Shift[8, C::L]` and `<'G+1+C::L>`, and the top's latency `some P` (`P := 1 + C::L`). Moving S later inside Core
   and adding a stage (body plus `L := 4`), with nothing outside Core edited: compiles, and every output is the
   original delayed by exactly one cycle (transactional behavior kept, interface latency +1). Forgetting `L := 4`:
   type error at `c = c4.out` (`['G+4,'G+5]` vs `['G+L,'G+L+1]`).

Caveats: equality holds for all transactions after reset; in the first pipeline-depth cycles the `Delay`s' reset
values flow through `Xor` with the constant, so `y` differed there between placements (no valid transaction). The
"previous" of `ContPrev`/`Prev` is the previous invocation (= previous cycle at delay 1), not the previous valid
transaction. No scheduler: Filament never moves an invocation itself. A pipelined (`'G: 1`) value can't be held
longer than one cycle ("bundle's availability is greater than the delay of the event"), so there's no slack to move
a consumer within.

Docs: toolchains/filament/README.md (timeline types, ContPrev, no casts between invocations); Nigam et al.,
"Parameterized Hardware Design with Latency-Abstract Interfaces" (ASPLOS'26; /tmp/a2a-jd/fil-pdf/lilac.txt §2.4, §3);
filament tests/run/exist.fil (output parameters); primitives/state.fil (`Delay`, `ContPrev`, `Shift`).
