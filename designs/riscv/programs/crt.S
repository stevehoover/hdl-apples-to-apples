// Startup for C programs: a stack at the top of memory; main's return value r goes to TOHOST as riscv-tests report
// results (1 for pass if r is 0, else (r << 1) | 1).
  .section .text.start
  .globl _start
_start:
  li sp, 0x4000
  call main
  beqz a0, 1f
  slli a0, a0, 1
  ori a0, a0, 1
  j 2f
1:
  li a0, 1
2:
  sw a0, -16(zero)
3:
  j 3b
