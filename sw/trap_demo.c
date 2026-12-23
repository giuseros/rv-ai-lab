// trap_demo.c — traps on the core, caught by a handler written in C.
//   make run PROG=trap_demo [SYNC=1]          on the board: make load PROG=trap_demo
//
// Each test runs one instruction that must trap (or, for a near miss, must
// not), in inline assembly so GCC can't change or drop it. The handler records
// mcause, mepc, mtval and mstatus, and returns to the instruction after the one
// that trapped. The test then compares what was recorded with what the
// hardware should have recorded, prints one line, and counts mismatches; the
// exit code is the number of failures.
//
// Every test starts with `auipc pc_, 0`: pc_ = the auipc's own address, so the
// instruction under test is at pc_ + 4. That is the expected mepc, and the
// expected mtval follows from it (ebreak: its PC; a jump: its target; an
// illegal instruction: the word at that address, read back from memory).
//
// The handler replaces the runtime's default trap_handler (soc.h): crt0 points
// mtvec at trap.S's trap_entry, which saves every register into a frame and
// calls it with the frame; what it leaves in f->pc is where the program goes on.

#include "soc.h"

// ---- the handler and what it records ----
static volatile uint32_t t_cause, t_epc, t_val, t_status;
static volatile int t_count;                // traps taken

void trap_handler(struct trap_frame *f)
{
    t_cause  = f->cause;
    t_epc    = f->pc;
    t_val    = f->tval;
    t_status = f->status;
    t_count  = t_count + 1;
    f->pc   += 4;                           // carry on after the trapping instruction
}

static int failures;

static void fail(const char *what, uint32_t got, uint32_t want)
{
    printf("      FAIL %s = %08x, expected %08x\n", what, (unsigned)got, (unsigned)want);
    failures++;
}

// Before each test: values no real trap records, so a trap that didn't happen
// can't pass on the previous one's values.
static int before;
static void poison(void)
{
    t_cause = t_epc = t_val = t_status = 0xFFFFFFFFu;
    before = t_count;
}

// A test that must have trapped exactly once, with these values.
static void trapped(const char *name, uint32_t cause, uint32_t epc, uint32_t val)
{
    printf("  %-18s mcause %2u %-30s mepc %08x mtval %08x", name,
           (unsigned)t_cause, trap_cause_name(t_cause), (unsigned)t_epc, (unsigned)t_val);
    int f = failures;
    if (t_count != before + 1) fail("traps taken", (uint32_t)(t_count - before), 1);
    if (t_cause != cause)      fail("mcause", t_cause, cause);
    if (t_epc != epc)          fail("mepc", t_epc, epc);
    if (t_val != val)          fail("mtval", t_val, val);
    // in the handler: MIE = 0, MPIE = the MIE before the trap (1), MPP = 11
    if (t_status != 0x1880u)   fail("mstatus in the handler", t_status, 0x1880u);
    if (failures == f) printf("  ok\n");
}

// A near miss: the same kind of instruction, legal this time: no trap.
static void no_trap(const char *name)
{
    printf("  %-18s no trap%*s", name, 62, "");
    if (t_count != before) fail("traps taken", (uint32_t)(t_count - before), 0);
    else printf("  ok\n");
}

static void check(const char *what, uint32_t got, uint32_t want)
{
    if (got != want) fail(what, got, want);
}

#define WORD_AT(a) (*(volatile uint32_t *)(a))
#define DEST 0x5A5A5A5Au            // a trapping instruction's rd keeps this
static uint32_t buf[4];             // .bss: the loads read it, the stores aim at it

