# core_jpeg's jpeg_output (../SPEC.md) in MyHDL: the decoder's output stage. The 2-D IDCT's samples (each block's 64
# in column order, with the block's id: its kind and position) are written by position into three block buffers, Y,
# Cb and Cr (block_buffer: a RAM, a level count and a one-sample output stage), and each Y block's id into a FIFO.
# Once a block is buffered in all three (4:2:0: a whole MCU), its pixels are read out one per cycle in raster order
# (in 4:2:0, each chroma sample for a 2x2 of pixels), converted to RGB and registered as the output, with their
# coordinates from the id. The two sub-blocks are @block functions specialized by Python arguments (block count,
# chroma); MyHDL flattens them into one Verilog module. Behavior is the original's, quirks included (noted
# "Original:"); reset clears only control state.
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, concat, intbv, modbv

# BEGIN-CORE
MONOCHROME, YCBCR_444, YCBCR_420, UNSUPPORTED = range(4)  # img_mode_i.
Y, CB, CR, EOI = range(4)  # A block id's kind (EOI: the blocks after an image's last).


def word():  # A sample: 32-bit two's complement.
    return Signal(intbv(0, min=-2**31, max=2**31))


# BEGIN-STITCH
@block
def saturate(v, q):  # q: v clamped to 0-255.
    # END-STITCH
    @always_comb
    def clamp():
        if v < 0:
            q.next = 0
        elif v > 255:
            q.next = 255
        else:
            q.next = v[8:]
    # BEGIN-STITCH
    return clamp
    # END-STITCH


# A block buffer: a RAM of `blocks` 64-sample blocks, each sample written at its position in the block that the write
# count has reached, and read out in order (raster order; for 4:2:0 chroma, an MCU's pixels in turn) through an
# output stage: the RAM's registered read and a skid register, which keeps a sample offered but not taken.
# BEGIN-STITCH
@block
def block_buffer(clk, rst, flush, upsample, push, push_idx, push_data, pop, data, level, blocks, chroma=False):
    # upsample: 4:2:0 chroma read order (and level in pixels). data: the next sample (or, if there's none, the RAM's
    # last read). level: samples written and not yet popped (4:2:0 chroma: pixels, four per sample).
    # END-STITCH
    aw = (blocks * 64).bit_length() - 1
    ram = [word() for _ in range(blocks * 64)]
    wr_ptr, rd_ptr = Signal(modbv(0)[aw:]), Signal(modbv(0)[aw:])
    rd_data, skid_data = word(), word()
    rd_valid, skid, valid = Signal(bool(0)), Signal(bool(0)), Signal(bool(0))
    taken, read_ok, advance = Signal(bool(0)), Signal(bool(0)), Signal(bool(0))
    added = Signal(intbv(0)[3:])

    # A read is taken (the address advances) when there's a sample to read and the output stage is free or being
    # popped. (Original: a chroma buffer reads while its level counts more than one sample, including the one in its
    # output stage; the Y buffer while its write count is ahead of its reads.)
    @always_comb
    def handshake():
        taken.next = pop and valid
        added.next = 0
        if push:
            added.next = 4 if upsample else 1
        read_ok.next = level > 1 if chroma else wr_ptr != rd_ptr
        advance.next = read_ok and (not valid or pop)

    # 4:2:0 chroma: pixel p of an MCU (in Y block p[7:6], row p[5:3], column p[2:0]) reads row {p[7], p[5:4]} and
    # column {p[6], p[2:1]} of the chroma block in slot `mcu`, which advances every 256 pixels. up_addr holds the next
    # read's position. (Original: a flush doesn't clear it, so an image's first read can use the last's.)
    pix, next_pix = Signal(modbv(0)[8:]), Signal(modbv(0)[8:])
    mcu = Signal(modbv(0)[aw - 6:])
    up_addr = Signal(intbv(0)[6:])
    next_up_addr = ConcatSignal(next_pix(7), next_pix(6, 4), next_pix(6), next_pix(3, 1))
    rd_addr = Signal(intbv(0)[aw:])
    wr_addr = ConcatSignal(wr_ptr(aw, 6), push_idx)

    @always_comb
    def address():
        next_pix.next = pix + 1
        rd_addr.next = concat(mcu, up_addr) if upsample else rd_ptr

    # The level (32 bits, as the original's, since after an image's last pixel a 4:2:0 chroma level grows unbounded),
    # the pointers and the output stage's valids.
    @always_seq(clk.posedge, reset=rst)
    def control():
        if flush:
            level.next = 0
            wr_ptr.next = 0
            rd_ptr.next = 0
            pix.next = 0
            mcu.next = 0
            rd_valid.next = 0
            skid.next = 0
        else:
            if push or taken:
                level.next = level + added - taken
            if push:
                wr_ptr.next = wr_ptr + 1
            if advance:
                rd_ptr.next = rd_ptr + 1
                pix.next = next_pix
                if pix == 255:
                    mcu.next = mcu + 1
            rd_valid.next = advance
            skid.next = valid and not pop

    @always_seq(clk.posedge, reset=rst)
    def chroma_order():
        if advance:
            up_addr.next = next_up_addr

    # The RAM: written whenever a sample comes (a flush doesn't stop it), and read every cycle, registered. (Original:
    # the read isn't held, and a pop with no sample shows it.) The skid register takes a read sample that isn't
    # popped and holds it until it is.
    @always(clk.posedge)
    def storage():
        if push:
            ram[wr_addr].next = push_data
        rd_data.next = ram[rd_addr]
        if rd_valid and not skid and not pop:
            skid_data.next = rd_data

    @always_comb
    def output():
        valid.next = rd_valid or skid
        data.next = skid_data if skid else rd_data
    # BEGIN-STITCH
    return handshake, address, control, chroma_order, storage, output
    # END-STITCH


