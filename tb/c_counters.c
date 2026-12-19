// c_counters.c — regression test: the counter helpers in soc.h, from C
//
// p_csr tests the CSR instructions themselves; this tests what C programs use:
//
//   rdcycle/rdinstret  two reads in a row must give two values (GCC merges
//                      them if the asm is neither __volatile__ nor clobbers
//                      "memory"; without __volatile__ alone it moves them,
//                      which the sweep below catches)
//   rdcycle64          the high/low/high retry loop. The low half can carry
//   rdinstret64        between the two reads, but only if the carry lands in a
//                      window of a few cycles, so the test puts it there: it
//                      sets the counter to 2^32 - k below a known high half,
//                      reads at once, and sweeps k = 1..64. For some k the carry
//                      falls between the high read and the low read, whatever
//                      the memory latency (fetch never waits; this code has no
//                      loads or stores). A read without the retry then returns
//                      a value 2^32 off.
//
// It prints one line per test and exits with the number of failures.

#include "soc.h"

static int failures;

static void check(const char *name, int ok)
{
    if (ok) {
        puts("  ok  ");
    } else {
        failures++;
        puts("FAIL  ");
    }
    puts(name);
    putchar('\n');
}

// One 64-bit read per k, each just after the counter was set to
// HIGH:(2^32 - k): it must not be below that, nor more than a few cycles past.
// Returns the number of k that failed; *bad is the first such k's value.
#define HIGH  5u
#define SLACK 200u      // the read is a handful of instructions after the write

static int sweep_cycle(uint64_t *bad)
{
    int fails = 0;
    for (uint32_t k = 1; k <= 64; k++) {
        csr_write(mcycleh, HIGH);           // the low half is small: no carry here
        csr_write(mcycle, 0u - k);
        uint64_t v = rdcycle64();
        uint64_t start = ((uint64_t)HIGH << 32) | (0u - k);
        if (v - start > SLACK) {            // unsigned: below start is huge too
            if (fails++ == 0) *bad = v;
        }
    }
    return fails;
}

static int sweep_instret(uint64_t *bad)
{
    int fails = 0;
    for (uint32_t k = 1; k <= 64; k++) {
        csr_write(minstreth, HIGH);
        csr_write(minstret, 0u - k);
        uint64_t v = rdinstret64();
        uint64_t start = ((uint64_t)HIGH << 32) | (0u - k);
        if (v - start > SLACK) {
            if (fails++ == 0) *bad = v;
        }
    }
    return fails;
}

int main(void)
{
    // Two reads, two values. instret: the second read is a few instructions
    // after the first (GCC places them; usually adjacent: a difference of 1).
    uint32_t c0 = rdcycle(),   c1 = rdcycle();
    uint32_t i0 = rdinstret(), i1 = rdinstret();
    check("rdcycle twice: the counter moved", c1 != c0);
    check("rdinstret twice: 1..4 instructions apart", i1 - i0 >= 1 && i1 - i0 <= 4);

    uint64_t bad = 0;
    int n = sweep_cycle(&bad);
    if (n) printf("      %d of 64 wrong, first %08lx_%08lx\n", n,
                  (unsigned long)(bad >> 32), (unsigned long)bad);
    check("rdcycle64 across a carry, every timing", n == 0);

    n = sweep_instret(&bad);
    if (n) printf("      %d of 64 wrong, first %08lx_%08lx\n", n,
                  (unsigned long)(bad >> 32), (unsigned long)bad);
    check("rdinstret64 across a carry, every timing", n == 0);

    // The counters were set to 5:xxxxxxxx above and keep running from there.
    check("cycleh = the high half written, + a carry", (rdcycle64() >> 32) == HIGH + 1);
    check("instreth = the high half written, + a carry", (rdinstret64() >> 32) == HIGH + 1);

    return failures;
}
