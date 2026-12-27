.section .text
.globl _start
_start:
  li s0, 0
  li t0, 32
  .option push
  .option norvc
1:
  addi s0, s0, 1
  addi t0, t0, -1
  bne t0, zero, 1b
  bne t0, zero, fail
  beq t0, zero, 2f
  sw zero, 0(zero)
2:
  .option pop
#ifdef __riscv_compressed
  li a0, 16
  .balign 4
  c.nop
3:
  c.addi s0, 1
  c.addi a0, -1
  c.bnez a0, 3b
  c.beqz a0, 4f
  sw zero, 0(zero)
4:
#else
  addi s0, s0, 16
#endif
  # A backward branch predicted taken whose condition is false. Reaching the
  # target on the wrong path would issue a store with an invalid signature.
  .option push
  .option norvc
  jal zero, 6f
5:
  sw zero, 0(zero)
6:
  bne zero, zero, 5b
  li t0, 48
  bne s0, t0, fail
  fence.i
  li t0, 123
  sw t0, 0(zero)
  j .
fail:
  sw zero, 0(zero)
  j .
  .option pop
