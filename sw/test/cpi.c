// cpi.c — the core measures itself: cycles, instructions and CPI of a few loops
//   make run PROG=cpi [LAT=1|3] [SYNC=1]     on the board: make load PROG=cpi
//
// Each test reads cycle and instret, runs some code, reads them again, and
// prints the differences, less what the reading itself costs (the "empty"
// line, measured first). CPI = cycles per instruction: 1.00 is the most a
// single-cycle core can do; anything above is time spent waiting, for the
// memory (a load on the clocked RAM, or on slow memory) or for the serial line.
//
// The measured code takes its inputs from globals and stores its results to
// globals: the counter reads clobber "memory" (soc.h), so the loads can't move
// above the first read and the stores can't sink below the second, and the
// computation between them stays in place.

#include "soc.h"

#define N 100

uint32_t seed = 0x12345678u, result;
uint32_t data[N];                          // .bss: filled by the store test
uint32_t mul_b = 1000003u;
volatile int n_iter = N;                   // so GCC can't unroll by a known count

static uint32_t empty_c, empty_i;          // the cost of measuring nothing

static void report(const char *name, int iters, uint32_t c, uint32_t i, int raw)
{
    if (!raw) { c -= empty_c; i -= empty_i; }
    uint32_t cpi100 = (uint32_t)((uint64_t)c * 100 / (i ? i : 1));
    printf("%-22s %6u %8u %8u  %3u.%02u %8u\n", name, (unsigned)iters,
           (unsigned)c, (unsigned)i, (unsigned)(cpi100 / 100), (unsigned)(cpi100 % 100),
           (unsigned)(iters ? c / (uint32_t)iters : c));
}

// c0/i0 ... c1/i1 around `code`: the cycle window holds the instret read too,
// the instret window the second cycle read; the empty line takes both out.
#define MEASURE(c, i, code) do {                       \
        uint32_t c0_ = rdcycle(), i0_ = rdinstret();   \
        code;                                          \
        uint32_t c1_ = rdcycle(), i1_ = rdinstret();   \
        c = c1_ - c0_; i = i1_ - i0_;                  \
    } while (0)

int main(void)
{
    uint32_t c, i;
    int n = n_iter;

    printf("cpi: the core measures itself\n");
    printf("%-22s %6s %8s %8s  %6s %8s\n", "", "iters", "cycles", "instrs", "CPI", "cyc/iter");

    MEASURE(empty_c, empty_i, (void)0);
    report("empty (the reads)", 0, empty_c, empty_i, 1);

    // ALU only: shifts and xors, no memory. Every instruction takes one cycle.
    MEASURE(c, i, {
        uint32_t x = seed;
        for (int k = 0; k < n; k++)
            x = (x << 1) ^ (x >> 3) ^ (uint32_t)k;
        result = x;
    });
    report("alu loop", n, c, i, 0);

    // Stores: on every RAM here a store completes in its own cycle.
    MEASURE(c, i, {
        uint32_t x = seed;
        for (int k = 0; k < n; k++)
            data[k] = x + (uint32_t)k;
    });
    report("store loop", n, c, i, 0);

    // Loads: the clocked RAM (as on the board) answers a load one cycle late.
    MEASURE(c, i, {
        uint32_t s = 0;
        for (int k = 0; k < n; k++)
            s += data[k];
        result = s;
    });
    report("load loop", n, c, i, 0);

    // Multiply: RV32I has no mul instruction, so a * b is a call to libgcc's
    // __mulsi3: a loop that adds and shifts once per bit of one operand, until
    // the bits left are 0. So its cost depends on that operand's value (here
    // a value that changes every iteration: mostly 32 rounds).
    MEASURE(c, i, {
        uint32_t x = seed;
        for (int k = 0; k < n; k++)
            x = x * mul_b + 1;
        result = x;
    });
    report("multiply (libgcc)", n, c, i, 0);

    // Divide: __udivsi3, a shift-and-subtract loop (32 steps, or fewer).
    MEASURE(c, i, {
        uint32_t x = 0;
        for (int k = 0; k < n; k++)
            x += (seed + (uint32_t)k) / 7u;
        result = x;
    });
    report("divide by 7", n, c, i, 0);

    // Printing: each character is a store to the console, which waits while
    // the serial line is still sending the previous one: the CPU stalls.
    MEASURE(c, i, puts("  (a line of 32 characters ...)\n"));
    report("print 32 characters", 32, c, i, 0);

    uint64_t tc = rdcycle64(), ti = rdinstret64();
    printf("since reset: %llu cycles, %llu instructions\n",
           (unsigned long long)tc, (unsigned long long)ti);
    return 0;
}
