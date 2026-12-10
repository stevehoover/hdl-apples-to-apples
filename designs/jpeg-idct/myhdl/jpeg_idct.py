# core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), in MyHDL, from one block. A MyHDL block is
# generic in its ports' widths (they're the signals' it's converted with) and takes Python values as elaboration
# parameters, and conversion names the module: so jpeg_idct's data inputs are signed and as wide as the signals given
# (sign-extending into the 32-bit datapath), out_shift is a Python int in `>>`, and transposed chooses, at
# elaboration, the output index's signal (the counter, or a shadow ConcatSignal of its swapped halves). __main__
# converts it twice, with each module's port signals and parameters, to two specialized modules. The datapath's
# 32-bit wraparound (../SPEC.md "Equivalence") is modbv's: the products by 181 and the output sums are wires
# (wrapping modbv signals), before the division and shift.
import math
import sys

from myhdl import ResetSignal

# BEGIN-COMPONENT
from myhdl import ConcatSignal, Signal, always, always_comb, always_seq, block, concat, intbv, modbv

# BEGIN-CORE
C1, C2, C3, C4, C5, C6, C7 = (round(4096 * math.cos(k * math.pi / 16)) for k in range(1, 8))  # cos(k pi/16) x4096
R2 = round(256 / math.sqrt(2))  # 1/sqrt(2) x256


def word():  # A datapath signal: 32-bit two's complement, wrapping.
    return Signal(modbv(0, min=-2**31, max=2**31))


@block
def multiplier(clk, a, b, q):  # q = a * b, two cycles later.
    p = word()

    @always(clk.posedge)
    def pipeline():
        p.next = a * b
        q.next = p
    return pipeline


@block
def butterfly(a, b, sum_, dif):  # a + b and a - b (wrapping).
    @always_comb
    def add():
        sum_.next = a + b
        dif.next = a - b
    return add
# END-CORE


