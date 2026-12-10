# core_jpeg's 1-D IDCTs, jpeg_idct_x and jpeg_idct_y (../SPEC.md), in PyMTL3, from one parameterized component.
# JpegIdct's construct() takes elaboration parameters, as PyMTL3 components do: in_width sizes the data ports, which
# sext() extends into the 32-bit datapath; out_shift is a constant slice bound in the arithmetic shift
# (sext(v[out_shift:32], 32): the translatable subset has no signed shift); and transposed chooses, at elaboration, how
# the output index is wired to the counter. Translation emits a specialized module per parameterization, which
# __main__ names JpegIdct_x and JpegIdct_y; adapter.sv gives them the host's names and clk_i/rst_i (PyMTL3 always
# names them clk and reset). PyMTL3's Bits arithmetic keeps the operands' width, so the original's 32-bit wraparound
# (../SPEC.md "Equivalence") is the natural behavior; `/ 256`, rounding toward zero, is a shift of the product biased
# by 255 if negative.
import os
import sys

from pymtl3.passes.backends.verilog import VerilogTranslationPass

# BEGIN-COMPONENT
import math

from pymtl3 import Bits32, Component, InPort, OutPort, Wire, concat, sext, update, update_ff

# BEGIN-CORE
C1, C2, C3, C4, C5, C6, C7 = (Bits32(round(4096 * math.cos(k * math.pi / 16))) for k in range(1, 8))  # x4096
R2 = Bits32(round(256 / math.sqrt(2)))  # 1/sqrt(2) x256
# END-CORE


