# core_jpeg's entropy decoding in PyMTL3: the bit buffer (jpeg_bitbuffer), the standard Huffman tables (jpeg_dht, in
# the host's configuration, SUPPORT_WRITABLE_DHT = 0), and the block decoder (jpeg_mcu_proc, with jpeg_mcu_id). The
# links between them, and to the dequantizer (jpeg_dqt.py), are PyMTL3 interfaces, one class per link whose
# construct() parameter picks the side (the producer's ports are the consumer's flipped), so each link is one `//=`.
# Behavior and registers are the SV reference's (../systemverilog/), as its headers describe them; reset (and an image
# start) clears only control state.
# BEGIN-COMPONENT
from pymtl3 import (Bits1, Bits3, Bits5, Bits8, Bits16, Component, InPort, Interface, OutPort, Wire, bitstruct,
                    concat, connect, trunc, update, update_ff, zext)

from jpeg_output import BlockId

# BEGIN-CORE
MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = range(4)  # img_mode_i.
Y, CB, CR, EOI = range(4)  # Block kinds (EOI: the blocks after an image's last).


# BEGIN-STITCH
def ports(producer):  # Out and In from the producer's side.
    return (OutPort, InPort) if producer else (InPort, OutPort)


class BitsIfc(Interface):  # The scan's next 32 bits (the first in bit 31), and the bits consumed (when valid).
    def construct(s, producer):
        Out, In = ports(producer)
        s.valid = Out()
        s.data = Out(32)
        s.pop = In(6)


class LookupIfc(Interface):  # A Huffman lookup, and its result a cycle later.
    def construct(s, producer):
        Out, In = ports(producer)
        s.req = Out()
        s.sel = Out(2)  # The table: {chrominance, AC} (not "table", an SV keyword).
        s.code = Out(16)  # The next 16 bits of the scan.
        s.valid = In()
        s.width = In(5)  # The matching code's length (0 if none matches),
        s.symbol = In(8)  # and its symbol.


class CoeffIfc(Interface):  # Coefficients, and whether a block may start.
    def construct(s, producer):
        Out, In = ports(producer)
        s.valid = Out()
        s.data = Out(16)
        s.idx = Out(6)  # Its position in zig-zag order,
        s.id = Out(BlockId)  # of this block.
        s.eob = Out()  # The block ends (with or without a coefficient).
        s.blk_space = In()


class BitBuffer(Component):
    def construct(s):
        s.flush_i = InPort()  # (An image start: empties the buffer.)
        s.in_valid_i = InPort()
        s.in_data_i = InPort(8)
        s.in_last_i = InPort()  # The scan has ended (with no byte).
        s.in_accept_o = OutPort()
        s.out = BitsIfc(producer=True)
        # END-STITCH

        # An eight-byte circular buffer. Output is valid with at least 32 bits buffered, or any after the scan's end.
        s.ram = [Wire(8) for _ in range(8)]
        s.wr_ptr = Wire(6)  # In bits: byte [3:6], bit [0:3].
        s.rd_ptr = Wire(6)
        s.count = Wire(7)  # Bits buffered.
        s.drain = Wire()  # The scan has ended.
        s.push = Wire()
        s.pop = Wire()

        @update
        def status():
            s.in_accept_o @= s.count <= 56
            s.out.valid @= (s.count >= 32) | s.drain & (s.count != 0)
            s.push @= s.in_valid_i & s.in_accept_o
            s.pop @= s.out.valid & (s.out.pop != 0)

        @update_ff
        def buffer():
            if s.reset | s.flush_i:
                s.wr_ptr <<= 0
                s.rd_ptr <<= 0
                s.count <<= 0
                s.drain <<= 0
            else:
                if s.push:
                    s.ram[s.wr_ptr[3:6]] <<= s.in_data_i
                    s.wr_ptr <<= s.wr_ptr + 8
                if s.pop:
                    s.rd_ptr <<= s.rd_ptr + s.out.pop
                if s.push | s.pop:
                    s.count <<= s.count + (8 if s.push else 0) - (zext(s.out.pop, 7) if s.pop else 0)
                if s.in_last_i:
                    s.drain <<= 1

        # The five bytes from the read pointer's, shifted to its bit.
        s.aligned = Wire(40)

        @update
        def align():
            a = s.rd_ptr[3:6]
            window = concat(s.ram[a], s.ram[a + 1], s.ram[a + 2], s.ram[a + 3], s.ram[a + 4])
            s.aligned @= window << zext(s.rd_ptr[0:3], 40)

        s.out.data //= s.aligned[8:40]


