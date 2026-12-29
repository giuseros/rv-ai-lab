# p_trap.S — traps: every exception cause, what the CPU records, and mret.
#
# A handler (at the end) records mcause, mepc, mtval and mstatus in x29, x30,
# x31, x25, counts the trap in x28, and returns to the instruction AFTER the
# one that trapped (mepc + 4). After each trapping instruction the program
# checks what was recorded against what it expected, and counts every
# mismatch in x27. soc_tb then checks x27 = 0, x28 = the number of traps, and
# a few registers and memory words directly.
#
# Test data follows the rule "a wrong implementation gives a different answer":
#   - before each case, POISON sets the recorded registers to -1, so a trap
#     that did not happen cannot pass on the previous trap's values;
#   - a trapping instruction's destination register holds a value nothing
#     else produces (0x5A5A5A5A), so a write that should not happen shows;
#   - the expected mtval of an illegal instruction is the word read back from
#     the instruction's own address, so it is exactly its encoding;
#   - next to each trapping case is a near miss that must NOT trap (a not-taken
#     branch, jalr's bit 0, an aligned halfword), so "always trap" also fails.
#
# Handler registers: x24 x25 x28 x29 x30 x31. Check temporaries: x1 x2.

    .equ  CONSOLE, 0x10000000

# reg == the constant val, else count a failure
.macro EXPECT reg, val
    li    x2, \val
    beq   \reg, x2, 1f
    addi  x27, x27, 1
1:
.endm
# reg == other, else count a failure
.macro EXPECTR reg, other
    beq   \reg, \other, 1f
    addi  x27, x27, 1
1:
.endm
.macro POISON
    li    x29, -1
    li    x30, -1
    li    x31, -1
.endm
# the trap that just happened: mcause = cause, mepc = the label at, and it
# was trap number n
.macro TRAPPED cause, at, n
    EXPECT  x29, \cause
    la      x1, \at
    EXPECTR x30, x1
    EXPECT  x28, \n
.endm

    .text
    .globl _start
_start:
    li    x27, 0                # failures
    li    x28, 0                # traps taken
    # mtvec's MODE bits (1:0) read 0 here (direct mode only): write handler+1,
    # and traps must still land exactly on the handler.
    la    x1, handler
    addi  x1, x1, 1
    csrw  mtvec, x1
    csrr  x3, mtvec
    la    x1, handler
    EXPECTR x3, x1
    csrsi mstatus, 8            # MIE = 1, so the trap's MPIE <- MIE shows
    li    x5, 0x5A5A5A5A        # destination of the trapping instructions
    li    x6, 0x13579BDF        # store data

    # --- illegal instructions: mcause 2, mtval = the instruction ---
    POISON
t_custom:
    .word 0x1234500B            # custom-0 opcode: not implemented
    TRAPPED 2, t_custom, 1
    lw    x1, 0(x1)             # x1 = t_custom: the word there
    EXPECTR x31, x1
    EXPECT  x25, 0x1880         # in the handler: MPIE = 1 (was MIE), MIE = 0
    csrr  x3, mstatus
    EXPECT  x3, 0x1888          # after mret: MIE <- MPIE = 1, MPIE = 1

    POISON
t_wcycle:
    csrrw x5, cycle, x6         # a write to a read-only CSR
    TRAPPED 2, t_wcycle, 2
    lw    x1, 0(x1)
    EXPECTR x31, x1
    EXPECT  x5, 0x5A5A5A5A      # rd not written

    POISON
t_time:
    rdtime x5                   # no timer yet: time does not exist
    TRAPPED 2, t_time, 3
    lw    x1, 0(x1)
    EXPECTR x31, x1
    EXPECT  x5, 0x5A5A5A5A

    # --- ecall: mcause 11, mtval 0; and a trapping instruction does not
    #     retire: instret moves by the rdinstret and the 8 handler instructions
    POISON
    rdinstret x3
t_ecall:
    ecall
    rdinstret x4
    TRAPPED 11, t_ecall, 4
    EXPECT  x31, 0
    sub   x4, x4, x3
    EXPECT  x4, 9

    # --- ebreak: mcause 3, mtval = its PC ---
    POISON
t_ebreak:
    ebreak
    TRAPPED 3, t_ebreak, 5
    EXPECTR x31, x1

    # --- misaligned loads: mcause 4, mtval = the address; rd not written ---
    la    x7, data              # data: 0x80017FFF, 0x11223344, 0, 0
    addi  x8, x7, 2
    POISON
t_lw2:
    lw    x5, 2(x7)             # a word at 2 mod 4
    TRAPPED 4, t_lw2, 6
    EXPECTR x31, x8
    EXPECT  x5, 0x5A5A5A5A
    addi  x8, x7, 1
    POISON
t_lh1:
    lh    x5, 1(x7)             # a halfword at an odd address, inside one word
    TRAPPED 4, t_lh1, 7
    EXPECTR x31, x8
    addi  x8, x7, 3
    POISON
