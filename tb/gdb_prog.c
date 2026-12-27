// gdb_prog.c — gdb_tb's program: whose handler gets its traps?
// Linked with crt0.S and trap.S only (Makefile): ~500 bytes, quick to send.
//
// main() executes an ebreak, then returns 1 (the exit code).
//   - Run by the bootloader from an RVLD frame, as `make load` does: mtvec is
//     0, so crt0 installs trap_entry, and the handler below gets the ebreak:
//     exit code 0x600D03 (0x600D00 + mcause 3).
//   - Run under GDB (the stub's continue): mtvec is the stub's, crt0 leaves it,
//     and the ebreak stops the program in GDB: S05, no exit. Continued after
//     the ebreak (pc + 4), main returns: exit code 1.
#include "soc.h"

void trap_handler(struct trap_frame *f)
{
    exit(0x600D00 + (int)f->cause);
}

int main(void)
{
    __asm__ volatile ("ebreak");
    return 1;
}
