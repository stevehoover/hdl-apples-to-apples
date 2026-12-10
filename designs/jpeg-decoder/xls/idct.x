// core_jpeg's 1-D IDCT: the jpeg-idct design's Idct proc (../../jpeg-idct/xls/jpeg_idct.x, whose header describes it),
// by way of jpeg-idct2d's copy (../../jpeg-idct2d/xls/idct.x: Sample parametric in its data's width), copied as a team
// reuses its own modules, and adapted to compose in one proc (jpeg_core.x says why): the proc's members are the state
// struct Idct, its activation the step function idct_next<OUT_SHIFT>, and its send the function result<TRANSPOSED>, of
// the state alone. jpeg_idct.x uses it for rows and for columns. The logic is unchanged but for one detail: the
// coefficients come straight from the buffer, where a channel's non-blocking receive gave zeros when nothing was sent
// (as in the SystemVerilog design; the results don't depend on them). Its interface is stitching here (METRICS.md
// "Code tiers").
// BEGIN-COMPONENT
// BEGIN-CORE
// cos(k pi / 16) x 4096.
const C1 = s32:4017;
const C2 = s32:3784;
const C3 = s32:3406;
const C4 = s32:2896;
const C5 = s32:2276;
const C6 = s32:1567;
const C7 = s32:799;

// BEGIN-STITCH
// One cycle's input: four of a row's coefficients and the row's step (0-7).
pub struct Coefs<W: u32> { idx: u3, data: sN[W][4] }

// One result of a row, and its index in the block.
pub struct Sample<W: u32> { data: sN[W], idx: u6 }

// END-STITCH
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

// Results i and 7 - i, if c: (a + b) and (a - b), descaled. (Each result is written at one step, its index out of
// range at the others, so that its register keeps a write enable: jpeg_core.x.)
fn outputs<SHIFT: u32>(block: s32[8], c: bool, i: u3, a: s32, b: s32) -> s32[8] {
    update(update(block, !c ++ i, (a + b) >> SHIFT), !c ++ (u3:7 - i), (a - b) >> SHIFT)
}

pub struct Idct {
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
}

// BEGIN-STITCH
pub fn idct_next<OUT_SHIFT: u32, W: u32>(s: Idct, start: bool, valid: bool, c: Coefs<W>) -> Idct {
    // END-STITCH
    let d = map(c.data, widen<W>);
    let o = s.butterfly;
    let (c3, c6, c7) = (s.steps[3] == (true, u3:3), s.steps[3] == (true, u3:6), s.steps[3] == (true, u3:7));
    let block = update(outputs<OUT_SHIFT>(s.block, c3, u3:3, o.t3, o.t4), !c3 ++ u3:0, (o.t0 + o.t7) >> OUT_SHIFT);
    let block = update(block, !c6 ++ u3:7, s.result7);
    let block = outputs<OUT_SHIFT>(outputs<OUT_SHIFT>(block, c7, u3:1, o.t1, o.v6), c7, u3:2, o.t2, o.v5);
    let result7 = if c3 { (o.t0 - o.t7) >> OUT_SHIFT } else { s.result7 };
    Idct {
        i0: match c.idx { u3:0 => d[0] + d[2], u3:2 => d[0] - d[2], _ => s.i0 },
        operands: operands_at(s.operands, c.idx, d, s.i0),
        products: map(s.operands, product),
        muls: s.products,
        steps: [(valid, c.idx), s.steps[0], s.steps[1], s.steps[2]],
        butterfly: butterfly_at(o, s.steps[2].1, s.muls),
        block, result7,
        valids: if start { u7:0 } else { s.valids[0:6] ++ (s.steps[3].0 as u1) },
        ptr: if start { u6:0 } else if s.valids[6+:bool] { s.ptr + u6:1 } else { s.ptr },
    }
}

// The result emitted this cycle, if valid.
// BEGIN-STITCH
pub fn result<TRANSPOSED: bool>(s: Idct) -> (bool, Sample<32>) {
    // END-STITCH
    let idx = if TRANSPOSED { s.ptr[0:3] ++ s.ptr[3:6] } else { s.ptr };
    (s.valids[6+:bool], Sample<32> { data: s.block[s.ptr[0:3]], idx })
}
// END-CORE
// END-COMPONENT
