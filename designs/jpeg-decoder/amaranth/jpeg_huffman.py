# core_jpeg's entropy decoding (../SPEC.md), new in the decoder: the bit buffer (BitBuffer, jpeg_bitbuffer), the
# standard Huffman tables (Dht, jpeg_dht with SUPPORT_WRITABLE_DHT = 0: generated here from T.81 Annex K's BITS and
# HUFFVAL at elaboration, each table a m.Switch of wildcard code patterns), and the block-by-block decoding of the scan
# (McuProc, jpeg_mcu_proc, with McuId, jpeg_mcu_id, for each block's kind and position). The three interfaces between
# them and the dequantizer (Bits, Lookup, Coeffs) are wiring.Signatures, so the top joins each pair with one
# wiring.connect. Reset (and an image start) clears only control state; data registers are reset_less, with their
# own Signals where they drive a signature member (members can't be reset_less).

# BEGIN-COMPONENT
from amaranth import Array, Cat, Module, Mux, ResetInserter, ResetSignal, Signal
from amaranth.lib import enum, wiring
from amaranth.lib.wiring import In, Out

from jpeg_output import BlockId, Kind, Mode

# BEGIN-CORE
# BEGIN-STITCH
Bits = wiring.Signature({"valid": Out(1), "data": Out(32), "pop": In(6)})  # The scan's next 32 bits; bits consumed.
Lookup = wiring.Signature({
    "req": Out(1), "table": Out(2), "input": Out(16),  # Table: {chrominance, AC}; the next 16 bits.
    "valid": In(1), "width": In(5), "value": In(8),  # A cycle later: the code's length (0: none) and symbol.
})
Coeffs = wiring.Signature({  # Coefficients by zig-zag position, and their block's end (with or without one).
    "valid": Out(1), "data": Out(16), "idx": Out(6), "id": Out(BlockId), "eob": Out(1),
    "space": In(1),  # A block may start.
})


# The scan's bytes into an eight-byte circular buffer, and its next 32 bits out, from any bit position: the decoder
# consumes a Huffman code and its coefficient's bits (up to 31) at once. Output is valid with at least 32 bits
# buffered, or any after the scan's end.
class BitBuffer(wiring.Component):
    flush: In(1)  # Empties the buffer.
    in_valid: In(1)
    in_data: In(8)
    in_last: In(1)  # The scan has ended (with no byte).
    in_accept: Out(1)
    out: Out(Bits)

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        ram = Array(Signal(8, reset_less=True, name=f"ram{i}") for i in range(8))
        wr_ptr, rd_ptr = Signal(6), Signal(6)  # In bits: byte [3:6], bit [:3].
        count = Signal(7)  # Bits buffered.
        drain = Signal()  # The scan has ended.
        push = self.in_valid & self.in_accept
        pop = self.out.valid & (self.out.pop != 0)
        m.d.comb += [self.in_accept.eq(count <= 56), self.out.valid.eq((count >= 32) | drain & (count != 0))]
        with m.If(self.flush | ResetSignal()):  # (Reset too, so that it doesn't write the RAM, as SV doesn't.)
            m.d.sync += [wr_ptr.eq(0), rd_ptr.eq(0), count.eq(0), drain.eq(0)]
        with m.Else():
            with m.If(push):
                m.d.sync += [ram[wr_ptr[3:]].eq(self.in_data), wr_ptr.eq(wr_ptr + 8)]
            with m.If(pop):
                m.d.sync += rd_ptr.eq(rd_ptr + self.out.pop)
            with m.If(push | pop):
                m.d.sync += count.eq(count + Mux(push, 8, 0) - Mux(pop, self.out.pop, 0))
            with m.If(self.in_last):
                m.d.sync += drain.eq(1)

        # The five bytes from the read pointer's (the first in the top bits), shifted to its bit.
        window = Cat(ram[(rd_ptr[3:] + k)[:3]] for k in reversed(range(5)))
        m.d.comb += self.out.data.eq((window << rd_ptr[:3])[8:40])
        return m


# The standard tables (T.81 K.3-K.6), in lookup order: BITS, the number of codes of each length 1-16, and HUFFVAL,
# the symbols in code order. In the AC tables, the symbols of the 16-bit codes are left out: they're every other
# run/size symbol (a run of zeros in [4:8], a coefficient's size 1-10 in [:4]), in increasing order.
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


def codes(bits, huffval):
    """A table's codes (T.81 Annex C), as (length, code, symbol): the symbols, in order, take consecutive codes of
    each length in turn, and each length's first code is the previous length's next one, doubled."""
    symbols = iter([*huffval, *(s for s in range(256) if 1 <= s % 16 <= 10 and s not in huffval)])
    code = 0
    for length, count in enumerate(bits, 1):
        for _ in range(count):
            yield length, code, next(symbols)
            code += 1
        code <<= 1


