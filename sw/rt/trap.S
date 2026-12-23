# trap.S — where every trap lands (crt0 puts trap_entry in mtvec)
#
# A trap can happen between any two instructions of the program, so on the way
# in every register still holds the program's values. The handler is C, and C
# freely uses (and overwrites) registers, so this stub first saves all 31 of
# them into a frame on the program's stack, then calls
#
#     void trap_handler(struct trap_frame *f);      (soc.h)
#
# with a0 = the frame's address. On return it loads every register back from
# the frame, so whatever the handler changed there is what the program
# continues with: f->x[10] = 42 returns 42 in a0, f->pc += 4 skips the
# trapping instruction (mepc points AT it).
#
# The frame (144 bytes, a multiple of 16 so sp stays 16-byte aligned, as the
# calling convention requires; soc.h's struct trap_frame must match):
#     0  x[0]..x[31]   x[n] at 4*n; x[0] holds 0, x[2] the program's sp
#   128  pc            mepc: written back to mepc on return
#   132  cause         mcause (read only: what the handler is told)
#   136  tval          mtval  (read only)
#   140  status        mstatus: written back on return
#
# pc and status are saved because a trap INSIDE the handler (an ecall made by
# it, say) overwrites mepc and mstatus: this stub runs again for that one, on
# a second frame below the first, and each level restores its own values.
#
# It is the program's own stack: no mscratch, no stack of its own. The cost is
# that a trap with a broken sp (misaligned) traps again on the first store,
# forever. Nothing here can catch that without a separate stack. (gp, which C
# needs too, is not taken from the program: see below.)

    .equ  FRAME,  144
    .equ  F_PC,   128
    .equ  F_CAUSE, 132
    .equ  F_TVAL, 136
    .equ  F_STATUS, 140

    .text
    .balign 4                       # mtvec: bits 1:0 are the MODE, the address is 4-aligned
    .globl trap_entry
trap_entry:
    addi  sp, sp, -FRAME            # the frame; the program's sp is sp + FRAME
    sw    zero, 0(sp)               # x0: so f->x[n] is right for every n
    sw    x1,   4(sp)
    # x2 (sp) below, from sp + FRAME
    sw    x3,  12(sp)
    sw    x4,  16(sp)
    sw    x5,  20(sp)
    sw    x6,  24(sp)
    sw    x7,  28(sp)
    sw    x8,  32(sp)
    sw    x9,  36(sp)
    sw    x10, 40(sp)
    sw    x11, 44(sp)
    sw    x12, 48(sp)
    sw    x13, 52(sp)
    sw    x14, 56(sp)
    sw    x15, 60(sp)
    sw    x16, 64(sp)
    sw    x17, 68(sp)
    sw    x18, 72(sp)
    sw    x19, 76(sp)
    sw    x20, 80(sp)
    sw    x21, 84(sp)
    sw    x22, 88(sp)
    sw    x23, 92(sp)
    sw    x24, 96(sp)
    sw    x25, 100(sp)
    sw    x26, 104(sp)
    sw    x27, 108(sp)
    sw    x28, 112(sp)
    sw    x29, 116(sp)
    sw    x30, 120(sp)
    sw    x31, 124(sp)
    # every register is saved now: t0 is free to use
    addi  t0, sp, FRAME
    sw    t0,   8(sp)               # x2: the program's sp
    csrr  t0, mepc
    sw    t0, F_PC(sp)
    csrr  t0, mcause
    sw    t0, F_CAUSE(sp)
    csrr  t0, mtval
    sw    t0, F_TVAL(sp)
    csrr  t0, mstatus
    sw    t0, F_STATUS(sp)

    # The handler is compiled C: it reaches globals through gp, so gp must be
    # the runtime's, whatever the program had in it (assembly may use x3 as an
    # ordinary register; a debugger may set it). The program's gp is in the
    # frame and comes back with the rest. Not relaxed: relaxed, it would be
    # computed from gp itself (see crt0.S).
    .option push
    .option norelax
    la    gp, __global_pointer$
    .option pop
    mv    a0, sp                    # trap_handler(f): f = the frame
    call  trap_handler

    lw    t0, F_PC(sp)              # possibly changed by the handler
    csrw  mepc, t0
    lw    t0, F_STATUS(sp)
    csrw  mstatus, t0
    lw    x1,   4(sp)
    lw    x3,  12(sp)
    lw    x4,  16(sp)
    lw    x5,  20(sp)
    lw    x6,  24(sp)
    lw    x7,  28(sp)
    lw    x8,  32(sp)
    lw    x9,  36(sp)
    lw    x10, 40(sp)
    lw    x11, 44(sp)
    lw    x12, 48(sp)
    lw    x13, 52(sp)
    lw    x14, 56(sp)
    lw    x15, 60(sp)
    lw    x16, 64(sp)
    lw    x17, 68(sp)
    lw    x18, 72(sp)
    lw    x19, 76(sp)
    lw    x20, 80(sp)
    lw    x21, 84(sp)
    lw    x22, 88(sp)
    lw    x23, 92(sp)
    lw    x24, 96(sp)
    lw    x25, 100(sp)
    lw    x26, 104(sp)
    lw    x27, 108(sp)
    lw    x28, 112(sp)
    lw    x29, 116(sp)
    lw    x30, 120(sp)
    lw    x31, 124(sp)
    lw    x2,   8(sp)               # sp last: it is the base of every load above
    mret                            # PC <- mepc, MIE <- MPIE
