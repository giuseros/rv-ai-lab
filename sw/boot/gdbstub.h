// gdbstub.h — the GDB remote stub (gdbstub.c + gdbtrap.S), linked into the bootloader.
#ifndef GDBSTUB_H
#define GDBSTUB_H

#include "soc.h"

// The program's registers while GDB has it: x0..x31 and pc (the rest of the
// frame is unused). Filled by gdbtrap.S on a trap, read and written by GDB.
extern struct trap_frame gdb_frame;

// Called by the bootloader when GDB's first '$' arrives (already read): GDB
// talks about a program that has not started yet, every register 0 and pc =
// entry. Returns when GDB detaches or kills it (the bootloader waits for a
// frame again). On continue it does not return: the program runs from
// gdb_frame, and its traps come back to the stub (mtvec = gdb_trap_entry).
void gdb_start(uint32_t entry);

// gdbtrap.S
void gdb_trap_entry(void);                          // what mtvec holds under GDB
__attribute__((noreturn)) void gdb_resume(void);    // run the program from gdb_frame

#endif
