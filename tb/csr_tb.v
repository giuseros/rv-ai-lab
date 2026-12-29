// csr_tb.v — self-checking testbench for the CSR block (the cycle and
// instruction counters, the trap CSRs, trap entry and mret).
// Run: make sim MOD=csr      (waveform: make wave MOD=csr)
//
// Two parts:
//   1. Named tests, one per rule in csr.v's header: counting from reset, the
//      read-only copies, write/set/clear, carries into the high halves, a write
//      beating the increment, what is illegal (and that illegal writes write
//      nothing); the trap CSRs' fixed bits, trap entry, mret, a trap dropping
//      a write in the same cycle.
//   2. A random run against a reference model kept here: 4000 cycles of random
//      accesses (legal and not), retires, traps, mrets and the occasional
//      reset. Every cycle, rdata, illegal, tvec, epc and (on a legal write)
//      wnew must match the model.
// The model is written differently from the RTL where it can be: it knows the
// CSRs as a list of addresses, "read-only" as "address >= 0xC00", and the
// fixed bits as one expression per CSR, where the RTL decodes bits and uses
// one write mask.
//
// Inputs change on the falling edge; outputs are checked 1 ns later (they are
// combinational), and the model steps on every rising edge, as the RTL does.
`timescale 1ns/1ps
`include "csr_defs.vh"

