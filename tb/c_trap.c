// c_trap.c — the runtime's trap path: trap.S's frame, a handler in C, nesting.
//
// The handler sees, and may change, every register of the interrupted program
// through the frame; this checks each part of that:
//   - crt0 put trap_entry in mtvec;
//   - every register (but x0) is saved to its own slot, and comes back from
//     the frame: the assembly below gives each one a value of its own
//     (0xA5nnnnnn for xn), and the handler inverts every one in the frame and
//     moves sp down 16, so a register restored from the wrong slot, or not
//     restored at all (left as it happened to be), shows;
//   - the frame holds the right pc, cause, tval, status and argument registers;
//   - a system call: the handler's f->x[10] is what a0 holds afterwards;
//   - a trap inside the handler (it makes a system call of its own) returns to
//     the right place twice, and MIE comes back as it was: 0 here, and
//     without the frame's status the nested mret would leave MIE = 1;
//   - finally an unhandled trap goes to trap_report(), which prints the frame
//     and exits with 0xBAD000 + mcause: 0xBAD002 is what soc_tb expects. Any
//     failure before that exits with the number of failures instead.

#include "soc.h"

#define SYS_ADD 1u                  // a7: the call number; a0 = a0 + a1
#define V(n) (0xA5000000u + (uint32_t)(n) * 0x010101u)   // regs_through_trap's xn
#define SYS_FLIP V(17)              // its a7: invert every register, sp -= 16

static volatile int traps;
static struct trap_frame seen;      // the frame of the last trap, as it arrived
static struct trap_frame bp_seen;   // the ebreak's, before its nested ecall
static int failures;

static void check(const char *what, uint32_t got, uint32_t want)
{
    if (got != want) {
        printf("FAIL %s = %08x, expected %08x\n", what, (unsigned)got, (unsigned)want);
        failures++;
    }
}

// ecall with a7 = SYS_ADD; *at = the ecall's address
static uint32_t sys_add(uint32_t a, uint32_t b, uint32_t *at)
{
    register uint32_t a0 __asm__("a0") = a;
    register uint32_t a1 __asm__("a1") = b;
    register uint32_t a7 __asm__("a7") = SYS_ADD;
    uint32_t pc;
    __asm__ __volatile__ ("auipc %0, 0\n\tecall"
                          : "=&r"(pc), "+r"(a0) : "r"(a1), "r"(a7) : "memory");
    *at = pc + 4;
    return a0;
}

void trap_handler(struct trap_frame *f)
{
    seen = *f;
    traps = traps + 1;
    uint32_t at;
    switch (f->cause) {
    case TRAP_ECALL:
        if (f->x[17] == SYS_ADD)
            f->x[10] = f->x[10] + f->x[11];
        if (f->x[17] == SYS_FLIP) {
            for (int n = 1; n < 32; n++)
                if (n != 2)
                    f->x[n] = ~f->x[n];
            f->x[2] -= 16;
        }
        f->pc += 4;
        return;
    case TRAP_BREAKPOINT:           // a0 += 100, by a system call: a nested trap
        bp_seen = *f;
        f->x[10] = sys_add(f->x[10], 100, &at);
        f->pc += 4;
        return;
    default:
        trap_report(f);
    }
}

