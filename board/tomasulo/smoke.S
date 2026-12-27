/* SPDX-License-Identifier: BSD-3-Clause */
#ifndef SMOKE_CLOCK_HZ
#define SMOKE_CLOCK_HZ 100000000
#endif
#if SMOKE_CLOCK_HZ != 50000000 && SMOKE_CLOCK_HZ != 100000000
#error Unsupported smoke test clock
#endif
  .section .text
  .option norvc
  .option norelax
  .globl _start
_start:
  li s0, 0xfff50000           /* UART0 */
  sw zero, 0(s0)
  li t0, (SMOKE_CLOCK_HZ / (2 * 115200))
  sw t0, 4(s0)
  li t0, 2                    /* TX enable */
  sw t0, 0(s0)
  la t0, trap_handler
  csrw mtvec, t0

  li a0, 0x80000000           /* DMEM */
  li a1, 5
  li a2, 7
  li a3, 12
  li t0, 37
  sw t0, 0(a0)
  lw t0, 0(a0)
  add t1, t0, a1
  add t2, a2, a3
  addi t3, t2, 1
  li t4, 37
  bne t0, t4, fail
  li t4, 42
  bne t1, t4, fail
  li t4, 19
  bne t2, t4, fail
  li t4, 20
  bne t3, t4, fail

  li s1, 1                    /* expect exactly one alignment trap */
  li t0, 10
  li t1, 11
  li t2, 12
  li t3, 13
faulting_lw:
  lw t0, 1(a0)
  add t1, t0, a1
  add t2, a2, a3
  addi t3, t2, 1
  j fail                      /* handler must redirect past this block */
after_trap:
  bnez s1, fail
  li t4, 10
  bne t0, t4, fail
  li t4, 11
  bne t1, t4, fail
  li t4, 12
  bne t2, t4, fail
  li t4, 13
  bne t3, t4, fail

  # Arm hart 0's machine timer without changing the free-running MTIME.
  li s3, 0                    /* timer handler count */
  li s4, 0xfff44000           /* CLINT MTIMECMP[0] */
  li s5, 0xfff4bff8           /* CLINT MTIME */
  li t0, -1
  sw t0, 4(s4)                /* keep comparator inactive while updating */
read_time:
  lw t1, 4(s5)
  lw t0, 0(s5)
  lw t2, 4(s5)
  bne t1, t2, read_time
  addi t2, t0, 1024
  sltu t3, t2, t0
  add t1, t1, t3
  sw t2, 0(s4)
  sw t1, 4(s4)
  li t0, 128
  csrs mie, t0
  li t0, 100000
  csrsi mstatus, 8
wait_irq:
  bnez s3, irq_returned
  addi t0, t0, -1
  bnez t0, wait_irq
  j fail
irq_returned:
  li t1, 1
  bne s3, t1, fail
  csrci mstatus, 8
  la s2, pass_msg
  j report

  .balign 4
trap_handler:
  csrr t4, mcause
  li t5, 0x80000007
  beq t4, t5, timer_handler
  li t4, 1
  bne s1, t4, fail
  csrr t4, mcause
  li t5, 4
  bne t4, t5, fail
  csrr t4, mepc
  la t5, faulting_lw
  bne t4, t5, fail
  csrr t4, mtval
  addi t5, a0, 1
  bne t4, t5, fail
  li s1, 0
  la t4, after_trap
  csrw mepc, t4
  mret

timer_handler:
  bnez s3, fail
  csrr t4, mtval
  bnez t4, fail
  li t5, -1
  sw t5, 4(s4)
  sw t5, 0(s4)
  li t5, 128
  csrc mie, t5
  addi s3, s3, 1
  mret

fail:
  la s2, fail_msg
report:
  mv a4, s2
next_byte:
  lbu a5, 0(a4)
  beqz a5, pause
wait_tx:
  lw a6, 0(s0)
  srli a6, a6, 14
  andi a6, a6, 1
  bnez a6, wait_tx
  sw a5, 8(s0)
  addi a4, a4, 1
  j next_byte
pause:
  li a6, 2000000
1:
  addi a6, a6, -1
  bnez a6, 1b
  j report

pass_msg:
  .asciz "TOMASULO_IRQ_SMOKE_PASS\r\n"
fail_msg:
  .asciz "TOMASULO_IRQ_SMOKE_FAIL\r\n"
  .balign 4
