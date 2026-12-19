// csr.v — the control and status registers (CSRs): for now, the two counters
//
// A CSR instruction (csrrw, csrrs, csrrc, and their immediate forms csrrwi,
// csrrsi, csrrci) does two things in one cycle:
//   rd  <- the CSR's old value        (rdata, written back by cpu.v: RES_CSR)
//   CSR <- a new value from the old   (write, set bits, or clear bits)
// so a program can swap a value in, or flip some bits, in one instruction.
//
// The CSRs here (addresses in csr_defs.vh):
//   mcycle    every clock cycle since reset, stalls included
//   minstret  every instruction retired (completed): `retire`, from cpu.v
// Both are 64 bits, read and written as two 32-bit halves (mcycleh is bits
// 63:32). cycle/instret (+h) are read-only copies at other addresses: what
// rdcycle/rdinstret read. 64 bits never overflow in practice (25 MHz: 23,000
// years); 32 would wrap in under three minutes.
//
// What is ILLEGAL (the instruction then has no effect: cpu.v suppresses the
// register write, and nothing is written here):
//   - an address that is not one of the above
//   - a write to a read-only CSR (address bits 11:10 == 11)
// "Write" means the instruction would change the CSR: csrrw always does (even
// with x0 as the source: it writes 0), csrrs/csrrc only if the source is not
// x0 (for the immediate forms, a 0 immediate), because setting or clearing no
// bits is a pure read. That is how `rdcycle a0` = `csrrs a0, cycle, x0` reads
// a read-only CSR legally.
//
// A write and an increment in the same cycle: the write wins, and the counter
// does not count that cycle (for minstret: the writing instruction itself is
// not counted). The spec requires this for minstret, so that the next
// instruction reads exactly the value written; mcycle does the same. A write
// to one half also stops the other half moving that cycle: it is one counter.
//
// Purely a register file with a read mux: it knows nothing about stalls or
// instruction formats. cpu.v decides when an instruction retires and what the
// source operand is.

`timescale 1ns/1ps
`include "csr_defs.vh"

module csr (
    input  wire        clk,
    input  wire        rst,
    input  wire        en,          // a CSR instruction is executing (control's `csr`)
    input  wire [11:0] addr,        // which CSR: instr[31:20]
    input  wire [1:0]  op,          // funct3[1:0]: `CSR_OP_WRITE / _SET / _CLEAR
    input  wire [31:0] src,         // register rs1, or the immediate (zero-extended)
    input  wire        src_x0,      // the rs1 field is 0 (x0, or an immediate of 0)
    input  wire        retire,      // an instruction completes this cycle
    output reg  [31:0] rdata,       // the CSR's value now (before this instruction)
    output wire        illegal      // en, and the access is not allowed (see above)
);
    reg [63:0] mcycle, minstret;
    reg        known;               // addr is a CSR that exists

    // read: every CSR this core has, by address
    always @(*) begin
        known = 1'b1;
        case (addr)
            `CSR_MCYCLE,    `CSR_CYCLE:    rdata = mcycle[31:0];
            `CSR_MCYCLEH,   `CSR_CYCLEH:   rdata = mcycle[63:32];
            `CSR_MINSTRET,  `CSR_INSTRET:  rdata = minstret[31:0];
            `CSR_MINSTRETH, `CSR_INSTRETH: rdata = minstret[63:32];
            default: begin rdata = 32'd0; known = 1'b0; end
        endcase
    end

    wire writes    = (op == `CSR_OP_WRITE) || !src_x0;
    wire read_only = (addr[11:10] == 2'b11);
    assign illegal = en && (!known || (writes && read_only));

    // The new value, and whether it is stored. No `&& !illegal` needed: the
    // stores below match only the four writable addresses, and an access to
    // one of those is never illegal, so an illegal write (an unknown CSR, or a
    // read-only one) matches none of them and lands nowhere. (Mutation testing
    // showed the term was dead: removing it changed nothing.)
    wire        we    = en && writes;
    wire [31:0] wdata = (op == `CSR_OP_WRITE) ? src :
                        (op == `CSR_OP_SET)   ? (rdata | src) :
                                                (rdata & ~src);

    always @(posedge clk) begin
        if (rst) begin
            mcycle   <= 64'd0;
            minstret <= 64'd0;
        end else begin
            if (we && addr == `CSR_MCYCLE)          mcycle[31:0]    <= wdata;
            else if (we && addr == `CSR_MCYCLEH)    mcycle[63:32]   <= wdata;
            else                                    mcycle          <= mcycle + 64'd1;

            if (we && addr == `CSR_MINSTRET)        minstret[31:0]  <= wdata;
            else if (we && addr == `CSR_MINSTRETH)  minstret[63:32] <= wdata;
            else if (retire)                        minstret        <= minstret + 64'd1;
        end
    end
endmodule
