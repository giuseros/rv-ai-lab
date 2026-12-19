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

// ---- operations: funct3[1:0] of a CSR instruction ----
`define CSR_OP_WRITE   2'b01     // csrrw(i):  csr = src
`define CSR_OP_SET     2'b10     // csrrs(i):  csr = csr |  src
`define CSR_OP_CLEAR   2'b11     // csrrc(i):  csr = csr & ~src

`endif
