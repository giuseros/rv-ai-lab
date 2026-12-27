// soc.h — what a C program needs to know about the rv-ai-lab SoC
//
// There is no operating system and no C library: this is the whole "standard
// library" a program gets. The console's registers are reached by loading
// from and storing to their addresses, through volatile pointers so that the
// compiler performs every access exactly as written (never merges, drops or
// reorders them: each one is an action, not a memory update; loading RX_DATA
// takes a byte, so even a load whose value is unused must happen).

#ifndef SOC_H
#define SOC_H

#include <stdint.h>     // freestanding headers: these come with the compiler
#include <stddef.h>

// Memory map. Keep in sync with rtl/soc_map.vh.
#define CONSOLE_ADDR 0x10000000u    // store a byte: print it
#define EXIT_ADDR    0x10000004u    // store a word: end the program with that code
#define RX_DATA_ADDR 0x10000008u    // load: the oldest byte received, or < 0 if none
#define RX_STAT_ADDR 0x1000000Cu    // load: receiver status; store: clear flags

#define CONSOLE (*(volatile uint8_t  *)CONSOLE_ADDR)
#define EXIT    (*(volatile uint32_t *)EXIT_ADDR)
#define RX_DATA (*(volatile int32_t  *)RX_DATA_ADDR)
#define RX_STAT (*(volatile uint32_t *)RX_STAT_ADDR)

// RX_STAT bits. WAITING is live; DROPPED and FRAMING are sticky: they stay set
// until a 1 is stored to them ("write 1 to clear"). Loading RX_STAT changes
// nothing, so it is safe to poll. To handle errors: s = RX_STAT, act on it,
// then RX_STAT = s clears exactly the flags that were seen.
#define RX_WAITING   1u     // a byte is waiting (RX_DATA would return it)
#define RX_DROPPED   2u     // a byte arrived with the FIFO full and was lost
#define RX_FRAMING   4u     // a byte arrived with a stop bit of 0 (kept anyway)

// Received bytes wait in a FIFO of this many bytes (console.v's RX_DEPTH):
// the program may fall this far behind the line before bytes are lost.
#define RX_FIFO_BYTES 16

// The character also goes out of the serial line. The line is slow, so a
// store that finds it still sending the previous character waits (the CPU
// stalls) until it is free: printing costs time, but nothing is ever lost.
static inline void uart_putchar(int c) { CONSOLE = (uint8_t)c; }

// Wait for a byte from the serial line and return it (0..255). One load both
// asks and takes: RX_DATA is negative while nothing has arrived. Unlike the
// standard getchar there is no EOF: it waits for as long as it takes.
static inline int uart_getchar(void)
{
    int32_t c;
    do c = RX_DATA; while (c < 0);
    return (int)c;
}

#ifndef SOC_GDB_IO
static inline void putchar(int c) { uart_putchar(c); }
static inline int getchar(void) { return uart_getchar(); }

// End the program now (returning from main does the same). The store waits
// until the serial line has sent everything printed.
static inline __attribute__((noreturn)) void exit(int code)
{
    EXIT = (uint32_t)code;
    for (;;) { }        // the testbench stops here; real hardware would idle
}
#else
// Built for GDB (make gdb): under GDB the serial line carries GDB's packets, so
// the console goes through GDB instead (runtime.c); without GDB, the line.
// Output is line-buffered (sent at each '\n'), getchar may return -1 (EOF on
// GDB's console), exit tells GDB the program has ended.
void putchar(int c);
int getchar(void);
__attribute__((noreturn)) void exit(int code);
#endif