# A Huffman table's codes (T.81 Annex C), built at elaboration from BITS, the number of codes of each length 1-16, and
# HUFFVAL, the symbols in code order: the symbols take consecutive codes of each length in turn, and each length's
# first code is the previous length's next one, doubled. In the AC tables, the symbols of the 16-bit codes aren't
# listed: they're every other run/size symbol (a run of zeros [4:8] and a coefficient's size 1-10), in increasing
# order. Each code is a (width, code, symbol).
def huffman_codes(bits, huffval):
    symbols = list(huffval)
    symbols += [v for v in range(256) if 1 <= v % 16 <= 10 and v not in symbols][:sum(bits) - len(symbols)]
    codes, code = [], 0
    for width, n in enumerate(bits, 1):
        codes += [(width, code + j) for j in range(n)]
        code = (code + n) << 1
    return [(width, code, symbol) for (width, code), symbol in zip(codes, symbols)]


# The tables (T.81 K.3-K.6): luminance DC, luminance AC, chrominance DC, chrominance AC, in LookupIfc.sel order.
TABLES = [
    ((0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0), bytes.fromhex("00 01 02 03 04 05 06 07 08 09 0A 0B")),
    ((0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125),
     bytes.fromhex("01 02 03 00 04 11 05 12 21 31 41 06 13 51 61 07 22 71 14 32 81 91 A1 08 23 42 B1 C1 15 52 D1 F0"
                   " 24 33 62 72 82")),
    ((0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0), bytes.fromhex("00 01 02 03 04 05 06 07 08 09 0A 0B")),
    ((0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119),
     bytes.fromhex("00 01 02 03 11 04 05 21 31 06 12 41 51 07 61 71 13 22 32 81 08 14 42 91 A1 B1 C1 09 23 33 52 F0"
                   " 15 62 72 D1 0A 16 24 34 E1 25 F1")),
]


@bitstruct
class Code:  # A code, left-aligned in 16 bits, with a mask of its width.
    mask: Bits16
    code: Bits16
    width: Bits5
    symbol: Bits8


# A lookup compares the next 16 bits with every code (they're prefix-free, so at most one matches). The codes are
# constant wires: PyMTL3 translation takes constant scalars from Python, but not constant lists.
# BEGIN-STITCH
class HuffmanTable(Component):
    def construct(s, bits, huffval):
        s.code_i = InPort(16)
        s.width_o = OutPort(5)
        s.symbol_o = OutPort(8)
        # END-STITCH
        codes = huffman_codes(bits, huffval)
        n = len(codes)
        s.codes = [Wire(Code) for _ in codes]
        for wire, (width, code, symbol) in zip(s.codes, codes):
            wire //= Code(0xFFFF0000 >> width & 0xFFFF, code << 16 - width, width, symbol)

        @update
        def lookup():
            s.width_o @= 0
            s.symbol_o @= 0
            for i in range(n):
                if s.code_i & s.codes[i].mask == s.codes[i].code:
                    s.width_o @= s.codes[i].width
                    s.symbol_o @= s.codes[i].symbol


# BEGIN-STITCH
class Dht(Component):
    def construct(s):
        s.lookup = LookupIfc(producer=False)
        s.tables = [HuffmanTable(bits, huffval) for bits, huffval in TABLES]
        for table in s.tables:
            table.code_i //= s.lookup.code
        # END-STITCH

        @update_ff
        def respond():
            s.lookup.valid <<= 0 if s.reset else s.lookup.req
            if s.lookup.req:
                s.lookup.width <<= s.tables[s.lookup.sel].width_o
                s.lookup.symbol <<= s.tables[s.lookup.sel].symbol_o


