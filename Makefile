# rv-ai-lab — simulation flow (Icarus Verilog + GTKWave)
#
# Usage:
#   make sim   MOD=regfile    # compile rtl/<MOD>.v + tb/<MOD>_tb.v, run, self-check
#   make wave  MOD=regfile    # same, then open the waveform in gtkwave
#   make trace PROG=p_mem     # run the soc, print one line per retired instruction
#   make trace PROG=p_mem LAT=3   # same, on the SoC whose RAM answers 3 cycles late
#   make run   PROG=count     # run sw/test/count.S (or .c) on one SoC: output, exit code, CPI
#                             #   add LAT=3 for slow memory, TRACE=1 for the retire log
#   make dis   PROG=p_mem     # disassemble a test program
#   make sim   MOD=boot       # the bootloader (sw/boot/boot.c) receiving a program in sim
#   make load  PROG=talk      # send sw/test/talk.c to the board's bootloader, then talk to it
#   make clean
#
# Convention: each module <MOD> has rtl/<MOD>.v and a testbench tb/<MOD>_tb.v
# whose top module is <MOD>_tb and which dumps build/<MOD>.vcd.

MOD   ?= regfile
BUILD := build
# -g2005 = strict Verilog-2005. SystemVerilog constructs are rejected on
# purpose: this project is for learning Verilog.
IVFLAGS := -g2005 -Wall -I rtl