# BEGIN-STITCH
class Dht(wiring.Component):
    """The four standard tables, and a lookup registered for a cycle."""
    lookup: In(Lookup)

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        # The table's code matching the input's leading bits (they're prefix-free, so at most one does).
        width, value = Signal(5), Signal(8)
        with m.Switch(Cat(self.lookup.input, self.lookup.table)):
            for table, (bits, huffval) in enumerate(TABLES):
                for length, code, symbol in codes(bits, huffval):
                    with m.Case(f"{table:02b} {code:0{length}b}{'-' * (16 - length)}"):
                        m.d.comb += [width.eq(length), value.eq(symbol)]
        width_q, value_q = Signal(5, reset_less=True), Signal(8, reset_less=True)
        m.d.sync += self.lookup.valid.eq(self.lookup.req)
        with m.If(self.lookup.req):
            m.d.sync += [width_q.eq(width), value_q.eq(value)]
        # BEGIN-STITCH
        m.d.comb += [self.lookup.width.eq(width_q), self.lookup.value.eq(value_q)]
        # END-STITCH
        return m


# The kind (Y, Cb, Cr) and position of each block, in the scan's order of blocks within MCUs (monochrome: Y; 4:4:4:
# Y Cb Cr; 4:2:0: four Y blocks, a 2x2 square, then Cb and Cr), and the end of the image: the block after the last
# row's last MCU, for which it reports an end-of-image (EOI) block. (An image start resets it: ResetInserter.)
# BEGIN-STITCH
class McuId(wiring.Component):
    img_end: In(1)
    img_width: In(16)
    img_mode: In(Mode)
    start_of_block: In(1)
    end_of_block: In(1)
    block_id: Out(BlockId)
    end_of_image: Out(1)

    def elaborate(self, platform):
        m = Module()
        # END-STITCH
        mode, start, end = self.img_mode, self.start_of_block, self.end_of_block

        # The block's kind, and in 4:2:0 its index in the MCU (0-3: Y, 4: Cb, 5: Cr).
        kind = Signal(Kind)
        mcu_idx = Signal(3)
        with m.If(start & self.end_of_image):
            m.d.sync += [kind.eq(Kind.EOI), mcu_idx.eq(0)]
        with m.Elif(mode == Mode.MONOCHROME):
            m.d.sync += kind.eq(Kind.Y)
        with m.Elif((mode == Mode.YCBCR_444) & end):
            m.d.sync += kind.eq(Mux(kind == Kind.CR, Kind.Y, kind.as_value() + 1))
        with m.Elif((mode == Mode.YCBCR_420) & end):
            m.d.sync += [mcu_idx.eq(Mux(mcu_idx == 5, 0, mcu_idx + 1)),
                         kind.eq(Mux(mcu_idx == 3, Kind.CB, Mux(mcu_idx == 4, Kind.CR, Kind.Y)))]

        # The block's position. Monochrome and 4:4:4 step a block at a time (at the end of an MCU's last block);
        # 4:2:0 places each Y block in its MCU's 2x2 square as it starts, from y_count (the Y blocks started in the MCU
        # row, four per MCU) and mcu_row (the MCU row's top block row). The image ends at the end of the last block row
        # (in 4:2:0, as the last MCU's Cr block starts).
        block_x, block_y, y_count, mcu_row = (Signal(16, name=n) for n in ("block_x", "block_y", "y_count", "mcu_row"))
        blocks_x = (self.img_width + 7)[:16] >> 3  # Blocks across.
        next_x, y_next = (block_x + 1)[:16], (y_count + 1)[:16]
        row_end, mcu_row_end = next_x == blocks_x, y_next == 2 * blocks_x
        with m.If(end & ((mode == Mode.MONOCHROME) | (mode == Mode.YCBCR_444) & (kind == Kind.CR))):
            m.d.sync += block_x.eq(Mux(row_end, 0, next_x))
            with m.If(row_end):
                m.d.sync += block_y.eq(block_y + 1)
            with m.If(self.img_end & row_end):
                m.d.sync += self.end_of_image.eq(1)
        with m.Elif(start & (mode == Mode.YCBCR_420) & (kind == Kind.Y)):
            m.d.sync += [block_x.eq(Cat(mcu_idx[0], y_count[2:])), block_y.eq(mcu_row + mcu_idx[1])]
            with m.If(mcu_idx < 4):
                m.d.sync += y_count.eq(Mux(mcu_row_end, 0, y_next))
                with m.If(mcu_row_end):
                    m.d.sync += mcu_row.eq(mcu_row + 2)
        with m.Elif(start & (mode == Mode.YCBCR_420) & (kind == Kind.CR) & self.img_end & row_end):
            m.d.sync += self.end_of_image.eq(1)
        m.d.comb += self.block_id.eq(Cat(block_x, block_y[:14], kind))
        return m


class State(enum.Enum):
    IDLE = 0
    FETCH = 1  # The bit buffer's next 32 bits.
    LOOKUP = 2  # The code's table lookup (a cycle).
    OUTPUT = 3  # Its coefficient (output the next cycle), popping the code and the coefficient's bits.
    END_BLOCK = 4
    END_IMAGE = 5  # An end-of-image block.


