# rv-ai-lab

A RISC-V (RV32I) core and a small SoC in Verilog, built **simulation-first** as a
lab for exploring microarchitecture: pipelining, caches, branch prediction, and
eventually custom accelerators. Built by a human and an AI, together.

## How this is built

This is a pair project between Giuseppe Rossini and Claude, Anthropic's AI
assistant, working in Claude Code.

- The single-cycle core (`regfile`, `alu`, `decoder`, `memory`, `control`, `cpu`)
  was written by hand, to learn Verilog properly.
- From the SoC onward, Claude implements and Giuseppe reviews, steering the design
  and asking questions until each piece is understood.
- Testbenches, test programs and tooling are Claude's. Commits it co-authored say so.
- [`CLAUDE.md`](CLAUDE.md) holds the conventions the AI works from: dialect,
  testbench rules, design decisions.

## What is here

- A **single-cycle RV32I core**: one instruction per clock, strict Verilog-2005.
- A **SoC** around it: a valid/ready **bus**, 32 KiB of RAM, and a memory-mapped
  **console** and exit register, so programs can print and finish.
- A self-checking testbench for every module. Every test program runs at memory
  latencies 0, 1 and 3 and must produce identical results; key testbenches are
  checked with mutation testing (deliberately broken RTL must make them fail).