# soc.v instantiates every other module, so it needs the whole rtl/ tree. Every
# testbench may use tb/tb_lib.v; -s picks <MOD>_tb as the one top module, so the
# library's (and rtl/'s) other modules are just parsed, never run.
# A module built from other modules lists them in DEPS_<MOD>.
DEPS_console  := rtl/uart_tx.v rtl/uart_rx.v
DEPS_ram_sync := rtl/ram_lane.v
ifneq ($(filter soc boot gdb,$(MOD)),)
SRCS := $(wildcard rtl/*.v) tb/tb_lib.v tb/$(MOD)_tb.v
else
SRCS := rtl/$(MOD).v $(DEPS_$(MOD)) tb/tb_lib.v tb/$(MOD)_tb.v
endif

# Test programs: .S -> .hex (one 32-bit little-endian word per line, for
# $readmemh). This is the Phase 2 GCC flow in miniature.
RISCV   := riscv64-unknown-elf
ASFLAGS := -march=rv32i_zicsr -mabi=ilp32

# Every tb/p_*.S and tb/c_*.c program, as the .hex image the soc testbench loads. The
# soc simulation depends on these, so editing a program rebuilds it.
PROG_HEX := $(patsubst tb/%.S,$(BUILD)/%.hex,$(wildcard tb/p_*.S)) \
            $(patsubst tb/%.c,$(BUILD)/%.hex,$(wildcard tb/c_*.c))

# Every .hex also gets its byte lanes, <name>.hex.b0 .. .b3: one byte per line,
# byte i of each word, for ram_sync's four byte-wide RAMs. A line of the .hex is
# 8 hex digits, most significant first, so byte i is the 2 digits at 7 - 2i.
define HEX_LANES
	for b in 0 1 2 3; do awk -v b=$$b '{print substr($$1, 7 - 2*b, 2)}' $@ > $@.b$$b; done
endef

# Assembly programs live in sw/test/ (programs you run) or tb/ (regression tests).
define ASM_TO_HEX
	$(RISCV)-as $(ASFLAGS) -o $(BUILD)/$*.o $<
	$(RISCV)-ld -m elf32lriscv -Ttext=0 -o $(BUILD)/$*.elf $(BUILD)/$*.o
	$(RISCV)-objcopy -O binary $(BUILD)/$*.elf $(BUILD)/$*.bin
	od -An -tx4 -v -w4 $(BUILD)/$*.bin | awk '{print $$1}' > $@
	$(HEX_LANES)
endef
$(BUILD)/%.hex: sw/test/%.S | $(BUILD)
	$(ASM_TO_HEX)
$(BUILD)/%.hex: tb/%.S | $(BUILD)
	$(ASM_TO_HEX)

# C programs (sw/test/<name>.c, tb/c_*.c): compiled with the runtime in sw/rt/ (crt0 startup,
# link.ld memory layout, soc.h + runtime.c library) and linked with libgcc,
# which supplies multiply/divide on RV32I. No C library: -ffreestanding.
# -g: debug info, for GDB (source lines, variables). It is only in ELF sections
# objcopy leaves out, so every image is byte-identical with or without it.
CFLAGS := -march=rv32i_zicsr -mabi=ilp32 -O2 -g -ffreestanding -nostdlib -nostartfiles \
          -Wall -Wextra -Wshadow -Isw/rt
# Code and data share one RAM with no protection, so its single segment really is
# read-write-execute; the linker's warning about that is expected here.
LDFLAGS := -Wl,--no-warn-rwx-segments
RT     := sw/rt/crt0.S sw/rt/trap.S sw/rt/runtime.c
define C_TO_HEX
	$(RISCV)-gcc $(CFLAGS) -T sw/rt/link.ld $(LDFLAGS) $(LDSYMS) -o $(BUILD)/$*.elf $(RT) $< -lgcc
	$(RISCV)-objcopy -O binary $(BUILD)/$*.elf $(BUILD)/$*.bin
	od -An -tx4 -v -w4 $(BUILD)/$*.bin | awk '{print $$1}' > $@
	$(HEX_LANES)
endef
$(BUILD)/%.hex: sw/test/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)
	$(C_TO_HEX)
$(BUILD)/%.hex: tb/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)
	$(C_TO_HEX)

# The bootloader (sw/boot/boot.c) owns RAM below LOAD_ORIGIN; the programs it loads
# are linked to start there. It is built like any program (build/boot.hex, the
# image for `make fpga ... PROG=boot`), except: its stack starts at LOAD_ORIGIN
# (inside its own space, below anything it loads), it needs little of it, and it
# links crt0 and the GDB stub only (runtime.c's printf would not fit; without
# trap.S its own mtvec stays 0, see crt0.S).
LOAD_ORIGIN := 0x2000
BOOT_RT     := sw/rt/crt0.S sw/boot/gdbstub.c sw/boot/gdbtrap.S
$(BUILD)/boot.hex: $(BUILD)/%.hex: sw/boot/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)
	$(C_TO_HEX)
$(BUILD)/boot.hex: RT     := $(BOOT_RT)
$(BUILD)/boot.hex: sw/boot/gdbstub.c sw/boot/gdbtrap.S sw/boot/gdbstub.h
# --no-relax-gp: __load_addr is an absolute symbol near gp, and the linker turned
# its address into a gp-relative addi in an early pass that later relaxation put
# out of range ("relocation truncated to fit", at 0x2000; crt0.S's la sp is the
# same trap). Without gp relaxation globals cost a lui more: the room is there.
BOOT_LDSYMS := -Wl,--defsym=STACK_TOP=$(LOAD_ORIGIN) -Wl,--defsym=STACK_MIN=512 \
               -Wl,--defsym=__load_addr=$(LOAD_ORIGIN) -Wl,--no-relax-gp
$(BUILD)/boot.hex: LDSYMS := $(BOOT_LDSYMS)

# The simulation's bootloader (tb/boot_tb.v): the same, except that after reset it
# waits 2000 polls for a new program instead of ~1 s (25M cycles: minutes of sim).
$(BUILD)/boot_sim.hex: sw/boot/boot.c $(BOOT_RT) sw/boot/gdbstub.h sw/rt/soc.h sw/rt/link.ld | $(BUILD)
	$(RISCV)-gcc $(CFLAGS) -DWAIT_POLLS=2000 -T sw/rt/link.ld $(LDFLAGS) $(BOOT_LDSYMS) \
	    -o $(BUILD)/boot_sim.elf $(BOOT_RT) $< -lgcc
	$(RISCV)-objcopy -O binary $(BUILD)/boot_sim.elf $(BUILD)/boot_sim.bin
	od -An -tx4 -v -w4 $(BUILD)/boot_sim.bin | awk '{print $$1}' > $@
	$(HEX_LANES)

# A program for the bootloader: linked at LOAD_ORIGIN, as a raw image (its first
# byte belongs at LOAD_ORIGIN), plus one byte per line for a testbench to send.
define C_TO_LOAD
	$(RISCV)-gcc $(CFLAGS) -T sw/rt/link.ld $(LDFLAGS) -Wl,--defsym=PROG_ORIGIN=$(LOAD_ORIGIN) \
	    -o $(BUILD)/load/$*.elf $(RT) $< -lgcc
	$(RISCV)-objcopy -O binary $(BUILD)/load/$*.elf $@
endef
$(BUILD)/load/%.bin: sw/test/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)/load
	$(C_TO_LOAD)
$(BUILD)/load/%.bin: tb/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)/load
	$(C_TO_LOAD)
# gdb_tb's program: crt0 and trap.S only (it defines its own trap_handler), so it
# is small enough to send through GDB's M packets quickly.
$(BUILD)/load/gdb_prog.bin: RT := sw/rt/crt0.S sw/rt/trap.S
$(BUILD)/load/%.bytes: $(BUILD)/load/%.bin
	od -An -tx1 -v -w1 $< | awk '{print $$1}' > $@
$(BUILD)/load:
	@mkdir -p $@
.PRECIOUS: $(BUILD)/load/%.bin              # make load sends it: not an intermediate

# A program built for GDB (make gdb): linked at LOAD_ORIGIN like make load's,
# but -Og (each variable where the debug info says it is: at -O2 GDB can show a
# loop variable a step behind) and SOC_GDB_IO: its console goes through GDB
# (soc.h, runtime.c, sw/boot/gdbstub.c's File-I/O). Its own directory, build/gdb/.
GDB_CFLAGS := $(subst -O2,-Og,$(CFLAGS)) -DSOC_GDB_IO
define C_TO_GDB
	$(RISCV)-gcc $(GDB_CFLAGS) -T sw/rt/link.ld $(LDFLAGS) -Wl,--defsym=PROG_ORIGIN=$(LOAD_ORIGIN) \
	    -o $@ $(RT) $< -lgcc
endef
$(BUILD)/gdb/%.elf: sw/test/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)/gdb
	$(C_TO_GDB)
$(BUILD)/gdb/%.elf: tb/%.c $(RT) sw/rt/soc.h sw/rt/link.ld | $(BUILD)/gdb
	$(C_TO_GDB)
$(BUILD)/gdb/%.bytes: $(BUILD)/gdb/%.elf      # for a testbench to send (gdb_tb)
	$(RISCV)-objcopy -O binary $< $(BUILD)/gdb/$*.bin
	od -An -tx1 -v -w1 $(BUILD)/gdb/$*.bin | awk '{print $$1}' > $@
# gdb_tb's: only the runtime functions it calls, so that it is quick to send in sim
$(BUILD)/gdb/gdb_io.elf: GDB_CFLAGS += -ffunction-sections -fdata-sections -Wl,--gc-sections
$(BUILD)/gdb:
	@mkdir -p $@
.PRECIOUS: $(BUILD)/gdb/%.elf

# Debug a program on the board: make gdb PROG=<prog> [BOARD=...] [PORT=...] [NOW=1]
# Waits for the bootloader (press KEY[0]; NOW=1: it is already waiting) and
# makes it stay (no rerun of the last program), then starts GDB connected to
# it, with the program loaded and stopped at its first instruction. Then e.g.
# break main, continue, next, step, print, info locals, bt; quit (kills it).
gdb: $(BUILD)/gdb/$(PROG).elf
	@python3 tools/load.py $(PORT) --hold $(if $(NOW),--now)
	@gdb-multiarch -q -ex "set serial baud 115200" -ex "target remote $(PORT)" -ex load $<
.PHONY: gdb

# Disassemble a test program, to read alongside the waveform.
dis: $(BUILD)/$(PROG).hex
	@$(RISCV)-objdump -d -M no-aliases,numeric $(BUILD)/$(PROG).elf | sed -n '/>:/,$$p'
.PHONY: dis

.PHONY: sim wave trace clean
BOOT_SIM := $(BUILD)/boot_sim.hex $(BUILD)/load/c_basics.bytes $(BUILD)/load/primes.bytes
sim: $(BUILD)/$(MOD).vvp $(if $(filter soc,$(MOD)),$(PROG_HEX)) $(if $(filter boot,$(MOD)),$(BOOT_SIM)) \
     $(if $(filter gdb,$(MOD)),$(BUILD)/boot_sim.hex $(BUILD)/load/gdb_prog.bytes \
                               $(BUILD)/gdb/gdb_io.bytes)
	@vvp $<

wave: sim
	@gtkwave $(BUILD)/$(MOD).vcd $(wildcard tb/$(MOD).gtkw) >/dev/null 2>&1 &

# Retire log for one soc_tb core (named by its program), with disassembly.
trace:
	@$(MAKE) -s --no-print-directory MOD=soc $(BUILD)/soc.vvp $(PROG_HEX)
	@vvp $(BUILD)/soc.vvp +trace=$(PROG)$(if $(filter-out 0,$(LAT)),@$(LAT)) | python3 tb/annotate.py $(BUILD)/$(PROG).elf

# Run one program (sw/test/<PROG>.c|.S, or tb/) on a single SoC.
#   make run PROG=count [LAT=3] [TRACE=1] [SYNC=1]   (SYNC=1: clocked RAM, ram_sync)
RUN_SRCS := $(wildcard rtl/*.v) tb/tb_lib.v tb/run_tb.v
run: $(BUILD)/$(PROG).hex
	@iverilog $(IVFLAGS) -o $(BUILD)/run.vvp \
	    -Prun_tb.HEXFILE='"$(BUILD)/$(PROG).hex"' \
	    -Prun_tb.LAT=$(or $(LAT),0) \
	    -Prun_tb.SYNC=$(or $(SYNC),0) \
	    -Prun_tb.ECHO=$(if $(TRACE),0,1) \
	    $(RUN_SRCS)
	@vvp -n $(BUILD)/run.vvp $(if $(TRACE),+trace=run) \
	    | grep -vE "Not enough words in the file|finish called at" \
	    $(if $(TRACE),| python3 tb/annotate.py --all $(BUILD)/$(PROG).elf)
.PHONY: run

# Send a program to the bootloader on the board (sw/boot/boot.c, built into the FPGA
# with `make fpga BOARD=de10-lite TOP=soc PROG=boot`), then talk to it.
#   make load PROG=talk [BOARD=de10-nano] [PORT=...] [NOW=1: the bootloader is already waiting]
# Each board's serial adapter, by its USB name (ttyUSB numbers depend on plug order).
PORT_de10-lite := $(firstword $(wildcard /dev/serial/by-id/usb-Prolific*) /dev/ttyUSB0)
PORT_de10-nano := $(firstword $(wildcard /dev/serial/by-id/usb-Silicon_Labs_CP2103*) /dev/CP2103-not-connected)
PORT ?= $(PORT_$(BOARD))
load: $(BUILD)/load/$(PROG).bin
	@python3 tools/load.py $(PORT) $< $(if $(NOW),--now)
.PHONY: load

$(BUILD)/$(MOD).vvp: $(SRCS) | $(BUILD)
	iverilog $(IVFLAGS) -s $(MOD)_tb -o $@ $(SRCS)

# ---- Architecture tests (riscv-arch-test, ACT4) ---------------------------------
# The official RISC-V tests, configured for our core in arch-test/. Their framework builds
# each test twice: once to run on Sail (the reference model), which records the right
# answers, then again with those answers compiled in, as a self-checking ELF. We run
# those ELFs on our core in run_tb; each prints TEST PASSED or FAILED and exits 0 or 1.
#   make arch-setup              # once: download the framework, Sail and GCC 15 into build/ext/
#   make arch                    # build the tests, run every one, list the failures
#   make arch ARCH_SUITES=I      # only some suites (default I,Zicsr,Sm,Exceptions)
# The framework requires GCC 15 (ours is 13), so it uses its own; our builds are unchanged.
EXT         := $(BUILD)/ext
ACT         := $(EXT)/riscv-arch-test
ACT_COMMIT  := ff048d2af0f435591255c37d2cd07a2f4b2b7c26
SAIL_URL    := https://github.com/riscv/sail-riscv/releases/download/0.17.1/sail-riscv-Linux-x86_64.tar.gz
GCC15_URL   := https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v15.2.0-1/xpack-riscv-none-elf-gcc-15.2.0-1-linux-x64.tar.gz
ARCH_DIR    := $(BUILD)/arch
ARCH_SUITES ?= I,Zicsr,Sm,Exceptions
ARCH_WORDS  := 65536       # 256 KiB of RAM in sim: arch-test/link.ld's RAM_LENGTH
ARCH_ENV    := VIRTUAL_ENV=$(CURDIR)/$(EXT)/act-venv \
               PATH="$(CURDIR)/$(EXT)/act-venv/bin:$(CURDIR)/$(EXT)/gcc15/bin:$(CURDIR)/$(EXT)/sail/bin:$$PATH"
comma       := ,
ARCH_ELFS    = $(sort $(foreach s,$(subst $(comma), ,$(ARCH_SUITES)),\
                   $(wildcard $(ARCH_DIR)/rv-ai-lab/elfs/*/$(s)/*.elf)))
ARCH_LOGS    = $(patsubst $(ARCH_DIR)/rv-ai-lab/elfs/%.elf,$(ARCH_DIR)/run/%.log,$(ARCH_ELFS))

arch-setup:
	@mkdir -p $(EXT)
	@test -d $(ACT) || { git init -q $(ACT) && \
	    git -C $(ACT) fetch -q --depth 1 https://github.com/riscv-non-isa/riscv-arch-test.git $(ACT_COMMIT) && \
	    git -C $(ACT) checkout -q FETCH_HEAD; }
	@test -x $(EXT)/sail/bin/sail_riscv_sim || { mkdir -p $(EXT)/sail && \
	    curl -sSfL $(SAIL_URL) | tar xz -C $(EXT)/sail --strip-components=1; }
	@test -x $(EXT)/gcc15/bin/riscv-none-elf-gcc || { mkdir -p $(EXT)/gcc15 && \
	    curl -sSfL -o $(EXT)/gcc15.tar.gz $(GCC15_URL) && \
	    echo "$$(curl -sSfL $(GCC15_URL).sha | cut -d' ' -f1)  $(EXT)/gcc15.tar.gz" | sha256sum -c --quiet && \
	    tar xzf $(EXT)/gcc15.tar.gz -C $(EXT)/gcc15 --strip-components=1 && rm $(EXT)/gcc15.tar.gz; }
	@test -x $(EXT)/act-venv/bin/act || { python3 -m venv $(EXT)/act-venv && \
	    $(EXT)/act-venv/bin/pip install -q -e $(ACT)/framework -e $(ACT)/generators/testgen \
	        -e $(ACT)/generators/coverage; }
	@echo "arch-setup: $$($(EXT)/sail/bin/sail_riscv_sim --version | sed 's/^/Sail /'), \
	    $$($(EXT)/gcc15/bin/riscv-none-elf-gcc -dumpversion | sed 's/^/GCC /'), framework $(ACT_COMMIT)"

# The framework's make, then ours again: ARCH_ELFS is a wildcard, so it must be expanded
# after the ELFs exist. -j: each test is its own simulation.
arch:
	@test -x $(EXT)/act-venv/bin/act || { echo "arch: run make arch-setup first"; exit 1; }
	@$(ARCH_ENV) $(MAKE) --no-print-directory -C $(ACT) CONFIG_FILES=$(CURDIR)/arch-test/test_config.yaml \
	    WORKDIR=$(CURDIR)/$(ARCH_DIR) EXTENSIONS=$(ARCH_SUITES)
	@$(MAKE) --no-print-directory -j $(shell nproc) arch-run

# One test: ELF -> hex -> run_tb with 256 KiB of RAM. The log is rebuilt when the ELF or
# the RTL changes.
$(ARCH_DIR)/run/%.log: $(ARCH_DIR)/rv-ai-lab/elfs/%.elf $(RUN_SRCS)
	@mkdir -p $(@D)
	@$(RISCV)-objcopy -O binary $< $(@:.log=.bin)
	@od -An -tx4 -v -w4 $(@:.log=.bin) | awk '{print $$1}' > $(@:.log=.hex)
	@iverilog $(IVFLAGS) -o $(@:.log=.vvp) -Prun_tb.HEXFILE='"$(@:.log=.hex)"' \
	    -Prun_tb.WORDS=$(strip $(ARCH_WORDS)) $(RUN_SRCS)
	@vvp -n $(@:.log=.vvp) 2>&1 | grep -vE "Not enough words in the file|finish called at" > $@.tmp
	@mv $@.tmp $@

# Passed = the test printed TEST PASSED and exited with 0. A failure shows its report.
arch-run: $(ARCH_LOGS)
	@pass=0; fail=0; \
	for l in $(ARCH_LOGS); do \
	    if grep -q "TEST PASSED" $$l && grep -q -- "--- exit code 0:" $$l; then pass=$$((pass + 1)); \
	    else fail=$$((fail + 1)); echo "FAIL $$(basename $$l .log)"; \
	        grep -vE "^\s*$$|SUMMARY|DEBUG INFORMATION" $$l | head -12 | sed 's/^/    /'; fi; \
	done; \
	echo "arch: $$pass passed, $$fail failed ($(ARCH_SUITES))"; test $$fail -eq 0
.PHONY: arch-setup arch arch-run

# ---- FPGA (Phase 3) --------------------------------------------------------
# Each board is a folder boards/<BOARD>/ holding its tops (<TOP>_top.v), their
# testbenches (<TOP>_top_tb.v), pins.tcl, timing.sdc and build.tcl. Quartus runs
# from the command line only, inside build/<BOARD>/<TOP>/.
#   make fpga-sim BOARD=de10-lite TOP=blinky   # simulate the top first
#   make fpga     BOARD=de10-lite TOP=blinky   # synthesise, fit, report
#   make program  BOARD=de10-lite TOP=blinky   # load it into the FPGA (until power-off)
# TOP=soc runs a program, built into the bitstream as the RAM's contents:
#   make fpga BOARD=de10-lite TOP=soc PROG=primes   (PROG: sw/test/ or tb/, default primes;
#                                                    PROG=boot: the bootloader, sw/boot/boot.c)
# Each program gets its own Quartus directory, build/<BOARD>/soc-<PROG>/, so
# switching programs never reuses a bitstream built for another one. Its
# testbench always runs primes, whose answer it knows.
QUARTUS  ?= $(HOME)/altera_lite/25.1std/quartus/bin
BOARD    ?= de10-lite
TOP      ?= blinky
FPGA_DIR := $(BUILD)/$(BOARD)/$(TOP)
ifeq ($(TOP),soc)
PROG     ?= primes
FPGA_DIR := $(BUILD)/$(BOARD)/soc-$(PROG)
FPGA_HEX := $(BUILD)/$(PROG).hex
FPGA_SIM_HEX := $(BUILD)/primes.hex
endif
SOF      := $(FPGA_DIR)/output_files/$(TOP)_top.sof
FPGA_SRC := $(wildcard rtl/*.v rtl/*.vh) \
            $(filter-out %_tb.v,$(wildcard boards/$(BOARD)/*.v)) \
            $(wildcard boards/$(BOARD)/*.tcl boards/$(BOARD)/*.sdc)

# Board modules that are not tops (e.g. a PLL wrapper): every top may use them.
BOARD_LIB := $(filter-out %_tb.v %_top.v,$(wildcard boards/$(BOARD)/*.v))

fpga-sim: $(FPGA_SIM_HEX) | $(BUILD)
	@iverilog $(IVFLAGS) -s $(TOP)_top_tb -o $(BUILD)/$(BOARD)-$(TOP).vvp \
	    $(wildcard rtl/*.v) tb/tb_lib.v $(BOARD_LIB) boards/$(BOARD)/$(TOP)_top.v boards/$(BOARD)/$(TOP)_top_tb.v
	@vvp -n $(BUILD)/$(BOARD)-$(TOP).vvp | grep -vE "Not enough words in the file"

# The full Quartus log goes to quartus.log; on failure, its errors are shown.
$(SOF): $(FPGA_SRC) $(FPGA_HEX)
	@mkdir -p $(FPGA_DIR)
	@echo "quartus: building $(BOARD) $(TOP)_top (log: $(FPGA_DIR)/quartus.log)"
	@cd $(FPGA_DIR) && $(QUARTUS)/quartus_sh -t $(CURDIR)/boards/$(BOARD)/build.tcl \
	    $(TOP) $(CURDIR) $(if $(FPGA_HEX),$(CURDIR)/$(FPGA_HEX)) > quartus.log 2>&1 \
	 || { grep -E "^Error|BUILD FAILED" quartus.log; exit 1; }

# What it costs and how fast it could run, from Quartus's reports.
fpga: $(SOF)
	@echo "--- $(BOARD) $(TOP)_top ---"
	@grep -E "Total logic elements|Logic utilization|Total registers|Total pins|Total memory bits" \
	    $(FPGA_DIR)/output_files/$(TOP)_top.fit.summary | sed 's/^ */  /'
	@grep -A4 "Fmax Summary" $(FPGA_DIR)/output_files/$(TOP)_top.sta.rpt \
	    | grep -E "MHz" | head -1 | awk -F';' '{print "  Fmax (slow corner):" $$2 "(clock " $$4 ")"}'
	@grep -E "Warning \(332" $(FPGA_DIR)/quartus.log | head -5 || true

# Which USB-Blaster, by name: Quartus's numbers change with what is plugged in.
# CHAIN_POS: the FPGA's place on the board's JTAG chain, if it is not alone there
# (on the DE10-Nano the ARM side comes first, so the FPGA is device 2).
CABLE_de10-lite     := USB-Blaster
CABLE_de10-nano     := DE-SoC
CHAIN_POS_de10-nano := @2
CABLE     ?= $(or $(CABLE_$(BOARD)),$(error no JTAG cable name for BOARD=$(BOARD): add CABLE_$(BOARD)))
CHAIN_POS ?= $(CHAIN_POS_$(BOARD))
program: $(SOF)
	$(QUARTUS)/quartus_pgm -m jtag -c "$(CABLE)" -o "p;$(SOF)$(CHAIN_POS)"

.PHONY: fpga-sim fpga program

$(BUILD):
	@mkdir -p $(BUILD)

clean:
	@rm -rf $(BUILD)/*.vvp $(BUILD)/*.vcd $(BUILD)/*.o $(BUILD)/*.elf $(BUILD)/*.bin $(BUILD)/*.hex $(BUILD)/*.hex.b?
	@find $(BUILD) -mindepth 1 -maxdepth 1 -type d ! -name ext -exec rm -rf {} +
	@echo "cleaned (kept $(EXT)/: make arch-setup's downloads)"
