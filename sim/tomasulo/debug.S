/* SPDX-License-Identifier: BSD-3-Clause */
  .section .text
  .option norvc
  .option norelax
  .globl _start
_start:
  li a0, 1024
  li a1, 0
  li s0, 0
  li t0, 0
  li t1, 0
  li t2, 0
  li t3, 0
  j chain

  .org 0x100
chain:
  lw t0, 0(a0)
  addi t1, t1, 1
  addi t2, t2, 2
  addi t3, t3, 3
  addi s0, s0, 1
  sw t0, 4(a0)
  sw t1, 8(a0)
  sw t2, 12(a0)
  sw t3, 16(a0)
  sw s0, 20(a0)
  sw zero, 24(a0)
1: j 1b

  .org 0x200
park:
  csrr t4, dpc
  sw t4, 28(a0)
  csrr t4, dcsr
  srli t4, t4, 6
  andi t4, t4, 7
  sw t4, 32(a0)
  beqz a1, enable_step
  csrci dcsr, 4
  dret
enable_step:
  # Step the actual interrupted instruction in either execution mode.
  li a1, 1
  csrsi dcsr, 4
  dret

  .org 0x280
debug_exception:
  sw zero, 36(a0)
2: j 2b