// ---- CSRs: the counters (rtl/csr.v) ----
// A CSR is reached only through its own instructions, never by a load or a
// store, so C needs inline assembly. `name` is the CSR's assembler name
// (cycle, minstret, mcycleh, ...), pasted into the instruction text.
//   __volatile__  the asm has an effect the compiler can't see, so it stays
//                 where it is written and is never dropped. Without it GCC
//                 treats the read as a calculation it may move (out of a loop,
//                 before the csrw it was meant to follow: tb/c_counters.c
//                 catches that), and without "memory" as well it merges two
//                 reads into one (rdcycle() - rdcycle() became a constant 0).
//   "memory"      the asm may touch any memory, so no load or store moves
//                 across it: the code being measured stays between the two
//                 reads. (GCC 13 doesn't move them across a volatile asm even
//                 without it, but is allowed to.) Register-only arithmetic can
//                 still move: give measured code its input from memory and
//                 store its result.
// The ({ ... }) is a GCC "statement expression": a block with a value.
#define csr_read(name) ({ uint32_t v_; \
        __asm__ __volatile__ ("csrr %0, " #name : "=r"(v_) : : "memory"); v_; })
#define csr_write(name, v) \
        __asm__ __volatile__ ("csrw " #name ", %0" : : "r"((uint32_t)(v)) : "memory")

// The low 32 bits: enough to time anything shorter than 2^32 cycles (171 s at
// 25 MHz). `end - start` in uint32_t arithmetic is right even if the counter
// wrapped in between (modulo 2^32).
static inline uint32_t rdcycle(void)   { return csr_read(cycle); }
static inline uint32_t rdinstret(void) { return csr_read(instret); }

// All 64 bits. Two instructions read the two halves, and the low half can
// carry into the high one in between: high-then-low could pair the old high
// with the new (wrapped) low, 2^32 too small. So read high, low, high again,
// and retry until both highs agree: then no carry happened in between.
static inline uint64_t rdcycle64(void)
{
    uint32_t hi, lo;
    do {
        hi = csr_read(cycleh);
        lo = csr_read(cycle);
    } while (csr_read(cycleh) != hi);
    return ((uint64_t)hi << 32) | lo;
}

static inline uint64_t rdinstret64(void)
{
    uint32_t hi, lo;
    do {
        hi = csr_read(instreth);
        lo = csr_read(instret);
    } while (csr_read(instreth) != hi);
    return ((uint64_t)hi << 32) | lo;
}

// ---- traps (sw/rt/trap.S, runtime.c) ----
// crt0 points mtvec at trap_entry, which saves every register of the program
// into a frame on its stack and calls trap_handler(frame). When the handler
// returns, every register is loaded back from the frame, then mret: so the
// handler changes the program's registers by changing f->x[], and where it
// resumes by changing f->pc. pc points AT the trapping instruction; to carry
// on after it, add 4 (to retry it, change nothing).
//
// The runtime's own trap_handler is weak: a program that defines one replaces
// it. The default calls trap_report(): print the trap, exit 0xBAD000 + mcause
// (it shows as BAD0xx on the board's displays).
struct trap_frame {
    uint32_t x[32];     // x[n] = register n (x[10] = a0, ...), x[0] = 0, x[2] = sp
    uint32_t pc;        // mepc: where the program continues (written back)
    uint32_t cause;     // mcause, what happened (TRAP_*)
    uint32_t tval;      // mtval: the bad address, the instruction, or 0
    uint32_t status;    // mstatus as it was in the trap (written back)
};
_Static_assert(sizeof(struct trap_frame) == 144, "trap.S's FRAME");

#define TRAP_INSTR_MISALIGNED  0u   // a jump/branch to an address with bit 1 set
#define TRAP_ILLEGAL           2u   // tval = the instruction
#define TRAP_BREAKPOINT        3u   // ebreak; tval = its address
#define TRAP_LOAD_MISALIGNED   4u   // tval = the address
#define TRAP_STORE_MISALIGNED  6u   // tval = the address
#define TRAP_ECALL             11u  // ecall (from M-mode, the only mode); tval = 0
#define TRAP_EXIT_BASE         0xBAD000u

void trap_entry(void);                              // trap.S: what mtvec holds
void trap_handler(struct trap_frame *f);            // called on every trap
__attribute__((noreturn)) void trap_report(const struct trap_frame *f);
const char *trap_cause_name(uint32_t cause);        // "illegal instruction", ...

// sw/rt/runtime.c
// printf supports %d %i %u %x %X %c %s %p %%, '-' and '0' flags, a width, and
// l/ll (ll = 64-bit). No precision, no floating point. The format attribute
// makes GCC check the arguments against the format string (-Wformat).
int printf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
int snprintf(char *buf, size_t size, const char *fmt, ...)
    __attribute__((format(printf, 3, 4)));
// NOTE: unlike the standard puts, this one does NOT add a newline.
void puts(const char *s);                // print s (no newline added)
void print_dec(int32_t v);               // print v in decimal
void print_hex(uint32_t v);              // print v as 0x followed by 8 hex digits

// GCC may call these itself (struct copies, array initialisers), even in
// freestanding code, so every program must have them.
void  *memset(void *dst, int c, size_t n);
void  *memcpy(void *dst, const void *src, size_t n);
void  *memmove(void *dst, const void *src, size_t n);
int    memcmp(const void *a, const void *b, size_t n);
size_t strlen(const char *s);

#endif