# The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
# Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
# row's last MCU, for which it reports an end-of-image (EOI) block.
# BEGIN-STITCH
class McuId(Component):
    def construct(s):
        s.img_start_i = InPort()
        s.img_end_i = InPort()
        s.img_width_i = InPort(16)
        s.img_mode_i = InPort(2)
        s.start_of_block_i = InPort()
        s.end_of_block_i = InPort()
        s.block_id_o = OutPort(BlockId)  # Position in blocks.
        s.end_of_image_o = OutPort()
        # END-STITCH

        # The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
        s.kind = Wire(2)
        s.mcu_idx = Wire(3)

        @update_ff
        def sequence_kind():
            if s.reset | s.img_start_i:
                s.kind <<= Y
                s.mcu_idx <<= 0
            elif s.start_of_block_i & s.end_of_image_o:
                s.kind <<= EOI
                s.mcu_idx <<= 0
            elif s.img_mode_i == MONOCHROME:
                s.kind <<= Y
            elif (s.img_mode_i == YCBCR_444) & s.end_of_block_i:
                s.kind <<= Y if s.kind == CR else s.kind + 1
            elif (s.img_mode_i == YCBCR_420) & s.end_of_block_i:
                s.mcu_idx <<= 0 if s.mcu_idx == 5 else s.mcu_idx + 1
                s.kind <<= CB if s.mcu_idx == 3 else CR if s.mcu_idx == 4 else Y

        # The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block);
        # 4:2:0 places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the
        # MCU row, four per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block
        # row (in 4:2:0, as the last MCU's Cr block starts).
        s.block_x = Wire(16)
        s.block_y = Wire(16)
        s.y_count = Wire(16)
        s.mcu_row = Wire(16)
        s.blocks_x = Wire(16)  # Blocks across.
        s.next_x = Wire(16)
        s.y_next = Wire(16)
        s.row_end = Wire()
        s.mcu_row_end = Wire()

        @update
        def steps():
            s.blocks_x @= (s.img_width_i + 7) >> 3
            s.next_x @= s.block_x + 1
            s.y_next @= s.y_count + 1
            s.row_end @= s.next_x == s.blocks_x
            s.mcu_row_end @= s.y_next == s.blocks_x << 1

        @update_ff
        def position():
            if s.reset | s.img_start_i:
                s.block_x <<= 0
                s.block_y <<= 0
                s.y_count <<= 0
                s.mcu_row <<= 0
                s.end_of_image_o <<= 0
            elif s.end_of_block_i & ((s.img_mode_i == MONOCHROME) | (s.img_mode_i == YCBCR_444) & (s.kind == CR)):
                s.block_x <<= 0 if s.row_end else s.next_x
                if s.row_end:
                    s.block_y <<= s.block_y + 1
                if s.img_end_i & s.row_end:
                    s.end_of_image_o <<= 1
            elif s.start_of_block_i & (s.img_mode_i == YCBCR_420) & (s.kind == Y):
                s.block_x <<= zext(concat(s.y_count[2:16], Bits1(0)), 16) + zext(s.mcu_idx[0], 16)
                s.block_y <<= s.mcu_row + zext(s.mcu_idx[1], 16)
                if s.mcu_idx < 4:
                    s.y_count <<= 0 if s.mcu_row_end else s.y_next
                    if s.mcu_row_end:
                        s.mcu_row <<= s.mcu_row + 2
            elif s.start_of_block_i & (s.img_mode_i == YCBCR_420) & (s.kind == CR) & s.img_end_i & s.row_end:
                s.end_of_image_o <<= 1

        s.block_id_o.kind //= s.kind
        s.block_id_o.y //= s.block_y[0:14]
        s.block_id_o.x //= s.block_x


# Huffman decoding of the scan, block by block, from the bit buffer. A block starts when the dequantizer has space for
# it; then for each code: fetch (the bit buffer's next 32 bits), look the code up in its table (Dht, a cycle), and
# output its coefficient, popping the code and the coefficient's bits. The first code is the DC difference from the
# component's previous DC; the rest are AC coefficients after runs of zeros, to the end of the block. McuId gives
# each block's id; after the image's last block, end-of-image blocks follow.
IDLE, FETCH, LOOKUP, OUTPUT, END_BLOCK, END_IMAGE = (Bits3(x) for x in range(6))


