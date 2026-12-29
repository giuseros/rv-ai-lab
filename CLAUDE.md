# rv-ai-lab — project context for Claude

A RISC-V (RV32I) core in Verilog, used as a platform for learning RTL properly and for
exploring microarchitecture. It started as a single-cycle core; the plan is to keep
going — pipelining, caches, branch prediction, and eventually custom units such as a
matmul accelerator — and compare designs against each other.

**Claude writes the RTL and the tests; the owner reviews to understand it.** (Phase 1's
RTL was written by hand to learn Verilog; from Phase 2 on Claude implements.) Work in
small, reviewable steps and explain each one: what every new signal is for, why the
design is shaped that way, and what the test proves.
Everything is **simulation-first**: no FPGA work until a design is verified in sim.

## Objectives
- Learn Verilog and HDL verification discipline the proper way.
- Run **GCC-compiled C programs** on the core.
- Use the core to explore design directions and measure them (cycles, CPI, hit rates).

Implications for how things are built now:
- **Keep tests architectural.** Check end state and program output, never internal
  timing, so the same tests verify a single-cycle, pipelined or cached core. The C
  programs from Phase 2 become the regression suite every future design must pass.
- **Keep module interfaces honest.** Today's memory answers instantly (async read); a
  cache only matters once memory has latency, so a ready/valid style interface will be
  needed before caches. Don't let the CPU assume zero-latency memory more than it has to.
- **Accelerators** can use RISC-V's reserved *custom-0* opcode (`0001011`), which the
  control unit currently treats as illegal, or sit behind memory-mapped registers.

## Toolchain (Ubuntu 24.04)
```sh
sudo apt install -y iverilog gtkwave gcc-riscv64-unknown-elf universal-ctags
```
FPGA: Quartus Prime Lite 25.1std (MAX 10 + Cyclone V only, no Questa) in
`~/altera_lite/25.1std`; the Makefile's `QUARTUS` points at its `quartus/bin`, so it
needn't be on `PATH`. USB-Blaster access needs a udev rule (vendor `09fb`, mode 0666).
**Vendor tools are used from the command line only, never their IDEs** (no GUI project
settings, no Platform Designer): projects are generated from the Tcl files in `boards/`.

