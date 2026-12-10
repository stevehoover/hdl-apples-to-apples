# JPEG IDCT: two drop-in modules from one definition

Reuse and parameterization in a real design: [core_jpeg](../../hosts/core_jpeg/README.md)'s 1-D inverse DCT exists
twice, as `jpeg_idct_x` (rows) and `jpeg_idct_y` (columns), about 400 identical lines each. An implementation replaces
both, under their names and ports, with the logic written once: how the two differ is expressed with the language's
own means of reuse (parameters, generics, type parameters, elaboration-time functions or flags, higher-order
functions, ...). As in [jpeg-input](../jpeg-input/SPEC.md), the unmodified decoder must work as before.

## The modules

Each computes the 8-point 1-D IDCT of a row of coefficients, delivered four per cycle over eight cycles
(`inport_idx_i` 0-7 selects what the pipeline does with them each cycle), through a hand-scheduled
pipeline of five multipliers whose operations are selected by the index, and emits the row's eight results on
eight consecutive cycles, six cycles after the row's last input, with a running index (`outport_idx_o`). An image
start (`img_start_i`) clears the output sequencing. They differ in:

- **input width**: `jpeg_idct_x`'s four data inputs are 16 bits, sign-extended to 32; `jpeg_idct_y`'s are 32;
- **output shift**: `OUT_SHIFT`, 11 in x and 15 in y (the arithmetic right shift of each result);
- **output index**: x's `outport_idx_o` counts 0-63; y's is transposed (bits `[2:0]` and `[5:3]` swapped), so a
  row-major count comes out column-major.

(`INPUT_WIDTH` is declared in both but unused, and the host instantiates both with their defaults.) The originals,
[jpeg_idct_x.v](../../hosts/core_jpeg/src_v/jpeg_idct_x.v) and [jpeg_idct_y.v](../../hosts/core_jpeg/src_v/jpeg_idct_y.v),
are the specification: an implementation reproduces their cycle behavior where the host can observe it.

## Drop-in rules

As for [jpeg-input](../jpeg-input/SPEC.md) ("Drop-in rules"), for both modules: names and ports exactly the
originals' (the flow checks both), clock `clk_i`, synchronous active-high `rst_i`, Verilog from the language's
toolchain compiled with the host's files, and an `adapter.sv` only where the language can't produce a module itself
(counted).

**Write the logic once.** The datapath and its sequencing appear once in the source; the two modules differ only in
what the language specializes. What the generated Verilog looks like is the language's own: one parameterized module
with two thin wrappers, or two specialized modules, or anything else that gives the host its two modules (the flow
records it).

## Equivalence

After reset, at every cycle's end, each module's `outport_valid_o` must equal the original's, and its
`outport_data_o` and `outport_idx_o` too whenever `outport_valid_o` is 1. Inputs follow the host's conventions: a
row is eight consecutive cycles with `inport_valid_i` 1 and `inport_idx_i` 0 to 7; between rows, `inport_idx_i` is
0 and the data arbitrary (as the host's read-out leaves them); `img_start_i` comes with no row in flight; a reset
abandons any row in flight, and rows start again at index 0. x's coefficients may be any 16-bit value, and y's lie in
the range of x's results (|v| < 2^17).

The arithmetic is part of the behavior: the original's datapath is 32-bit two's complement, and it wraps for such
inputs (in the products by 181, `(t * 181) / 256`, and in the output sums before the shift), so implementations
reproduce that wraparound, and `/ 256` as a signed division rounding toward zero (not a shift, which rounds down).
Arithmetic that widens instead fails the standalone phase, though not the real images.

## Testbench

`tb/jpeg_idct_tb.sv` binds a checker (`tb/jpeg_idct_check.sv`) to every instance of either module; it runs the
original (renamed, `tb/jpeg_idct_x_ref.v`, `tb/jpeg_idct_y_ref.v`) on the same inputs and compares as above, every
cycle. Two phases:

1. **In the host**: the unmodified decoder decodes the five test images of [jpeg-input](../jpeg-input/SPEC.md)
   (`tb/images/`), and each image's pixels must match the original decoder's.
2. **Standalone**: both modules, through `jpeg_idct_pair.sv`, fed about 3,800 random rows each with random gaps,
   occasional image starts and a reset mid-traffic. Its last 10,000 cycles are the power workload.

It ends with `PASS` and the images, pixels, rows and cycles. The originals pass it; so does a SystemVerilog version
with one parameterized module behind two thin wrappers (3,167 LLM tokens, against the originals' 6,584), and one
that zeroes data when not valid; four broken versions fail it (y's index not transposed, x's shift 12, x's inputs
zero-extended, 1/√2 as 180/256).

## Measures

As for every design (`../../METRICS.md` "Code tiers"): the core (the IDCT logic, counted once), the component (the
reusable definition with its natural interface and parameters) and the total (both modules, with everything that
gives them the originals' names and ports). Hardware is measured on `jpeg_idct_pair.sv` (both modules; not part of
any implementation), whose synthesis keeps the two modules for the gate-level simulation of the host.

For scale, the originals are 771 lines and 6,584 LLM tokens without comments; hardware about 183,000 µm² of sky130
cells with 2,130 flops (they're multiplier-heavy).

## Implementation guidance

- Write the IDCT once, as a fluent user of the language would, and specialize it into the two modules with the
  language's reuse mechanisms; say in a header comment which you used and why.
- The timing is fixed by the host (the pipeline's schedule and latency), so compiler-scheduled languages must
  reproduce it.
- Mark the core (`BEGIN-CORE`/`END-CORE`) and component (`BEGIN-COMPONENT`/`END-COMPONENT`); the specializations into
  the two modules are module tier.

## Variants

- **`@author`**: written (or directed) by the language's author, outside the study's AI-written implementations
  (`../../METRICS.md` "Interpreting synthesis differences"). `tl-verilog@author` has the SystemVerilog version's
  structure (a parameterized module, `idct_1d`, here in TL-Verilog, and two thin SystemVerilog wrappers), with its
  values computed under when-conditions (compiled `--clkEnable`, so what's not needed holds); its `dev/` holds a
  Makerchip visualization of a row's computation graph, from the testbench's trace (not counted).