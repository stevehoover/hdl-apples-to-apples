# core_jpeg's entropy decoding (../SPEC.md), new in the decoder, as @block functions: the bit buffer (bit_buffer,
# jpeg_bitbuffer), the standard Huffman tables (jpeg_dht with SUPPORT_WRITABLE_DHT = 0, its codes generated in Python
# from T.81 Annex K's BITS and HUFFVAL at elaboration), and the block-by-block decoding of the scan (mcu_proc,
# jpeg_mcu_proc, with mcu_id, jpeg_mcu_id, for each block's kind and position). Reset (and an image start) clears only
# control state: those registers are in @always_seq generators (which reset all they drive), data registers in
# @always ones.

# BEGIN-COMPONENT
from myhdl import Signal, always, always_comb, always_seq, block, concat, enum, intbv, modbv

from jpeg_output import CB, CR, EOI, MONOCHROME, Y, YCBCR_420, YCBCR_444


# The scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any bit position: the decoder
# consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid with at least 32 bits
# buffered, or any after the scan's end.
# BEGIN-CORE
# BEGIN-STITCH
@block
def bit_buffer(clk, rst, flush, in_valid, in_data, in_last, pop_bits, in_accept, out_valid, out_data):
    # flush: empties the buffer. in_last: the scan has ended (with no byte). pop_bits: bits consumed (when valid).
    # out_data: the next 32 bits, the first in bit 31.
    # END-STITCH
    ram = [Signal(intbv(0)[8:]) for _ in range(8)]
    wr_ptr, rd_ptr = Signal(modbv(0)[6:]), Signal(modbv(0)[6:])  # In bits: byte [6:3], bit [3:].
    count = Signal(modbv(0)[7:])  # Bits buffered.
    drain = Signal(bool(0))  # The scan has ended.
    push, pop = Signal(bool(0)), Signal(bool(0))
    added, removed = Signal(intbv(0)[4:]), Signal(intbv(0)[6:])

    @always_comb
    def status():
        in_accept.next = count <= 56
        out_valid.next = count >= 32 or drain and count != 0

    @always_comb
    def handshake():
        push.next = in_valid and in_accept
        pop.next = out_valid and pop_bits != 0

    @always_comb
    def amounts():
        added.next = 8 if push else 0
        removed.next = pop_bits if pop else 0

    @always(clk.posedge)
    def update():
        if rst or flush:
            wr_ptr.next = 0
            rd_ptr.next = 0
            count.next = 0
            drain.next = 0
        else:
            if push:
                ram[wr_ptr[6:3]].next = in_data
                wr_ptr.next = wr_ptr + 8
            if pop:
                rd_ptr.next = rd_ptr + pop_bits
            if push or pop:
                count.next = count + added - removed
            if in_last:
                drain.next = 1

    # The five bytes from the read pointer's, shifted to its bit.
    @always_comb
    def window():
        bits = modbv(0)[40:]
        for k in range(5):
            bits[:] = bits << 8 | ram[(rd_ptr[6:3] + k) % 8]
        bits[:] = bits << rd_ptr[3:]
        out_data.next = bits[40:8]
    # BEGIN-STITCH
    return status, handshake, amounts, update, window
    # END-STITCH


# The standard tables (T.81 K.3-K.6), in lookup order: BITS, the number of codes of each length 1-16, and HUFFVAL,
# the symbols in code order. In the AC tables, the symbols of the 16-bit codes are left out: they're every other
# run/size symbol (a run of zeros in [8:4], a coefficient's size 1-10 in [4:]), in increasing order.
TABLES = [
    ([0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0], range(12)),  # Luminance DC.
    ([0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125],  # Luminance AC.
     bytes.fromhex("01 02 03 00 04 11 05 12 21 31 41 06 13 51 61 07 22 71 14 32 81 91 A1 08 23 42 B1 C1 15 52 D1 F0"
                   "24 33 62 72 82")),
    ([0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0], range(12)),  # Chrominance DC.
    ([0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119],  # Chrominance AC.
     bytes.fromhex("00 01 02 03 11 04 05 21 31 06 12 41 51 07 61 71 13 22 32 81 08 14 42 91 A1 B1 C1 09 23 33 52 F0"
                   "15 62 72 D1 0A 16 24 34 E1 25 F1")),
]


# A table's codes (T.81 Annex C), as (length, code, symbol): the symbols, in HUFFVAL's order, take consecutive codes of
# each length in turn, and each length's first code is the previous length's next one, doubled.
def codes(bits, huffval):
    symbols = iter([*huffval, *(s for s in range(256) if 1 <= s % 16 <= 10 and s not in huffval)])
    code = 0
    for length, count in enumerate(bits, 1):
        for _ in range(count):
            yield length, code, next(symbols)
            code += 1
        code <<= 1


