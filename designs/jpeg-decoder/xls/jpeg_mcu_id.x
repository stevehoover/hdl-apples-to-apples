// core_jpeg's jpeg_mcu_id: the kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within
// MCUs (monochrome: Y; 4:4:4: Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image:
// the block after the last row's last MCU, for which it reports an end-of-image (EOI) block. A state struct and its
// step function (jpeg_core.x says why).
// BEGIN-COMPONENT
// BEGIN-CORE
enum Mode : u2 { MONOCHROME = 0, YCBCR_444 = 1, YCBCR_420 = 2, UNSUPPORTED = 3 }

pub enum Kind : u2 { Y = 0, CB = 1, CR = 2, EOI = 3 }

pub struct McuId {
    kind: Kind,
    mcu_idx: u3,  // 4:2:0: the block's index in the MCU (0-3: Y, 4: Cb, 5: Cr).
    // The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
    // places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row,
    // four per MCU) and mcu_row (the MCU row's top block row).
    block_x: u16,
    block_y: u16,
    y_count: u16,
    mcu_row: u16,
    end_of_image: bool,
}

// {kind, row [16:30], column [0:16]} (in blocks).
// BEGIN-STITCH
pub fn block_id(m: McuId) -> u32 {
    // END-STITCH
    m.kind as u2 ++ m.block_y[0:14] ++ m.block_x
}

// The ids after a cycle, at a block's start or end. The image ends at the end of the last block row (in 4:2:0, as the
// last MCU's Cr block starts).
// BEGIN-STITCH
pub fn mcu_id_next(m: McuId, img_start: bool, img_end: bool, img_width: u16, img_mode: u2, start_of_block: bool,
                   end_of_block: bool) -> McuId {
    // END-STITCH
    let mode = img_mode as Mode;
    let (kind, mcu_idx) = if img_start {
        (Kind::Y, u3:0)
    } else if start_of_block && m.end_of_image {
        (Kind::EOI, u3:0)
    } else if mode == Mode::MONOCHROME {
        (Kind::Y, m.mcu_idx)
    } else if mode == Mode::YCBCR_444 && end_of_block {
        (if m.kind == Kind::CR { Kind::Y } else { (m.kind as u2 + u2:1) as Kind }, m.mcu_idx)
    } else if mode == Mode::YCBCR_420 && end_of_block {
        (
            match m.mcu_idx { u3:3 => Kind::CB, u3:4 => Kind::CR, _ => Kind::Y },
            if m.mcu_idx == u3:5 { u3:0 } else { m.mcu_idx + u3:1 },
        )
    } else {
        (m.kind, m.mcu_idx)
    };

    let blocks_x = (img_width + u16:7) >> 3;  // Blocks across.
    let next_x = m.block_x + u16:1;
    let y_next = m.y_count + u16:1;
    let row_end = next_x == blocks_x;
    let mcu_row_end = y_next == blocks_x << 1;
    let ids = McuId { kind, mcu_idx, ..m };
    if img_start {
        McuId { block_x: u16:0, block_y: u16:0, y_count: u16:0, mcu_row: u16:0, end_of_image: false, ..ids }
    } else if end_of_block && (mode == Mode::MONOCHROME || mode == Mode::YCBCR_444 && m.kind == Kind::CR) {
        McuId {
            block_x: if row_end { u16:0 } else { next_x },
            block_y: if row_end { m.block_y + u16:1 } else { m.block_y },
            end_of_image: if img_end && row_end { true } else { m.end_of_image },
            ..ids
        }
    } else if start_of_block && mode == Mode::YCBCR_420 && m.kind == Kind::Y {
        let y_block = m.mcu_idx < u3:4;
        McuId {
            block_x: (m.y_count[2:16] ++ u1:0) as u16 + m.mcu_idx[0+:u1] as u16,
            block_y: m.mcu_row + (m.mcu_idx[1+:u1] as u16),
            y_count: if !y_block { m.y_count } else if mcu_row_end { u16:0 } else { y_next },
            mcu_row: if y_block && mcu_row_end { m.mcu_row + u16:2 } else { m.mcu_row },
            ..ids
        }
    } else if start_of_block && mode == Mode::YCBCR_420 && m.kind == Kind::CR && img_end && row_end {
        McuId { end_of_image: true, ..ids }
    } else {
        ids
    }
}
// END-CORE
// END-COMPONENT
