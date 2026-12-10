# core_jpeg's 1-D IDCT, JpegIdct: the jpeg-idct design's (../../jpeg-idct/amaranth/jpeg_idct.py, whose header
# describes it), copied as a team reuses its own modules: here a sub-block of jpeg_idct (jpeg_idct2d.py), which
# instantiates it for rows and for columns, so the host modules (jpeg_idct_x, jpeg_idct_y) and the __main__ that
# converts them aren't needed. Adapted only where a submodule must differ: it takes its clock and reset from the
# parent's sync domain (no clk_i and rst_i members), and its interface is stitching here (METRICS.md "Code tiers").

# BEGIN-COMPONENT
import math

from amaranth import Array, Cat, Module, Mux, Signal, signed
from amaranth.lib import wiring
from amaranth.lib.wiring import In, Out

# BEGIN-CORE
C = [round(4096 * math.cos(k * math.pi / 16)) for k in range(8)]  # cos(k pi/16), x4096.
R2 = round(256 / math.sqrt(2))  # 1/sqrt(2), x256.
# The five multipliers' operands loaded at each input index: {multiplier: (data input, or the even part i0; constant)}.
SCHEDULE = {
    (0,): {0: (1, C[2]), 1: (3, C[6])},
    (1,): {0: (0, C[1]), 1: (3, C[7]), 2: (2, C[5]), 3: (1, C[3]), 4: ("i0", C[4])},
    (3, 4): {0: (0, C[7]), 1: (3, C[1]), 2: (2, C[3]), 3: (1, C[5])},
    (5,): {0: (1, C[6]), 1: (3, C[2]), 4: ("i0", C[4])},
}


def div256(v):  # v / 256, rounded toward zero (as Verilog's signed division).
    return (v + Mux(v < 0, 255, 0)) >> 8


def word(name):  # A datapath register (32-bit, signed; not reset).
    return Signal(signed(32), name=name, reset_less=True)


def wrap32(v):  # v in 32-bit two's complement, wrapping as the original does.
    return v[:32].as_signed()