# The four tables' codes, built at elaboration as constants {table [31:29], length [29:24], code [24:8], symbol [8:]},
# and a lookup registered for a cycle: it compares the table and the next 16 bits with every code (they're prefix-free,
# so at most one matches). (The original's DHT configuration port only accepts and ignores DHT segments here, so it's
# left out: jpeg_core accepts them itself.)
ENTRIES = tuple(t << 29 | length << 24 | code << 8 | symbol
                for t, (bits, huffval) in enumerate(TABLES) for length, code, symbol in codes(bits, huffval))


# BEGIN-STITCH
@block
def jpeg_dht(clk, rst, req, table_id, code_in, valid, width, value):
    # table_id: luminance DC, luminance AC, chrominance DC, chrominance AC. code_in: the next 16 bits of the scan.
    # valid, width, value: the request's result, a cycle later (width: the matching code's length, 0 if none).
    # END-STITCH
    found_width, found_value = Signal(intbv(0)[5:]), Signal(intbv(0)[8:])

    @always_comb
    def lookup():
        found_width.next = 0
        found_value.next = 0
        entry = intbv(0)[31:]
        for i in range(len(ENTRIES)):
            entry[:] = ENTRIES[i]  # (A tuple of ints is only convertible indexed as a whole right-hand side.)
            if entry[31:29] == table_id and code_in >> (16 - entry[29:24]) == entry[24:8]:
                found_width.next = entry[29:24]
                found_value.next = entry[8:]

    @always_seq(clk.posedge, reset=rst)
    def result_valid():
        valid.next = req

    @always(clk.posedge)
    def result():
        if req:
            width.next = found_width
            value.next = found_value
    # BEGIN-STITCH
    return lookup, result_valid, result
    # END-STITCH


# The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
# Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
# row's last MCU, for which it reports an end-of-image (EOI) block.
# BEGIN-STITCH
@block
def mcu_id(clk, rst, img_start, img_end, img_width, img_mode, start, end, block_id, end_of_image):
    # start, end: a block starts, ends. block_id: {kind, row [13:0], column [15:0]} (in blocks).
    # END-STITCH
    # The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
    kind = Signal(intbv(Y)[2:])
    mcu_idx = Signal(intbv(0)[3:])

    @always_seq(clk.posedge, reset=rst)
    def kinds():
        if img_start:
            kind.next = Y
            mcu_idx.next = 0
        elif start and end_of_image:
            kind.next = EOI
            mcu_idx.next = 0
        elif img_mode == MONOCHROME:
            kind.next = Y
        elif img_mode == YCBCR_444 and end:
            kind.next = Y if kind == CR else kind + 1
        elif img_mode == YCBCR_420 and end:
            mcu_idx.next = 0 if mcu_idx == 5 else mcu_idx + 1
            kind.next = CB if mcu_idx == 3 else CR if mcu_idx == 4 else Y

    # The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block); 4:2:0
    # places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU row, four
    # per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row (in 4:2:0,
    # as the last MCU's Cr block starts).
    block_x, block_y, y_count, mcu_row = (Signal(modbv(0)[16:]) for _ in range(4))
    width7, next_x, y_next = (Signal(modbv(0)[16:]) for _ in range(3))  # (16-bit sums, wrapping as SV's.)
    row_end, mcu_row_end = Signal(bool(0)), Signal(bool(0))

    @always_comb
    def sums():
        width7.next = img_width + 7
        next_x.next = block_x + 1
        y_next.next = y_count + 1

    @always_comb
    def ends():  # (Blocks across: width7 >> 3.)
        row_end.next = next_x == width7 >> 3
        mcu_row_end.next = y_next == 2 * (width7 >> 3)
        block_id.next = concat(kind, block_y[14:], block_x)

    @always_seq(clk.posedge, reset=rst)
    def position():
        if img_start:
            block_x.next = 0
            block_y.next = 0
            y_count.next = 0
            mcu_row.next = 0
            end_of_image.next = 0
        elif end and (img_mode == MONOCHROME or img_mode == YCBCR_444 and kind == CR):
            block_x.next = 0 if row_end else next_x
            if row_end:
                block_y.next = block_y + 1
            if img_end and row_end:
                end_of_image.next = 1
        elif start and img_mode == YCBCR_420 and kind == Y:
            block_x.next = concat(y_count[16:2], mcu_idx[0])
            block_y.next = mcu_row + mcu_idx[1]
            if mcu_idx < 4:
                y_count.next = 0 if mcu_row_end else y_next
                if mcu_row_end:
                    mcu_row.next = mcu_row + 2
        elif start and img_mode == YCBCR_420 and kind == CR and img_end and row_end:
            end_of_image.next = 1
    # BEGIN-STITCH
    return kinds, sums, ends, position
    # END-STITCH


# Huffman decoding of the scan, block by block, from the bit buffer. A block starts when the dequantizer has space for
# it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its table (jpeg_dht, a cycle),
# and output its coefficient, popping the code and the coefficient's bits. The first code is the DC difference from
# the component's previous DC; the rest are AC coefficients after runs of zeros, to the end of the block. mcu_id gives
# each block's id; after the image's last block, end-of-image blocks follow.
State = enum('IDLE', 'FETCH', 'LOOKUP', 'OUTPUT', 'END_BLOCK', 'END_IMAGE')


