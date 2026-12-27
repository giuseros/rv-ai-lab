// gdb_io.c — gdb_tb's program built for GDB (build/gdb/gdb_io: SOC_GDB_IO),
// whose console goes through GDB. No printf, and linked with --gc-sections
// (Makefile): ~1 KB, quick to send in simulation.
//
// It prints "hi 42\n", then a prompt "> " (no newline), reads one character
// and prints "got <it>\n"; reads another and prints "eof" or "more" (no
// newline), then returns 3.
//   - Under GDB (the testbench plays it): each line is one Fwrite request (and
//     GDB writing only part of one gets the rest asked again); the prompt is
//     still buffered when getchar runs, which sends it first (else it would not
//     show before the program waits); characters come from Fread, and an Fread
//     answered 0 (end of file) is getchar's -1; main's return is exit(3), which
//     sends the "eof" still buffered, then W03.
//   - Run by the bootloader, without GDB (mtvec is its own trap_entry): the
//     same build prints on the serial line and reads from it; exit code 3.
#include "soc.h"

// Its own handler, so that runtime.c's trap_report (and printf with it) is not
// linked. No trap is expected: one would end the program with code 0xBAD.
void trap_handler(struct trap_frame *f)
{
    (void)f;
    exit(0xBAD);
}

int main(void)
{
    puts("hi ");
    print_dec(42);
    putchar('\n');
    puts("> ");
    int c = getchar();
    puts("got ");
    putchar(c);
    putchar('\n');
    puts(getchar() < 0 ? "eof" : "more");
    return 3;
}
