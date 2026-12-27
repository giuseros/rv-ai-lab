// gdbstub.c — GDB's remote serial protocol over the UART, in the bootloader.
//
// GDB, on the PC, debugs a program on the board by sending it short text
// commands, packets, and reading the answers (GDB manual, "Remote Protocol"):
//
//     $<data>#<checksum>       checksum = the sum of the data bytes, mod 256,
//                              as two hex digits
//
// The receiver answers every packet with '+' (got it) or '-' (bad checksum:
// send it again). The stub answers each command with one packet; an empty one
// means "not supported", and GDB then does without (or uses another command).
//
// The commands served here, enough to see and change the program's state:
//   qSupported...   what we accept: PacketSize=200 (hex: 512 bytes of data)
//   ?               why the program stopped: S<signal>, below (S05 before
//                   it has run: SIGTRAP, as if at a breakpoint at its entry)
//   g               every register: x0..x31, then pc, each 8 hex digits in
//                   memory order (little-endian: x10 = 0x1234 is "34120000")
//   G<264 digits>   write them all (x0 stays 0)                   -> OK
//   p<n>            register n (hex: 0..1f = x0..x31, 20 = pc)
//   P<n>=<8 digits> write register n                              -> OK
//   m<addr>,<len>   read len bytes of memory: 2 hex digits each
//   M<addr>,<len>:<digits>   write them                           -> OK
//   c[<addr>]       continue (at addr, if given). No answer now: the answer
//                   is the stop reply, sent when the program next traps
//   C<sig>[;<addr>] the same; the signal is not delivered (nothing to deliver
//                   it to: the program's own trap handler is not installed)
//   D               detach: OK. A program that has run continues (its next
//                   trap stops it again, and the stub waits for GDB to come
//                   back); one that has not: back to the bootloader
//   k               kill: no answer; back to the bootloader (restarted)
//   F<ret>[,<errno>[,C]]   GDB's answer to a File-I/O request (below): a0 =
//                   ret, and the program continues after its ecall; with C
//                   (Ctrl-C was pressed meanwhile) it stops instead: S02
// A malformed command gets E01. Anything else (GDB asks for threads, trace
// status, symbol lookups, binary writes, ...) gets the empty answer.
//
// The program stops when it traps (gdbtrap.S): the stub sends the stop reply
// S<signal>, as GDB numbers them (gdb/signals.def, not the host's):
//   ebreak                                   S05  SIGTRAP (GDB's breakpoints)
//   illegal instruction                      S04  SIGILL
//   misaligned load, store or jump target    S0a  SIGBUS
//   ecall                                    S0c  SIGSYS
// and GDB says "Program received signal SIGILL" and so on. pc = the trapping
// instruction: continuing re-runs it (and traps again) unless GDB moves pc.
// GDB needs no single-step command: for RISC-V it steps by planting an ebreak
// after the instruction (m/M) and continuing.
//
// Console I/O, for a program built for GDB (make gdb: soc.h's SOC_GDB_IO).
// Under GDB the serial line carries packets, so the program can't use it
// itself: it asks with an ecall, as a program asks its kernel, a7 = the call
// (Linux's numbers), a0..a2 its arguments. The stub passes the request on to
// GDB as File-I/O (GDB manual, "File-I/O Remote Protocol Extension"), sent
// instead of a stop reply:
//   a7 = 64  write(fd, buf, len)  ->  Fwrite,<fd>,<buf>,<len>   GDB reads buf
//            with m, prints it on its own console, answers F<len>
//   a7 = 63  read(fd, buf, len)   ->  Fread,<fd>,<buf>,<len>    GDB reads its
//            console, writes the bytes with M, answers F<count>
//   a7 = 93  exit(code)           ->  W<code & 0xff>: GDB says "exited with
//            code ...", and lets go: the stub restarts the bootloader
// Any other ecall is a stop (S0c), as above.
//
// The registers are a struct trap_frame (soc.h: trap.S's frame), because its
// first 33 words are exactly what GDB's g packet holds for RV32: x0..x31, pc.
// Memory is read and written where it is, one byte at a time (lbu/sb: no
// alignment to get wrong). Careful with I/O: reading RX_DATA takes a byte.
//
// Everything a packet holds fits in buf, and each answer is built in the same
// buffer: the command is fully parsed before its answer overwrites it.

