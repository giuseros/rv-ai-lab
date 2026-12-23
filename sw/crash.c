// crash.c — a program with a bug, and no trap handler of its own.
//   make run PROG=crash          on the board: make load PROG=crash
//
// It reads a struct through a pointer that is not a multiple of 4. The load
// traps (load address misaligned), and since this program doesn't define
// trap_handler, the runtime's default one runs: it prints the cause, the pc,
// the bad address and every register, then exits with 0xBAD000 + mcause =
// 0xBAD004 (BAD004 on the board's displays). Find the pc in `make dis
// PROG=crash` to see which instruction it was.

#include "soc.h"

struct point { int32_t x, y; };

static int32_t sum(const struct point *p)
{
    return p->x + p->y;
}

int main(void)
{
    volatile uint32_t addr = 0x1002;        // volatile: GCC can't see the bug coming
    printf("crash: reading a struct at %08x\n", (unsigned)addr);
    int32_t s = sum((const struct point *)addr);
    printf("not reached: %ld\n", s);
    return 0;
}
