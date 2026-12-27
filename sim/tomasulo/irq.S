/* SPDX-License-Identifier: BSD-3-Clause */
  .section .text
  .option norvc
  .option norelax
  .globl _start
_start:
  li a0, 1024
  la t0, handler
  csrw mtvec, t0
  li t0, 128
  csrs mie, t0
  csrsi mstatus, 8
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
  sw t0, 4(a0)
  sw t1, 8(a0)
  sw t2, 12(a0)
  sw t3, 16(a0)
  sw zero, 32(a0)
1: j 1b

  .org 0x200
handler:
  csrr t4, mcause
  sw t4, 20(a0)
  csrr t4, mepc
  sw t4, 24(a0)
  csrr t4, mtval
  sw t4, 28(a0)
  mret