@block
def jpeg_idct(clk_i, rst_i, img_start_i, img_end_i, inport_valid_i, inport_data0_i, inport_data1_i, inport_data2_i,
              inport_data3_i, inport_idx_i, outport_valid_o, outport_data_o, outport_idx_o, out_shift, transposed):
    """The 8-point 1-D IDCT of rows of coefficients, four per cycle over eight cycles, results shifted right by
    out_shift, and the output index optionally transposed (column-major)."""
    # BEGIN-CORE
    d0, d1, d2, d3 = inport_data0_i, inport_data1_i, inport_data2_i, inport_data3_i
    # The index and valid, pipelined alongside the data (stages 1-4).
    valid1, valid2, valid3, valid4 = (Signal(bool(0)) for _ in range(4))
    idx1, idx2, idx3, idx4 = (Signal(intbv(0)[3:]) for _ in range(4))

    @always_seq(clk_i.posedge, reset=rst_i)
    def stages():
        valid1.next = inport_valid_i
        valid2.next = valid1
        valid3.next = valid2
        valid4.next = valid3

    @always(clk_i.posedge)
    def indices():
        idx1.next = inport_idx_i
        idx2.next = idx1
        idx3.next = idx2
        idx4.next = idx3

    # Stage 1: the five multipliers' operands, by the input index, and the even part (i0) for the C4 products.
    i0 = word()
    a0, a1, a2, a3, a4 = (word() for _ in range(5))
    b0, b1, b2, b3, b4 = (Signal(intbv(0)[12:]) for _ in range(5))

    @always(clk_i.posedge)
    def operands():
        if inport_idx_i == 0:
            i0.next = d0 + d2
            a0.next = d1
            b0.next = C2
            a1.next = d3
            b1.next = C6
        elif inport_idx_i == 1:
            a0.next = d0
            b0.next = C1
            a1.next = d3
            b1.next = C7
            a2.next = d2
            b2.next = C5
            a3.next = d1
            b3.next = C3
            a4.next = i0
            b4.next = C4
        elif inport_idx_i == 2:
            i0.next = d0 - d2
        elif inport_idx_i == 3 or inport_idx_i == 4:
            a0.next = d0
            b0.next = C7
            a1.next = d3
            b1.next = C1
            a2.next = d2
            b2.next = C3
            a3.next = d1
            b3.next = C5
        elif inport_idx_i == 5:
            a0.next = d1
            b0.next = C6
            a1.next = d3
            b1.next = C2
            a4.next = i0
            b4.next = C4

    # Stages 2-3: the products.
    m0, m1, m2, m3, m4 = (word() for _ in range(5))
    multipliers = [multiplier(clk_i, a, b, m) for a, b, m in zip((a0, a1, a2, a3, a4), (b0, b1, b2, b3, b4),
                                                                   (m0, m1, m2, m3, m4))]

    # Stage 4: the butterflies, by stage 3's index.
    s5, s6, s7, t0, t1, t2, t3, t4, t5, t6, t7, t6_5, t5_6 = (word() for _ in range(13))
    p6_5, p5_6 = word(), word()

    @always_comb
    def scale():  # By 1/sqrt(2), x256.
        p6_5.next = t6_5 * R2
        p5_6.next = t5_6 * R2

    @always(clk_i.posedge)
    def butterflies():
        if idx3 == 0:
            t3.next = m0 + m1  # s3
        elif idx3 == 1:
            s7.next = m0 + m1
            s6.next = m2 + m3
            t0.next = m4  # s0
        elif idx3 == 2:
            t0.next = t0 + t3
            t3.next = t0 - t3
            t7.next = s6 + s7
        elif idx3 == 3:
            t4.next = m0 - m1 + m2 - m3
        elif idx3 == 4:
            t0.next = m0 - m1  # s4
            s5.next = m2 - m3
        elif idx3 == 5:
            t3.next = m0 - m1  # s2
            t4.next = m4  # s1
            t5.next = t0 - s5
            t6.next = s7 - s6
        elif idx3 == 6:
            t1.next = t4 + t3
            t2.next = t4 - t3
            t6_5.next = t6 - t5
            t5_6.next = t5 + t6
        else:  # / 256, rounding toward zero.
            s5.next = (p6_5 + 255) >> 8 if p6_5 < 0 else p6_5 >> 8
            s6.next = (p5_6 + 255) >> 8 if p5_6 < 0 else p5_6 >> 8

    # Stage 5: the row's eight results, from the sums and differences of four pairs. out[7] waits in out7 until the
    # row's previous results have been read out.
    sum07, dif07, sum34, dif34, sum16, dif16, sum25, dif25 = (word() for _ in range(8))
    pairs = [butterfly(t0, t7, sum07, dif07), butterfly(t3, t4, sum34, dif34), butterfly(t1, s6, sum16, dif16),
             butterfly(t2, s5, sum25, dif25)]
    out = [word() for _ in range(8)]
    out7 = word()

    @always(clk_i.posedge)
    def results():
        if valid4:
            if idx4 == 3:
                out[0].next = sum07 >> out_shift
                out7.next = dif07 >> out_shift
                out[3].next = sum34 >> out_shift
                out[4].next = dif34 >> out_shift
            elif idx4 == 6:
                out[7].next = out7
            elif idx4 == 7:
                out[1].next = sum16 >> out_shift
                out[6].next = dif16 >> out_shift
                out[2].next = sum25 >> out_shift
                out[5].next = dif25 >> out_shift

    # The results, one per cycle, seven cycles after stage 5, and their running index.
    late = Signal(intbv(0)[7:])  # Stage 5's valid, delayed.
    ptr = Signal(modbv(0)[6:])
    out_idx = ConcatSignal(ptr(3, 0), ptr(6, 3)) if transposed else ptr

    @always_seq(clk_i.posedge, reset=rst_i)
    def read_out():
        if img_start_i:
            late.next = 0
            ptr.next = 0
        else:
            late.next = concat(late[6:], valid4)
            if late[6]:
                ptr.next = ptr + 1

    @always_comb
    def outputs():
        outport_valid_o.next = late[6]
        outport_data_o.next = out[ptr[3:]]
        outport_idx_o.next = out_idx
    # END-CORE

    return stages, indices, operands, multipliers, scale, butterflies, pairs, results, read_out, outputs
# END-COMPONENT


if __name__ == "__main__":
    for name, in_width, out_shift, transposed in (("jpeg_idct_x", 16, 11, False), ("jpeg_idct_y", 32, 15, True)):
        bit = lambda: Signal(bool(0))
        coef = lambda: Signal(intbv(0, min=-2**(in_width - 1), max=2**(in_width - 1)))
        jpeg_idct(bit(), ResetSignal(0, active=1, isasync=False), bit(), bit(), bit(), coef(), coef(), coef(), coef(),
                  Signal(intbv(0)[3:]), bit(), word(), Signal(intbv(0)[6:]), out_shift, transposed
                  ).convert(hdl="Verilog", path=sys.argv[1], name=name, testbench=False)