# A FIFO of `depth` values (pushes when full are dropped), its head readable even when empty.
# BEGIN-LIBRARY
@block
def fifo(clk, rst, flush, push, din, pop, valid, dout, depth=8):
    mem = [Signal(intbv(0)[len(din):]) for _ in range(depth)]
    wr_ptr, rd_ptr = Signal(modbv(0, min=0, max=depth)), Signal(modbv(0, min=0, max=depth))
    count = Signal(intbv(0, min=0, max=depth + 1))
    pushed, popped = Signal(bool(0)), Signal(bool(0))

    @always_comb
    def status():
        pushed.next = push and count != depth
        popped.next = pop and count != 0
        valid.next = count != 0
        dout.next = mem[rd_ptr]

    @always_seq(clk.posedge, reset=rst)
    def pointers():
        if flush:
            wr_ptr.next = 0
            rd_ptr.next = 0
            count.next = 0
        else:
            if pushed:
                wr_ptr.next = wr_ptr + 1
            if popped:
                rd_ptr.next = rd_ptr + 1
            if pushed and not popped:
                count.next = count + 1
            elif popped and not pushed:
                count.next = count - 1

    @always(clk.posedge)  # (Not @always_seq, which would reset the memory.)
    def write():
        if pushed and not (rst or flush):
            mem[wr_ptr].next = din
    return status, pointers, write
# END-LIBRARY
# END-CORE