#include "gdbstub.h"

#define BUF 0x200                       // a packet's data, between '$' and '#'
static char buf[BUF + 1];               // + the terminating NUL
_Static_assert(BUF == 0x200, "qSupported's answer says PacketSize=200");

static const char hexdigit[] = "0123456789abcdef";

struct trap_frame gdb_frame;            // the program's registers (gdbstub.h)
static uint32_t stop_sig;               // why it stopped (? answers S<stop_sig>)

enum { GDB_GO, GDB_DETACH, GDB_KILL };  // what gdb_serve returns: GDB said c, D, k

static int unhex(int c)                 // a hex digit's value, -1 if not one
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

// A number as GDB writes addresses, lengths and register numbers: hex, most
// significant digit first, any length. Returns the text after it, or 0 if p
// does not start with a digit.
static const char *number(const char *p, uint32_t *v)
{
    const char *start = p;
    uint32_t n = 0;
    int d;
    while ((d = unhex(*p)) >= 0) {
        n = (n << 4) | (uint32_t)d;
        p++;
    }
    *v = n;
    return p == start ? 0 : p;
}

static int byte_at(const char *p)       // two hex digits, -1 if not
{
    int h = unhex(p[0]);
    if (h < 0) return -1;               // (p[0] may be the NUL: stop before p[1])
    int l = unhex(p[1]);
    if (l < 0) return -1;
    return (h << 4) | l;
}

// A register value: 8 digits, the lowest byte first (memory order).
static char *put_word(char *o, uint32_t w)
{
    for (int i = 0; i < 4; i++, w >>= 8) {
        *o++ = hexdigit[(w >> 4) & 15];
        *o++ = hexdigit[w & 15];
    }
    return o;
}

static const char *get_word(const char *p, uint32_t *w)    // 0 if not 8 digits
{
    uint32_t v = 0;
    for (int i = 0; i < 32; i += 8, p += 2) {
        int b = byte_at(p);
        if (b < 0) return 0;
        v |= (uint32_t)b << i;
    }
    *w = v;
    return p;
}

// GDB's register n: 0..31 = x0..x31, 32 = pc; 0 for any other n.
static uint32_t *reg(struct trap_frame *f, uint32_t n)
{
    if (n < 32)  return &f->x[n];
    if (n == 32) return &f->pc;
    return 0;
}

// Receive one packet into buf, NUL-terminated, and acknowledge it. A bad one
// (checksum wrong, or longer than buf) gets '-', and we wait for GDB to send
// it again. A '$' inside a packet starts a new one: the old one was cut short.
static void get_packet(int dollar)
{
    for (;;) {
        if (!dollar)
            while (getchar() != '$')
                ;                       // '+' acks, junk before a packet
        dollar = 0;
        uint32_t n = 0, sum = 0;
        int c;
        while ((c = getchar()) != '#') {
            if (c == '$') { n = sum = 0; continue; }
            if (n < BUF) buf[n] = (char)c;
            n++;
            sum += (uint32_t)c;
        }
        int h = unhex(getchar());
        int l = unhex(getchar());
        if (n <= BUF && h >= 0 && l >= 0 && (uint32_t)((h << 4) | l) == (sum & 255)) {
            buf[n] = 0;
            putchar('+');
            return;
        }
        putchar('-');
    }
}

// Send buf as a packet, again for as long as GDB answers '-'. Returns GDB's
// answer: '+', or '$' if GDB went straight on to its next packet (then that
// '$' is already read, and get_packet must not wait for another).
static int put_packet(void)
{
    int c;
    do {
        uint32_t sum = 0;
        putchar('$');
        for (const char *p = buf; *p; p++) {
            putchar(*p);
            sum += (uint8_t)*p;
        }
        putchar('#');
        putchar(hexdigit[(sum >> 4) & 15]);
        putchar(hexdigit[sum & 15]);
        c = getchar();
    } while (c == '-');
    return c;
}

