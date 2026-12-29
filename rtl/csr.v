// csr.v — the control and status registers (CSRs): counters and traps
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
//   mstatus   MIE (bit 3): interrupts enabled; MPIE (bit 7): MIE before the
//             last trap; MPP (12:11): the privilege before it, always M (11)
//   mtvec     where traps go: BASE in bits 31:2. Bits 1:0 are MODE, and only
//             0 (direct: every trap to BASE) exists, so they read 0
//   mepc      the PC of the instruction that trapped: where mret returns.
//             Instructions are 4-byte aligned, so bits 1:0 read 0
//   mcause    why: an exception code (csr_defs.vh), bit 31 set for interrupts
//   mtval     more about it: the bad address, or the bad instruction's bits
//   mscratch  nothing: a register the trap handler may use (to find its
//             stack without overwriting a register the program owns)
//
// The spec also requires some CSRs that, on this core, are constants: misa
// (the ISA: RV32I), mstatush (mstatus 63:32: all 0), mie and mip (interrupt
// enables and pending: 0 until there are interrupts), the read-only IDs
// mvendorid, marchid, mimpid, mhartid, mconfigptr (all 0), and the performance
// counters mhpmcounter3..31 (+h) with their event selectors mhpmevent3..31:
// all 0, which the spec allows ("hpm" below: three address ranges). Not here:
// mcountinhibit (optional), and the user copies hpmcounter3..31 (Zihpm).
//
// A bit that cannot change (MODE, mepc's low bits, MPP, a constant CSR)
// ignores writes: the CSR takes wnew = the written bits where wmask is 1, and
// keeps what it reads where wmask is 0 (the spec calls such bits WARL: write
// anything, read a legal value). Writing a constant CSR is legal and changes
// nothing.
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
// Traps (cpu.v decides when; this block only records them):
//   trap   on this edge: mepc <- trap_pc, mcause <- trap_cause,
//          mtval <- trap_val, MPIE <- MIE, MIE <- 0. The trapping instruction
//          has no effect, so a CSR write in the same cycle is dropped.
//   mret   on this edge: MIE <- MPIE, MPIE <- 1. (cpu.v jumps to epc.)
// tvec and epc are where cpu.v sends the PC for each.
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
    input  wire        trap,        // take a trap on this edge (see above)
    input  wire [31:0] trap_cause,  //   -> mcause
    input  wire [31:0] trap_pc,     //   -> mepc: the trapping instruction's PC
    input  wire [31:0] trap_val,    //   -> mtval
    input  wire        mret,        // an mret completes on this edge
    output reg  [31:0] rdata,       // the CSR's value now (before this instruction)
    output wire        illegal,     // en, and the access is not allowed (see above)
    output wire [31:0] wnew,        // the value a write leaves in the CSR (retire log)
    output wire [31:0] tvec,        // where a trap goes: mtvec's BASE
    output wire [31:0] epc          // where mret goes: mepc
);
    reg [63:0] mcycle, minstret;
    reg        mie, mpie;           // mstatus.MIE, mstatus.MPIE
    reg [31:2] mtvec, mepc;         // bits 1:0 read 0: not stored
    reg [31:0] mscratch, mcause, mtval;

    reg        known;               // addr is a CSR that exists
    // mhpmcounter3..31 (0xB03-B1F), mhpmcounter3h..31h (0xB83-B9F), mhpmevent3..31
    // (0x323-33F): each range is 32 addresses (bits 11:5 alike) minus the first three
    wire hpm = (addr[11:5] == 7'h58 || addr[11:5] == 7'h5C || addr[11:5] == 7'h19)
               && addr[4:0] >= 5'd3;
    reg [31:0] wmask;               // the bits of it a write can change

    // read: every CSR this core has, by address; and which bits are writable
    always @(*) begin
        known = 1'b1;
        wmask = 32'hFFFF_FFFF;
        case (addr)
            `CSR_MCYCLE,    `CSR_CYCLE:    rdata = mcycle[31:0];
            `CSR_MCYCLEH,   `CSR_CYCLEH:   rdata = mcycle[63:32];
            `CSR_MINSTRET,  `CSR_INSTRET:  rdata = minstret[31:0];
            `CSR_MINSTRETH, `CSR_INSTRETH: rdata = minstret[63:32];
            `CSR_MSTATUS: begin
                rdata = `MSTATUS_MPP | (mpie << `MSTATUS_MPIE) | (mie << `MSTATUS_MIE);
                wmask = (32'd1 << `MSTATUS_MPIE) | (32'd1 << `MSTATUS_MIE);
            end
            `CSR_MTVEC:    begin rdata = {mtvec, 2'b00}; wmask = 32'hFFFF_FFFC; end
            `CSR_MEPC:     begin rdata = {mepc,  2'b00}; wmask = 32'hFFFF_FFFC; end
            `CSR_MSCRATCH: rdata = mscratch;
            `CSR_MCAUSE:   rdata = mcause;
            `CSR_MTVAL:    rdata = mtval;
            `CSR_MISA:     begin rdata = `MISA_RV32I; wmask = 32'd0; end
            `CSR_MSTATUSH, `CSR_MIE, `CSR_MIP,
            `CSR_MVENDORID, `CSR_MARCHID, `CSR_MIMPID, `CSR_MHARTID, `CSR_MCONFIGPTR:
                           begin rdata = 32'd0; wmask = 32'd0; end
            default:       begin rdata = 32'd0; wmask = 32'd0; known = hpm; end
        endcase
    end

    wire writes    = (op == `CSR_OP_WRITE) || !src_x0;
    wire read_only = (addr[11:10] == 2'b11);
    assign illegal = en && (!known || (writes && read_only));

    // The new value, and whether it is stored. No `&& !illegal` needed: the
    // stores below match only writable addresses, and an access to one of
    // those is never illegal, so an illegal write (an unknown CSR, or a
    // read-only one) matches none of them and lands nowhere. (Mutation testing
    // showed the term was dead: removing it changed nothing.) A trap drops
    // the write: the trapping instruction has no effect.
    wire        we    = en && writes && !trap;
    wire [31:0] wdata = (op == `CSR_OP_WRITE) ? src :
                        (op == `CSR_OP_SET)   ? (rdata | src) :
                                                (rdata & ~src);
    assign wnew = (wdata & wmask) | (rdata & ~wmask);

    assign tvec = {mtvec, 2'b00};
    assign epc  = {mepc,  2'b00};

    always @(posedge clk) begin
        if (rst) begin
            mcycle   <= 64'd0;
            minstret <= 64'd0;
            mie      <= 1'b0;           // the spec: interrupts off after reset
            mpie     <= 1'b0;
            mtvec    <= 30'd0;          // a trap before software sets mtvec: to 0
            mepc     <= 30'd0;
            mscratch <= 32'd0;
            mcause   <= 32'd0;
            mtval    <= 32'd0;
        end else begin
            if (we && addr == `CSR_MCYCLE)          mcycle[31:0]    <= wnew;
            else if (we && addr == `CSR_MCYCLEH)    mcycle[63:32]   <= wnew;
            else                                    mcycle          <= mcycle + 64'd1;

            if (we && addr == `CSR_MINSTRET)        minstret[31:0]  <= wnew;
            else if (we && addr == `CSR_MINSTRETH)  minstret[63:32] <= wnew;
            else if (retire)                        minstret        <= minstret + 64'd1;

            if (trap) begin
                mepc   <= trap_pc[31:2];
                mcause <= trap_cause;
                mtval  <= trap_val;
                mpie   <= mie;
                mie    <= 1'b0;
            end else if (mret) begin
                mie    <= mpie;
                mpie   <= 1'b1;
            end else if (we) begin
                case (addr)
                    `CSR_MSTATUS: begin
                        mie  <= wnew[`MSTATUS_MIE];
                        mpie <= wnew[`MSTATUS_MPIE];
                    end
                    `CSR_MTVEC:    mtvec    <= wnew[31:2];
                    `CSR_MEPC:     mepc     <= wnew[31:2];
                    `CSR_MSCRATCH: mscratch <= wnew;
                    `CSR_MCAUSE:   mcause   <= wnew;
                    `CSR_MTVAL:    mtval    <= wnew;
                    default: ;
                endcase
            end
        end
    end
endmodule
