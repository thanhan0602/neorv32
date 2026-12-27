/* SPDX-License-Identifier: BSD-3-Clause */
  .section .text
  .option norvc
  .option norelax
  .globl _start
_start:
  li a0, 1024
  li a1, 5
  li a2, 7
  li a3, 12
  li t0, 10
  li t1, 11
  li t2, 12
  li t3, 13
  la t4, trap_handler
  csrw mtvec, t4
  j chain

  .org 0x100
chain:
  .ifdef MISALIGNED
  lw t0, 1(a0)
  .else
  lw t0, 0(a0)
  .endif
  add t1, t0, a1
  add t2, a2, a3
  addi t3, t2, 1
  sw t0, 4(a0)
  sw t1, 8(a0)
  sw t2, 12(a0)
  sw t3, 16(a0)
  lw zero, 0(a0)
  j finish

  .org 0x200
trap_handler:
  csrr t4, mepc
  csrr t5, mcause
  sw t4, 20(a0)
  sw t5, 24(a0)
  sw t0, 28(a0)
  sw t1, 32(a0)
  sw t2, 36(a0)
  sw t3, 40(a0)
  csrr t5, mtval
  sw t5, 48(a0)
  j finish

  .org 0x240
finish:
  sw zero, 44(a0)
1: j 1b