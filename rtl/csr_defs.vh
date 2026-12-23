// csr_defs.vh — the CSR addresses this core implements (12-bit, from the
// RISC-V privileged spec; the address is instr[31:20] of a CSR instruction).
//
// Address bits [11:10] == 2'b11 mark a read-only CSR: writing one is illegal.
// The c-prefixed counters are read-only copies of the machine-mode (m) ones,
// which are writable: same counter, two addresses. RV32 reads a 64-bit
// counter as two halves: the h address is bits 63:32.

`ifndef CSR_DEFS_VH
`define CSR_DEFS_VH

// ---- machine counters: read/write ----
`define CSR_MCYCLE     12'hB00   // clock cycles since reset, bits 31:0
`define CSR_MINSTRET   12'hB02   // instructions retired, bits 31:0
`define CSR_MCYCLEH    12'hB80   //   ... bits 63:32
`define CSR_MINSTRETH  12'hB82   //   ... bits 63:32

// ---- the same counters, read-only (rdcycle, rdinstret, rdcycleh, rdinstreth) ----
`define CSR_CYCLE      12'hC00
`define CSR_INSTRET    12'hC02
`define CSR_CYCLEH     12'hC80
`define CSR_INSTRETH   12'hC82

// ---- machine trap setup and handling: read/write ----
`define CSR_MSTATUS    12'h300   // status: MIE (bit 3), MPIE (bit 7), MPP (12:11, reads 11)
`define CSR_MISA       12'h301   // the ISA: reads RV32I, writes ignored
`define CSR_MIE        12'h304   // interrupt enables: reads 0 (no interrupts yet)
`define CSR_MTVEC      12'h305   // where a trap goes: BASE (31:2); MODE (1:0) reads 0 = direct
`define CSR_MSTATUSH   12'h310   // mstatus bits 63:32 on RV32: reads 0
`define CSR_MSCRATCH   12'h340   // a free register for the trap handler
`define CSR_MEPC       12'h341   // the PC of the instruction that trapped (1:0 read 0)
`define CSR_MCAUSE     12'h342   // why: bit 31 = interrupt, the rest the code
`define CSR_MTVAL      12'h343   // more about it: the bad address or instruction
`define CSR_MIP        12'h344   // interrupts pending: reads 0 (no interrupts yet)

// ---- machine information: read-only, all 0 here ----
`define CSR_MVENDORID  12'hF11   // 0 = not a commercial implementation
`define CSR_MARCHID    12'hF12
`define CSR_MIMPID     12'hF13
`define CSR_MHARTID    12'hF14   // the hart's number: the only one is 0
`define CSR_MCONFIGPTR 12'hF15   // 0 = no configuration structure

// misa: MXL (31:30) = 1 (32-bit), extension bit 8 = I
`define MISA_RV32I     32'h4000_0100

// mstatus bits
`define MSTATUS_MIE    3         // machine interrupts enabled
`define MSTATUS_MPIE   7         // MIE before the last trap
`define MSTATUS_MPP    32'h0000_1800   // privilege before the trap: always M (11)

// mcause exception codes (bit 31 = 0); interrupts set bit 31
`define CAUSE_INSTR_MISALIGNED  32'd0
`define CAUSE_ILLEGAL           32'd2
`define CAUSE_BREAKPOINT        32'd3
`define CAUSE_LOAD_MISALIGNED   32'd4
`define CAUSE_STORE_MISALIGNED  32'd6
`define CAUSE_ECALL_M           32'd11

// ---- operations: funct3[1:0] of a CSR instruction ----
`define CSR_OP_WRITE   2'b01     // csrrw(i):  csr = src
`define CSR_OP_SET     2'b10     // csrrs(i):  csr = csr |  src
`define CSR_OP_CLEAR   2'b11     // csrrc(i):  csr = csr & ~src

`endif
