// cpu.v — single-cycle RV32I core
//
// One instruction per clock: fetch, decode, execute, memory and writeback all
// happen between two rising edges, and the PC, register file and any store
// commit together on the closing edge.
//
// The core has no memory of its own. It talks to the outside through two ports:
//
//   Fetch port   i_addr -> instruction address (the PC)
//                i_data <- the instruction word at that address (same cycle)
//                i_next -> the PC of the NEXT cycle: what the PC register takes
//                          on this edge (0 in reset, the same PC while stalled).
//                          A memory that reads on the clock edge (ram_sync)
//                          samples this instead of i_addr, so the instruction
//                          for the new PC is ready as the new cycle starts.
//
//   Data port    d_valid -> there is a load or store this cycle
//   (the bus)    d_addr  -> byte address (the ALU result)
//                d_wstrb -> byte lanes to write; 4'b0000 means this is a load
//                d_wdata -> store data, already placed in the right lane(s)
//                d_rdata <- the aligned 32-bit word read from d_addr
//                d_ready <- the target has completed the request this cycle
//
// d_valid is high only for real loads and stores: targets must ignore the bus
// otherwise, because a device read can have side effects.
//
// Waiting: a load or store completes in the cycle where d_valid and d_ready are
// both 1. Until then the instruction STALLS: the PC holds and the register file
// is not written, so the same instruction stays in place and keeps presenting
// the same request on the bus, which is exactly what the handshake requires.
//
// CSRs (csr.v, instance u_csr): csrrw/csrrs/csrrc(i) read a CSR into rd and
// write it back changed, in the same cycle.
//
// Traps (exceptions; no interrupts yet). An instruction TRAPS when it is
//   illegal                  unknown to the control unit, or a CSR access csr.v
//                            refuses               mcause 2, mtval = its bits
//   ebreak                                         mcause 3, mtval = its PC
//   ecall                                          mcause 11, mtval = 0
//   a misaligned jump        a taken jump or branch to an address that is not
//                            a multiple of 4       mcause 0, mtval = the target
//   a misaligned load/store  a halfword at an odd address, a word at one that
//                            is not a multiple of 4: mcause 4 (load) or 6
//                            (store), mtval = the address
// A trapping instruction has no effect at all: no register write, no store
// (and no bus request: d_valid stays 0, so no device sees it), no CSR write,
// and it is not counted as retired. Instead, on the same edge, csr.v records
// mepc = its PC, mcause, mtval (and MPIE <- MIE, MIE <- 0), and the PC goes to
// mtvec. mret goes back: PC <- mepc (csr.v: MIE <- MPIE). A handler that wants
// to continue after the trapping instruction adds 4 to mepc first.
// None of these ever waits for the bus, so a trap never coincides with a stall.
//
// tb/soc_tb.v reaches into the register file, so it must stay named u_rf; the
// retire log taps u_csr.