@block
def jpeg_output(clk_i, rst_i, img_start_i, img_end_i, img_width_i, img_height_i, img_mode_i, inport_valid_i,
                inport_data_i, inport_idx_i, inport_id_i, outport_accept_i, inport_accept_o, outport_valid_o,
                outport_width_o, outport_height_o, outport_pixel_x_o, outport_pixel_y_o, outport_pixel_r_o,
                outport_pixel_g_o, outport_pixel_b_o, idle_o):
    # (inport_data_i is signed: the samples are.)
    # BEGIN-CORE
    # Samples go to their kind's buffer, end-of-image blocks' to all three; each Y block's id, with its first sample,
    # to the FIFO.
    in_kind = inport_id_i(32, 30)
    push_y, push_cb, push_cr, push_id, upsample = (Signal(bool(0)) for _ in range(5))
    pop, pop_id = Signal(bool(0)), Signal(bool(0))

    @always_comb
    def route():
        push_y.next = inport_valid_i and (in_kind == Y or in_kind == EOI)
        push_cb.next = inport_valid_i and (in_kind == CB or in_kind == EOI)
        push_cr.next = inport_valid_i and (in_kind == CR or in_kind == EOI)
        push_id.next = inport_valid_i and (in_kind == Y or in_kind == EOI) and inport_idx_i == 0
        upsample.next = img_mode_i == YCBCR_420

    # BEGIN-STITCH
    y_data, cb_data, cr_data = word(), word(), word()
    y_level, cb_level, cr_level = (Signal(modbv(0)[32:]) for _ in range(3))
    id_valid = Signal(bool(0))
    head = Signal(intbv(0)[32:])  # The oldest Y block's id: the one being output.
    y_buf = block_buffer(clk_i, rst_i, img_start_i, False, push_y, inport_idx_i, inport_data_i, pop, y_data, y_level,
                         blocks=8)
    cb_buf = block_buffer(clk_i, rst_i, img_start_i, upsample, push_cb, inport_idx_i, inport_data_i, pop, cb_data,
                          cb_level, blocks=4, chroma=True)
    cr_buf = block_buffer(clk_i, rst_i, img_start_i, upsample, push_cr, inport_idx_i, inport_data_i, pop, cr_data,
                          cr_level, blocks=4, chroma=True)
    ids = fifo(clk_i, rst_i, img_start_i, push_id, inport_id_i, pop_id, id_valid, head)
    # END-STITCH
    kind, block_y, block_x = head(32, 30), head(29, 16), head(13, 0)  # (Positions in blocks, cut to 13 bits.)

    # Blocks are taken while there's room for two more Y blocks and a chroma block's worth of 4:2:0 pixels, and
    # always once idle. (Original: the Cr level stands for both chroma buffers'.)
    @always_comb
    def accept():
        inport_accept_o.next = y_level <= 384 and cr_level <= 128 or idle_o

    # Read-out: a block's 64 pixels (pix), one per cycle that the output register is free, from when it's buffered
    # (4:2:0: its whole MCU, for the first of the MCU's four Y blocks, counted by quad). (Original: an unsupported
    # mode waits as 4:2:0 does.)
    active = Signal(bool(0))
    pix = Signal(modbv(0)[6:])
    quad = Signal(modbv(0)[2:])

    @always_comb
    def popping():
        pop.next = active and (not outport_valid_o or outport_accept_i)
        pop_id.next = active and (not outport_valid_o or outport_accept_i) and pix == 63

    @always_seq(clk_i.posedge, reset=rst_i)
    def read_out():
        if img_start_i:
            active.next = 0
            pix.next = 0
            quad.next = 0
        elif not active:
            if img_mode_i == MONOCHROME:
                active.next = y_level >= 64
            elif img_mode_i == YCBCR_444:
                active.next = y_level >= 64 and cb_level >= 64 and cr_level >= 64
            else:
                active.next = quad != 0 or y_level >= 256 and cb_level >= 256 and cr_level >= 256
        elif pop:
            pix.next = pix + 1
            if pix == 63:
                active.next = 0
                if upsample:
                    quad.next = quad + 1

    # Color conversion (JFIF YCbCr to RGB, coefficients in 1/4096ths; samples are centered on 0), saturated.
    luma, r, g, b = word(), word(), word(), word()
    # BEGIN-STITCH
    r8, g8, b8 = (Signal(intbv(0)[8:]) for _ in range(3))
    saturated = [saturate(v, q) for v, q in ((r, r8), (g, g8), (b, b8))]
    # END-STITCH

    @always_comb
    def centered():
        luma.next = 128 + y_data

    @always_comb
    def color():
        if img_mode_i == MONOCHROME:
            r.next = luma
            g.next = luma
            b.next = luma
        else:
            r.next = luma + (cr_data * 5743 >> 12)  # 1.402 Cr
            g.next = luma - (cb_data * 1410 >> 12) - (cr_data * 2925 >> 12)  # 0.34414 Cb, 0.71414 Cr
            b.next = luma + (cb_data * 7258 >> 12)  # 1.772 Cb

    # The output pixel, registered as it's popped, at its block's position x 8 plus its column and row,
    # valid unless it's an end-of-image block's.
    @always_seq(clk_i.posedge, reset=rst_i)
    def output_valid():
        if not outport_valid_o or outport_accept_i:
            outport_valid_o.next = active and kind != EOI

    @always(clk_i.posedge)
    def output_pixel():
        if pop:
            outport_pixel_x_o.next = concat(block_x, pix[3:])
            outport_pixel_y_o.next = concat(block_y, pix[6:3])
            outport_pixel_r_o.next = r8
            outport_pixel_g_o.next = g8
            outport_pixel_b_o.next = b8

    # Idle from reset, and from when an end-of-image block is the oldest, until the next image.
    @always(clk_i.posedge)
    def idle():
        if rst_i:
            idle_o.next = 1
        elif img_start_i:
            idle_o.next = 0
        elif id_valid and kind == EOI:
            idle_o.next = 1
    # END-CORE

    @always_comb
    def image_size():
        outport_width_o.next = img_width_i
        outport_height_o.next = img_height_i

    return (route, y_buf, cb_buf, cr_buf, ids, accept, popping, read_out, centered, color, saturated, output_valid,
            output_pixel, idle, image_size)
# END-COMPONENT


if __name__ == "__main__":
    bit = lambda: Signal(bool(0))
    bits = lambda width: Signal(intbv(0)[width:])
    jpeg_output(bit(), ResetSignal(0, active=1, isasync=False), bit(), bit(), bits(16), bits(16), bits(2), bit(),
                word(), bits(6), bits(32), bit(), bit(), bit(), bits(16), bits(16), bits(16), bits(16), bits(8),
                bits(8), bits(8), bit()).convert(hdl="Verilog", path=sys.argv[1], testbench=False)
