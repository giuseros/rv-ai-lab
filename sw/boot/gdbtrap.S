# gdbtrap.S — the GDB stub's way in and out of the program being debugged
#
# Under GDB, mtvec = gdb_trap_entry: every trap the program takes (an ebreak
# GDB planted, an illegal instruction, ...) lands here. The program is stopped
# at that instruction, mepc = its address, and every register still holds the
# program's value. This saves them all into gdb_frame (gdbstub.c; its x[] and
# pc are GDB's g packet), then calls the stub in C on the bootloader's own
# stack, which answers GDB until GDB says continue:
#
#     gdb_trap_entry  ->  gdb_stop()  ->  returns  ->  gdb_resume
#
# gdb_resume loads every register from gdb_frame, mepc = its pc, and mrets: the
# program continues with whatever GDB wrote there. The bootloader also jumps to
# it to start a program under GDB (gdbstub.c's gdb_start).
#
# Unlike trap.S this uses no byte of the program's stack: a debugger must work
# even when the program's sp is wrong. One register has to be freed first, to
# hold the frame's address: mscratch keeps t0 meanwhile.
#
# mstatus is neither saved nor restored: nothing here changes it, and the trap
# and the mret undo each other (MIE <- 0 and MPIE <- MIE; then MIE <- MPIE).
# mcause is read by gdb_stop itself.
#
# Every la here is norelax: the linker would otherwise turn it into an offset
# from gp, and on the way in gp is the PROGRAM's.

    .equ  F_PC, 128                 # struct trap_frame: x[32], then pc

    .text
    .balign 4                       # mtvec: bits 1:0 are the MODE
    .globl gdb_trap_entry
gdb_trap_entry:
    csrw  mscratch, t0              # t0 (x5) is free now
    .option push
    .option norelax
    la    t0, gdb_frame
    .option pop
    sw    x1,   4(t0)
    sw    x2,   8(t0)
    sw    x3,  12(t0)
    sw    x4,  16(t0)
    # x5 below, from mscratch
    sw    x6,  24(t0)
    sw    x7,  28(t0)
    sw    x8,  32(t0)
    sw    x9,  36(t0)
    sw    x10, 40(t0)
    sw    x11, 44(t0)
    sw    x12, 48(t0)
    sw    x13, 52(t0)
    sw    x14, 56(t0)
    sw    x15, 60(t0)
    sw    x16, 64(t0)
    sw    x17, 68(t0)
    sw    x18, 72(t0)
    sw    x19, 76(t0)
    sw    x20, 80(t0)
    sw    x21, 84(t0)
    sw    x22, 88(t0)
    sw    x23, 92(t0)
    sw    x24, 96(t0)
    sw    x25, 100(t0)
    sw    x26, 104(t0)
    sw    x27, 108(t0)
    sw    x28, 112(t0)
    sw    x29, 116(t0)
    sw    x30, 120(t0)
    sw    x31, 124(t0)
    csrr  t1, mscratch
    sw    t1,  20(t0)               # x5, the program's t0
    csrr  t1, mepc
    sw    t1, F_PC(t0)              # where it stopped
    # (x[0] is never written: it stays 0 from .bss)

    # The bootloader's own stack and gp, for the C code. Its stack is free:
    # the bootloader's main() is not coming back (it jumped to the program).
    # Today no bootloader code uses gp (it links with --no-relax-gp: nothing is
    # gp-relative), so the gp here is insurance: without it, linking with
    # relaxation one day would make the stub use the program's gp, silently.
    .option push
    .option norelax
    la    sp, __stack_top
    la    gp, __global_pointer$
    .option pop
    call  gdb_stop                  # returns when GDB continues the program

    .globl gdb_resume
gdb_resume:
    .option push
    .option norelax
    la    t0, gdb_frame
    .option pop
    lw    t1, F_PC(t0)
    csrw  mepc, t1
    lw    x1,   4(t0)
    lw    x2,   8(t0)
    lw    x3,  12(t0)
    lw    x4,  16(t0)
    lw    x6,  24(t0)
    lw    x7,  28(t0)
    lw    x8,  32(t0)
    lw    x9,  36(t0)
    lw    x10, 40(t0)
    lw    x11, 44(t0)
    lw    x12, 48(t0)
    lw    x13, 52(t0)
    lw    x14, 56(t0)
    lw    x15, 60(t0)
    lw    x16, 64(t0)
    lw    x17, 68(t0)
    lw    x18, 72(t0)
    lw    x19, 76(t0)
    lw    x20, 80(t0)
    lw    x21, 84(t0)
    lw    x22, 88(t0)
    lw    x23, 92(t0)
    lw    x24, 96(t0)
    lw    x25, 100(t0)
    lw    x26, 104(t0)
    lw    x27, 108(t0)
    lw    x28, 112(t0)
    lw    x29, 116(t0)
    lw    x30, 120(t0)
    lw    x31, 124(t0)
    lw    x5,  20(t0)               # t0 last: it is the base of every load above
    mret                            # PC <- mepc