// regs_through_trap(out): every register but sp gets V(n), then an ecall (a7 =
// SYS_FLIP: the handler inverts them all in the frame and moves sp down 16),
// then sp += 16 and all are stored to out[1..31]; out[0] = sp before the ecall
// (out[2] is sp after, back up 16). The registers C
// expects back (ra, gp, tp, s0-s11) are saved and restored around it, at
// 132..188 of its own 192 bytes: never below sp, where trap.S puts the frame.
void regs_through_trap(uint32_t *out);
__asm__ (
    "    .text\n"
    "    .globl regs_through_trap\n"
    "regs_through_trap:\n"
    "    addi  sp, sp, -192\n"
    "    sw    a0, 128(sp)\n"
    "    .set  o, 132\n"
    "    .irp  r, ra, gp, tp, s0, s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11\n"
    "    sw    \\r, o(sp)\n"
    "    .set  o, o + 4\n"
    "    .endr\n"
    "    sw    sp, 0(sp)\n"             // out[0]: sp before
    "    .irp  n, 1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31\n"
    "    li    x\\n, 0xA5000000 + \\n * 0x010101\n"
    "    .endr\n"
    "    ecall\n"
    "    addi  sp, sp, 16\n"            // undo the handler's sp -= 16
    "    .irp  n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31\n"
    "    sw    x\\n, 4 * \\n(sp)\n"
    "    .endr\n"
    "    .set  o, 132\n"
    "    .irp  r, ra, gp, tp, s0, s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11\n"
    "    lw    \\r, o(sp)\n"
    "    .set  o, o + 4\n"
    "    .endr\n"
    "    lw    a0, 128(sp)\n"
    "    li    t0, 0\n"                 // copy the 32 words to out
    "1:  add   t1, sp, t0\n"
    "    lw    t2, 0(t1)\n"
    "    add   t1, a0, t0\n"
    "    sw    t2, 0(t1)\n"
    "    addi  t0, t0, 4\n"
    "    li    t1, 128\n"
    "    blt   t0, t1, 1b\n"
    "    addi  sp, sp, 192\n"
    "    ret\n"
);

int main(void)
{
    uint32_t at, r, out[32];
    char name[16];

    check("mtvec = trap_entry", csr_read(mtvec), (uint32_t)trap_entry);

    // a system call: the result comes back in a0 through the frame
    r = sys_add(40, 2, &at);
    check("sys_add(40, 2)", r, 42);
    check("traps after ecall", (uint32_t)traps, 1);
    check("frame pc", seen.pc, at);
    check("frame cause", seen.cause, TRAP_ECALL);
    check("frame tval", seen.tval, 0);
    check("frame status (MIE 0, MPIE 0)", seen.status, 0x1800u);
    check("frame a0", seen.x[10], 40);
    check("frame a1", seen.x[11], 2);
    check("frame a7", seen.x[17], SYS_ADD);
    check("frame x0", seen.x[0], 0);

    // every register survives a trap
    regs_through_trap(out);
    check("traps after regs", (uint32_t)traps, 2);
    check("sp after = sp before (-16 +16)", out[2], out[0]);
    check("frame sp = sp at the ecall", seen.x[2], out[0]);
    for (int n = 1; n < 32; n++) {
        if (n == 2) continue;
        snprintf(name, sizeof name, "x%d after", n);
        check(name, out[n], ~V(n));          // the frame's value, inverted
        snprintf(name, sizeof name, "frame x%d", n);
        check(name, seen.x[n], V(n));        // as saved
    }

    // a trap inside the handler: ebreak -> the handler's own ecall
    register uint32_t a0 __asm__("a0") = 5;
    uint32_t pc;
    __asm__ __volatile__ ("auipc %0, 0\n\tebreak" : "=&r"(pc), "+r"(a0) :: "memory");
    r = a0;
    check("ebreak -> nested sys_add: a0", r, 105);
    check("traps after nesting", (uint32_t)traps, 4);
    check("ebreak frame pc", bp_seen.pc, pc + 4);
    check("ebreak frame tval", bp_seen.tval, pc + 4);
    check("ebreak frame cause", bp_seen.cause, TRAP_BREAKPOINT);
    check("nested frame cause", seen.cause, TRAP_ECALL);
    check("nested frame status (in a handler: MIE 0)", seen.status, 0x1800u);
    // mret sets MPIE = 1, MIE = the saved MPIE = 0: 0x1880. Without the frame's
    // status the nested mret's MPIE = 1 would reach MIE: 0x1888.
    check("mstatus after nesting (MIE still 0)", csr_read(mstatus), 0x1880u);

    printf("c_trap: %d traps, %d failures\n", traps, failures);
    if (failures)
        return failures;

    // an unhandled trap: trap_report prints the frame and exits 0xBAD002
    __asm__ __volatile__ (".word 0x0000000B" ::: "memory");    // custom-0, illegal
    printf("FAIL: still running after an unhandled trap\n");
    return 1;
}