# BEGIN-STITCH
class JpegIdct(wiring.Component):
    """The 8-point 1-D IDCT of rows of coefficients, four per cycle over eight cycles, with in_width-bit inputs,
    results shifted right by out_shift, and the output index optionally transposed (column-major)."""

    def __init__(self, in_width, out_shift, transposed):
        self.out_shift, self.transposed = out_shift, transposed
        super().__init__({
            "img_start_i": In(1), "img_end_i": In(1),
            "inport_valid_i": In(1), "inport_idx_i": In(3),
            **{f"inport_data{i}_i": In(signed(in_width)) for i in range(4)},
            "outport_valid_o": Out(1), "outport_data_o": Out(signed(32)), "outport_idx_o": Out(6),
        })

    def elaborate(self, platform):
        m = Module()
        data = [getattr(self, f"inport_data{i}_i") for i in range(4)]
        # END-STITCH
        # The index and valid, pipelined alongside the data: stage s's (1-4) are valid[s] and idx[s].
        valid, idx = [self.inport_valid_i], [self.inport_idx_i]
        for s in range(1, 5):
            valid.append(Signal(name=f"valid{s}"))
            idx.append(Signal(3, name=f"idx{s}", reset_less=True))
            m.d.sync += [valid[s].eq(valid[s - 1]), idx[s].eq(idx[s - 1])]

        # Stage 1: the multipliers' operands, and the even part (i0) for the C4 multiplications.
        i0 = word("i0")
        a = [word(f"mul{k}_a") for k in range(5)]
        b = [Signal(12, name=f"mul{k}_b", reset_less=True) for k in range(5)]
        with m.Switch(self.inport_idx_i):
            with m.Case(0):
                m.d.sync += i0.eq(data[0] + data[2])
            with m.Case(2):
                m.d.sync += i0.eq(data[0] - data[2])
        with m.Switch(self.inport_idx_i):
            for indices, operands in SCHEDULE.items():
                with m.Case(*indices):
                    for k, (src, coef) in operands.items():
                        m.d.sync += [a[k].eq(i0 if src == "i0" else data[src]), b[k].eq(coef)]

        # Stages 2-3: the products, registered twice.
        prod = [word(f"mul{k}_q") for k in range(5)]
        mul = [word(f"mul{k}") for k in range(5)]
        m.d.sync += [prod[k].eq(a[k] * b[k]) for k in range(5)]
        m.d.sync += [mul[k].eq(prod[k]) for k in range(5)]

        # Stage 4: the butterflies, by stage 3's index.
        s5, s6, s7, t0, t1, t2, t3, t4, t5, t6, t7, t6_5, t5_6 = map(
            word, "s5 s6 s7 t0 t1 t2 t3 t4 t5 t6 t7 t6_5 t5_6".split())
        with m.Switch(idx[3]):
            with m.Case(0):
                m.d.sync += t3.eq(mul[0] + mul[1])  # s3
            with m.Case(1):
                m.d.sync += [s7.eq(mul[0] + mul[1]), s6.eq(mul[2] + mul[3]), t0.eq(mul[4])]  # t0: s0
            with m.Case(2):
                m.d.sync += [t0.eq(t0 + t3), t3.eq(t0 - t3), t7.eq(s6 + s7)]
            with m.Case(3):
                m.d.sync += t4.eq(mul[0] - mul[1] + mul[2] - mul[3])
            with m.Case(4):
                m.d.sync += [t0.eq(mul[0] - mul[1]), s5.eq(mul[2] - mul[3])]  # t0: s4
            with m.Case(5):
                m.d.sync += [t3.eq(mul[0] - mul[1]), t4.eq(mul[4]), t5.eq(t0 - s5), t6.eq(s7 - s6)]  # s2, s1
            with m.Case(6):
                m.d.sync += [t1.eq(t4 + t3), t2.eq(t4 - t3), t6_5.eq(t6 - t5), t5_6.eq(t5 + t6)]
            with m.Case(7):
                m.d.sync += [s5.eq(div256(wrap32(t6_5 * R2))), s6.eq(div256(wrap32(t5_6 * R2)))]

        # Stage 5: the row's eight results, in pairs out[i], out[7 - i] = (a +- b) >> out_shift. out[7] waits in out7
        # until the row's previous results have been read out.
        out = Array(word(f"out{i}") for i in range(8))
        out7 = word("out7")

        def butterfly(lo, hi, a, b):
            return [lo.eq(wrap32(a + b) >> self.out_shift), hi.eq(wrap32(a - b) >> self.out_shift)]
        with m.If(valid[4]):
            with m.Switch(idx[4]):
                with m.Case(3):
                    m.d.sync += butterfly(out[0], out7, t0, t7) + butterfly(out[3], out[4], t3, t4)
                with m.Case(6):
                    m.d.sync += out[7].eq(out7)
                with m.Case(7):
                    m.d.sync += butterfly(out[1], out[6], t1, s6) + butterfly(out[2], out[5], t2, s5)

        # The results, one per cycle, seven cycles after the stage, and their running index.
        late = Signal(7)  # Stage 5's valid, delayed.
        ptr = Signal(6)
        with m.If(self.img_start_i):
            m.d.sync += [late.eq(0), ptr.eq(0)]
        with m.Else():
            m.d.sync += [late.eq(Cat(valid[4], late)), ptr.eq(ptr + self.outport_valid_o)]
        m.d.comb += [
            self.outport_valid_o.eq(late[6]),
            self.outport_data_o.eq(out[ptr[:3]]),
            self.outport_idx_o.eq(Cat(ptr[3:], ptr[:3]) if self.transposed else ptr),
        ]
        # END-CORE
        return m
# END-COMPONENT

