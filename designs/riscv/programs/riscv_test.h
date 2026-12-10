// Minimal riscv-tests environment for the riscv design (see ../SPEC.md "Test programs"): no CSRs or traps. Tests
// report through a store to TOHOST: 1 for pass, (test number << 1) | 1 for failure.
#ifndef A2A_RISCV_TEST_H
#define A2A_RISCV_TEST_H

#define TOHOST -16
#define TESTNUM gp
#define RVTEST_RV32U .macro init; .endm
#define RVTEST_RV64U RVTEST_RV32U
#define RVTEST_CODE_BEGIN .text; .globl _start; _start: li TESTNUM, 0;
#define RVTEST_CODE_END 1: j 1b;
#define RVTEST_PASS li TESTNUM, 1; sw TESTNUM, TOHOST(zero); 1: j 1b;
#define RVTEST_FAIL sll TESTNUM, TESTNUM, 1; or TESTNUM, TESTNUM, 1; sw TESTNUM, TOHOST(zero); 1: j 1b;
#define RVTEST_DATA_BEGIN .data; .align 4;
#define RVTEST_DATA_END

#endif