# BEGIN-STITCH
class McuProc(Component):
    def construct(s):
        s.img_start_i = InPort()
        s.img_end_i = InPort()
        s.img_width_i = InPort(16)
        s.img_mode_i = InPort(2)
        s.bits = BitsIfc(producer=False)
        s.lookup = LookupIfc(producer=True)
        s.out = CoeffIfc(producer=True)
        # END-STITCH

        s.state = Wire(3)
        s.start = Wire()  # A block starts.
        s.first = Wire()  # Its first code (the DC's) is next.
        s.coeff_idx = Wire(7)  # The next coefficient's (64 at the block's end; at most 79).
        s.kind = Wire(2)  # Y, Cb, Cr or end of image.

        # BEGIN-STITCH
        s.id = McuId()
        for name in "img_start_i", "img_end_i", "img_width_i", "img_mode_i":
            connect(getattr(s.id, name), getattr(s, name))
        s.id.start_of_block_i //= s.start
        s.id.end_of_block_i //= lambda: s.state == END_BLOCK
        s.id.block_id_o //= s.out.id
        # END-STITCH
        s.kind //= s.out.id.kind

        # The sequence: a block's codes, or after the image's last block, end-of-image blocks (until the image ends).
        @update
        def starts():
            s.start @= (s.state == IDLE) & s.out.blk_space & (s.id.end_of_image_o | s.bits.valid)

        @update_ff
        def control():
            if s.reset | s.img_start_i:
                s.state <<= IDLE
            elif s.state == IDLE:
                if s.start:
                    s.state <<= END_IMAGE if s.id.end_of_image_o else FETCH
            elif s.state == FETCH:
                if s.coeff_idx >= 63:
                    s.state <<= END_BLOCK
                elif s.bits.valid:
                    s.state <<= LOOKUP
            elif s.state == LOOKUP:
                if s.lookup.valid:
                    s.state <<= OUTPUT
            elif s.state == OUTPUT:
                s.state <<= FETCH
            elif s.state == END_BLOCK:
                s.state <<= IDLE
            elif s.state == END_IMAGE:
                if ~s.img_end_i:
                    s.state <<= IDLE
            if s.reset | (s.state == IDLE):
                s.first <<= 1
            elif s.state == OUTPUT:
                s.first <<= 0

        # The lookup: the code's length and symbol (run of zeros [4:8], coefficient size in bits [0:4]), and the 16
        # bits after the code.
        s.width = Wire(5)
        s.symbol = Wire(8)
        s.rest = Wire(16)
        s.size = Wire(4)

        @update_ff
        def lookup_result():
            if (s.state == LOOKUP) & s.lookup.valid:
                s.width <<= s.lookup.width
                s.symbol <<= s.lookup.symbol
                s.rest <<= trunc(s.bits.data >> zext(16 - s.lookup.width, 32), 16)

        @update
        def requests():
            s.size @= s.symbol[0:4]
            s.lookup.req @= (s.state == FETCH) & s.bits.valid
            s.lookup.sel @= concat(s.kind != Y, ~s.first)
            s.lookup.code @= s.bits.data[16:32]
            s.bits.pop @= zext(s.width, 6) + zext(s.size, 6) if s.state == OUTPUT else 0

        # The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative); a
        # DC coefficient's added to its component's previous DC (reset at each image's start). (The previous DCs are
        # three wires, not a list: Yosys infers a list written in @update_ff as a memory, as toolchains/pymtl3 says.)
        s.coeff = Wire(16)
        s.dc = Wire(16)
        s.dc_y, s.dc_cb, s.dc_cr = Wire(16), Wire(16), Wire(16)
        s.dc_pred = Wire(16)
        s.bits_v = Wire(16)  # The coefficient's bits.
        s.value = Wire(16)

        @update
        def extend():
            s.bits_v @= s.rest >> zext(16 - zext(s.size, 5), 16)
            s.value @= s.bits_v
            if (s.size != 0) & ~s.bits_v[s.size - 1]:
                s.value @= s.bits_v - (Bits16(1) << zext(s.size, 16)) + 1
            s.dc_pred @= s.dc_y if s.kind == Y else s.dc_cb if s.kind == CB else s.dc_cr
            if s.coeff_idx == 0:
                s.value @= s.value + s.dc_pred

        @update_ff
        def coefficient():
            if s.state == OUTPUT:
                s.coeff <<= s.value
                if s.coeff_idx == 0:
                    s.dc <<= s.value
            if s.img_start_i:
                s.dc_y <<= 0
                s.dc_cb <<= 0
                s.dc_cr <<= 0
            elif (s.state == END_BLOCK) & (s.kind == Y):
                s.dc_y <<= s.dc
            elif (s.state == END_BLOCK) & (s.kind == CB):
                s.dc_cb <<= s.dc
            elif (s.state == END_BLOCK) & (s.kind == CR):
                s.dc_cr <<= s.dc

        # The coefficient index: a step per code after the DC's, plus an AC code's run of zeros (ZRL, F0: 15 and its
        # own step), or to 64 at an end of block (EOB, 00).
        @update_ff
        def index():
            if s.reset | s.img_start_i | (s.state == END_BLOCK):
                s.coeff_idx <<= 0
            elif (s.state == FETCH) & ~s.first & s.bits.valid:
                s.coeff_idx <<= s.coeff_idx + 1
            elif (s.state == OUTPUT) & (s.coeff_idx != 0):
                s.coeff_idx <<= 64 if s.symbol == 0 else s.coeff_idx + zext(s.symbol[4:8], 7)

        # Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
        s.push = Wire()

        @update_ff
        def pushes():
            s.push <<= 0 if s.reset else (s.state == OUTPUT) | (s.state == END_IMAGE)

        @update
        def outputs():
            s.out.valid @= s.push & (s.coeff_idx < 64)
            s.out.eob @= (s.state == END_BLOCK) | (s.state == END_IMAGE) & s.push

        s.out.data //= s.coeff
        s.out.idx //= s.coeff_idx[0:6]
# END-CORE
# END-COMPONENT