# Huffman decoding of the scan, block by block, from the bit buffer. A block starts when the dequantizer has space
# for it; then for each code: fetch, look up, output. The first code is the DC difference from the component's
# previous DC; the rest are AC coefficients after runs of zeros, to the end of the block. McuId gives each block's
# id; after the image's last block, end-of-image blocks follow (until the image ends).
# BEGIN-STITCH
class McuProc(wiring.Component):
    img_start: In(1)
    img_end: In(1)
    img_width: In(16)
    img_mode: In(Mode)
    bits: In(Bits)
    lookup: Out(Lookup)
    coeffs: Out(Coeffs)

    def elaborate(self, platform):
        m = Module()
        m.submodules.id = mcu_id = ResetInserter(self.img_start)(McuId())
        m.d.comb += [mcu_id.img_end.eq(self.img_end), mcu_id.img_width.eq(self.img_width),
                     mcu_id.img_mode.eq(self.img_mode), self.coeffs.id.eq(mcu_id.block_id)]
        # END-STITCH
        bits, kind = self.bits, mcu_id.block_id.kind
        state = Signal(State)
        first = Signal(init=1)  # The block's first code (the DC's) is next.
        coeff_idx = Signal(7)  # The next coefficient's (64 at the block's end; at most 79).
        width, symbol = Signal(5, reset_less=True), Signal(8, reset_less=True)  # The code's length and symbol,
        rest = Signal(16, reset_less=True)  # and the 16 bits after it.
        size = symbol[:4]  # The coefficient's, in bits.
        start = (state == State.IDLE) & self.coeffs.space & (mcu_id.end_of_image | bits.valid)
        # BEGIN-STITCH
        m.d.comb += [mcu_id.start_of_block.eq(start), mcu_id.end_of_block.eq(state == State.END_BLOCK)]
        # END-STITCH
        m.d.comb += [self.lookup.req.eq((state == State.FETCH) & bits.valid),
                     self.lookup.table.eq(Cat(~first, kind != Kind.Y)), self.lookup.input.eq(bits.data[16:]),
                     bits.pop.eq(Mux(state == State.OUTPUT, width + size, 0))]

        # The coefficient: its size's bits, sign-extended as T.81 F.2.2.1's EXTEND does (a leading 0 is negative);
        # a DC coefficient's added to its component's previous DC (cleared at each image's start).
        coeff, dc = Signal(16, reset_less=True), Signal(16, reset_less=True)
        dc_pred = Array(Signal(16, reset_less=True, name=f"dc_pred{k}") for k in range(3))
        v = (rest << size)[16:]
        extended = Mux((size != 0) & ~rest[15], v - (1 << size) + 1, v)
        value = (extended + Mux(coeff_idx == 0, dc_pred[kind.as_value()], 0))[:16]

        with m.Switch(state):
            with m.Case(State.IDLE):
                m.d.sync += first.eq(1)
                with m.If(start):
                    m.d.sync += state.eq(Mux(mcu_id.end_of_image, State.END_IMAGE, State.FETCH))
            with m.Case(State.FETCH):
                with m.If(coeff_idx >= 63):
                    m.d.sync += state.eq(State.END_BLOCK)
                with m.Elif(bits.valid):
                    m.d.sync += state.eq(State.LOOKUP)
                with m.If(~first & bits.valid):  # A step per AC code.
                    m.d.sync += coeff_idx.eq(coeff_idx + 1)
            with m.Case(State.LOOKUP):
                with m.If(self.lookup.valid):
                    m.d.sync += [state.eq(State.OUTPUT), width.eq(self.lookup.width), symbol.eq(self.lookup.value),
                                 rest.eq((bits.data << self.lookup.width)[16:32])]
            with m.Case(State.OUTPUT):
                m.d.sync += [state.eq(State.FETCH), first.eq(0), coeff.eq(value)]
                with m.If(coeff_idx == 0):
                    m.d.sync += dc.eq(value)
                with m.Else():  # An AC code's run of zeros (ZRL, F0: 15 more), or to 64 at an end of block (EOB, 00).
                    m.d.sync += coeff_idx.eq(Mux(symbol == 0x00, 64, coeff_idx + symbol[4:]))
            with m.Case(State.END_BLOCK):
                m.d.sync += [state.eq(State.IDLE), coeff_idx.eq(0), dc_pred[kind.as_value()].eq(dc)]
            with m.Case(State.END_IMAGE):
                with m.If(~self.img_end):
                    m.d.sync += state.eq(State.IDLE)
        with m.If(self.img_start):
            m.d.sync += [state.eq(State.IDLE), coeff_idx.eq(0), *(pred.eq(0) for pred in dc_pred)]

        # Output, the cycle after OUTPUT (an EOB code's: not valid), or each cycle of an end-of-image block.
        push = Signal()
        m.d.sync += push.eq((state == State.OUTPUT) | (state == State.END_IMAGE))
        m.d.comb += [self.coeffs.valid.eq(push & (coeff_idx < 64)), self.coeffs.data.eq(coeff),
                     self.coeffs.idx.eq(coeff_idx[:6]),
                     self.coeffs.eob.eq((state == State.END_BLOCK) | (state == State.END_IMAGE) & push)]
        # END-CORE
        return m
# END-COMPONENT