# BEGIN-STITCH
@block
def mcu_proc(clk, rst, img_start, img_end, img_width, img_mode, in_valid, in_data, lookup_valid, lookup_width,
             lookup_value, blk_space, pop_bits, lookup_req, lookup_table, lookup_input, out_valid, out_data, out_idx,
             out_id, out_eob):
    # in_data: the bit buffer's next 32 bits; pop_bits: bits consumed. lookup_table: {chrominance, AC}. out_data: a
    # coefficient (two's complement), at its position in zig-zag order (out_idx), of block out_id. out_eob: the block ends.
    # END-STITCH
    state = Signal(State.IDLE)
    first = Signal(bool(1))  # The block's first code (the DC's) is next.
    coeff_idx = Signal(intbv(0)[7:])  # The next coefficient's (64 at the block's end; at most 79).
    push = Signal(bool(0))  # Output.
    # The lookup: the code's length and symbol (run of zeros [8:4], coefficient size in bits [4:]), and the 16 bits
    # after the code.
    width, symbol = Signal(intbv(0)[5:]), Signal(intbv(0)[8:])
    rest = Signal(modbv(0)[16:])
    size = symbol(4, 0)

    # BEGIN-STITCH
    start, end_block, end_of_image = Signal(bool(0)), Signal(bool(0)), Signal(bool(0))
    ids = mcu_id(clk, rst, img_start, img_end, img_width, img_mode, start, end_block, out_id, end_of_image)

    @always_comb
    def block_end():
        end_block.next = state == State.END_BLOCK
    # END-STITCH
    kind = out_id(32, 30)  # Y, Cb, Cr or end of image.

    # The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
    @always_comb
    def starts():
        start.next = state == State.IDLE and blk_space and (end_of_image or in_valid)

    @always_seq(clk.posedge, reset=rst)
    def control():
        if img_start:
            state.next = State.IDLE
        elif state == State.IDLE:
            if start:
                state.next = State.END_IMAGE if end_of_image else State.FETCH
        elif state == State.FETCH:
            if coeff_idx >= 63:
                state.next = State.END_BLOCK
            elif in_valid:
                state.next = State.LOOKUP
        elif state == State.LOOKUP:
            if lookup_valid:
                state.next = State.OUTPUT
        elif state == State.OUTPUT:
            state.next = State.FETCH
        elif state == State.END_BLOCK:
            state.next = State.IDLE
        elif state == State.END_IMAGE:
            if not img_end:
                state.next = State.IDLE
        if state == State.IDLE:
            first.next = 1
        elif state == State.OUTPUT:
            first.next = 0
        # The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its
        # own step), or to 64 at an end of block (EOB, 00).
        if img_start or state == State.END_BLOCK:
            coeff_idx.next = 0
        elif state == State.FETCH and not first and in_valid:
            coeff_idx.next = coeff_idx + 1
        elif state == State.OUTPUT and coeff_idx != 0:
            coeff_idx.next = 64 if symbol == 0x00 else coeff_idx + symbol[8:4]
        # Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
        push.next = state == State.OUTPUT or state == State.END_IMAGE

    @always(clk.posedge)
    def code():
        if state == State.LOOKUP and lookup_valid:
            width.next = lookup_width
            symbol.next = lookup_value
            rest.next = in_data >> (16 - lookup_width)

    @always_comb
    def lookup():
        lookup_req.next = state == State.FETCH and in_valid
        lookup_table.next = concat(kind != Y, not first)
        lookup_input.next = in_data[32:16]
        pop_bits.next = width + size if state == State.OUTPUT else 0

    # The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a DC
    # coefficient's added to its component's previous DC (cleared at each image's start).
    v, extended, value = Signal(intbv(0)[16:]), Signal(modbv(0)[16:]), Signal(modbv(0)[16:])
    dc = Signal(modbv(0)[16:])
    dc_pred = [Signal(modbv(0)[16:]) for _ in range(3)]

    @always_comb
    def bits():
        v.next = rest >> (16 - size)

    @always_comb
    def extend():
        if size != 0 and not v[size - 1]:
            extended.next = v - (1 << size) + 1
        else:
            extended.next = v

    @always_comb
    def predict():
        value.next = extended + dc_pred[kind] if coeff_idx == 0 else extended

    @always(clk.posedge)
    def coefficient():
        if state == State.OUTPUT:
            out_data.next = value
        if state == State.OUTPUT and coeff_idx == 0:
            dc.next = value
        if img_start:
            for k in range(3):
                dc_pred[k].next = 0
        elif state == State.END_BLOCK:
            dc_pred[kind].next = dc

    @always_comb
    def outputs():
        out_valid.next = push and coeff_idx < 64
        out_idx.next = coeff_idx[6:]
        out_eob.next = state == State.END_BLOCK or state == State.END_IMAGE and push
    # BEGIN-STITCH
    return ids, block_end, starts, control, code, lookup, bits, extend, predict, coefficient, outputs
    # END-STITCH
# END-CORE
# END-COMPONENT