t_lhu3:
    lhu   x5, 3(x7)             # a halfword across two words
    TRAPPED 4, t_lhu3, 8
    EXPECTR x31, x8
    EXPECT  x5, 0x5A5A5A5A
    # near misses: aligned halfword and any byte load, no trap
    lh    x12, 2(x7)
    EXPECT  x12, 0xFFFF8001     # bytes 2..3 of 0x80017FFF, sign-extended
    lbu   x12, 3(x7)
    EXPECT  x12, 0x80
    EXPECT  x28, 8

    # --- misaligned stores: mcause 6; nothing is written anywhere ---
    addi  x8, x7, 6
    POISON
t_sw6:
    sw    x6, 6(x7)             # would hit the second data word
    TRAPPED 6, t_sw6, 9
    EXPECTR x31, x8
    addi  x8, x7, 5
    POISON
t_sh5:
    sh    x6, 5(x7)
    TRAPPED 6, t_sh5, 10
    EXPECTR x31, x8
    lw    x3, 4(x7)
    EXPECT  x3, 0x11223344      # the second data word untouched
    li    x9, CONSOLE
    addi  x8, x9, 1
    POISON
t_scon:
    sw    x6, 1(x9)             # misaligned, to the console: must print nothing
    TRAPPED 6, t_scon, 11
    EXPECTR x31, x8
    # near misses: an aligned halfword and a byte store, no trap
    sh    x6, 10(x7)            # data word 2, bytes 2..3 <- 9BDF
    sb    x6, 13(x7)            # data word 3, byte 1 <- DF
    lw    x3, 8(x7)
    EXPECT  x3, 0x9BDF0000
    lw    x3, 12(x7)
    EXPECT  x3, 0x0000DF00
    EXPECT  x28, 11

    # --- misaligned jumps: mcause 0, mtval = the target, mepc = the jump; the
    #     jump does nothing (no link register written) ---
    la    x9, target
    addi  x8, x9, 2
    li    x10, 0x5A5A5A5A
    POISON
t_jalr2:
    jalr  x10, 2(x9)            # target + 2
    TRAPPED 0, t_jalr2, 12
    EXPECTR x31, x8
    EXPECT  x10, 0x5A5A5A5A
    # near miss: jalr clears bit 0, so target + 1 is target: no trap
    jalr  x10, 1(x9)            # target returns through x10
    EXPECT  x28, 12
    EXPECT  x11, 0x0000600D     # set by target

    li    x10, 0x5A5A5A5A
    POISON
t_jal6:
    .word 0x0060056F            # jal x10, .+6
    TRAPPED 0, t_jal6, 13
    addi  x8, x1, 6
    EXPECTR x31, x8
    EXPECT  x10, 0x5A5A5A5A
    POISON
t_beq6:
    .word 0x00000363            # beq x0, x0, .+6: taken
    TRAPPED 0, t_beq6, 14
    addi  x8, x1, 6
    EXPECTR x31, x8
    # near miss: a branch to a misaligned target that is NOT taken
    .word 0x00001363            # bne x0, x0, .+6
    EXPECT  x28, 14

    # --- fence and wfi: no-ops. They retire (instret counts them), take no
    #     trap and write no register: the odd fence names rd = x5. ---
    rdinstret x3
    fence
    .word 0x8330000F            # fence.tso
    .word 0xFFF5828F            # fence, fm = 1111 (reserved: a normal fence), rs1 = x11, rd = x5
    wfi
    rdinstret x4
    sub   x4, x4, x3
    EXPECT  x4, 5               # the first rdinstret and the four
    EXPECT  x28, 14
    EXPECT  x5, 0x5A5A5A5A
    # ... but fence.i (Zifencei: not here) and the other MISC-MEM funct3s trap
    POISON
t_fencei:
    .word 0x0000100F            # fence.i
    TRAPPED 2, t_fencei, 15
    lw    x1, 0(x1)
    EXPECTR x31, x1
    POISON
t_cbo:
    .word 0x0000200F            # MISC-MEM funct3 010 (cbo.*: Zicbom, not here)
    TRAPPED 2, t_cbo, 16
    lw    x1, 0(x1)
    EXPECTR x31, x1

loop:
    jal   x0, loop

target:
    li    x11, 0x600D
    jalr  x0, 0(x10)

# Record the trap and return past the trapping instruction. 8 instructions,
# all of which retire (the ecall case counts them).
handler:
    csrr  x29, mcause
    csrr  x30, mepc
    csrr  x31, mtval
    csrr  x25, mstatus
    addi  x28, x28, 1
    addi  x24, x30, 4
    csrw  mepc, x24
    mret

    .balign 4                   # in .text: the image has no separate data section
data:
    .word 0x80017FFF, 0x11223344, 0, 0
