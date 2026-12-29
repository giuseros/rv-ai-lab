// rvmodel_macros.h — how an architecture test prints and stops on our SoC.
//
// The framework includes this in every test. In the build that runs on Sail (the
// signature build) its own sail_macros.h replaces the printing and halting below; the
// self-checking build, the one our core runs, uses these. Addresses: rtl/soc_map.vh.

#ifndef _RVMODEL_MACROS_H
#define _RVMODEL_MACROS_H

#define RVMODEL_DATA_SECTION

// mstatus, mtvec, mepc, mcause, mtval, mscratch exist (csr.v): the framework can use
// its default M-mode boot code (tests/env/rvtest_setup.h) and trap handler. The boot
// code also zeroes mhpmevent3..31, which csr.v has as read-only 0.
#define STANDARD_SM_SUPPORTED

// No access faults: unmapped loads read 0 and unmapped stores are dropped (bus.v).
//#define RVMODEL_ACCESS_FAULT_ADDRESS

// #### TERMINATION #####

.EQU SOC_CONSOLE_ADDR, 0x10000000   // store a byte: print it
.EQU SOC_EXIT_ADDR,    0x10000004   // store a word: end the simulation with that code

// Exit code 0 = passed, 1 = failed (run_tb prints it). The loop is never reached in
// sim; it keeps a core that ignored the store from running into whatever follows.
#define RVMODEL_HALT_PASS        \
  LI(t0, SOC_EXIT_ADDR)         ;\
  sw zero, 0(t0)                ;\
  self_loop_pass:               ;\
    j self_loop_pass            ;

#define RVMODEL_HALT_FAIL        \
  LI(t0, SOC_EXIT_ADDR)         ;\
  LI(t1, 1)                     ;\
  sw t1, 0(t0)                  ;\
  self_loop_fail:               ;\
    j self_loop_fail            ;

// #### IO #####

// Print the NUL-terminated string at _STR_PTR, a byte at a time.
#define RVMODEL_IO_WRITE_STR(_R1, _R2, _R3, _STR_PTR) \
  LI(_R2, SOC_CONSOLE_ADDR)  ;                        \
1:                           ;                        \
  lbu  _R1, 0(_STR_PTR)      ;                        \
  beqz _R1, 2f               ;                        \
  sb   _R1, 0(_R2)           ;                        \
  addi _STR_PTR, _STR_PTR, 1 ;                        \
  j 1b                       ;                        \
2:

// #### Interrupts #####

// None yet (mie and mip read 0); the framework requires both values to be defined.
#define RVMODEL_INTERRUPT_LATENCY 10
#define RVMODEL_TIMER_INT_SOON_DELAY 100

#endif // _RVMODEL_MACROS_H
