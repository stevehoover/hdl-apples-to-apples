// core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), written once in DSLX (XLS) as the parametric proc
// Idct<W, OUT_SHIFT, TRANSPOSED>, which two empty top procs spawn at the originals' settings. Parametrics are DSLX's
// means of reuse for procs (it has no higher-order functions beyond `map`, and type generics are experimental), and
// they cover the three differences: W is the coefficients' width (the channel's type, sN[W], sign-extended to s32),
// OUT_SHIFT the results' arithmetic shift, and TRANSPOSED a bool selecting the column-major output index (a
// constant `if`, folded away). Each top is built separately (one IR per top), so codegen emits one module per
// specialization (Idct, mangled with its parametrics) under a thin top module; adapter.sv gives each the original's
// name and ports. The cycle behavior is the original's hand-scheduled pipeline, every register a state element:
// scheduled (codegen.flags) as one stage without I/O flops, each activation is one cycle. A row's coefficients arrive
// on a channel whose valid is inport_valid_i (received non-blocking, so zero when absent: between rows the data don't
// matter).
// BEGIN-COMPONENT
#![feature(explicit_state_access)]

// BEGIN-CORE
// cos(k pi / 16) x 4096.
const C1 = s32:4017;
const C2 = s32:3784;
const C3 = s32:3406;
const C4 = s32:2896;
const C5 = s32:2276;
const C6 = s32:1567;
const C7 = s32:799;

// END-CORE
// One cycle's input: four of a row's coefficients and the row's step (0-7).
pub struct Coefs<W: u32> { idx: u3, data: sN[W][4] }

// One result of a row, and its index in the block.
pub struct Sample { data: s32, idx: u6 }

// BEGIN-CORE
// The butterflies after the multipliers, a step of the row (named as in the original, which reuses registers; but
// its s5-s7 are v5-v7, s5 being a type).
struct Butterfly {
    v5: s32, v6: s32, v7: s32, t0: s32, t1: s32, t2: s32, t3: s32, t4: s32, t5: s32, t6: s32, t7: s32,
    t6_5: s32, t5_6: s32,
}

// Each multiplier's operands for a step's input d (i0 being d[0] + d[2] from step 0, then d[0] - d[2] from step 2).
fn operands_at(m: (s32, s32)[5], idx: u3, d: s32[4], i0: s32) -> (s32, s32)[5] {
    match idx {
        u3:0 => [(d[1], C2), (d[3], C6), m[2], m[3], m[4]],
        u3:1 => [(d[0], C1), (d[3], C7), (d[2], C5), (d[1], C3), (i0, C4)],
        u3:3 | u3:4 => [(d[0], C7), (d[3], C1), (d[2], C3), (d[1], C5), m[4]],
        u3:5 => [(d[1], C6), (d[3], C2), m[2], m[3], (i0, C4)],
        _ => m,
    }
}

fn product(m: (s32, s32)) -> s32 { m.0 * m.1 }

fn widen<W: u32>(x: sN[W]) -> s32 { x as s32 }

// The butterflies at a step, from the products of its operands.
fn butterfly_at(o: Butterfly, idx: u3, m: s32[5]) -> Butterfly {
    match idx {
        u3:0 => Butterfly { t3: m[0] + m[1], ..o },  // s3
        u3:1 => Butterfly { v7: m[0] + m[1], v6: m[2] + m[3], t0: m[4], ..o },  // t0: s0
        u3:2 => Butterfly { t0: o.t0 + o.t3, t3: o.t0 - o.t3, t7: o.v6 + o.v7, ..o },
        u3:3 => Butterfly { t4: (m[0] - m[1]) + (m[2] - m[3]), ..o },
        u3:4 => Butterfly { t0: m[0] - m[1], v5: m[2] - m[3], ..o },  // t0: s4
        u3:5 => Butterfly { t3: m[0] - m[1], t4: m[4], t5: o.t0 - o.v5, t6: o.v7 - o.v6, ..o },  // s2, s1
        u3:6 => Butterfly { t1: o.t4 + o.t3, t2: o.t4 - o.t3, t6_5: o.t6 - o.t5, t5_6: o.t5 + o.t6, ..o },
        _ => Butterfly { v5: o.t6_5 * s32:181 / s32:256, v6: o.t5_6 * s32:181 / s32:256, ..o },  // x 1/sqrt(2)
    }
}

// Results i and 7 - i, if c: (a + b) and (a - b), descaled. Each result is written at one step, its index out of
// range (a no-op) at the others: written in a `match` (selected AND-OR) or as `if c { update(a, i, v) } else { a }`
// (which XLS's optimizer turns into a write every cycle of `if c { v } else { a[i] }`), it would lose its write
// enable, and synthesis couldn't merge bits always written equal (the results' sign extension).
fn outputs<SHIFT: u32>(block: s32[8], c: bool, i: u3, a: s32, b: s32) -> s32[8] {
    update(update(block, !c ++ i, (a + b) >> SHIFT), !c ++ (u3:7 - i), (a - b) >> SHIFT)
}

