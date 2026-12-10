// core_jpeg's jpeg_dqt: the quantization tables (DQT segments' bodies, written into a 4 x 64-byte RAM) and a
// two-stage pipeline that dequantizes each coefficient (times its table's entry, read from the RAM in the first
// stage) and moves it from zig-zag order to its row-major position in the block. A state struct, its step function
// and its outputs' functions of the state (jpeg_core.x says why).
// BEGIN-COMPONENT
import jpeg_mcu_proc;

// BEGIN-CORE
// Zig-zag order (T.81 Figure 5): the k-th coefficient's row-major position is ZIGZAG[k]. The scan runs along the
// anti-diagonals (row + column = d), down-left on odd ones and up-right on even ones.
fn zigzag() -> u6[64] {
    let (zz, _) = for (d, (zz, k)): (u32, (u6[64], u32)) in u32:0..u32:15 {
        for (i, (zz, k)): (u32, (u6[64], u32)) in u32:0..u32:8 {
            if d >= i && d - i < u32:8 {
                (update(zz, k, if d[0+:u1] { i * u32:8 + d - i } else { (d - i) * u32:8 + i } as u6), k + u32:1)
            } else {
                (zz, k)
            }
        }((zz, k))
    }((u6[64]:[0, ...], u32:0));
    zz
}

const ZIGZAG = zigzag();

pub struct Dqt {
    // The tables: a segment's bytes are numbered from its first table's number (0xFF), as the original does, so that
    // a second table in the same segment overwrites the first's.
    dqt: u8[256],
    cfg_idx: u8,
    cfg_table: u2,
    // Stage 1: the coefficient, and its table's entry; stage 2: the dequantized coefficient at its position.
    stage1: jpeg_mcu_proc::Coefficient,
    entry1: u8,
    stage2: jpeg_mcu_proc::Coefficient,
}

pub const DQT = Dqt { cfg_idx: u8:0xFF, ..zero!<Dqt>() };

// The dequantized coefficient stream (its eob delayed with it).
// BEGIN-STITCH
pub fn coefficient(d: Dqt) -> jpeg_mcu_proc::Coefficient {
    // END-STITCH
    d.stage2
}

// A block may start: the IDCT can take it (outport_accept) and no block end is in flight.
// BEGIN-STITCH
pub fn blk_space(d: Dqt, outport_accept: bool) -> bool {
    // END-STITCH
    outport_accept && !d.stage1.eob && !d.stage2.eob
}

// BEGIN-STITCH
pub fn dqt_next(d: Dqt, img_start: bool, table_y: u2, table_cb: u2, table_cr: u2, cfg_valid: bool, cfg_data: u8,
                cfg_last: bool, c: jpeg_mcu_proc::Coefficient) -> Dqt {
    // END-STITCH
    let cfg_write = cfg_valid && d.cfg_idx != u8:0xFF;
    // The coefficient's table, by its block's kind: Y, Cb or Cr (end-of-image blocks use table 0).
    let table = match c.id[30:32] { u2:0 => table_y, u2:1 => table_cb, u2:2 => table_cr, _ => u2:0 };
    let first = d.stage1;
    Dqt {
        dqt: update(d.dqt, !cfg_write ++ d.cfg_table ++ d.cfg_idx[0:6], cfg_data),  // (Write enable: jpeg_core.x.)
        cfg_idx: if !cfg_valid { d.cfg_idx } else if cfg_last { u8:0xFF } else { d.cfg_idx + u8:1 },
        cfg_table: if cfg_valid && d.cfg_idx == u8:0xFF { cfg_data[0:2] } else { d.cfg_table },
        // The valids are dropped at an image start; the data are loaded with a valid coefficient.
        stage1: jpeg_mcu_proc::Coefficient {
            valid: c.valid && !img_start, eob: c.eob, ..if c.valid { c } else { first }
        },
        entry1: if c.valid { d.dqt[table ++ c.idx] } else { d.entry1 },
        stage2: if first.valid {
            jpeg_mcu_proc::Coefficient {
                valid: !img_start, data: first.data * d.entry1 as u16, idx: ZIGZAG[first.idx], ..first
            }
        } else {
            jpeg_mcu_proc::Coefficient { valid: false, eob: first.eob, ..d.stage2 }
        },
    }
}
// END-CORE
// END-COMPONENT