static void answer(const char *s)       // a fixed answer, into buf
{
    char *o = buf;
    while ((*o++ = *s++))
        ;
}

static void stop_reply(void)            // S<stop_sig>, into buf
{
    buf[0] = 'S';
    buf[1] = hexdigit[stop_sig >> 4];
    buf[2] = hexdigit[stop_sig & 15];
    buf[3] = 0;
}

static int starts(const char *s, const char *prefix)
{
    while (*prefix)
        if (*s++ != *prefix++) return 0;
    return 1;
}

// Answer GDB's packets about the program in gdb_frame until GDB says continue,
// detach or kill. dollar = 1: the first packet's '$' is already read.
static int gdb_serve(int dollar)
{
    struct trap_frame *f = &gdb_frame;
    for (;;) {
        get_packet(dollar);
        const char *p = buf + 1;        // after the command letter
        char *o = buf;                  // the answer, built over the packet
        uint32_t a, n, v, *r;

        switch (buf[0]) {
        case '?':
            stop_reply();
            break;

        case 'c':                       // c[addr]
            a = f->pc;
            if (*p && (!(p = number(p, &a)) || *p)) { answer("E01"); break; }
            f->pc = a;
            return GDB_GO;

        case 'C':                       // C<sig>[;addr]: sig is ignored
            a = f->pc;
            if (!(p = number(p, &v)) ||
                (*p == ';' && !(p = number(p + 1, &a))) || *p) {
                answer("E01");
                break;
            }
            f->pc = a;
            return GDB_GO;

        case 'g':
            for (n = 0; n < 33; n++)
                o = put_word(o, *reg(f, n));
            *o = 0;
            break;

        case 'G': {
            uint32_t w[33];             // all or nothing: parse first, then write
            for (n = 0; n < 33 && p; n++)
                p = get_word(p, &w[n]);
            if (!p || *p) { answer("E01"); break; }
            for (n = 1; n < 33; n++)    // from 1: x0 is 0
                *reg(f, n) = w[n];
            answer("OK");
            break;
        }

        case 'p':
            p = number(p, &n);
            if (!p || *p || !(r = reg(f, n))) { answer("E01"); break; }
            *put_word(o, *r) = 0;
            break;

        case 'P':
            p = number(p, &n);
            if (!p || *p != '=' || !(p = get_word(p + 1, &v)) || *p || !(r = reg(f, n))) {
                answer("E01");
                break;
            }
            if (n != 0)
                *r = v;
            answer("OK");
            break;

        case 'm':
            p = number(p, &a);
            if (!p || *p != ',' || !(p = number(p + 1, &n)) || *p || n > BUF / 2) {
                answer("E01");
                break;
            }
            for (uint32_t i = 0; i < n; i++) {
                uint32_t b = *(volatile uint8_t *)(a + i);
                *o++ = hexdigit[b >> 4];
                *o++ = hexdigit[b & 15];
            }
            *o = 0;
            break;

        case 'M': {
            p = number(p, &a);
            if (!p || *p != ',' || !(p = number(p + 1, &n)) || *p != ':' || n > BUF / 2) {
                answer("E01");
                break;
            }
            p++;                        // (n <= BUF/2: 2 * n can't wrap round)
            uint32_t i = 0;             // all digits checked before any byte is written
            while (i < 2 * n && unhex(p[i]) >= 0)
                i++;
            if (i != 2 * n || p[i]) { answer("E01"); break; }
            for (i = 0; i < n; i++)
                *(volatile uint8_t *)(a + i) = (uint8_t)byte_at(p + 2 * i);
            answer("OK");
            break;
        }

        case 'F': {                     // F<ret>[,<errno>[,C]]: a request done
            uint32_t neg = (*p == '-'), ret;
            if (!(p = number(p + neg, &ret)) ||
                (*p == ',' && !(p = number(p + 1, &v)))) {   // errno: not kept
                answer("E01");
                break;
            }
            int ctrl_c = *p == ',' && p[1] == 'C' && !p[2];
            if (*p && !ctrl_c) { answer("E01"); break; }
            f->x[10] = neg ? -ret : ret;                     // the call's result
            if (!ctrl_c)
                return GDB_GO;
            stop_sig = 2;               // SIGINT: stopped, after the call
            stop_reply();
            break;
        }

        case 'D':
            answer("OK");
            put_packet();
            return GDB_DETACH;

        case 'k':
            return GDB_KILL;

        case 'q':
            answer(starts(buf, "qSupported") ? "PacketSize=200" : "");
            break;

        default:
            answer("");
        }
        dollar = put_packet() == '$';
    }
}