int main(void)
{
    uint32_t pc, v;

    printf("trap_demo: traps caught by a C handler\n");

    // crt0 set mtvec. Its MODE bits read 0 (direct mode only): trap_entry + 1
    // reads back as trap_entry, and traps still land exactly on it.
    check("mtvec (set by crt0)", csr_read(mtvec), (uint32_t)trap_entry);
    csr_write(mtvec, (uint32_t)trap_entry | 1u);
    check("mtvec (MODE bits read 0)", csr_read(mtvec), (uint32_t)trap_entry);
    // MIE = 1 (no interrupt sources exist yet, so nothing can interrupt), so
    // that a trap's MPIE <- MIE, MIE <- 0 and mret's MIE <- MPIE all show.
    __asm__ __volatile__ ("csrsi mstatus, 8" ::: "memory");
    check("mstatus before", csr_read(mstatus), 0x1808u);   // MIE = 1, MPIE = 0 (reset)
    printf("mtvec = %08x\n\n", (unsigned)csr_read(mtvec));

    buf[0] = 0x80017FFFu; buf[1] = 0x11223344u; buf[2] = 0; buf[3] = 0;

    // ---- illegal instructions: mcause 2, mtval = the instruction itself ----
    printf("illegal instructions (rd must keep %08x):\n", (unsigned)DEST);
    poison(); v = DEST;
    __asm__ __volatile__ ("auipc %0, 0\n\t.word 0x1234500B" : "=&r"(pc), "+r"(v) :: "memory");
    trapped("custom-0 opcode", 2, pc + 4, WORD_AT(pc + 4));

    poison(); v = DEST;
    __asm__ __volatile__ ("auipc %0, 0\n\tcsrrw %1, cycle, %1" : "=&r"(pc), "+r"(v) :: "memory");
    trapped("write to cycle", 2, pc + 4, WORD_AT(pc + 4));
    check("csrrw rd", v, DEST);

    poison(); v = DEST;
    __asm__ __volatile__ ("auipc %0, 0\n\trdtime %1" : "=&r"(pc), "+r"(v) :: "memory");
    trapped("rdtime (no timer)", 2, pc + 4, WORD_AT(pc + 4));
    check("rdtime rd", v, DEST);

    // ---- ecall and ebreak ----
    printf("ecall, ebreak:\n");
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\tecall" : "=&r"(pc) :: "memory");
    trapped("ecall", 11, pc + 4, 0);
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\tebreak" : "=&r"(pc) :: "memory");
    trapped("ebreak", 3, pc + 4, pc + 4);

    // ---- misaligned loads: mcause 4, mtval = the address, rd not written ----
    uint32_t b = (uint32_t)buf;
    printf("loads (buf at %08x = %08x %08x):\n", (unsigned)b,
           (unsigned)buf[0], (unsigned)buf[1]);
    poison(); v = DEST;
    __asm__ __volatile__ ("auipc %0, 0\n\tlw %1, 2(%2)" : "=&r"(pc), "+r"(v) : "r"(b) : "memory");
    trapped("lw  buf+2", 4, pc + 4, b + 2);
    check("lw rd", v, DEST);
    poison(); v = DEST;
    __asm__ __volatile__ ("auipc %0, 0\n\tlh %1, 1(%2)" : "=&r"(pc), "+r"(v) : "r"(b) : "memory");
    trapped("lh  buf+1", 4, pc + 4, b + 1);
    check("lh rd", v, DEST);
    poison(); v = DEST;
    __asm__ __volatile__ ("auipc %0, 0\n\tlhu %1, 3(%2)" : "=&r"(pc), "+r"(v) : "r"(b) : "memory");
    trapped("lhu buf+3", 4, pc + 4, b + 3);
    check("lhu rd", v, DEST);
    poison();
    __asm__ __volatile__ ("lh %0, 2(%1)" : "=r"(v) : "r"(b) : "memory");
    no_trap("lh  buf+2");
    check("lh buf+2", v, 0xFFFF8001u);       // bytes 2..3 of 0x80017FFF, sign-extended
    poison();
    __asm__ __volatile__ ("lbu %0, 3(%1)" : "=r"(v) : "r"(b) : "memory");
    no_trap("lbu buf+3");
    check("lbu buf+3", v, 0x80u);

    // ---- misaligned stores: mcause 6, and nothing is written ----
    uint32_t d = 0x13579BDFu;
    printf("stores (data %08x):\n", (unsigned)d);
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\tsw %1, 6(%2)" : "=&r"(pc) : "r"(d), "r"(b) : "memory");
    trapped("sw  buf+6", 6, pc + 4, b + 6);
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\tsh %1, 5(%2)" : "=&r"(pc) : "r"(d), "r"(b) : "memory");
    trapped("sh  buf+5", 6, pc + 4, b + 5);
    check("buf[1] untouched", buf[1], 0x11223344u);
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\tsw %1, 1(%2)" : "=&r"(pc) : "r"(d), "r"(CONSOLE_ADDR) : "memory");
    trapped("sw  console+1", 6, pc + 4, CONSOLE_ADDR + 1);   // prints nothing
    poison();
    __asm__ __volatile__ ("sh %0, 10(%1)\n\tsb %0, 13(%1)" :: "r"(d), "r"(b) : "memory");
    no_trap("sh buf+10, sb +13");
    check("buf[2]", buf[2], 0x9BDF0000u);
    check("buf[3]", buf[3], 0x0000DF00u);

    // ---- misaligned jumps: mcause 0, mtval = the target, mepc = the jump ----
    printf("jumps and branches:\n");
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\tjalr x0, 2(%0)" : "=&r"(pc) :: "memory");
    trapped("jalr to pc+2", 0, pc + 4, pc + 2);
    poison();
    // jalr clears bit 0 of its target: pc + 13 -> pc + 12, past the nop
    __asm__ __volatile__ ("auipc %0, 0\n\tjalr x0, 13(%0)\n\tnop" : "=&r"(pc) :: "memory");
    no_trap("jalr to pc+13");
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\t.word 0x0060006F" : "=&r"(pc) :: "memory");  // jal x0, .+6
    trapped("jal  .+6", 0, pc + 4, pc + 10);
    poison();
    __asm__ __volatile__ ("auipc %0, 0\n\t.word 0x00000363" : "=&r"(pc) :: "memory");  // beq x0, x0, .+6
    trapped("beq  .+6 (taken)", 0, pc + 4, pc + 10);
    poison();
    __asm__ __volatile__ (".word 0x00001363" ::: "memory");                           // bne x0, x0, .+6
    no_trap("bne  .+6 (not)");

    // after every mret: MIE <- MPIE = 1, MPIE <- 1
    check("mstatus after", csr_read(mstatus), 0x1888u);

    printf("\n%d traps taken, %d failures\n", t_count, failures);
    return failures;
}
