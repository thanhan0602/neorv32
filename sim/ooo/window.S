.option norvc
.section .text
.globl _start
_start:
  li a0, 0x400
  li a1, 5
  li a2, 7
  li a3, 12
  li t0, 0
  li t1, 0
  li t2, 0
  la t3, handler
  csrw mtvec, t3
  j sample
.org 0x100
sample:
  lw t0, 0(a0)        # bus returns 37
  add t1, t0, a1      # RAW on load, result 42
  add t2, a2, a3      # independent, result 19
  sw t1, 4(a0)
  sw t2, 8(a0)
  lw t0, 0(a0)
  add t1, a1, a2      # both operands ready, result 12
  add t2, a1, t1      # RAW on first ADD, result 17
  sw t2, 12(a0)
  lw zero, 0(a0)
  add t0, zero, t2    # load to x0, result 17
  add t2, a1, a1      # WAR with previous ADD, result 10
  sw t0, 16(a0)
  sw t2, 20(a0)
  lw t0, 0(a0)
  add t0, a2, a2      # WAW with load, result 14
  add t0, a3, a3      # WAW with both older instructions, result 24
  sw t0, 24(a0)
  lw t0, 0(a0)
  beq t0, t0, barrier # control flow stops collection
  add t2, a2, a2
barrier:
  sw t2, 28(a0)
  lw t0, 0(a0)
  add t1, a2, a2
  sw t1, 32(a0)       # only the first slot filled
  lw t0, 0(a0)
  .ifdef COMPRESSED
    .option push
    .option rvc
    c.add a1, a2      # compressed instruction stops collection
    .option pop
  .else
    add a1, a1, a2
  .endif
  add t1, a1, a2
  sw t1, 36(a0)
  j alu_cases
.org 0x200
handler:
  csrr t3, mepc
  sw t3, 44(a0)
  csrr t3, mcause
  sw t3, 48(a0)
  sw t0, 52(a0)
  sw t1, 56(a0)
  sw t2, 60(a0)
  sw zero, 40(a0)
2: j 2b

# Writeback at the two PCs following each LW is checked against alu_expected in
# the testbench. Every pair is independent, including immediates aliasing x5.
.org 0x280
alu_cases:
  li a4, 0x80000005
  li a5, 63
  li a6, -1
j alu_pairs
.org 0x2a0
alu_pairs:
  lw t0, 0(a0)
  add t1, a4, a4
  sub t2, zero, a4
  lw t0, 0(a0)
  xor t1, a4, a6
  xori t2, a4, -1
  lw t0, 0(a0)
  and t1, a4, a5
  andi t2, a4, -2048
  lw t0, 0(a0)
  or t1, a4, a5
  ori t2, a4, -2048
  lw t0, 0(a0)
  slt t1, a4, a5
  sltu t2, a4, a5
  lw t0, 0(a0)
  slti t1, a4, -1
  sltiu t2, a4, -1
  lw t0, 0(a0)
  sll t1, a4, a5
  slli t2, a4, 0
  lw t0, 0(a0)
  srl t1, a4, a5
  srli t2, a4, 31
  lw t0, 0(a0)
  sra t1, a4, a5
  srai t2, a4, 5
  lw t0, 0(a0)
  addi t1, a4, 5       # imm[4:0] = load rd, still independent
  addi t2, a4, -2048
  # A supported shift with a RAW dependency and an M-extension encoding
  # sharing ADD's funct3 must use the normal execution path.
  lw t0, 0(a0)
  srli t1, t0, 2
  mul t2, a6, a5
  sw zero, 40(a0)
1: j 1b
