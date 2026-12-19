// csr_tb.v — self-checking testbench for the CSR block (the cycle and
// instruction counters).
// Run: make sim MOD=csr      (waveform: make wave MOD=csr)
//
// Two parts:
//   1. Named tests, one per rule in csr.v's header: counting from reset, the
//      read-only copies, write/set/clear, carries into the high halves, a write
//      beating the increment, what is illegal (and that illegal writes write
//      nothing).
//   2. A random run against a reference model kept here: 4000 cycles of random
//      accesses (legal and not), retires and the occasional reset. Every cycle,
//      rdata and illegal must match the model.
// The model is written differently from the RTL where it can be: it knows the
// CSRs as a list of addresses and "read-only" as "address >= 0xC00", where
// the RTL decodes bits.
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
    wire [31:0] rdata;
    wire        illegal;

    csr dut (.clk(clk), .rst(rst), .en(en), .addr(addr), .op(op), .src(src),
             .src_x0(src_x0), .retire(retire), .rdata(rdata), .illegal(illegal));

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
    function m_known(input [11:0] a);
        m_known = (a == 12'hB00 || a == 12'hB80 || a == 12'hB02 || a == 12'hB82 ||
                   a == 12'hC00 || a == 12'hC80 || a == 12'hC02 || a == 12'hC82);
    endfunction
    function [31:0] m_read(input [11:0] a);
        case (a)
            12'hB00, 12'hC00: m_read = m_cyc[31:0];
            12'hB80, 12'hC80: m_read = m_cyc[63:32];
            12'hB02, 12'hC02: m_read = m_ins[31:0];
            12'hB82, 12'hC82: m_read = m_ins[63:32];
            default:          m_read = 32'd0;
        endcase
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
        end else begin
            mwe = en && m_writes(op, src_x0) && !m_illegal(en, addr, op, src_x0);
            nv  = (op == 2'b01) ? src : (op == 2'b10) ? (m_read(addr) | src)
                                                       : (m_read(addr) & ~src);
            if (mwe && addr == 12'hB00)      m_cyc = {m_cyc[63:32], nv};
            else if (mwe && addr == 12'hB80) m_cyc = {nv, m_cyc[31:0]};
            else                             m_cyc = m_cyc + 1;
            if (mwe && addr == 12'hB02)      m_ins = {m_ins[63:32], nv};
            else if (mwe && addr == 12'hB82) m_ins = {nv, m_ins[31:0]};
            else if (retire)                 m_ins = m_ins + 1;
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
        if (rdata !== m_read(a) || illegal !== m_illegal(e, a, o, x0)) begin
            errors = errors + 1;
            $display("FAIL: t=%0t en=%b addr=%h op=%b src=%h x0=%b: rdata %h illegal %b, model %h %b",
                     $time, e, a, o, s, x0, rdata, illegal, m_read(a), m_illegal(e, a, o, x0));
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
    reg [11:0] bad [0:7];
    reg [11:0] good [0:7];

    initial begin
        $dumpfile("build/csr.vcd");
        $dumpvars(0, csr_tb);
        good[0] = `CSR_MCYCLE;  good[1] = `CSR_MCYCLEH;  good[2] = `CSR_MINSTRET; good[3] = `CSR_MINSTRETH;
        good[4] = `CSR_CYCLE;   good[5] = `CSR_CYCLEH;   good[6] = `CSR_INSTRET;  good[7] = `CSR_INSTRETH;
        // not implemented: time (0xC01, until there is a timer), neighbours of the
        // real ones (a decoder that ignores a bit accepts them), mstatus, 0, the top
        bad[0] = 12'hC01; bad[1] = 12'hB01; bad[2] = 12'hB03; bad[3] = 12'h300;
        bad[4] = 12'h000; bad[5] = 12'hFFF; bad[6] = 12'h380; bad[7] = 12'hC03;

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
        cyc(1, 12'hB03, `CSR_OP_SET, 32'hABCD, 0, 0);
        rd(`CSR_MINSTRET); chk("... illegal writes changed no counter: minstret 50", got == 50);
        rd(`CSR_MINSTRETH); chk("... nor minstreth", got == 32'h78);
        cyc(1, 12'hC01, `CSR_OP_SET, 0, 1, 0);
        chk("rdtime: illegal (no timer yet)", got_ill);
        cyc(0, 12'hC01, `CSR_OP_WRITE, 32'h5, 0, 0);
        chk("not a CSR instruction (en = 0): never illegal", !got_ill);
        wr(`CSR_MINSTRET, 32'd60);
        cyc(0, `CSR_MINSTRET, `CSR_OP_WRITE, 32'h5, 0, 0);
        rd(`CSR_MINSTRET); chk("... and writes nothing: minstret still 60", got == 60);

        $display("--- reset ---");
        rst = 1'b1;
        @(negedge clk) rst = 1'b0;
        rd(`CSR_MCYCLE);   chk("reset clears mcycle", got == 0);
        rd(`CSR_MINSTRETH); chk("reset clears minstreth", got == 0);
        rd(`CSR_MCYCLEH);   chk("reset clears mcycleh", got == 0);

        $display("--- random, against the model ---");
        k = checks;
        for (i = 0; i < 4000; i = i + 1) begin
            ra = ($random & 3) != 0 ? good[$random & 7] : bad[$random & 7];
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
            case ($random & 3)
                0: cyc(0, ra, $random, v1, $random, $random);                  // not a CSR instr
                1: cyc(1, ra, `CSR_OP_SET, 0, 1, $random);                     // a read
                2: cyc(1, ra, ($random & 1) ? `CSR_OP_SET : `CSR_OP_CLEAR,
                       v1, v1 == 0 && ($random & 1), $random);
                3: cyc(1, ra, `CSR_OP_WRITE, v1, v1 == 0 && ($random & 1), $random);
            endcase
        end
        $display("  %0d random cycles checked", checks - k);

        $display("--------------------------------------------------");
        if (errors == 0) $display("CSR: ALL TESTS PASSED (%0d checks)", checks);
        else             $display("CSR: %0d/%0d CHECKS FAILED", errors, checks);
        $display("--------------------------------------------------");
        $finish;
    end
endmodule