- The **official RISC-V architecture tests** too
  ([riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test), with the
  [Sail](https://github.com/riscv/sail-riscv) formal model supplying the expected
  answers): 76 tests of RV32I, Zicsr, machine mode and exceptions, all passing. They
  are written independently of this project, so they catch misreadings of the spec
  that our own tests would share. See [`arch-test/`](arch-test/README.md).

## Project structure

- **[`rtl/`](rtl/)**: the hardware. The core (`cpu.v` and its parts: register file,
  ALU, decoder, control, CSRs) and the SoC around it (`soc.v`: bus, RAM, console,
  serial port). Plain Verilog-2005 with nothing board-specific, so any board can use it.
- **[`tb/`](tb/)**: the tests. Each module has a self-checking testbench
  (`<mod>_tb.v`), and `soc_tb.v` runs every regression program, in assembly and C, on
  four kinds of memory.
- **[`sw/`](sw/)**: the software that runs on the core. A small C runtime (startup
  code, trap handling, `printf` and friends), example programs, and the bootloader
  with its GDB stub.
- **[`boards/`](boards/)**: one folder per FPGA board, with what only that board needs:
  its top-level modules, pins, timing constraints and Quartus build script.
- **[`tools/`](tools/)**: the PC's side of the serial line: `load.py` sends a program
  to the bootloader, then becomes a terminal.
- **[`arch-test/`](arch-test/README.md)**: the configuration that runs the official
  RISC-V architecture tests on the core.

Everything generated goes to `build/` (gitignored). The [`Makefile`](Makefile) has every
command, and [`CLAUDE.md`](CLAUDE.md) the conventions and design decisions in full.

## Quick start

```sh
sudo apt install -y iverilog gtkwave gcc-riscv64-unknown-elf

make run PROG=hello            # compile and run sw/test/hello.c
make run PROG=count            # run sw/test/count.S: output, exit code, cycles, CPI
make run PROG=count TRACE=1    # ...plus every instruction it executed
make run PROG=count LAT=3      # ...with memory answering 3 cycles late
make sim MOD=soc               # the system regression (also: regfile alu decoder
                               #   memory control bus)
make wave MOD=soc              # open the waveform in gtkwave
make arch-setup                # once: the official tests, Sail and GCC 15 (~3 GB)
make arch                      # run the official tests on the core
```

To write your own program, copy [`sw/test/hello.c`](sw/test/hello.c) (C, using
[`sw/rt/soc.h`](sw/rt/soc.h): `puts`, `print_dec`, `exit`) or
[`sw/test/count.S`](sw/test/count.S) (assembly: a store of a byte to `0x1000_0000` prints it,
a store of a word to `0x1000_0004` exits with that code). There is no C library:
RV32I has no multiply or divide instruction, so GCC calls libgcc for those.

## On the board

Each supported board is a folder in [`boards/`](boards/), and `BOARD=` picks one (the
default is `de10-lite`; see [Tested boards](#tested-boards)). The FPGA runs a bootloader
([`sw/boot/boot.c`](sw/boot/boot.c)), built into the bitstream once; programs then
arrive over a USB-serial adapter wired to the board's GPIO header, in about a second.

```sh
make program BOARD=<board> TOP=soc PROG=boot   # build (Quartus) and load the bitstream
make load    BOARD=<board> PROG=primes         # send a program, then a terminal
make gdb     BOARD=<board> PROG=gdb_demo       # or debug it with GDB (gdb-multiarch)
```

`BOARD` also selects the JTAG cable and the serial adapter (by its USB id), so several
boards can be plugged in at once; `PORT=` overrides the serial port. Each board's
testbench simulates its top before anything is built:
`make fpga-sim BOARD=<board> TOP=soc`.

`make load` and `make gdb` wait for the bootloader: press the board's reset button
(KEY[0] on both tested boards), or pass `NOW=1` if it is already waiting. `make gdb`
then starts GDB connected to it and loads the program: then `break`, `continue`,
`next`, `step`, `print`, `bt`, `finish` as usual. The bootloader contains a GDB stub
([`sw/boot/gdbstub.c`](sw/boot/gdbstub.c)) speaking GDB's remote protocol over the
serial line; breakpoints are `ebreak`s GDB writes into RAM, and stepping is GDB
planting one after each instruction. The program is built for GDB (`-Og`, and its
`printf`/`getchar` go through GDB's console).

## Tested boards

Both are Intel (Altera) FPGAs, built with Quartus Prime Lite from the command line.
The core runs at 25 MHz on both, from a PLL: the single-cycle core's critical path
doesn't make 50 MHz.

| | Terasic DE10-Lite | Terasic DE10-Nano |
|---|---|---|
| FPGA | MAX 10 10M50 | Cyclone V SoC 5CSEBA6 (FPGA side only; the ARM cores are unused) |
| `BOARD=` | `de10-lite` | `de10-nano` |
| tops | `blinky`, `uart_hello`, `uart_echo`, `soc` | `blinky`, `uart_hello`, `soc` |
| verified on the board | programs in the bitstream, the bootloader (`make load`), GDB (`make gdb`) | the same |
| SoC with the bootloader | ~4,200 LEs, 33 M9K block RAMs, Fmax ~30 MHz | 1,744 ALMs, 65 M10K block RAMs, Fmax 37.5 MHz |
| serial adapter | PL2303, set to 3.3 V | SparkFun CP2103 (3.3 V) |
| exit code shown on | HEX5..0, the 7-segment displays | LED[7:0], one byte at a time, chosen by SW[1:0] |

The serial adapter is not part of either board: three wires to the GPIO header JP1
(pin numbers from Terasic's manuals; leave the adapter's power pin unconnected):

| JP1 pin | DE10-Lite | DE10-Nano |
|---:|---|---|
| 28 | FPGA TX -> adapter RXD | not used (never make it an output: the CP2103's 4-wire plug joins it to the adapter's GPIO0) |
| 30 | GND | GND |
| 32 | FPGA RX <- adapter TXD | FPGA TX -> adapter RXI |
| 34 | | FPGA RX <- adapter TXO |

The DE10-Nano also needs its own 5 V supply; its USB-Blaster is the Mini-B port beside
the HDMI connector. Pins, timing constraints and build scripts are in each board's folder.

## Memory map

| address | |
|---|---|
| `0x0000_0000` – `0x0000_7FFF` | RAM, 32 KiB (code and data share it) |
| `0x1000_0000` | console: store a byte to print it (and send it on the serial line) |
| `0x1000_0004` | exit: store a word to end the program with that code |
| `0x1000_0008` | RX_DATA: load = the oldest byte received (`0x8000_0000` if none) |
| `0x1000_000C` | RX_STAT: bit 0 a byte is waiting, bits 1-2 dropped / framing error |

## Roadmap

- [x] Single-cycle RV32I core
- [x] SoC: bus with valid/ready handshake, console, runner, slow-memory testing
- [x] Run C programs compiled with GCC (`crt0`, linker script, a small runtime)
- [x] CSRs and exceptions (traps), performance counters
- [x] On the FPGA (see [Tested boards](#tested-boards)): UART, a serial bootloader, a GDB stub
- [x] The official RISC-V architecture tests pass
- [ ] A pipelined core, compared against the single-cycle one
- [ ] Caches in front of a slower memory
- [ ] The M extension; a matmul accelerator

## License

MIT, see [LICENSE](LICENSE).
