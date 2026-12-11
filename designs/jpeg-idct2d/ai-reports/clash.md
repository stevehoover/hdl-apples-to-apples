# jpeg-idct2d in Clash: report

## What I built

`clash/JpegIdct2d.hs` (`jpeg_idct`, the 2-D IDCT and its whole subtree) and `clash/Lib/JpegIdct.hs` (the 1-D IDCT,
copied from `designs/jpeg-idct/clash`). The same pipeline as the SystemVerilog design:

```
coefficients -> blockBuffer (4 blocks, sparse) -> idct (rows) -> blockBuffer (2 blocks, by column) -> idct (columns)
             -> results, with the block's id from an 8-entry FIFO
```

- Sub-blocks are Haskell functions on signals, applied in a `where` clause. `blockBuffer` serves as both the input
  buffer and the transpose buffer, as in SystemVerilog: its block count is a type-level natural (`SNat n`, 2^n
  blocks), its value width comes from its argument types (`Signed w`), and its read direction and sparseness are
  plain `Bool` arguments, fixed at elaboration. Four banks of `asyncRam` are read through a `delayEn` register that
  loads only while a block is being read. (`blockRam`'s hidden enable would gate the writes too.) The written-bit
  array is a `Vec (2^n) (BitVector 64)` register. Control is one `Ctrl` record register with a `step` function.
- The id FIFO is inline, as in SystemVerilog: `asyncRam d8` with 4-bit wrap-bit pointers.
- `idct` (the 1-D IDCT) is applied twice: `Idct.idct 11 id` for rows and ``Idct.idct 15 (`rotateL` 3)`` for columns.
  Its input width is inferred from the buffer's `Row w` type.
- The module tier is `withClockResetEnable` on a domain with synchronous reset, plus `makeTopEntityWithName`. Port
  names come from `:::` labels on the `In`/`Out` record fields.

## Reuse

The 1-D IDCT is the jpeg-idct design's polymorphic `idct`, copied into `Lib/JpegIdct.hs` without its two top
entities. It has to live in a subdirectory because `build.sh` compiles every top-level `.hs` as a design, and Clash
rejects a module with no top entity. I changed one function, `finish` (explained in the copy's header). The original
applied `update which` in two guards, and Clash merged the two into one `imap` shared by both. Each result register
was therefore enabled in both guards' cycles and reloaded itself in the other one. Yosys then couldn't merge the
sign-extension flops of the shifted results, as it does in SystemVerilog, nor the transpose memory bits that store
them (1,408 flops). Area was 540,115 µm² against SystemVerilog's 457,304. With each entry decided on its own
(`imap result rs`, guards inside), area is 466,205. The same change would help `designs/jpeg-idct/clash`, which has
this +18% area too; I didn't touch it, since it's outside this task.

## Stitching

The stitching is 546 tokens, against SystemVerilog's 691. In Clash, composition is function application:

- A sub-block's interface is its type signature (`blockBuffer`'s, with argument comments, and `idct`'s, plus the
  `Row` and `In`/`Out` records it uses).
- An instantiation is one line, `(accept, rows) = blockBuffer d2 False True start ...`. Connecting signals need no
  declarations, because they're bindings.
- What costs tokens is adapting between interfaces. The 1-D IDCT keeps jpeg-idct's 8-field `In`/`Out` records (the
  host modules' ports), so the stitching has small converters: `toIdct`, `written` and `lastOf`.
- Tuples avoid naming connecting signals at all.
- In the copy, the `In`/`Out` records and `idct`'s signature are marked as stitching.

## Deviations from SystemVerilog

- **Shared phase constants (no enables).** The block buffers' 2-bit phase registers have no enables. GHC substitutes
  the known constructor for `phase` in each `case` alternative, so the `_ -> phase` default becomes constants. That's
  4 flop bits. On the other hand, `complete` gets per-bit enables where SystemVerilog's has none.
- **Read-ahead position.** The read-ahead position is `rdPos + (if Active then 1 else 0)`, not the same
  `if ... then rdPos + 1 else rdPos` that `step` computes. Clash shared that one mux net, which hid `rdPos`'s hold path
  (fixed this session).
- **Write path.** The id FIFO's RAM is written during reset as well, if an end of block arrives then. Nothing
  observable changes.
- **Flops and power.** RTL flop bits match SystemVerilog's outside the 1-D IDCTs. The IDCTs carry jpeg-idct's own
  +402 flop bits before synthesis, almost all merged away by Yosys (9,576 flops against 9,577).

## Difficulties

- The previous attempt was interrupted. Its implementation already passed `--sim-only`, so I continued from it.
- Using a register-level review (Yosys flop types and Q-net names compared with SystemVerilog's), I found:
  - the shared read-ahead mux;
  - the `finish` sharing, which only showed up in synthesis, because RTL flop counts were the same.
- Tool gotchas are recorded in `toolchains/clash/README.md`: the `Lib/` subdirectory, `blockRam` vs `asyncRam` and
  `delayEn`, expression sharing that hides hold paths, function applications merged across alternatives, and known
  constructors replacing a scrutinee.

## Memories and library code

- **RAMs (primitive, plus a read register).** Each `blockBuffer`'s four banks are `asyncRam`s (a clash-prelude
  primitive with a combinational read, contents not reset), written with an accepted value, and read through a
  `delayEn` register enabled while a block is read (phase not `Idle`): SV's `if (state != IDLE) rd_data <= mem[...]`,
  the same read-ahead timing and hold. Clash's synchronous-read primitive, `blockRam`, takes its read enable from
  the hidden enable, which gates its write too, so it can't hold a read while writes continue; that's kept and said
  in the file's header comment. No library code: it's the primitive's use, as SV's arrays. The sparse buffer's
  written bits are design logic, read alongside the banks as in SV.
- **FIFO (hand-built, inline).** The id FIFO is SV's: eight entries in an `asyncRam`, 4-bit pointers with a wrap
  bit, pushes when full dropped, the head readable when empty. Marked library (pointers, push/pop, storage), as SV
  marks its inline FIFO; clash-prelude has no single-clock FIFO. Already aligned.
- **Differences kept.** The FIFO's RAM is also written during reset (the reset is hidden, so the write isn't gated
  by it, as SV's is); unobservable, since the pointers reset.

Only markers changed (no hardware); `bin/compare jpeg-idct2d clash --sim-only --no-record`: Sim=PASS.

## Recorded results

`bin/compare jpeg-idct2d clash` (run by the orchestrator): Sim PASS, Gate sim PASS, tool-gated gate sim PASS.

| | clash | SystemVerilog |
|---|---|---|
| Core / stitch / library / component / total tokens | 2,649 / 546 / 146 / 2,874 / 2,994 | 2,705 / 691 / 166 / 2,844 / 2,844 |
| sky130 area (µm²) / flops | 481,835 / 9,576 | 457,304 / 9,577 |
| Logic depth | 35 | 35 |
| Power / tool-gated power (mW) | 50.571 / 12.9887 | 55.2358 / 16.7777 |
