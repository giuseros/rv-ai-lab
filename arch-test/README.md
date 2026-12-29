# The official RISC-V architecture tests

Our own tests are written by the same people (and the same AI) who wrote the core, so
they can share its misreadings of the spec. This folder runs the **official RISC-V
architecture tests** on the core. They are maintained by RISC-V International, not by us,
and the expected answers come from the spec's formal model.

```sh
make arch-setup     # once: download the tests, the reference model and a compiler (~3 GB)
make arch           # build the tests, run every one on our core, list the failures
```
```
arch: 76 passed, 0 failed (I,Zicsr,Sm,Exceptions)
```

## The pieces

Two separate projects are involved, and they are easy to confuse:

- **[riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test)**: the tests
  (assembly files, thousands of cases) and the framework that builds them, a Makefile
  plus a Python package. Its current generation is called **ACT4**. It knows nothing
  about our core except what this folder tells it.
- **[Sail](https://github.com/riscv/sail-riscv)**: the RISC-V formal model, an
  executable version of the spec. `sail_riscv_sim` runs a RISC-V program the way the
  spec says it must run. It serves as the reference: whatever Sail computes is the
  right answer.

Plus two tools of our own:
- **GCC 15**, which the framework requires (the system's GCC 13 is too old for it).
  It gets its own copy; it builds the tests and nothing else.
- **Our core**, simulated in Icarus by [`tb/run_tb.v`](../tb/run_tb.v), the same
  testbench `make run` uses, with 256 KiB of RAM instead of 32 KiB, because the
  largest test is 141 KB.

## How one test runs

Take `I-add-00.S`, the tests for `add`. Each case runs one `add` with chosen operands,
then records the result. The framework turns it into a pass/fail program in four steps:

1. **Build for Sail.** GCC builds `I-add-00.sig.elf`. Here "record the result" means
   *store it*: every result goes into a memory area, the signature.
2. **Run on Sail.** Sail runs it and writes the signature out as a file,
   `I-add-00.sig`: one line per result, the values the spec says are right.
3. **Turn the answers into data.** The framework converts each line into a `.word`.
4. **Build for us.** GCC builds the same test again as `I-add-00.elf`, with those
   words compiled in. Now "record the result" means *compare it*: load the expected
   word, `beq` to the next case if it matches, jump to the failure report if not.
   At the end the test prints `TEST PASSED` (or the details of the first mismatch)
   and stops by storing to our exit address.

Only step 4's ELF runs on our core. So the core is never compared against Sail while
it runs: each test already contains Sail's answers and checks itself. `make arch` then
runs every ELF in `run_tb`. A test passes if it printed `TEST PASSED` and exited
with 0.

## Setup

Needs Linux on x86-64 (Sail is a prebuilt binary), `git`, `curl`, Python 3.11 or newer
with `venv` (on Ubuntu: `python3-venv`), plus the project's usual tools (`iverilog`,
`gcc-riscv64-unknown-elf`).

```sh
make arch-setup
```

It downloads everything into `build/ext/`, and does nothing for parts already there:

| | what | size |
|---|---|---:|
| `build/ext/riscv-arch-test/` | the tests and framework, at a pinned commit (`ACT_COMMIT` in the Makefile) | 1.3 GB |
| `build/ext/sail/` | Sail 0.17.1, the framework's required version | 12 MB |
| `build/ext/gcc15/` | xPack `riscv-none-elf-gcc` 15.2.0, checked against its published SHA-256 | 1.6 GB |
| `build/ext/act-venv/` | a Python venv with the framework installed in it | 144 MB |

Nothing is installed system-wide, and `make clean` keeps `build/ext/`. To move to a
newer version of the tests, change `ACT_COMMIT`, delete `build/ext/riscv-arch-test/` and
`build/ext/act-venv/`, and run `make arch-setup` again.

## Running

```sh
make arch                         # the four suites we implement
make arch ARCH_SUITES=I           # only some of them: any of I,Zicsr,Sm,Exceptions
```

The first run builds every test (each one twice, plus a Sail run): about 40 s. After
that the built tests are reused, and a test's simulation only reruns when its ELF or
the RTL changes: about 8 s for all 76 after an RTL change, a few seconds if nothing
changed. Simulations run in parallel, one per CPU. After changing a file in this
folder, delete `build/arch/` so that everything is built again with it.

| suite | tests | what it covers |
|---|---:|---|
| I | 39 | every RV32I computational, load/store and branch/jump instruction, `fence` |
| Zicsr | 6 | the CSR instructions |
| Sm | 27 | machine mode: the CSRs (`mstatus`, `mtvec`, `mepc`, `misa`, ...), read-only and illegal ones |
| Exceptions | 4 | traps: illegal instructions, misaligned accesses and jumps, `ecall`/`ebreak` |

## When a test fails

`make arch` prints each failing test and its report, then exits with an error. For
example, an ALU whose `sra` shifted in zeros instead of copies of the sign bit:

```
FAIL I-sra-00
    RVCP: Test Info: "test: 9; cg: I_sra_cg; cp: cp_rs1; bin: b8"
    RVCP: Instruction: 0x41b458b3
    RVCP: Approximate address (failure may be slightly after this): 0x00001180
    RVCP: Register: x17
    RVCP: Bad Value:      0x00000f56
    RVCP: Expected Value: 0xffffff56
    --- exit code 1: 2776 instructions in 15430 cycles (CPI 5.56) ---
arch: 75 passed, 1 failed (I,Zicsr,Sm,Exceptions)
```

That's the instruction (`0x41b458b3` = `sra x17, x8, x27`), the register and the value
it got, against the value Sail says is right. Only the first mismatch in a test is
reported. To dig in:

- the test's source: `build/ext/riscv-arch-test/tests/rv32i/I/I-sra-00.S`
  (privileged suites: `tests/priv/Sm/`, `tests/priv/Exceptions/`);
- the program our core ran, disassembled:
  `build/ext/gcc15/bin/riscv-none-elf-objdump -d build/arch/rv-ai-lab/elfs/rv32i/I/I-sra-00.elf`;
- our core's full output: `build/arch/run/rv32i/I/I-sra-00.log`.

A core that traps where it shouldn't fails differently: the test's trap handler
records each unexpected trap, and the report says `Trap signature overflow ... DUT
generated too many traps`. That's what an illegal `fence` looked like before it was
fixed. The report doesn't say which instruction trapped; the retire log does: one line
per instruction executed, as `make run PROG=... TRACE=1` prints. Tests also trap on
purpose (every test ends with an `ecall`), so look for the first trap the test didn't
ask for. Each test's compiled simulation is kept next to its log:

```sh
t=rv32i/I/I-fence-00
vvp -n build/arch/run/$t.vvp +trace=run | python3 tb/annotate.py --all build/arch/rv-ai-lab/elfs/$t.elf > build/trace.txt
grep -m1 -B3 "trap mcause" build/trace.txt
```
```
 173  0000b434  bd038393  addi x7,x7,-1072            x7 <- 00001000
 174  0000b438  00038067  jr x7
 175  00001000  8330000f  fence.tso                   trap mcause=00000002 mtval=8330000f   illegal instruction
```

## The files here

| file | read by | what it says |
|---|---|---|
| [`test_config.yaml`](test_config.yaml) | the framework | where everything else is: compiler, reference model, the files below; whether to include the privileged tests |
| [`rv-ai-lab.yaml`](rv-ai-lab.yaml) | the framework | what the core implements (RV32I, Zicsr, Sm) and how, where the spec allows choices (e.g. misaligned accesses trap, `mtval` holds the illegal instruction). It picks the tests and what they expect |
| [`sail.json`](sail.json) | Sail | the same machine, described for Sail: memory at 0 (256 KiB), I/O from `0x1000_0000`, no interrupts, no M, C or Zifencei. Must agree with `rv-ai-lab.yaml` |
| [`rvmodel_macros.h`](rvmodel_macros.h) | each test, when built | how a test prints and stops on our SoC: bytes to the console at `0x1000_0000`, the exit code to `0x1000_0004` |
| [`link.ld`](link.ld) | GCC | where a test's code and data go in memory |

`rv-ai-lab.yaml` and `sail.json` describe the same core twice, in two formats, because
the two projects don't share one. If they disagree, the tests check our core against a
machine that isn't ours.

## Not covered yet

- **Zicntr** (`rdcycle`, `rdtime`, `rdinstret` as an extension): its tests need the
  `time` CSR, and that needs a timer, which the SoC doesn't have yet. The cycle and
  instret counters are tested by our own `csr_tb` and `c_counters` instead.
- **Zifencei** (`fence.i`): not implemented; it traps as an illegal instruction.
- **`wfi`**: a no-op on our core, but none of the selected tests executes it (only a
  Zicntr test does); `tb/p_trap.S` checks it.
- Interrupts, M, C: the core doesn't have them.
