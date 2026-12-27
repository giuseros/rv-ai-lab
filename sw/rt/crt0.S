# crt0.S — the C runtime startup: everything that runs before main()
#
# The CPU leaves reset with PC = 0 and every register unspecified. Compiled C
# code assumes more than that, so this sets it up:
#
#   0. mtvec = trap_entry      (trap.S: a trap is reported, not a jump to 0),
#      unless a debugger has it; and every register 0
#   1. gp, the global pointer  (the linker uses it for short global accesses)
#   2. sp, the stack pointer   (C keeps return addresses and locals there)
#   3. .bss is all zeroes      (C promises uninitialised globals start at 0)
#
# then calls main() and hands its return value to the exit register, which is
# how the testbench learns the program's exit code. link.ld puts _start at
# address 0, where the CPU begins.

    .section .text.start, "ax"
    .globl _start
_start:
    # First, so that a trap anywhere after this is caught. But only if mtvec is
    # still 0 (its reset value, and the bootloader's: boot.c): otherwise GDB's
    # stub owns the traps (gdbtrap.S) and the program is being debugged. Its
    # ebreaks, faults and ecalls then stop it in GDB, not in its own handler.
    # trap_entry is weak: the bootloader links crt0 without trap.S, and there
    # it is 0, so mtvec stays 0 (a trap restarts the bootloader). lui/addi, an
    # absolute address, which is 0 when the symbol is absent wherever crt0 runs.
    .weak   trap_entry
    csrr    t0, mtvec
    bnez    t0, 9f
    lui     t0, %hi(trap_entry)
    addi    t0, t0, %lo(trap_entry)
    csrw    mtvec, t0
9:

    # Every register to 0. After reset they hold whatever they hold (X in
    # simulation); compiled C writes a register before reading it, but a trap
    # report prints all 32, and tp (x4) is one C never writes at all.
    .irp    n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li      x\n, 0
    .endr

    # gp must be set with a plain lui/addi: the linker could otherwise "relax"
    # this very instruction into one relative to gp, which is not set yet
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop

    # Not relaxed either: when __stack_top is within 2 KiB of gp the linker may
    # turn this into one gp-relative addi, decided in an early pass; relaxing
    # other code then shrinks it, gp moves down, and the distance can end up out
    # of range ("relocation truncated to fit"; seen linking c_basics at 0x800).
    .option push
    .option norelax
    la      sp, __stack_top         # top of RAM; the stack grows down
    .option pop

    # zero .bss, one word at a time
    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       1b
2:
    li      a0, 0                   # main(argc = 0, argv = NULL)
    li      a1, 0
    call    main
#ifdef SOC_GDB_IO
    call    exit                    # built for GDB: runtime.c's (output, GDB told)
#endif

    # main returned: its result (a0) is the exit code
    lui     t0, 0x10000             # 0x1000_0000; the exit register is at +4
    sw      a0, 4(t0)
3:  j       3b                      # nothing left to run