`timescale 1ns/1ps
`include "rv32i_defs.vh"
`include "alu_ops.vh"
`include "ctrl_defs.vh"
`include "csr_defs.vh"


module cpu (
    input  wire        clk,
    input  wire        rst,

    // fetch port
    output wire [31:0] i_addr,
    input  wire [31:0] i_data,
    output wire [31:0] i_next,

    // data port (to the bus)
    output wire        d_valid,
    output wire [31:0] d_addr,
    output wire [3:0]  d_wstrb,
    output wire [31:0] d_wdata,
    input  wire [31:0] d_rdata,
    input  wire        d_ready
);
    reg [31:0] PC;
    wire [31:0] next_pc;

    // A memory access whose target has not answered yet: hold everything.
    wire stall = d_valid && !d_ready;

    // PC register management
    always @(posedge clk) begin
        if (rst) begin
            PC <= 32'd0;
        end else if (!stall) begin
            PC <= next_pc;
        end
    end

    // The same choice as above, as a value: what PC becomes on this edge.
    assign i_next = rst ? 32'd0 : stall ? PC : next_pc;

    wire [1:0] alu_a_src, result_src, mem_size;
    wire [31:0] a, b, y, instr;
    wire [31:0] imm;
    wire [6:0] opcode, funct7;
    wire [2:0] funct3;
    wire [4:0] rd, rs1, rs2;
    wire [3:0] alu_op;
    wire [31:0] rd1, rd2, wd, load_data;
    wire [2:0] fmt;
    wire reg_write, jalr, branch, load_unsigned, mem_read, mem_write, illegal, zero, alu_b_src, jump, we;
    wire csr, csr_illegal, ecall, ebreak, mret;
    wire [31:0] csr_rdata;
    wire taken, lt, ltu, eq;


    alu u_alu(
        .a      (a      ),
        .b      (b      ),
        .alu_op (alu_op ),
        .y      (y      ),
        .zero   (zero   )
    );

    control u_control(
        .opcode        (opcode        ),
        .funct3        (funct3        ),
        .funct7        (funct7        ),
        .rs2           (rs2           ),
        .rs1           (rs1           ),
        .rd            (rd            ),
        .reg_write     (reg_write     ),
        .alu_a_src     (alu_a_src     ),
        .alu_b_src     (alu_b_src     ),
        .alu_op        (alu_op        ),
        .result_src    (result_src    ),
        .mem_read      (mem_read      ),
        .mem_write     (mem_write     ),
        .mem_size      (mem_size      ),
        .load_unsigned (load_unsigned ),
        .branch        (branch        ),
        .jump          (jump          ),
        .jalr          (jalr          ),
        .csr           (csr           ),
        .ecall         (ecall         ),
        .ebreak        (ebreak        ),
        .mret          (mret          ),
        .illegal       (illegal       )
    );

    decoder u_decoder(
       .instr  (instr),
       .opcode (opcode ),
       .rd     (rd     ),
       .funct3 (funct3 ),
       .rs1    (rs1    ),
       .rs2    (rs2    ),
       .funct7 (funct7 ),
       .imm    (imm    ),
       .fmt    (fmt    )
   );

   // fetch: the PC goes out, the instruction comes back in the same cycle
   assign i_addr = PC;
   assign instr  = i_data;

   regfile u_rf(
       .clk (clk ),
       .we  (we  ),
       .rs1 (rs1 ),
       .rs2 (rs2 ),
       .rd  (rd  ),
       .wd  (wd  ),
       .rd1 (rd1 ),
       .rd2 (rd2 )
   );

   assign a = (alu_a_src == `A_RS1) ? rd1 : (alu_a_src == `A_PC) ? PC : 32'd0;
   assign b = (alu_b_src == `B_RS2) ? rd2 : imm; 
   assign wd = (result_src == `RES_ALU) ? y :
               (result_src == `RES_MEM) ? load_data :
               (result_src == `RES_PC4) ? PC + 32'd4 :
                                          csr_rdata;        // `RES_CSR

   // ---- traps (see the header) ----
   // Where a taken jump or branch goes. jalr clears bit 0 (the spec), so only
   // bit 1 can make a target misaligned.
   wire        redirect = jalr || jump || (branch && taken);
   wire [31:0] target   = jalr ? ((rd1 + imm) & ~32'd1) : y;
   wire        mis_fetch = redirect && target[1];
   wire        mis_mem   = (mem_read || mem_write) &&
                           (((mem_size == `SZ_H) && y[0]) ||
                            ((mem_size == `SZ_W) && (y[1:0] != 2'b00)));
   // An instruction nobody can execute: unknown to the control unit, or a CSR
   // access csr.v refuses.
   wire        bad  = illegal || csr_illegal;
   wire        trap = !rst && (bad || ecall || ebreak || mis_fetch || mis_mem);
   // At most one cause is true for any instruction (an illegal one does nothing
   // else, ecall/ebreak access no memory and jump nowhere, and a jump is not a
   // load or store), so the order below is not a priority.
   wire [31:0] trap_cause = bad       ? `CAUSE_ILLEGAL :
                            ecall     ? `CAUSE_ECALL_M :
                            ebreak    ? `CAUSE_BREAKPOINT :
                            mis_fetch ? `CAUSE_INSTR_MISALIGNED :
                            mem_read  ? `CAUSE_LOAD_MISALIGNED :
                                        `CAUSE_STORE_MISALIGNED;
   wire [31:0] trap_val   = bad       ? instr :
                            ecall     ? 32'd0 :
                            ebreak    ? PC :
                            mis_fetch ? target :
                                        y;              // the load/store address
   wire [31:0] tvec, epc;

   // It completes this cycle: counted by minstret. (mret does; a trap doesn't.)
   wire retire = !rst && !stall && !trap;

   // The CSR source: register rs1 for csrrw/csrrs/csrrc, or for the immediate
   // forms (funct3[2] = 1) the rs1 FIELD itself, a 5-bit number zero-extended.
   // src_x0: the field is 0 (x0, or an immediate of 0): set/clear then only read.
   csr u_csr(
       .clk     (clk),
       .rst     (rst),
       .en      (csr),
       .addr    (instr[31:20]),
       .op      (funct3[1:0]),
       .src     (funct3[2] ? {27'd0, rs1} : rd1),
       .src_x0  (rs1 == 5'd0),
       .retire  (retire),
       .trap       (trap),
       .trap_cause (trap_cause),
       .trap_pc    (PC),
       .trap_val   (trap_val),
       .mret       (mret),
       .rdata   (csr_rdata),
       .illegal (csr_illegal),
       .wnew    (),                 // the retire log reads it hierarchically
       .tvec    (tvec),
       .epc     (epc)
   );

   // comparator logic
   assign ltu = (rd1 < rd2);
   assign lt = ($signed(rd1) < $signed(rd2));
   assign eq = (rd1 == rd2);
   assign taken = (funct3[2] ? (funct3[1] ? ltu : lt) : eq) ^ funct3[0];

   // next_pc logic
   wire [1:0] idx_B;
   wire idx_H;
   assign next_pc = trap     ? tvec :
                    mret     ? epc :
                    redirect ? target :
                               PC + 32'd4;
   assign idx_B = y[1:0];
   assign idx_H = y[1];
   wire [7:0]  ld_byte = d_rdata[idx_B*8  +: 8];
   wire [15:0] ld_half = d_rdata[idx_H*16 +: 16];

   assign load_data = (mem_size == `SZ_B) ? ((load_unsigned) ? {24'd0, ld_byte} : {{24{ld_byte[7]}}, ld_byte}) :
                      (mem_size == `SZ_H) ? ((load_unsigned) ? {16'd0, ld_half} : {{16{ld_half[15]}}, ld_half}) :
                      d_rdata;

   // d_wstrb means something only while d_valid (the bus masks it with each
   // target's valid), so a misaligned store needs no gate here: d_valid is 0.
   assign d_wstrb = (mem_write && !rst) ? ((mem_size == `SZ_B) ? (4'b0001 << y[1:0]) : (mem_size == `SZ_H) ? (4'b0011 << y[1:0]) : 4'b1111) : 4'b0000;
   assign d_addr  = y;
   // no register write while stalled: a load's data is not there yet
   assign we = reg_write && !trap && !rst && !stall;
   // Store data: replicate the byte/half into every lane, so whichever lane
   // d_wstrb selects already holds the right data (sb to 0x...1 writes lane 1,
   // which must contain rd2[7:0], not rd2[15:8]).
   assign d_wdata = (mem_size == `SZ_B) ? {4{rd2[7:0]}}  :
                    (mem_size == `SZ_H) ? {2{rd2[15:0]}} :
                                          rd2;
   // A request only for real loads and stores, and not for a misaligned one:
   // it traps instead. (The other causes are never loads or stores: an
   // illegal instruction has mem_read = mem_write = 0.)
   assign d_valid = (mem_read || mem_write) && !rst && !mis_mem;

endmodule