## Layout and commands
```
rtl/<mod>.v      RTL                          rtl/*.vh   shared `define headers
tb/<mod>_tb.v    self-checking testbench      tb/p_*.S   regression programs (soc_tb)
tb/tb_lib.v      console_sink, retire_log,    tb/c_*.c   C regression programs (soc_tb)
                 uart_monitor / uart_driver (the PC's receiving / sending end of a serial line)
tb/run_tb.v      runs any one program         sw/test/   programs to run (make run, make load)
sw/rt/           C runtime: crt0.S, trap.S, link.ld, soc.h, runtime.c
sw/boot/         the bootloader (boot.c), in the bitstream, + its GDB stub (gdbstub.c,
                 gdbstub.h, gdbtrap.S)
tools/           host-side scripts: load.py (send a program to the bootloader, then a
                 terminal; standard library only, no pyserial)
boards/<board>/  one folder per FPGA board: <top>_top.v + <top>_top_tb.v (blinky = smoke
                 test, written first for every board), other board modules (any non-top
                 .v, e.g. max10_pll.v: built and simulated with every top), pins.tcl,
                 timing.sdc, build.tcl, reference/README.md (where to get the vendor
                 manuals; PDFs gitignored)
arch-test/       the official RISC-V architecture tests' config for our core (make arch):
                 test_config.yaml, rv-ai-lab.yaml (what we implement), sail.json (the same
                 for Sail), rvmodel_macros.h (print/halt on our SoC), link.ld
build/           generated artifacts (gitignored); Quartus runs in build/<board>/<top>/
                 (build/<board>/soc-<prog>/ for the SoC top: one per program);
                 build/ext/ = make arch-setup's downloads (make clean keeps it)
```
```sh
make sim  MOD=<mod>        # compile rtl/<mod>.v + tb/tb_lib.v + tb/<mod>_tb.v, run, check
                           #   (plus the submodules listed in the Makefile's DEPS_<mod>)
make wave MOD=<mod>        # same, then open build/<mod>.vcd in gtkwave
make run   PROG=<prog>     # run sw/test/<prog>.c|.S (or tb/): console output, exit code, CPI
                           #   LAT=1|3 for slow memory, SYNC=1 for the clocked RAM (as on
                           #   an FPGA), TRACE=1 for the retire log
make build/<prog>.hex      # assemble sw/ or tb/<prog>.S into a $readmemh image
make dis   PROG=<prog>     # disassemble a test program
make trace PROG=<prog>     # retire log: one line per executed instruction + its effect
                           #   ends with instructions, cycles and CPI; LAT=1|3 for slow RAM,
                           #   LAT=sync for the clocked RAM. Runs all of soc_tb, so only for
                           #   its programs; any other: make run PROG=<prog> TRACE=1
make fpga-sim BOARD=<b> TOP=<t>   # simulate boards/<b>/<t>_top.v with its testbench
make fpga     BOARD=<b> TOP=<t>   # Quartus: synthesise, fit, assemble, time; report LEs/Fmax
make program  BOARD=<b> TOP=<t>   # load the .sof over JTAG (volatile: gone at power-off)
                                  #   TOP=soc takes PROG=<prog> (default primes): the program
                                  #   is the RAM's initial contents, so a new one = a new build
make load PROG=<prog>      # send sw/test/<prog>.c to the board's bootloader (bitstream built
                           #   with PROG=boot), then a terminal (Ctrl+] quits);
                           #   BOARD= picks the serial adapter (default de10-lite), PORT= overrides,
                           #   NOW=1 if the bootloader is already waiting (else: KEY[0])
make gdb  PROG=<prog>      # debug sw/test/<prog>.c on the board: builds it for GDB
                           #   (build/gdb/, -Og, SOC_GDB_IO), waits for the bootloader
                           #   (KEY[0]; NOW=1 if waiting), then gdb-multiarch connected
                           #   and the program loaded
make sim  MOD=boot         # the bootloader receiving c_basics and primes in sim (~3 min)
make sim  MOD=gdb          # the bootloader's GDB stub, the testbench playing GDB (~2.5 min)
make arch-setup            # once: riscv-arch-test (pinned), Sail 0.17.1, GCC 15 -> build/ext/
make arch                  # the official tests (riscv-arch-test, ACT4) on our core: ~6 s
                           #   ARCH_SUITES=I,Zicsr,Sm,Exceptions (default) or fewer
make clean
```
`MOD=soc` compiles all of `rtl/*.v`. The `.S -> .hex` rule is `as -march=rv32i_zicsr
-mabi=ilp32` -> `ld -m elf32lriscv -Ttext=0` -> `objcopy -O binary` -> `od -An -tx4 -v -w4`
(one little-endian 32-bit word per line), plus `<prog>.hex.b0`..`.b3` (byte i of each
word, one per line) for `ram_sync`'s byte lanes. C: `gcc -march=rv32i_zicsr -mabi=ilp32 -O2 -g
-ffreestanding -nostdlib -nostartfiles -T sw/rt/link.ld crt0.S trap.S runtime.c prog.c -lgcc` (the bootloader: crt0.S +
its stub; `-g` is only in ELF sections objcopy drops: every image is byte-identical with or without it)
(`_zicsr` only lets the assembler accept CSR instructions; GCC never emits them itself,
and every image stayed byte-identical. libgcc supplies mul/div; there is no libc, `soc.h` is the whole library: `printf` and
`snprintf` (`%d %i %u %x %X %c %s %p %%`, `-`/`0` flags, width, `ll`; no `%f`, no
precision), `puts` (which, unlike the standard one, adds NO newline), `print_dec`,
`print_hex`, `getchar` (waits; no EOF), `RX_DATA`/`RX_STAT` and their flag bits, `exit`,
`mem*`, `strlen`; counters: `rdcycle()`/`rdinstret()` (32-bit: differences are right
across a wrap), `rdcycle64()`/`rdinstret64()` (high/low/high, retried), `csr_read(name)`/
`csr_write(name, v)` (inline asm, `volatile` + `"memory"`); traps: `struct trap_frame`,
`trap_handler` (weak: define your own), `trap_report`, `trap_cause_name`, `TRAP_*`).
`-Wshadow` is on. On this toolchain `int32_t` is
`long`, so `printf("%d", an_int32)` warns: cast to `(int)` or use `%ld`.

## Conventions
- **Strict Verilog-2005** (`-g2005`). No SystemVerilog, including packages — SV is
  rejected by the compiler on purpose. Shared constants are `` `define `` headers in
  `rtl/*.vh` with include guards, pulled in via `-I rtl`.
- **`make sim` is the source of truth.** Editor linting is off: single-file linters can't
  see includes, submodules, or the Makefile's flags, so they report false errors.
- `<=` in clocked blocks, `=` in `always @*`. Combinational blocks assign defaults first.
- Every `.v` file declares its own `` `timescale 1ns/1ps ``.

## Testbench conventions
- **Design test data so a wrong implementation gives a different answer.** Tests here
  have passed for the wrong reason four times:
  - `control_tb` replays all vectors after 8 "poison" instructions, so a latched output
    can't hide behind a lucky predecessor (522 checks).
  - `p_mem` uses words where the selected byte's sign bit differs from byte 0's;
    `0xAABBCCDD` (every byte negative) once hid a wrong-lane sign-extension bug.
  - `p_mem` stores non-zero bytes/halves to non-zero lanes; storing only `x0` (zero in
    every lane) hid that store data was never moved into the strobed lane.
- C programs run with RAM outside the image filled with `0xDEADBEEF` (`RAM_FILL`, and
  `run_tb`'s default): real RAM powers up with garbage, and with zero-filled RAM a
  crt0 that never cleared `.bss` passed every test.
- Verify every new testbench before relying on it: against a reference implementation,
  or by **mutation testing** — break the RTL in realistic ways and confirm each mutant
  fails (done for `bus_tb` and the stall logic). A surviving mutant is either a test gap
  or *equivalent* (no test could ever see it): e.g. writing RAM on every waiting cycle is
  equivalent for RAM, but not for the console, so the console test must cover it.
  Survivors also expose **dead code** (the console's redundant lane-0 check, removed) and
  **masking**: a bus that leaks console stores into RAM is invisible at SoC level because
  `ram_delay` only writes on its own completed requests. Only `bus_tb` catches it, which
  is why unit tests stay even when system tests exist.
- The **retire log** (`retire_log` in `tb/tb_lib.v`, formatted by `tb/annotate.py`) is the
  reference for future microarchitectures: a pipelined core must retire exactly the same
  lines. It taps the CPU's ports (so stores to any target appear), the `u_rf` write
  port, the `u_csr` write (`csr[b82] <- ...`, the value the CSR takes: `csr.v`'s `wnew`,
  after its fixed bits) and `u_csr`'s trap input (a trapping instruction's line is only
  `trap mcause=... mtval=...`); a pipelined core must export its own retire signals. Timing-dependent values are not printed: a register read from a cycle
  CSR, or a cycle CSR set/cleared from its old value, shows as `(cycles)`. `soc_tb`
  instantiates it through `` `TRACE(name, instance, soc) ``.
- Stimulus changes on the opposite clock edge from the one the DUT samples (e.g. reset
  is released on a negedge).
- `soc_tb` runs every `tb/p_*.S` and `tb/c_*.c` at memory latency 0, 1 and 3 and on the
  clocked RAM (44 SoCs; per-program checks are `` `define `` macros taking the instance
  name), runs until every SoC reaches its final `jal x0, 0` (timeout otherwise), and
  checks state through hierarchical references, so instance names are a contract:
  **`soc.v` names `u_cpu` and `g_mem.u_mem`, and `g_mem.word(n)` reads RAM word n
  whichever RAM it is; `cpu.v` names `u_rf` and `u_csr`**. Never check `u_rf.regs[0]`: x0 is a
  read-mux constant, the array slot is X. The retire log must be identical on every RAM
  (`make trace PROG=c_basics` vs `LAT=sync`); only the cycle count may differ. Except for
  programs that wait for input (`c_rx`): how often a poll loop goes round depends on
  timing, so there only the stores and the bytes received must be identical. And for
  `p_csr`: a value computed from two cycle reads (`x8`, cycles for 6 instructions) differs.
  Tests check `instret` exactly and `cycle` only by properties (>=, <).
- Every `soc` instance must drive `serial_rx`: tie it to `1'b1` (idle) if nothing types.
  `c_rx` gets `rx_typist` (in `soc_tb.v`), which types the next script item each time the
  program prints a prompt (`>`), through `uart_driver`.

## Design decisions worth knowing
- **Memory** is one unified array (GCC emits one address space) with two async read
  ports and one sync write port with byte strobes (`wstrb`, no separate write enable).
  Byte addresses; `addr[1:0]` ignored by memory. Sub-word load extraction and store
  alignment live in `cpu.v`, keeping memory ISA-agnostic.
- **Two RAMs, chosen by `soc`'s `SYNC_RAM`.** `memory.v` (async read) is the ideal
  memory, sim only. `ram_sync.v` reads on the clock edge, as FPGA block RAM does: fetch
  samples the CPU's `i_next` (the value the PC takes on this edge: 0 in reset, PC while
  stalled, else next_pc), loads wait one cycle (`ram_delay`'s `MIN_READ`), stores don't.
  It is four byte-wide `ram_lane`s, one write enable each: Quartus (Verilog-2005) builds
  block RAM from a 32-bit array with per-byte writes but then DROPS its initial contents,
  and a fill loop next to per-byte writes is not recognised as RAM at all (it then tries
  131k flip-flops and seems to hang). Lanes also suit RAM without byte enables (DVK600).
  Same edge, same word: reads see the old data (RISC-V needs FENCE.I for that anyway).
- **The ALU computes every address** (branch/jump targets, load/store addresses,
  lui/auipc), so `alu_a_src`/`alu_b_src`/`alu_op` are defined for every instruction.
  Branch comparison is a separate comparator in `cpu.v` driven by funct3.
- Illegal instructions (unknown opcode or unallocated funct3) force `reg_write` and
  `mem_write` to 0. Writes are also gated off during reset. `cpu.v`'s `bad` = control's
  `illegal` OR `csr.v`'s (unknown CSR, write to a read-only one).
- **Traps** (exceptions only, no interrupts yet; direct mode: every trap to `mtvec`).
  `cpu.v`'s `trap` = `bad` (mcause 2, mtval = the instruction), `ebreak` (3, its PC),
  `ecall` (11, 0), a taken jump/branch to a target with bit 1 set (0, the target; on
  the jump, not the target), a halfword at an odd address or a word not at a multiple
  of 4 (4 load / 6 store, the address; bytes never). A trapping instruction has no
  effect: no register, store or CSR write, no bus request (`d_valid` low for a
  misaligned access), not counted in `minstret`. On the same edge `csr.v` records
  `mepc` = its PC, `mcause`, `mtval`, MPIE <- MIE, MIE <- 0, and PC <- `mtvec`. `mret`
  (it retires): PC <- `mepc`, MIE <- MPIE, MPIE <- 1. A handler continuing after the
  trapping instruction adds 4 to `mepc`. Trap beats `mret` beats a CSR write. Misaligned
  accesses trap rather than being split: GCC never emits them, so they are bugs.
- **Traps in the C runtime.** crt0 first sets `mtvec` = `trap_entry` if `mtvec` is 0
  (else the GDB stub owns traps: the program is being debugged; a weak symbol: the
  bootloader links crt0 without `trap.S`, so its `mtvec` stays 0) and zeroes all 31
  registers (a trap report prints them all; `tp` is never written by C, and in sim a
  never-written register is X). `trap.S` saves every register into a 144-byte frame on
  the program's own stack (`soc.h`'s `struct trap_frame`: `x[32]`, `pc`, `cause`, `tval`,
  `status`; no `mscratch`), reloads `gp` (C needs it; assembly or a debugger may have
  changed it), calls `trap_handler(f)`, then reloads every register, `mepc` and
  `mstatus` from the frame and `mret`s: a handler changes the program by changing `*f`.
  `pc`/`status` are in the frame so that a trap inside the handler (nesting) restores
  each level's own. The default `trap_handler` (weak) is `trap_report`: cause, pc,
  mtval, all 32 registers, then exit `0xBAD000 + mcause` (`BAD004` on the displays).
  Limit: a misaligned `sp` traps again on the first save, forever.
  `control.v` decodes `ecall`/`ebreak`/`mret`/`wfi` from instr[31:20] with rs1 = rd = 0;
  `sret`/`uret`, `sfence.vma` are illegal. `wfi` and `fence` (MISC-MEM, funct3 000; rd,
  rs1, fm/pred/succ ignored, as the spec says) are no-ops: every control output on its
  default. `fence.i` (Zifencei) and the other MISC-MEM funct3s are illegal.
- **CSRs** (`csr.v`, `csr_defs.vh`): a second register file, 12-bit addresses, 32-bit
  CSRs. `mcycle`/`minstret` (+`h`, writable, `0xB00/B02/B80/B82`) and their read-only
  copies `cycle`/`instret` (+`h`, `0xC00/C02/C80/C82`), two 64-bit counters. Read-only =
  address bits 11:10 = `11`. `csrrs`/`csrrc` with rs1 FIELD 0 do not write (so `rdcycle`
  is legal); a register holding 0 does. A write beats the increment in the same cycle
  (the spec's rule for `minstret`; `mcycle` too). `retire` = `!rst && !stall && !trap`.
  Trap CSRs: `mstatus` (only MIE bit 3, MPIE bit 7; MPP reads `11`: `0x1800` after
  reset), `mtvec` (MODE bits 1:0 read 0), `mepc` (1:0 read 0), `mcause`, `mtval`,
  `mscratch`; all reset to 0. Constants the spec requires: `misa` = `0x40000100` (RV32I,
  writes ignored), `mie`/`mip`/`mstatush` = 0, IDs `0xF11`-`F15` = 0 (read-only),
  `mhpmcounter3..31` (+`h`, `0xB03`-`B1F`, `0xB83`-`B9F`) and `mhpmevent3..31`
  (`0x323`-`33F`) = 0 (writes ignored; csr.v's `hpm`). Not: `mcountinhibit`, the
  user `hpmcounter`s (Zihpm).
  Fixed bits are WARL: a write's value is `wnew` = written bits where `wmask`, read bits
  elsewhere. `time` is illegal until there is a timer; `medeleg`/`mideleg` (no S-mode).

## Status and roadmap
- **Phase 1 — done.** Single-cycle core: regfile, alu, decoder, memory, control, cpu.
- **Phase 2 — in progress.** Done: step 1 (memory out of the cpu, `soc.v`), step 2
  (`bus.v`, `soc_map.vh`, `bus_tb`), step 3 (`d_ready` stall + `ram_delay`), step 4
  (`console.v`, `p_hello.S` prints "hello"), step 5 (C: `sw/rt/`; `tb/c_basics.c`
  self-checks mul/div via libgcc, 64-bit, recursion, .data/.bss, jump tables, function
  pointers, and printf via snprintf, then exits with its failure count). **Phase 2 is
  complete.** It built:
  Run C on a small SoC:
  - Memory moves out of `cpu.v`. New `soc.v` wires `cpu` + `bus` + RAM. Instruction
    fetch stays a direct port to RAM; only the data side goes through the bus.
  - Bus interface (PicoRV32 native-interface style): `d_valid`, `d_addr`, `d_wstrb`
    (`0000` = load), `d_wdata` from the CPU; `d_rdata`, `d_ready` back. A transfer
    happens in a cycle where valid and ready are both 1; while valid && !ready the CPU
    holds the request (and its PC) unchanged. `d_valid` = load or store only, because
    device reads can have side effects and slow targets/caches must not see fake reads.
  - `d_ready` is in from day one: the single-cycle CPU stalls (holds PC, suppresses the
    register write) until ready. A slow-RAM test must exercise that path.
  - Memory map, decoded on `addr[31:28]`: `0` -> RAM (`0x0000_0000`-`0x0000_7FFF`,
    32 KiB since the GDB stub, 16 before; partial decode aliases), `1` -> I/O: `0x1000_0000` console (store a byte = print),
    `0x1000_0004` exit (store a word = end sim with that code); since Phase 3 also
    `0x1000_0008`/`0x1000_000C`, the receiver's RX_DATA/RX_STAT. Unmapped: stores
    dropped, loads return 0 (no traps yet).
  - The console is RTL (`console.v`): it decodes its two addresses and emits one-cycle
    char/exit *events* on completed stores; `soc` exposes the events and the testbench's
    `console_sink` prints/records them. This is the template for future MMIO devices.
  - Then `crt0.S`, a linker script, `volatile` MMIO from C, and a hello-world.
  - The existing `p_*.S` programs and retire log must keep passing on the SoC.
- **Phase 3 — FPGA bring-up (in progress).** Target several boards, starting with the
  **Terasic DE10-Lite** (Altera MAX 10 10M50, Quartus Prime Lite, built-in USB-Blaster).
  Then the **DE10-Nano** (Cyclone V SoC: done, see below), later
  a **Waveshare DVK600 + Core3S500E** (Spartan-3E XC3S500E: Xilinx ISE 14.7 only, external
  JTAG programmer, RS-232 via an onboard SP3232; its block RAM has no byte write enables, so
  memory must be four 8-bit lanes). Plan:
  - Layout: everything reusable is plain RTL in `rtl/` with unit tests in `tb/` (a UART,
    a clocked RAM, `hex7seg.v` are not "FPGA code"; test: could another board use it
    unchanged?). `boards/<board>/` holds only board-specific things: tops (pins, clock,
    reset, polarity), their testbenches, pins/timing/build scripts. Quartus output never
    lands in the source tree.
  - Bring-up order per board: `blinky_top` first (clock, LEDs, switches, displays, keys),
    then the SoC top. **DE10-Lite blinky: done** (97 LEs, 44 regs, Fmax 212 MHz, verified
    on the board). **DE10-Lite UART TX: done**: `rtl/uart_tx.v` (8N1, valid/ready) and
    `uart_hello_top` (a numbered line per second; 210 LEs, Fmax 131 MHz), verified on the
    board with the PL2303 on JP1 pins 28 (TX -> adapter RXD), 30 (GND), 32 (RX <- adapter
    TXD); RX is only an activity LED until there is a `uart_rx`. **UART on the SoC: done
    in sim**: `console.v` owns a `uart_tx`; a char store prints as an event *and* on
    `soc.serial_tx`, and completes when the transmitter takes the byte (`d_ready` stall
    only if the line is still busy); exit completes only once the line is idle. The baud
    rate is a `soc` parameter, default a sim speed (4 cycles/bit at 10 ns, which makes
    printing C programs' CPI > 1); `console_tb` unit test; `soc_tb` decodes the line.
    **Clocked RAM: done in sim** (`ram_sync`, see Design decisions); every program passes
    on it with an identical retire log. Quartus synthesis of `soc` with `SYNC_RAM=1`:
    3,769 LEs, 1,094 registers (1,024 are the register file), 4 initialised M9K RAMs.
    **DE10-Lite SoC: done, verified on the board** (`soc_top`): `sw/test/primes.c` prints over
    the UART, byte-identical to simulation, and its exit code shows on HEX5..0 (`01295F`);
    KEY[0] reruns it (RAM is not reloaded: crt0 re-zeroes .bss, initialised globals keep
    their last values). The single-cycle core makes only ~40 MHz (slow corner): its
    critical path is the whole loop in one cycle, RAM out -> regfile read mux -> ALU ->
    console address decode -> `d_ready` -> stall -> PC mux -> `i_next` -> RAM address
    (the combinational ready alone is ~4 ns). So it runs at 25 MHz from a MAX 10 PLL
    (`max10_pll.v`: `altpll` for Quartus, a behavioural model under `` `ifdef __ICARUS__ ``,
    since iverilog can't compile Quartus's `altera_mf.v`); 3,131 LEs, setup slack +7.9 ns.
    **UART RX: done in sim**: `rtl/uart_rx.v` (8N1, one sample mid-bit, start re-checked
    at half a bit; `valid` is a one-cycle pulse, no ready; `armed` = a byte starts only on
    a falling edge after the line was seen high, so a break or a reset released mid-byte
    gives no phantom bytes); `uart_rx_tb` at 115200 and 59172 baud (a rate that doesn't
    divide evenly), senders +-3.5%. `uart_tx` now raises `ready` in the stop bit's last
    cycle too (a flop, `last`), so back-to-back frames are exactly 10 * DIV cycles; it
    used to idle one cycle between them, 0.02% slow, enough for an echo to fall behind
    a PC at the same nominal rate. Its new `idle` output (last frame over) is what the
    console's exit waits for. **`uart_echo_top`: done, verified on the board** (262 LEs, Fmax 182 MHz; 50 MHz,
    no PLL): echoes UART_RX to UART_TX through a one-byte buffer (rx has no ready), HEX1..0
    = last byte, HEX5..2 = bytes received, LEDR[0] framing error, LEDR[1] byte dropped
    (both sticky). Its testbench: a paste from a PC 0.2% fast (needs the buffer; at
    exactly equal rates and fixed phase it wouldn't), and a 1%-fast sender whose
    arrivals sweep every cycle of the echo's frame.
    **RX on the SoC: done in sim**: the console owns a `uart_rx` and a receive FIFO
    (`RX_DEPTH`, default 16 as in the 16550; pointers with an extra wrap bit). Its read is
    combinational, yet Quartus puts it in an M9K (Simple Dual Port, + "pass-through" logic
    for same-slot read/write): the read address `rx_rd` is a register, which it moves into
    the RAM's address register. `RX_DATA` `0x1000_0008`: load = the oldest
    byte (bits 7:0), taken; `0x8000_0000` if empty (SiFive-style: one load asks and takes;
    negative as an int). `RX_STAT` `0x1000_000C`: bit 0 waiting, bit 1 dropped (arrived with
    the FIFO full), bit 2 framing error; loading it has NO side effect (safe to poll); bits
    1-2 sticky, write-1-to-clear (`s = RX_STAT; RX_STAT = s`); a new event beats a clear in
    the same cycle. Both act only on completion. `soc.serial_rx` in; `soc_top` wires
    `UART_RX`. `console_tb` (159 checks, depth 16 and 2, sweeps
    with the FIFO full); `soc.h` `getchar()`; `tb/c_rx.c` reads what `soc_tb`'s typist
    types: getchar, RX_STAT polling, an `addi` = RX_DATA's address takes nothing, a
    17-byte flood (16 kept), a framing error. **On the board: done, verified**: `sw/test/talk.c`
    (echo with Backspace, each line back reversed, `quit` -> lines typed on the displays;
    3,296 LEs, Fmax 30.4 MHz slow corner, at 25 MHz).
    **Bootloader: done, verified on the board** (`sw/boot/boot.c`, ~1.1 KB; `make load` sent
    `primes`, 6.8 KB, in ~0.6 s; KEY[0] reruns it, `c_basics` is refused). Layout A: the CPU starts at 0, so the bootloader owns
    `0x0000`-`0x1FFF` (its stack grows down from `0x2000`) and loaded programs are
    linked at `LOAD_ORIGIN` = `0x2000` (Makefile; first `0x400`, outgrown by the rerun
    code, then `0x800`, outgrown by the GDB stub: RAM went from 16 to 32 KiB for it).
    `link.ld` takes `PROG_ORIGIN`, `STACK_TOP`, `STACK_MIN` via `--defsym` (defaults =
    the old layout: every other image is byte-identical); the bootloader gets the
    address as the link symbol `__load_addr`. Frame: `"RVLD"`, length (LE), bytes,
    CRC-32 (zlib's; 16-entry table, 2 lookups a byte) -> one answer line: `boot: ok`
    (then it jumps; the program's crt0 takes over), `bad length`, `bad checksum`,
    `bytes lost` (RX_STAT flags). A frame cut short leaves it waiting: KEY[0].
    After reset (Arduino-style) it waits ~1 s (`WAIT_POLLS`, a poll count: no timer
    yet) for a frame, else reruns the last program: a record {magic, length, CRC} in
    `.noinit` (a NOLOAD section crt0 doesn't clear) survives reset, and the RAM image
    must still match the CRC (`boot: running the last program`), else `boot: last
    program changed, send it again` (it wrote its own `.data`, as `c_basics` does).
    `tools/load.py` waits for `boot: ready` (press KEY[0]), so it lands in the wait.
    `tb/boot_tb.v` runs `build/boot_sim.hex` (same source, `WAIT_POLLS=2000`): power-on
    garbage reruns nothing (fills `0xDEADBEEF` and `0x00000123`: the latter's length
    looks valid, only the magic stops it), junk, bad length, bad CRC, a bad stop bit,
    `c_basics` at the load origin passes its self-checks, reset refuses to rerun it, `primes`
    sent in the wait runs, reset reruns it, bootloader code untouched. The testbench's
    CRC is its own bit-at-a-time code; `load.py` uses zlib: three implementations agree.
    Mutants 9/9 + 5/5. Lessons: a sender must idle >= 1 bit after a stop bit of 0, or
    `uart_rx` (armed) skips the next start bit and loses sync (the testbench did);
    `link.ld`'s stack-room ASSERT was a difference that wrapped and passed (now a sum);
    crt0's `la sp` must not be relaxed (an early-pass gp-relative relaxation went out of
    range at `0x800`: "relocation truncated to fit"); the same happened to the
    bootloader's `__load_addr` at `0x2000`, so the bootloader links with `--no-relax-gp`.
    Quartus has no Verilog-2005 mode: it parses as `VERILOG_2001`, and
    iverilog `-g2005` stays the strict language check.
  - Memory must read on the clock edge (block RAM): done, `ram_sync` (above).
  - DE10-Lite output: 7-segment + LEDs first; then `printf` through **our own UART**
    (`rtl/uart_tx.v` inside the console: done in sim) to a PL2303 USB-serial board set to 3.3 V
    on the GPIO header (GND, TXD, RXD only; never its VCCIO). The board's only USB port is
    the USB-Blaster (no USB-serial chip), and its JTAG UART would need Platform Designer.
    The same UART serves the DVK600 through its RS-232 port.
  - Simulate every board top before building it. The owner does what needs hands or sudo
    (installs, udev, wiring); Claude writes, simulates, builds, reports resources/timing,
    and programs over JTAG.
  - **DE10-Nano: done, verified on the board** (2026-12-28; 5CSEBA6U23I7, only the FPGA
    side, the ARM is unused). `blinky`, `uart_hello` and `soc`; with `PROG=boot`,
    `make load` and `make gdb` work with `BOARD=de10-nano`. `primes`, `cpi` and
    `trap_demo` print what the simulation prints (addresses and printing time aside).
    1,744 ALMs, 65 M10Ks, 25 MHz from `cyclonev_pll.v` (`altera_pll`), Fmax 37.5 MHz slow
    corner. Initial RAM contents need no special setting; Quartus builds each `ram_lane`
    twice (one copy per read port). No 7-segment displays: SW[1:0] picks what the LEDs
    show (00 status: LED[0] exited, LED[7] serial activity; 01/10/11 the exit code's
    low/middle/high byte).
    Serial: its USB UART connector is wired to the ARM's pins, so a SparkFun CP2103 sits on
    GPIO 0 (JP1), outer column: pin 34 = TXO, 32 = RXI, 30 = GND, 28 = the adapter's GPIO0
    (unused: never drive W11); the adapter's 3.3 V pin stays bare. The USB-Blaster is the
    Mini-B beside HDMI. The board needs its own 5 V supply.
  - Several boards at once: `make program` finds the USB-Blaster by name and `make load`/
    `gdb` the serial adapter by USB id, both from `BOARD` (`CABLE_<b>`, `CHAIN_POS_<b>`,
    `PORT_<b>` in the Makefile): Quartus's and `ttyUSB` numbers depend on plug order.
  - Board gotchas: a `.sof` is lost at power-off, so reprogram after every replug; if
    `jtagconfig` hangs after a replug, a stale `jtagd` holds the old USB handle (kill it).
    Reading the serial port: `stty ... raw clocal` (without `clocal` a read can wait for
    carrier forever); a shell older than the `dialout` membership needs `sg dialout -c`.
    Programs print bare `\n`: `picocom -b 115200 --imap lfcrlf /dev/ttyUSB0` (`cat` is
    fine as is). Only one reader per tty: two split the bytes between them.
    RAM with initial contents needs `INTERNAL_FLASH_UPDATE_MODE "SINGLE IMAGE WITH ERAM"`
    (in `build.tcl`): in the default mode the MAX 10 can't initialise RAM. Check a RAM
    with a synthesis-only run first (minutes) and read the map report's RAM Summary
    (Mode, MIF column) before a full build. Quartus unrolls a constant loop at most
    5000 times (Error 10106): `ram_lane`'s fill loop at 32 KiB needs 8192, so
    `build.tcl` sets `VERILOG_CONSTANT_LOOP_LIMIT`.
- **Phase 4 — the plan, in order** (agreed 2026-11-24):
  1. **Counters and traps.** Zicsr; `cycle`/`instret` (`rdcycle`/`rdinstret`) so the core
     measures itself, on the board too (**counters: done, verified on the board**: `csr.v`, `csr_tb` 4,098
     checks vs a model, 14/16 mutants (1 equivalent, 1 dead `!illegal` removed);
     `control_tb` SYSTEM vectors, 7/7; `tb/p_csr.S` in `soc_tb`; `cpu.v` wiring 10/10;
     `soc.h` helpers + `tb/c_counters.c`: 64-bit reads swept across a carry, 5/6 mutants,
     the survivor (no `"memory"` clobber) equivalent under GCC 13; `sw/test/cpi.c` prints
     cycles/instructions/CPI per loop: on `ram_sync` a load costs 2 cycles, a store 1,
     a libgcc multiply ~180, a divide ~250; on the DE10-Lite (`make load PROG=cpi`) every
     line matches `make run PROG=cpi SYNC=1` exactly, except printing: 2,168 cycles a
     character = 10 bits of 217 cycles at 25 MHz / 115200 baud; bootloader bitstream with
     CSRs: 3,837 LEs, 1,342 registers, Fmax 30.3 MHz slow corner, slack +7.0 ns); then traps (`mtvec`, `mepc`, `mcause`, `mret`),
     defined on the single-cycle core first, as the reference for the rest.
     **Traps in the RTL: done in sim** (see Design decisions): `control.v` decodes
     `ecall`/`ebreak`/`mret` (`control_tb` 1,560 checks: every other vector runs with
     rs2/rs1/rd all 0 and all 31; 17/17 mutants); `csr.v` trap CSRs + trap/mret ports
     (`csr_tb` 4,212 checks, model with traps and mrets; 24/24); `cpu.v` (`tb/p_trap.S`:
     every cause, a near miss next to each, a self-checking handler, 14 traps; in
     `soc_tb` with `align_monitor`: no misaligned request on the bus; 18/20 mutants:
     `mtval = target` for loads is equivalent, a `d_wstrb` gate was dead (the bus masks
     strobes with valid) and removed, and the retire log now prints a store only with
     `valid`). `p_csr`'s illegal section moved to `p_trap`. **On the board: done,
     verified**: `sw/test/trap_demo.c` (first with GCC's `interrupt("machine")`, now the
     runtime's frame handler; 14 traps + 5 near misses, each checked
     against `auipc`-derived mepc/mtval) prints the same on all four RAMs in sim and on
     the DE10-Lite (`make load PROG=trap_demo`); bootloader bitstream with traps:
     4,164 LEs, 1,500 registers, Fmax 30.1 MHz slow corner, slack +6.8 ns at 25 MHz.
     **C runtime traps: done, verified on the board** (see Design decisions):
     `tb/c_trap.c` in `soc_tb` (the handler inverts every register in the frame and
     moves sp, a nested ecall from inside the handler, frame contents, then an
     unhandled trap: exit `BAD002` = passed); 16/16 mutants of `trap.S`/`crt0.S` (two
     survived the first version: a handler that left a register alone, or sp, hid
     a missing restore). It found that the stub must set `gp` itself. `sw/test/crash.c`
     (no handler: the default report, exit `BAD004`). `trap_demo.c` uses the frame now.
     All three print the same in sim and on the board (only addresses shift by the
     load origin). Bootloader 1,212 bytes (was 1,088: mtvec + register zeroing).
  2. **Debugger:** a GDB stub in software (`ebreak` breakpoints planted in RAM, GDB's
     remote protocol over the UART). Try GDB's own software single-step first (the stub
     reports no step); else a hardware step bit, not an instruction decoder in C.
     GDB 15.1 (`gdb-multiarch`) checked: for RV32 its `g` packet is x0..x31 then pc,
     exactly the first 132 bytes of `struct trap_frame`, and `software_single_step_p()
     = 1`. Plan: A protocol, B entry + `load` + continue, C breakpoints/step, D board.
     **The debugger is done** (A-D below).
     **A, the protocol: done in sim.** `sw/boot/gdbstub.c` (`gdb_serve(frame, dollar)`), in
     the bootloader: a `$` while it waits for `RVLD` enters it with registers 0, pc =
     the load origin. `?` (S05), `g`/`G`, `p`/`P` (0..0x20), `m`/`M` (bytes, `lbu`/`sb`),
     `qSupported` (PacketSize=200: one 512-byte buffer, the answer built over the
     command), `D` (OK, returns), `k`; anything else empty, malformed E01. A bad
     checksum or an overlong packet gets `-`; it resends on GDB's `-`; a `$` instead
     of GDB's `+` starts the next packet. Bootloader 4,060 bytes + 672 bss.
     `tb/gdb_tb.v` replays GDB's real handshake (logged from GDB talking to a Python
     stand-in), then registers, memory, errors, D/k (two SoCs); 27/27 mutants.
     Bootloader bitstream with 32 KiB: 4,193 LEs, 1,500 registers, 33 M9Ks (4 lanes
     of 8192 x 8, each with its .mif), Fmax 30.8 MHz slow corner, slack +7.5 ns.
     **B, running the program: done in sim.** `sw/boot/gdbtrap.S`: under GDB `mtvec` =
     `gdb_trap_entry`, which saves x1..x31 + mepc into `gdb_frame` (`mscratch` frees
     t0; the program's stack is never touched), switches to the bootloader's sp/gp
     and calls `gdb_stop` (stop reply `S<sig>`, GDB's numbering: ebreak 05, illegal
     04, misaligned load/store/jump target 0a, ecall 0c; `?` repeats it); on
     continue `gdb_resume` reloads all and `mret`s. `c[addr]`, `C<sig>[;addr]` (signal
     ignored). From the bootloader (`gdb_start`: registers 0, pc = load origin): c
     sets `mtvec` and resumes; D/k return to the wait. After a stop: D = OK + the
     program continues (its next trap stops it again), k = restart the bootloader
     (`_start`). crt0 installs `trap_entry` only if `mtvec` is 0, and `boot.c` sets
     `mtvec` = 0 first (after a kill it is still the stub's). Bootloader 4,816 bytes
     + 676 bss. `gdb_tb` 224 checks: a probe at 0x7000 (G every register, c, it
     inverts all 31 and stops again: catches a register skipped on either way), one
     stop per cause, c/C forms and malformed ones, D then a stop, k; then
     `tb/gdb_prog.c` (own handler, crt0 + trap.S only, 584 bytes) M-loaded and run
     under GDB (S05, no exit), killed, sent as RVLD (its handler: exit 0x600D03),
     reset, GDB in the wait, pc + 4, exit 1. 28/29 mutants: the `gp` reload in
     gdbtrap.S is equivalent (nothing in the bootloader is gp-relative), kept as
     insurance.
     **C + D, breakpoints, stepping, on the board: done, verified** (2026-12-27, real
     gdb-multiarch 15.1 on the DE10-Lite at 115200). Nothing new was needed for C:
     GDB's `Z0` gets the empty answer, so it plants `ebreak` (`M...:73001000`) itself
     and restores the instruction at each stop; it steps by planting one after the
     instruction (it decodes branches) and sending `c` (never `s`): ~8 packets an
     instruction. `load` 4-5 KB/s. Verified: load, break (file:line, function),
     continue, next/step (into libgcc's `__modsi3`), finish (+ return value), bt,
     info locals, print, set var, tbreak, x, disassemble, kill, SIGBUS at the line
     (`crash`). Caveats: `break 30` right after `load` means crt0.S:30 (the current
     file): write `file.c:30`; at -O2 a loop variable can show a step behind (the
     GDB build is -Og); `watch` on a local: "optimized out", and software watchpoints
     single-step everything. **Console through GDB (File-I/O)**: under GDB the line
     carries packets, so a program built for GDB (`make gdb`: `build/gdb/`, `-Og -g
     -DSOC_GDB_IO`; normal builds unchanged, byte-identical) asks with `ecall`, Linux
     numbers in a7: 64 write -> `Fwrite,fd,buf,len` (GDB reads it with m, prints it,
     answers `F<n>`), 63 read -> `Fread` (GDB's console; bytes by M), 93 exit ->
     `W<code & 0xff>` (GDB prints it in octal) and the stub restarts the bootloader.
     `F<ret>[,errno][,C]`: a0 = ret, continue after the ecall (pc += 4 at the
     request); `,C` (Ctrl-C during the call) = stop, S02. `runtime.c` (`#ifdef
     SOC_GDB_IO`): `putchar` line-buffered (80), `getchar` flushes first and
     returns -1 on EOF, `exit` flushes, stores EXIT, ecalls; "under GDB" = `mtvec !=
     trap_entry`, else the same build uses the UART. crt0 calls `exit` after main
     in that build. `soc.h`'s raw ones are `uart_putchar`/`uart_getchar`.
     `tools/load.py --hold` (make gdb): waits for `boot: ready`, sends one `+` (ends
     the rerun wait; ignored by the bootloader), so GDB can take its time. Bootloader
     5,544 bytes + 676 bss. `gdb_tb` 324 checks: + a File-I/O probe at 0x7100 (each
     request's exact text, F results incl. -1, Ctrl-C, malformed F, W) and
     `tb/gdb_io.c` (built for GDB, `--gc-sections`, 1,549 bytes) under GDB (lines,
     partial write, prompt flushed before Fread, EOF, exit flush, W03) and via RVLD
     (same text on the UART); 25/26 mutants (the asm's `"memory"` clobber is
     equivalent under GCC 13 -Og, kept). `sw/test/gdb_demo.c`: a bill with a rounding bug to
     find. Limits: Ctrl-C only during a File-I/O call (else it needs interrupts);
     GDB's stdin is both commands and the program's input (pipe a script with -x).
  **Architecture tests: done in sim** (2026-12-28): `make arch` runs the official
     riscv-arch-test (ACT4, pinned commit) on the core. Its framework builds each test
     for Sail (the formal model, configured by `arch-test/sail.json`), which records the
     right answers, then rebuilds it with them compiled in as a self-checking ELF;
     we run those in `run_tb` (`WORDS` now a parameter: 256 KiB, the largest test is
     141 KB) and pass = `TEST PASSED` + exit 0. It needs GCC 15 (ours is 13: its own
     copy in build/ext/, our images unchanged). 76 tests (I 39, Zicsr 6, Sm 27,
     Exceptions 4; ~9,100 cases in I/Zicsr alone), all pass. They found three gaps,
     now fixed: `fence` was illegal (I-fence-00), `mhpmcounter`/`mhpmevent` didn't
     exist (the framework's boot code writes them: every test failed), `wfi` was
     illegal. `control_tb` 1,740 checks, 8/8 mutants; `csr_tb` 4,255, 11/11; `p_trap`
     + fence/fence.tso/odd fence/wfi retire, fence.i and MISC-MEM 010 trap (16 traps),
     3/3 mutants in `soc_tb`. Not yet: Zicntr (needs `time`, i.e. a timer), Zifencei.
  3. **Pipeline** (hazards, forwarding, branch prediction).
  4. **Caches** in front of a slower memory.
  Later: the M extension, a matmul accelerator, more boards.