module csr_tb;
    reg         clk = 1'b0, rst = 1'b1;
    reg         en = 1'b0, src_x0 = 1'b1, retire = 1'b0;
    reg  [11:0] addr = 12'd0;
    reg  [1:0]  op = 2'b00;
    reg  [31:0] src = 32'd0;
    reg         trap = 1'b0, mret = 1'b0;
    reg  [31:0] tcause = 32'd0, tpc = 32'd0, tval = 32'd0;
    wire [31:0] rdata, wnew, tvec, epc;
    wire        illegal;

    csr dut (.clk(clk), .rst(rst), .en(en), .addr(addr), .op(op), .src(src),
             .src_x0(src_x0), .retire(retire),
             .trap(trap), .trap_cause(tcause), .trap_pc(tpc), .trap_val(tval), .mret(mret),
             .rdata(rdata), .illegal(illegal), .wnew(wnew), .tvec(tvec), .epc(epc));

    always #5 clk = !clk;

    integer errors = 0, checks = 0;
    task chk(input [8*60:1] what, input ok);
    begin
        checks = checks + 1;
        if (!ok) begin errors = errors + 1; $display("FAIL: %0s", what); end
    end
    endtask

    // ---- the reference model ----
    reg [63:0] m_cyc, m_ins;
    // the trap CSRs, as they read (mstatus with MPP's 11 included)
    reg [31:0] m_mstatus, m_mtvec, m_mepc, m_mscratch, m_mcause, m_mtval;
    // mhpmcounter3..31, mhpmcounter3h..31h, mhpmevent3..31: exist, read 0
    function m_hpm(input [11:0] a);
        m_hpm = (a >= 12'hB03 && a <= 12'hB1F) || (a >= 12'hB83 && a <= 12'hB9F) ||
                (a >= 12'h323 && a <= 12'h33F);
    endfunction
    function m_known(input [11:0] a);
        m_known = m_hpm(a) || (a == 12'hB00 || a == 12'hB80 || a == 12'hB02 || a == 12'hB82 ||
                   a == 12'hC00 || a == 12'hC80 || a == 12'hC02 || a == 12'hC82 ||
                   a == 12'h300 || a == 12'h301 || a == 12'h304 || a == 12'h305 ||
                   a == 12'h310 || a == 12'h340 || a == 12'h341 || a == 12'h342 ||
                   a == 12'h343 || a == 12'h344 ||
                   (a >= 12'hF11 && a <= 12'hF15));
    endfunction
    function [31:0] m_read(input [11:0] a);
        case (a)
            12'hB00, 12'hC00: m_read = m_cyc[31:0];
            12'hB80, 12'hC80: m_read = m_cyc[63:32];
            12'hB02, 12'hC02: m_read = m_ins[31:0];
            12'hB82, 12'hC82: m_read = m_ins[63:32];
            12'h300:          m_read = m_mstatus;
            12'h301:          m_read = 32'h4000_0100;     // RV32I
            12'h305:          m_read = m_mtvec;
            12'h340:          m_read = m_mscratch;
            12'h341:          m_read = m_mepc;
            12'h342:          m_read = m_mcause;
            12'h343:          m_read = m_mtval;
            default:          m_read = 32'd0;             // incl. the constant-0 CSRs
        endcase
    endfunction
    // what a CSR holds after a write of v: its fixed bits stay
    function [31:0] m_new(input [11:0] a, input [31:0] v);
        case (a)
            12'h300:          m_new = 32'h0000_1800 | (v & 32'h0000_0088);  // MPP=11; MPIE, MIE
            12'h305, 12'h341: m_new = {v[31:2], 2'b00};
            12'h301:          m_new = 32'h4000_0100;
            12'h304, 12'h310, 12'h344: m_new = 32'd0;
            default:          m_new = m_hpm(a) ? 32'd0 : v;
        endcase
    endfunction
    function [31:0] m_nv(input [1:0] o, input [11:0] a, input [31:0] s);
        m_nv = m_new(a, (o == 2'b01) ? s : (o == 2'b10) ? (m_read(a) | s) : (m_read(a) & ~s));
    endfunction
    function m_writes(input [1:0] o, input x0);
        m_writes = (o == 2'b01) ? 1'b1 : !x0;        // csrrw always; rs/rc unless x0
    endfunction
    function m_illegal(input e, input [11:0] a, input [1:0] o, input x0);
        m_illegal = e && (!m_known(a) || (m_writes(o, x0) && a >= 12'hC00));
    endfunction

    // the model's rising edge: every edge, like the RTL's
    reg [31:0] nv;
    reg        mwe;
    always @(posedge clk) begin
        if (rst) begin
            m_cyc = 0; m_ins = 0;
            m_mstatus = 32'h0000_1800; m_mtvec = 0; m_mepc = 0;
            m_mscratch = 0; m_mcause = 0; m_mtval = 0;
        end else begin
            // a trapping instruction has no effect: its CSR write is dropped
            mwe = en && m_writes(op, src_x0) && !m_illegal(en, addr, op, src_x0) && !trap;
            nv  = m_nv(op, addr, src);
            if (mwe && addr == 12'hB00)      m_cyc = {m_cyc[63:32], nv};
            else if (mwe && addr == 12'hB80) m_cyc = {nv, m_cyc[31:0]};
            else                             m_cyc = m_cyc + 1;
            if (mwe && addr == 12'hB02)      m_ins = {m_ins[63:32], nv};
            else if (mwe && addr == 12'hB82) m_ins = {nv, m_ins[31:0]};
            else if (retire)                 m_ins = m_ins + 1;
            if (trap) begin                  // MPIE <- MIE, MIE <- 0
                m_mepc    = {tpc[31:2], 2'b00};
                m_mcause  = tcause;
                m_mtval   = tval;
                m_mstatus = 32'h0000_1800 | (m_mstatus[3] ? 32'h80 : 32'h0);
            end else if (mret) begin         // MIE <- MPIE, MPIE <- 1
                m_mstatus = 32'h0000_1880 | (m_mstatus[7] ? 32'h08 : 32'h0);
            end else if (mwe) begin
                case (addr)
                    12'h300: m_mstatus  = nv;
                    12'h305: m_mtvec    = nv;
                    12'h340: m_mscratch = nv;
                    12'h341: m_mepc     = nv;
                    12'h342: m_mcause   = nv;
                    12'h343: m_mtval    = nv;
                endcase
            end
        end
    end

    // ---- one cycle: apply inputs, check outputs against the model, clock ----
    // Called on a falling edge; returns on the next one.
    reg [31:0] got;         // rdata seen in the last cycle
    reg        got_ill;     // illegal seen in the last cycle
    task cyc(input e, input [11:0] a, input [1:0] o, input [31:0] s, input x0, input r);
    begin
        en = e; addr = a; op = o; src = s; src_x0 = x0; retire = r;
        #1;
        got = rdata; got_ill = illegal;
        checks = checks + 1;
        if (rdata !== m_read(a) || illegal !== m_illegal(e, a, o, x0) ||
            tvec !== m_mtvec || epc !== m_mepc ||
            (e && m_writes(o, x0) && !m_illegal(e, a, o, x0) && wnew !== m_nv(o, a, s))) begin
            errors = errors + 1;
            $display("FAIL: t=%0t en=%b addr=%h op=%b src=%h x0=%b trap=%b mret=%b: rdata %h illegal %b wnew %h tvec %h epc %h, model %h %b %h %h %h",
                     $time, e, a, o, s, x0, trap, mret, rdata, illegal, wnew, tvec, epc,
                     m_read(a), m_illegal(e, a, o, x0), m_nv(o, a, s), m_mtvec, m_mepc);
        end
        @(negedge clk);
    end
    endtask

    // shorthands for the instructions a program would use
    task idle;                    begin cyc(0, 12'h000, 2'b00, 0, 1, 0); end endtask
    task rd(input [11:0] a);      begin cyc(1, a, `CSR_OP_SET, 0, 1, 1); end endtask   // csrrs rd, a, x0
    task wr(input [11:0] a, input [31:0] v);                                          // csrrw x0, a, rs1
                                  begin cyc(1, a, `CSR_OP_WRITE, v, v == 0, 1); end endtask
    task setb(input [11:0] a, input [31:0] v); begin cyc(1, a, `CSR_OP_SET,   v, 0, 1); end endtask
    task clrb(input [11:0] a, input [31:0] v); begin cyc(1, a, `CSR_OP_CLEAR, v, 0, 1); end endtask

    integer i, k;
    reg [31:0] v0, v1;
    reg [11:0] ra;
    reg [11:0] bad [0:31];
    reg [11:0] good [0:31];

    initial begin
        $dumpfile("build/csr.vcd");
        $dumpvars(0, csr_tb);
        good[0] = `CSR_MCYCLE;  good[1] = `CSR_MCYCLEH;  good[2] = `CSR_MINSTRET; good[3] = `CSR_MINSTRETH;
        good[4] = `CSR_CYCLE;   good[5] = `CSR_CYCLEH;   good[6] = `CSR_INSTRET;  good[7] = `CSR_INSTRETH;
        good[8]  = `CSR_MSTATUS;  good[9]  = `CSR_MTVEC; good[10] = `CSR_MSCRATCH; good[11] = `CSR_MEPC;
        good[12] = `CSR_MCAUSE;   good[13] = `CSR_MTVAL; good[14] = `CSR_MISA;     good[15] = `CSR_MIE;
        good[16] = `CSR_MSTATUSH; good[17] = `CSR_MIP;   good[18] = `CSR_MVENDORID; good[19] = `CSR_MARCHID;
        good[20] = `CSR_MIMPID;   good[21] = `CSR_MHARTID; good[22] = `CSR_MCONFIGPTR;
        // the trap CSRs again: they have the most to get wrong
        good[23] = `CSR_MSTATUS;  good[24] = `CSR_MTVEC; good[25] = `CSR_MEPC;     good[26] = `CSR_MSCRATCH;
        good[27] = `CSR_MCAUSE;   good[28] = `CSR_MTVAL; good[29] = `CSR_MSTATUS;  good[30] = `CSR_MEPC;
        good[31] = `CSR_MTVEC;
        // not implemented: time (0xC01, until there is a timer), neighbours of the
        // real ones (a decoder that ignores a bit accepts them), 0, the top;
        // medeleg/mideleg (0x302/303: only with S-mode), mcounteren (0x306: only
        // with U-mode), mstatus/mepc neighbours, debug (0x7B0), S-mode CSRs; just
        // outside the hpm ranges (0x322, 0xB20, 0xBA0), mcountinhibit (0x320), the
        // user hpmcounters (0xC03, 0xC83: Zihpm)
        bad[0] = 12'hC01; bad[1] = 12'hB01; bad[2] = 12'h322; bad[3] = 12'h302;
        bad[4] = 12'h000; bad[5] = 12'hFFF; bad[6] = 12'h380; bad[7] = 12'hC03;
        bad[8] = 12'h303; bad[9] = 12'h306; bad[10] = 12'h345; bad[11] = 12'h311;
        bad[12] = 12'h7B0; bad[13] = 12'hF10; bad[14] = 12'hF16; bad[15] = 12'h100;
        bad[16] = 12'h105; bad[17] = 12'h141; bad[18] = 12'hB20; bad[19] = 12'h308;
        bad[20] = 12'h740; bad[21] = 12'h341 ^ 12'h400; bad[22] = 12'h305 ^ 12'h100; bad[23] = 12'hB41;
        bad[24] = 12'hBA0; bad[25] = 12'h320; bad[26] = 12'hC83; bad[27] = 12'h321;
        for (k = 28; k < 32; k = k + 1) bad[k] = bad[k - 28];

        @(negedge clk); @(negedge clk);
        rst = 1'b0;     // released on a falling edge: the cycle up to the next rising edge is cycle 0

        $display("--- counting from reset ---");
        rd(`CSR_MCYCLE);   chk("mcycle reads 0 in the first cycle after reset", got == 0);
        rd(`CSR_MCYCLE);   chk("... and 1 in the next", got == 1);
        idle; idle; idle;
        rd(`CSR_CYCLE);    chk("cycle (read-only copy) = mcycle: 5 after 3 idle cycles", got == 5);
        rd(`CSR_INSTRET);  chk("instret: the 3 reads retired, the idles did not", got == 3);
        rd(`CSR_MINSTRET); chk("minstret = instret (+1: the last read)", got == 4);
        rd(`CSR_CYCLEH);   chk("cycleh is 0", got == 0);

        $display("--- write, set, clear (on minstreth: it only moves on a carry) ---");
        wr(`CSR_MINSTRETH, 32'hF0F0_F0F0);
        rd(`CSR_INSTRETH);                chk("csrrw minstreth = F0F0F0F0", got == 32'hF0F0_F0F0);
        setb(`CSR_MINSTRETH, 32'h0F00_000F);
        chk("csrrs returns the old value", got == 32'hF0F0_F0F0);
        rd(`CSR_MINSTRETH);               chk("csrrs sets bits: FFF0F0FF", got == 32'hFFF0_F0FF);
        clrb(`CSR_MINSTRETH, 32'hFF00_0001);
        chk("csrrc returns the old value", got == 32'hFFF0_F0FF);
        rd(`CSR_MINSTRETH);               chk("csrrc clears bits: 00F0F0FE", got == 32'h00F0_F0FE);
        wr(`CSR_MCYCLEH, 32'h1234_5678);
        rd(`CSR_CYCLEH);                  chk("mcycleh written, read via cycleh", got == 32'h1234_5678);
        rd(`CSR_INSTRETH);                chk("... minstreth untouched", got == 32'h00F0_F0FE);

        $display("--- a write beats the increment ---");
        wr(`CSR_MCYCLE, 32'd100);
        rd(`CSR_MCYCLE);   chk("mcycle written 100: the next instruction reads 100", got == 100);
        rd(`CSR_MCYCLE);   chk("... then it counts again: 101", got == 101);
        wr(`CSR_MINSTRET, 32'd7);       // the writing instruction retires too: not counted
        rd(`CSR_MINSTRET); chk("minstret written 7 (retiring): the next reads 7", got == 7);
        rd(`CSR_INSTRET);  chk("... then 8", got == 8);
        wr(`CSR_MCYCLE, 32'd0);         // csrrw with the source x0: writes 0
        rd(`CSR_MCYCLE);   chk("csrrw with x0 as the source writes 0", got == 0);

        $display("--- carries into the high half ---");
        wr(`CSR_MCYCLEH, 32'h0000_0041);
        wr(`CSR_MCYCLE,  32'hFFFF_FFFE);
        rd(`CSR_MCYCLE);   chk("mcycle = FFFFFFFE", got == 32'hFFFF_FFFE);
        rd(`CSR_MCYCLEH);  chk("mcycleh still 41 while mcycle = FFFFFFFF", got == 32'h41);
        rd(`CSR_MCYCLEH);  chk("mcycleh: 41 + the carry = 42", got == 32'h42);
        rd(`CSR_MCYCLE);   chk("mcycle wrapped: 0 one cycle ago, now 1", got == 1);
        wr(`CSR_MINSTRETH, 32'h0000_0077);
        wr(`CSR_MINSTRET,  32'hFFFF_FFFF);
        rd(`CSR_INSTRET);  chk("instret = FFFFFFFF (this read retires: it wraps)", got == 32'hFFFF_FFFF);
        rd(`CSR_INSTRETH); chk("instreth: 77 + the carry = 78", got == 32'h78);
        rd(`CSR_INSTRET);  chk("instret: 0 after the wrap, +1 = 1", got == 1);

        $display("--- what is illegal ---");
        cyc(1, `CSR_CYCLE, `CSR_OP_SET, 0, 1, 1);
        chk("rdcycle (csrrs from x0 on read-only): legal", !got_ill);
        cyc(1, `CSR_CYCLE, `CSR_OP_CLEAR, 0, 1, 1);
        chk("csrrc from x0 on read-only: legal", !got_ill);
        cyc(1, `CSR_CYCLE, `CSR_OP_SET, 0, 0, 1);
        chk("csrrs from a register that holds 0, on read-only: illegal", got_ill);
        wr(`CSR_MCYCLE, 32'd500);
        cyc(1, `CSR_CYCLE, `CSR_OP_WRITE, 32'd9, 0, 0);
        chk("csrrw to cycle (read-only): illegal", got_ill);
        rd(`CSR_MCYCLE);   chk("... and mcycle kept counting: 501", got == 501);
        wr(`CSR_MINSTRET, 32'd50);
        cyc(1, `CSR_INSTRETH, `CSR_OP_SET, 32'hFFFF_FFFF, 0, 0);
        chk("csrrs to instreth: illegal", got_ill);
        cyc(1, 12'hB01, `CSR_OP_WRITE, 32'hABCD, 0, 0);
        chk("csrrw to 0xB01 (no such CSR): illegal", got_ill);
        cyc(1, 12'hB81, `CSR_OP_WRITE, 32'hABCD, 0, 0);
        cyc(1, 12'h320, `CSR_OP_SET, 32'hABCD, 0, 0);
        chk("csrrs to 0x320 (mcountinhibit: not implemented): illegal", got_ill);
        rd(`CSR_MINSTRET); chk("... illegal writes changed no counter: minstret 50", got == 50);
        rd(`CSR_MINSTRETH); chk("... nor minstreth", got == 32'h78);
        cyc(1, 12'hC01, `CSR_OP_SET, 0, 1, 0);
        chk("rdtime: illegal (no timer yet)", got_ill);
        cyc(0, 12'hC01, `CSR_OP_WRITE, 32'h5, 0, 0);
        chk("not a CSR instruction (en = 0): never illegal", !got_ill);
        wr(`CSR_MINSTRET, 32'd60);
        cyc(0, `CSR_MINSTRET, `CSR_OP_WRITE, 32'h5, 0, 0);
        rd(`CSR_MINSTRET); chk("... and writes nothing: minstret still 60", got == 60);

        // give the trap CSRs values, so the reset below has something to clear
        wr(`CSR_MSCRATCH, 32'h0000_0055); wr(`CSR_MTVEC, 32'h0000_0400);
        wr(`CSR_MEPC, 32'h0000_0044);     wr(`CSR_MCAUSE, 32'd7);
        wr(`CSR_MTVAL, 32'h0000_0099);    wr(`CSR_MSTATUS, 32'h0000_0088);

        $display("--- reset ---");
        rst = 1'b1;
        @(negedge clk) rst = 1'b0;
        rd(`CSR_MCYCLE);   chk("reset clears mcycle", got == 0);
        rd(`CSR_MINSTRETH); chk("reset clears minstreth", got == 0);
        rd(`CSR_MCYCLEH);   chk("reset clears mcycleh", got == 0);
        rd(`CSR_MSTATUS);   chk("reset: mstatus = 1800 (MPP = M, MIE = MPIE = 0)", got == 32'h1800);
        rd(`CSR_MTVEC);     chk("reset: mtvec = 0", got == 0 && tvec == 0);
        rd(`CSR_MEPC);      chk("reset: mepc = 0", got == 0 && epc == 0);
        rd(`CSR_MCAUSE);    chk("reset: mcause = 0", got == 0);
        rd(`CSR_MTVAL);     chk("reset: mtval = 0", got == 0);
        rd(`CSR_MSCRATCH);  chk("reset: mscratch = 0", got == 0);

        $display("--- the trap CSRs: what a write can change ---");
        wr(`CSR_MSCRATCH, 32'hA5A5_5A5A);
        rd(`CSR_MSCRATCH);  chk("mscratch: all 32 bits", got == 32'hA5A5_5A5A);
        setb(`CSR_MSCRATCH, 32'h0000_FFFF);
        clrb(`CSR_MSCRATCH, 32'hFF00_0000);
        rd(`CSR_MSCRATCH);  chk("mscratch: set then clear bits: 00A5FFFF", got == 32'h00A5_FFFF);
        wr(`CSR_MTVEC, 32'h0000_1235);
        rd(`CSR_MTVEC);     chk("mtvec written 1235 reads 1234 (MODE 01 = vectored: not here)", got == 32'h1234);
        chk("... and tvec = 1234", tvec == 32'h1234);
        wr(`CSR_MTVEC, 32'h8000_0003);
        rd(`CSR_MTVEC);     chk("mtvec written 80000003 reads 80000000", got == 32'h8000_0000);
        wr(`CSR_MEPC, 32'h0000_0807);
        rd(`CSR_MEPC);      chk("mepc written 807 reads 804", got == 32'h804 && epc == 32'h804);
        wr(`CSR_MCAUSE, 32'h8000_000B);
        rd(`CSR_MCAUSE);    chk("mcause: all 32 bits", got == 32'h8000_000B);
        wr(`CSR_MTVAL, 32'hDEAD_BEEF);
        rd(`CSR_MTVAL);     chk("mtval: all 32 bits", got == 32'hDEAD_BEEF);
        wr(`CSR_MSTATUS, 32'hFFFF_FFFF);
        rd(`CSR_MSTATUS);   chk("mstatus written FFFFFFFF reads 1888: MPP, MPIE, MIE", got == 32'h1888);
        wr(`CSR_MSTATUS, 32'd0);
        rd(`CSR_MSTATUS);   chk("mstatus written 0 reads 1800: MPP stays M", got == 32'h1800);
        setb(`CSR_MSTATUS, 32'h8);
        clrb(`CSR_MSTATUS, 32'h1800);
        rd(`CSR_MSTATUS);   chk("mstatus: set MIE, clear MPP: 1808", got == 32'h1808);
        wr(`CSR_MISA, 32'd0);
        chk("misa: a write is legal", !got_ill);
        rd(`CSR_MISA);      chk("... and ignored: misa = 40000100 (RV32I)", got == 32'h4000_0100);
        wr(`CSR_MIE, 32'hFFFF_FFFF);
        rd(`CSR_MIE);       chk("mie: writes ignored, reads 0 (no interrupts)", got == 0 && !got_ill);
        rd(`CSR_MHARTID);   chk("mhartid: legal to read, 0", got == 0 && !got_ill);
        cyc(1, `CSR_MHARTID, `CSR_OP_WRITE, 32'd1, 0, 0);
        chk("mhartid: read-only, a write is illegal", got_ill);
        cyc(1, 12'h302, `CSR_OP_SET, 0, 1, 0);
        chk("medeleg (no S-mode): illegal", got_ill);

        $display("--- mhpmcounter3..31 (+h), mhpmevent3..31: exist, read 0, ignore writes ---");
        rd(12'hB03);        chk("mhpmcounter3 (B03): legal, 0", got == 0 && !got_ill);
        wr(12'hB03, 32'hFFFF_FFFF);
        chk("... a write is legal", !got_ill);
        rd(12'hB03);        chk("... and ignored: still 0", got == 0);
        wr(12'hB1F, 32'h1234); rd(12'hB1F); chk("mhpmcounter31 (B1F): 0 after a write", got == 0 && !got_ill);
        setb(12'hB83, 32'hFF); rd(12'hB83); chk("mhpmcounter3h (B83): 0 after csrrs", got == 0 && !got_ill);
        wr(12'hB9F, 32'h5);  rd(12'hB9F); chk("mhpmcounter31h (B9F): 0", got == 0 && !got_ill);
        wr(12'h323, 32'h1);  rd(12'h323); chk("mhpmevent3 (323): 0", got == 0 && !got_ill);
        wr(12'h33F, 32'h1);  rd(12'h33F); chk("mhpmevent31 (33F): 0", got == 0 && !got_ill);
        wr(`CSR_MINSTRET, 32'd70);
        wr(12'hB02 + 12'h1, 32'd9);       // B03: one above minstret
        wr(12'hB82 + 12'h1, 32'd9);       // B83: one above minstreth
        rd(`CSR_MINSTRET);  chk("... writes to B03/B83 left minstret alone: 72", got == 72);
        rd(`CSR_MINSTRETH); chk("... and minstreth: 0", got == 0);
        rd(12'hB02);        chk("B02 is still minstret", got == 74);
        rd(12'h322);        chk("322 (below mhpmevent3): illegal", got_ill);
        rd(12'hB20);        chk("B20 (above mhpmcounter31): illegal", got_ill);
        rd(12'hBA0);        chk("BA0 (above mhpmcounter31h): illegal", got_ill);
        rd(12'hB81);        chk("B81 (no mtimeh): illegal", got_ill);
        rd(12'hC03);        chk("C03 (hpmcounter3: Zihpm, not here): illegal", got_ill);
        rd(12'h723);        chk("723 (mhpmevent3h: Sscofpmf, not here): illegal", got_ill);

        $display("--- a trap ---");
        wr(`CSR_MSTATUS, 32'h8);              // MIE = 1, MPIE = 0
        wr(`CSR_MSCRATCH, 32'h1111);
        wr(`CSR_MTVEC, 32'h200);
        trap = 1; tcause = 32'd2; tpc = 32'h124; tval = 32'hFFFF_FFFF;
        idle;
        trap = 0;
        rd(`CSR_MEPC);      chk("trap: mepc = its PC, 124", got == 32'h124);
        rd(`CSR_MCAUSE);    chk("trap: mcause = 2", got == 2);
        rd(`CSR_MTVAL);     chk("trap: mtval = FFFFFFFF", got == 32'hFFFF_FFFF);
        rd(`CSR_MSTATUS);   chk("trap: MPIE <- MIE (1), MIE <- 0: 1880", got == 32'h1880);
        rd(`CSR_MSCRATCH);  chk("trap: mscratch untouched", got == 32'h1111);
        rd(`CSR_MTVEC);     chk("trap: mtvec untouched", got == 32'h200);
        trap = 1; tcause = 32'd4; tpc = 32'h300; tval = 32'h102;
        idle;
        trap = 0;
        rd(`CSR_MTVAL);     chk("trap: mtval keeps its low bits (address 102)", got == 32'h102);
        rd(`CSR_MSTATUS);   chk("trap with MIE = 0: MPIE <- 0: 1800", got == 32'h1800);

        $display("--- mret ---");
        wr(`CSR_MSTATUS, 32'h80);             // MPIE = 1, MIE = 0
        mret = 1; idle; mret = 0;
        rd(`CSR_MSTATUS);   chk("mret: MIE <- MPIE (1), MPIE <- 1: 1888", got == 32'h1888);
        wr(`CSR_MSTATUS, 32'h08);             // MPIE = 0, MIE = 1
        mret = 1; idle; mret = 0;
        rd(`CSR_MSTATUS);   chk("mret: MIE <- MPIE (0), MPIE <- 1: 1880", got == 32'h1880);
        rd(`CSR_MEPC);      chk("mret leaves mepc alone", got == 32'h300);

        $display("--- a trap drops a CSR write in the same cycle ---");
        wr(`CSR_MSCRATCH, 32'h2222);
        trap = 1; tcause = 32'd11; tpc = 32'h400; tval = 32'd0;
        wr(`CSR_MSCRATCH, 32'h3333);
        trap = 0;
        rd(`CSR_MSCRATCH);  chk("mscratch keeps 2222", got == 32'h2222);
        trap = 1; tpc = 32'h500;
        wr(`CSR_MEPC, 32'h888);
        trap = 0;
        rd(`CSR_MEPC);      chk("mepc = the trap's PC, 500, not the write's 888", got == 32'h500);
        wr(`CSR_MSTATUS, 32'h08);
        trap = 1;
        wr(`CSR_MSTATUS, 32'h00);
        trap = 0;
        rd(`CSR_MSTATUS);   chk("mstatus: the trap's 1880, not the write's 1800", got == 32'h1880);
        wr(`CSR_MCYCLE, 32'd1000);
        trap = 1;
        wr(`CSR_MCYCLE, 32'd5);
        trap = 0;
        rd(`CSR_MCYCLE);    chk("mcycle not written (5): it counted, 1001", got == 1001);
        wr(`CSR_MSTATUS, 32'h80);
        trap = 1; mret = 1; idle; trap = 0; mret = 0;
        rd(`CSR_MSTATUS);   chk("trap and mret together: the trap wins, 1800", got == 32'h1800);

        $display("--- random, against the model ---");
        k = checks;
        for (i = 0; i < 4000; i = i + 1) begin
            ra = ($random & 3) != 0 ? good[$random & 31] : bad[$random & 31];
            if (($random & 7) == 0)                              // anywhere in an hpm range
                case ($random & 3)
                    0:       ra = 12'hB03 + {$random} % 29;
                    1:       ra = 12'hB83 + {$random} % 29;
                    default: ra = 12'h323 + {$random} % 29;
                endcase
            case ($random & 7)
                0:       v1 = 0;
                1:       v1 = 32'hFFFF_FFFF;
                2, 3:    v1 = 32'hFFFF_FFF0 | ($random & 15);     // a carry soon
                default: v1 = $random;
            endcase
            if (($random & 63) == 0) begin                       // a reset now and then
                rst = 1'b1;
                @(negedge clk) rst = 1'b0;
            end
            trap = ($random & 15) == 0;                          // a trap, an mret now and then
            mret = ($random & 15) == 0;
            tcause = $random; tpc = $random; tval = $random;
            case ($random & 3)
                0: cyc(0, ra, $random, v1, $random, $random);                  // not a CSR instr
                1: cyc(1, ra, `CSR_OP_SET, 0, 1, $random);                     // a read
                2: cyc(1, ra, ($random & 1) ? `CSR_OP_SET : `CSR_OP_CLEAR,
                       v1, v1 == 0 && ($random & 1), $random);
                3: cyc(1, ra, `CSR_OP_WRITE, v1, v1 == 0 && ($random & 1), $random);
            endcase
        end
        trap = 0; mret = 0;
        $display("  %0d random cycles checked", checks - k);

        $display("--------------------------------------------------");
        if (errors == 0) $display("CSR: ALL TESTS PASSED (%0d checks)", checks);
        else             $display("CSR: %0d/%0d CHECKS FAILED", errors, checks);
        $display("--------------------------------------------------");
        $finish;
    end
endmodule