class JpegIdct(Component):
    """The 8-point 1-D IDCT of rows of coefficients, four per cycle over eight cycles, with in_width-bit inputs,
    results shifted right by out_shift, and the output index optionally transposed (column-major)."""

    def construct(s, in_width, out_shift, transposed):
        s.img_start_i = InPort()
        s.img_end_i = InPort()
        s.inport_valid_i = InPort()
        s.inport_data0_i = InPort(in_width)
        s.inport_data1_i = InPort(in_width)
        s.inport_data2_i = InPort(in_width)
        s.inport_data3_i = InPort(in_width)
        s.inport_idx_i = InPort(3)
        s.outport_valid_o = OutPort()
        s.outport_data_o = OutPort(32)
        s.outport_idx_o = OutPort(6)

        # BEGIN-CORE
        s.d = [Wire(32) for _ in range(4)]  # The coefficients, sign-extended.

        @update
        def extend():
            s.d[0] @= sext(s.inport_data0_i, 32)
            s.d[1] @= sext(s.inport_data1_i, 32)
            s.d[2] @= sext(s.inport_data2_i, 32)
            s.d[3] @= sext(s.inport_data3_i, 32)

        # The valid and index, pipelined alongside the data: stage k's (1-4) are valid[k - 1] and idx[3k - 3:3k].
        s.valid = Wire(4)
        s.idx = Wire(12)

        @update_ff
        def stages():
            s.valid <<= 0 if s.reset else concat(s.valid[0:3], s.inport_valid_i)
            s.idx <<= concat(s.idx[0:9], s.inport_idx_i)

        # Stage 1: the five multipliers' operands, by the input index, and the even part (i0) for the C4 products.
        s.i0 = Wire(32)
        s.a = [Wire(32) for _ in range(5)]
        s.b = [Wire(32) for _ in range(5)]

        @update_ff
        def operands():
            if s.inport_idx_i == 0:
                s.i0 <<= s.d[0] + s.d[2]
                s.a[0] <<= s.d[1]
                s.b[0] <<= C2
                s.a[1] <<= s.d[3]
                s.b[1] <<= C6
            elif s.inport_idx_i == 1:
                s.a[0] <<= s.d[0]
                s.b[0] <<= C1
                s.a[1] <<= s.d[3]
                s.b[1] <<= C7
                s.a[2] <<= s.d[2]
                s.b[2] <<= C5
                s.a[3] <<= s.d[1]
                s.b[3] <<= C3
                s.a[4] <<= s.i0
                s.b[4] <<= C4
            elif s.inport_idx_i == 2:
                s.i0 <<= s.d[0] - s.d[2]
            elif (s.inport_idx_i == 3) | (s.inport_idx_i == 4):
                s.a[0] <<= s.d[0]
                s.b[0] <<= C7
                s.a[1] <<= s.d[3]
                s.b[1] <<= C1
                s.a[2] <<= s.d[2]
                s.b[2] <<= C3
                s.a[3] <<= s.d[1]
                s.b[3] <<= C5
            elif s.inport_idx_i == 5:
                s.a[0] <<= s.d[1]
                s.b[0] <<= C6
                s.a[1] <<= s.d[3]
                s.b[1] <<= C2
                s.a[4] <<= s.i0
                s.b[4] <<= C4

        # Stages 2-3: the products, registered twice.
        s.prod = [Wire(32) for _ in range(5)]
        s.mul = [Wire(32) for _ in range(5)]

        @update_ff
        def multiply():
            for k in range(5):
                s.prod[k] <<= s.a[k] * s.b[k]
                s.mul[k] <<= s.prod[k]

        # Stage 4: the butterflies, by stage 3's index.
        s.s5, s.s6, s.s7, s.t0, s.t1, s.t2, s.t3, s.t4, s.t5, s.t6, s.t7, s.t6_5, s.t5_6 = (Wire(32) for _ in range(13))
        s.s5_r2, s.s6_r2 = Wire(32), Wire(32)

        @update
        def scale():  # By 1/sqrt(2): * 181 / 256, rounding toward zero.
            p = s.t6_5 * R2
            q = s.t5_6 * R2
            if p[31]:
                p = p + 255
            if q[31]:
                q = q + 255
            s.s5_r2 @= sext(p[8:32], 32)
            s.s6_r2 @= sext(q[8:32], 32)

        @update_ff
        def butterflies():
            if s.idx[6:9] == 0:
                s.t3 <<= s.mul[0] + s.mul[1]  # s3
            elif s.idx[6:9] == 1:
                s.s7 <<= s.mul[0] + s.mul[1]
                s.s6 <<= s.mul[2] + s.mul[3]
                s.t0 <<= s.mul[4]  # s0
            elif s.idx[6:9] == 2:
                s.t0 <<= s.t0 + s.t3
                s.t3 <<= s.t0 - s.t3
                s.t7 <<= s.s6 + s.s7
            elif s.idx[6:9] == 3:
                s.t4 <<= s.mul[0] - s.mul[1] + s.mul[2] - s.mul[3]
            elif s.idx[6:9] == 4:
                s.t0 <<= s.mul[0] - s.mul[1]  # s4
                s.s5 <<= s.mul[2] - s.mul[3]
            elif s.idx[6:9] == 5:
                s.t3 <<= s.mul[0] - s.mul[1]  # s2
                s.t4 <<= s.mul[4]  # s1
                s.t5 <<= s.t0 - s.s5
                s.t6 <<= s.s7 - s.s6
            elif s.idx[6:9] == 6:
                s.t1 <<= s.t4 + s.t3
                s.t2 <<= s.t4 - s.t3
                s.t6_5 <<= s.t6 - s.t5
                s.t5_6 <<= s.t5 + s.t6
            else:
                s.s5 <<= s.s5_r2
                s.s6 <<= s.s6_r2

        # Stage 5: the row's eight results, in pairs res[i], res[7 - i] = (a +- b) >>> out_shift, the arithmetic shift
        # of a sign-extended slice. out[7] waits in out7 until the row's previous results have been read out.
        s.sum = [Wire(32) for _ in range(8)]
        s.res = [Wire(32) for _ in range(8)]
        s.out = [Wire(32) for _ in range(8)]
        s.out7 = Wire(32)

        @update
        def sums():
            s.sum[0] @= s.t0 + s.t7
            s.sum[7] @= s.t0 - s.t7
            s.sum[3] @= s.t3 + s.t4
            s.sum[4] @= s.t3 - s.t4
            s.sum[1] @= s.t1 + s.s6
            s.sum[6] @= s.t1 - s.s6
            s.sum[2] @= s.t2 + s.s5
            s.sum[5] @= s.t2 - s.s5
            for i in range(8):
                s.res[i] @= sext(s.sum[i][out_shift:32], 32)

        @update_ff
        def results():
            if s.valid[3]:
                if s.idx[9:12] == 3:
                    s.out[0] <<= s.res[0]
                    s.out7 <<= s.res[7]
                    s.out[3] <<= s.res[3]
                    s.out[4] <<= s.res[4]
                elif s.idx[9:12] == 6:
                    s.out[7] <<= s.out7
                elif s.idx[9:12] == 7:
                    s.out[1] <<= s.res[1]
                    s.out[6] <<= s.res[6]
                    s.out[2] <<= s.res[2]
                    s.out[5] <<= s.res[5]

        # The results, one per cycle, seven cycles after stage 5, and their running index.
        s.late = Wire(7)  # Stage 5's valid, delayed.
        s.ptr = Wire(6)

        @update_ff
        def read_out():
            if s.reset | s.img_start_i:
                s.late <<= 0
                s.ptr <<= 0
            else:
                s.late <<= concat(s.late[0:6], s.valid[3])
                if s.late[6]:
                    s.ptr <<= s.ptr + 1

        @update
        def outputs():
            s.outport_data_o @= s.out[s.ptr[0:3]]

        s.outport_valid_o //= s.late[6]
        if transposed:
            s.outport_idx_o[0:3] //= s.ptr[3:6]
            s.outport_idx_o[3:6] //= s.ptr[0:3]
        else:
            s.outport_idx_o //= s.ptr
        # END-CORE
# END-COMPONENT


if __name__ == "__main__":
    os.chdir(sys.argv[1])  # The translation pass writes to the working directory.
    for name, in_width, out_shift, transposed in (("JpegIdct_x", 16, 11, False), ("JpegIdct_y", 32, 15, True)):
        top = JpegIdct(in_width, out_shift, transposed)
        top.set_metadata(VerilogTranslationPass.enable, True)
        top.set_metadata(VerilogTranslationPass.explicit_module_name, name)
        top.set_metadata(VerilogTranslationPass.explicit_file_name, f"{name}.v")
        top.elaborate()
        top.apply(VerilogTranslationPass())