// The bootloader saw GDB's first '$': serve GDB about a program not started yet.
void gdb_start(uint32_t entry)
{
    for (int n = 1; n < 32; n++)        // (a previous session may have set them)
        gdb_frame.x[n] = 0;
    gdb_frame.pc = entry;
    stop_sig = 5;                       // as if stopped at a breakpoint, at its entry
    if (gdb_serve(1) != GDB_GO)
        return;                         // detach, kill: back to the bootloader
    csr_write(mtvec, (uint32_t)gdb_trap_entry);     // its traps come to us
    gdb_resume();
}

static uint32_t signal_of(uint32_t cause)          // GDB's numbers (gdb/signals.def)
{
    switch (cause) {
    case TRAP_ILLEGAL:          return 4;   // SIGILL
    case TRAP_INSTR_MISALIGNED:
    case TRAP_LOAD_MISALIGNED:
    case TRAP_STORE_MISALIGNED: return 10;  // SIGBUS
    case TRAP_ECALL:            return 12;  // SIGSYS
    default:                    return 5;   // SIGTRAP: ebreak
    }
}

extern __attribute__((noreturn)) void _start(void);    // crt0: the bootloader again

#define SYS_READ   63                   // the ecalls passed on to GDB (a7)
#define SYS_WRITE  64
#define SYS_EXIT   93

static char *put_hex(char *o, uint32_t v)          // hex, no leading zeros
{
    int s = 28;
    while (s > 0 && !(v >> s))
        s -= 4;
    for (; s >= 0; s -= 4)
        *o++ = hexdigit[(v >> s) & 15];
    return o;
}

// The program trapped (gdbtrap.S has saved it in gdb_frame): tell GDB, then
// serve it. Returning continues the program (gdbtrap.S's gdb_resume).
void gdb_stop(void);                    // (called from gdbtrap.S only)
void gdb_stop(void)
{
    struct trap_frame *f = &gdb_frame;
    uint32_t cause = csr_read(mcause), call = f->x[17];
    if (cause == TRAP_ECALL && call == SYS_EXIT) {
        buf[0] = 'W';
        buf[1] = hexdigit[(f->x[10] >> 4) & 15];
        buf[2] = hexdigit[f->x[10] & 15];
        buf[3] = 0;
        put_packet();
        _start();                       // the program is over, and GDB lets go
    }
    if (cause == TRAP_ECALL && (call == SYS_READ || call == SYS_WRITE)) {
        char *o = buf;
        for (const char *s = call == SYS_READ ? "Fread," : "Fwrite,"; *s; )
            *o++ = *s++;
        o = put_hex(o, f->x[10]);
        *o++ = ',';
        o = put_hex(o, f->x[11]);
        *o++ = ',';
        *put_hex(o, f->x[12]) = 0;
        f->pc += 4;                     // GDB's F answer continues after the ecall
    } else {
        stop_sig = signal_of(cause);
        stop_reply();
    }
    if (gdb_serve(put_packet() == '$') == GDB_KILL)
        _start();                       // kill: the bootloader, from the start
}                                       // continue, detach: the program goes on