// END-CORE
pub proc Idct<W: u32, OUT_SHIFT: u32, TRANSPOSED: bool> {
    coefs: chan<Coefs<W>> in,
    img_start: chan<()> in,
    results: chan<Sample> out,
    // BEGIN-CORE
    i0: s32,
    operands: (s32, s32)[5],  // The five multipliers' registered operands,
    products: s32[5],  // their products,
    muls: s32[5],  // and the products a cycle later.
    steps: (bool, u3)[4],  // Each input cycle's valid and step, delayed 1-4 cycles.
    butterfly: Butterfly,
    block: s32[8],  // The row's results,
    result7: s32,  // and result 7, until the previous row's has been emitted.
    valids: u7,  // Steps[3]'s valid, delayed 1-7 cycles: each result's.
    ptr: u6,  // The results' count.
    // END-CORE
}

impl Idct<W, OUT_SHIFT, TRANSPOSED> {
    pub fn new(coefs: chan<Coefs<W>> in, img_start: chan<()> in, results: chan<Sample> out) -> Self {
        Self {
            coefs, img_start, results,
            // BEGIN-CORE
            i0: s32:0, operands: zero!<(s32, s32)[5]>(), products: s32[5]:[0, ...], muls: s32[5]:[0, ...],
            steps: zero!<(bool, u3)[4]>(), butterfly: zero!<Butterfly>(), block: s32[8]:[0, ...], result7: s32:0,
            valids: u7:0, ptr: u6:0,
            // END-CORE
        }
    }

    fn next(self) {
        let (tok, c, valid) = recv_non_blocking(join(), self.coefs, zero!<Coefs<W>>());
        let (_, _, start) = recv_non_blocking(join(), self.img_start, ());
        // BEGIN-CORE
        let (i0, operands, products, muls, steps, butterfly, block, result7, valids, ptr) = (
            read(self.i0), read(self.operands), read(self.products), read(self.muls), read(self.steps),
            read(self.butterfly), read(self.block), read(self.result7), read(self.valids), read(self.ptr),
        );
        let d = map(c.data, widen<W>);
        write(self.i0, match c.idx { u3:0 => d[0] + d[2], u3:2 => d[0] - d[2], _ => i0 });
        write(self.operands, operands_at(operands, c.idx, d, i0));
        write(self.products, map(operands, product));
        write(self.muls, products);
        write(self.steps, [(valid, c.idx), steps[0], steps[1], steps[2]]);
        write(self.butterfly, butterfly_at(butterfly, steps[2].1, muls));

        let o = butterfly;
        let (c3, c6, c7) = (steps[3] == (true, u3:3), steps[3] == (true, u3:6), steps[3] == (true, u3:7));
        let next_block =
            update(outputs<OUT_SHIFT>(block, c3, u3:3, o.t3, o.t4), !c3 ++ u3:0, (o.t0 + o.t7) >> OUT_SHIFT);
        let next_block = update(next_block, !c6 ++ u3:7, result7);
        let next_block = outputs<OUT_SHIFT>(outputs<OUT_SHIFT>(next_block, c7, u3:1, o.t1, o.v6), c7, u3:2, o.t2, o.v5);
        write(self.block, next_block);
        write(self.result7, if c3 { (o.t0 - o.t7) >> OUT_SHIFT } else { result7 });

        let out_valid = valids[6+:bool];
        write(self.valids, if start { u7:0 } else { valids[0:6] ++ (steps[3].0 as u1) });
        write(self.ptr, if start { u6:0 } else if out_valid { ptr + u6:1 } else { ptr });
        let data = block[ptr[0:3]];
        let idx = if TRANSPOSED { ptr[0:3] ++ ptr[3:6] } else { ptr };
        // END-CORE
        send_if(tok, self.results, out_valid, Sample { data, idx });
    }
}
// END-COMPONENT

// The host's two modules.
pub proc jpeg_idct_x {}

impl jpeg_idct_x {
    fn new(coefs: chan<Coefs<16>> in, img_start: chan<()> in, results: chan<Sample> out) -> Self {
        Idct<u32:16, u32:11, false>::new(coefs, img_start, results).spawn();
        Self {}
    }

    fn next(self) {}
}

pub proc jpeg_idct_y {}

impl jpeg_idct_y {
    fn new(coefs: chan<Coefs<32>> in, img_start: chan<()> in, results: chan<Sample> out) -> Self {
        Idct<u32:32, u32:15, true>::new(coefs, img_start, results).spawn();
        Self {}
    }

    fn next(self) {}
}
