// gdb_tb.v — the bootloader's GDB stub (sw/boot/gdbstub.c), with the testbench as GDB.
// Run: make sim MOD=gdb      (builds build/boot_sim.hex)
//
// GDB's remote protocol: GDB sends $<data>#<checksum>, the stub acks '+' (or
// '-': send it again) and answers with a packet of its own, which GDB acks.
// Every packet the stub sends is checked here: framing, checksum, contents.
//
//   1. the handshake, packet for packet as GDB 15.1 sent it to a stand-in stub
//      (its log): qSupported -> PacketSize=200, ? -> S05, g, two m reads (the
//      code at pc: nothing loaded yet, RAM_FILL), and an empty answer (not
//      supported) to the other 12
//   2. registers: g before anything is written: all 0, pc = 0x2000 (the load
//      origin). P/p one register, in memory byte order (0x11223344 travels as
//      "44332211"); G all 33 with a value per register whose 4 bytes all differ
//      (a swapped byte or a register off by one shows), then g returns them,
//      except x0, which stays 0, as it does for P0. A G one digit short, or
//      one too many, is refused (E01) and changes nothing: every register then
//      still reads back its old value although the refused packet held
//      different ones
//   3. memory: M writes bytes at any address: non-zero bytes into every lane
//      and next to bytes that must not change (checked in RAM itself, through
//      g_mem.word), m reads them back from odd addresses and lengths. A 240-byte
//      M, as GDB's `load` sends them (PacketSize 200 -> 488 characters), and
//      the largest m (256 bytes = 512 characters, the whole buffer). Malformed
//      ones (no length, too long, odd or bad digits, junk after them, a
//      length whose digit count wraps round) get E01 and write nothing
//   4. the protocol's error paths: a wrong checksum gets '-' and no answer, the
//      same packet resent gets one; a '-' from GDB gets the answer again; GDB
//      sending its next packet without '+' first; junk before a '$'; a packet
//      cut short by a new '$'; a packet longer than the buffer ('-')
//   5. unsupported commands (Z0 breakpoint, X binary write) -> empty answer
//   6. D -> OK, and the bootloader is back waiting for a frame (it answers a
//      bad one); in again with a '$': every register 0 and pc = 0x2000 again
//      (they were wv(n) and 0x2104 when GDB detached); k -> no answer, back again
//   7. running a program: the probe below, written with M at 0x7000, started
//      with every register set by G. c: it stops at its first ebreak (S05) and
//      g returns every register as G set it; c7004 (continue at an address): it
//      inverts all 31 registers and stops at the next ebreak, and g shows them
//      inverted. So every register goes from the frame into the program (c)
//      and back into the frame (the trap); a register the stub skipped either
//      way would keep a value the program did not leave. sp and gp are G's
//      values too, garbage: the stub must use neither. Then one stop per trap
//      cause, each with its signal and pc = the trapping instruction, and ?
//      repeating it. c with no address re-runs the instruction at pc; C<sig>
//      ignores the signal, C<sig>;<addr> continues there; malformed c and C get
//      E01 (and run nothing). D: OK, and the program goes on: its next trap is
//      a stop reply all the same. k: the bootloader starts again ("boot:
//      ready")
//   8. a C program (gdb_prog.c, its own trap handler) loaded with M packets as
//      GDB's load does: c runs its crt0 and main, whose ebreak stops it in GDB
//      (S05, no exit: crt0 left mtvec to the stub). k, then the same program
//      from an RVLD frame: its own handler gets the ebreak (exit 0x600D03), so
//      the bootloader gave mtvec back after the kill. Reset, GDB again inside
//      the bootloader's wait: c stops at the ebreak, pc + 4 and c: main returns,
//      exit code 1
//   9. console I/O through GDB (File-I/O): the second probe below, at 0x7100.
//      Its ecalls with a7 = 64 / 63 come to GDB as Fwrite,<fd>,<buf>,<len> /
//      Fread,... instead of a stop reply (fd, buf, len = a0..a2, hex); GDB
//      answers F<result>: a0 = result, the program goes on after the ecall
//      (its ebreak stops it: S05). Fread's bytes arrive by M first. F-1,4 (an
//      error): a0 = -1. F3,0,C (Ctrl-C meanwhile): a0 = 3 and it stops, S02,
//      pc after the ecall. Malformed F -> E01. Another a7 -> S0c as before.
//      a7 = 93 (exit) -> W<code's low byte>, and the bootloader starts again.
//      Then gdb_io.c, built for GDB (SOC_GDB_IO): under GDB, each line it
//      prints is one Fwrite (read back with m), getchar sends the buffered
//      prompt first and reads through Fread, main's return is W03 (and the
//      exit store, 3). Sent as an RVLD frame instead, the same build uses the
//      serial line (its mtvec is its own): the same text, exit code 3
// Throughout: nothing but packets, acks and the bootloader's lines is sent.
//
// The probe (x0..x31 and pc as G sets them):
//   7000  ebreak
//   7004  xori x1,x1,-1 ... xori x31,x31,-1    31 instructions: every x inverted
//   7080  ebreak                               S05 SIGTRAP
//   7084  .word 0 (illegal)                    S04 SIGILL
//   7088  lw  a1, 1(x0)    misaligned load     S0a SIGBUS
//   708c  sw  a1, 2(x0)    misaligned store    S0a
//   7090  jalr x0, 2(x0)   jump to 2           S0a (pc = the jump, not 2)
//   7094  ecall                                S0c SIGSYS
// The second probe (File-I/O), text at 0x7200:
//   7100  a7 = 64, a0 = 1, a1 = 0x7200, a2 = 5    (5 instructions)
//   7114  ecall                                Fwrite,1,7200,5
//   7118  ebreak
//   711c  a7 = 63, a0 = 0, a2 = 3
//   7128  ecall                                Fread,0,7200,3
//   712c  ebreak
//   7130  a7 = 64
//   7134  ecall                                Fwrite,3,7200,3 (a0 = read's 3)
//   7138  ebreak
//   713c  ecall                                Fwrite,ffffffff,7200,3 (a0 = -1)
//   7140  a7 = 66
//   7144  ecall                                S0c: not a call for GDB
//   7148  a7 = 93, a0 = 0x15a
//   7150  ecall                                W5a
//
// Two SoCs: the clocked RAM (as on the board) and memory answering 3 cycles
// late. The line runs at 16 cycles a bit, as in boot_tb.
`timescale 1ns/1ps

module gdb_check #(
    parameter SYNC = 0,
    parameter LAT  = 0,
    parameter [31:0] FILL = 32'hDEAD_BEEF,  // RAM outside the image
    parameter [8*4:1] NAME = "    "         // exactly 4 characters (iverilog quirk)
) (
    input wire clk,
    input wire go
);
    localparam BAUD = 6_250_000;            // at 100 MHz: 16 cycles a bit
    localparam LOAD = 32'h2000;             // the Makefile's LOAD_ORIGIN
    localparam LW   = LOAD / 4;             // its word index

    reg rst = 1'b1;
    wire        cv, ev, tx, rx;
    wire [7:0]  ch;
    wire [31:0] code;
    soc #(.WORDS(8192), .HEXFILE("build/boot_sim.hex"), .SYNC_RAM(SYNC),
          .RAM_LATENCY(LAT), .IO_LATENCY(LAT), .RAM_FILL(FILL),
          .CLK_HZ(100_000_000), .BAUD(BAUD)) dut (
        .clk(clk), .rst(rst), .serial_rx(rx),
        .char_valid(cv), .char_data(ch), .exit_valid(ev), .exit_code(code), .serial_tx(tx));
    uart_driver #(.BAUD(BAUD)) u (.line(rx));

    integer errors = 0, checks = 0;
    reg     done = 1'b0;
    task chk(input [8*60:1] what, input ok);
    begin
        checks = checks + 1;
        if (ok) $display("  ok: %0s %0s", NAME, what);
        else begin $display("FAIL: %0s %0s", NAME, what); errors = errors + 1; end
    end
    endtask

    // ---- what the SoC sends: every byte, in order ----
    reg [7:0] out [0:4095];
    integer   n_out = 0, n_read = 0, nexits = 0;
    reg [31:0] last_code = 0;
    always @(posedge clk) if (!rst) begin
        if (cv) begin out[n_out % 4096] = ch; n_out = n_out + 1; end
        if (ev) begin nexits = nexits + 1; last_code = code; end
    end

    task next_byte(output [7:0] b);
    begin
        wait (n_out > n_read);
        b = out[n_read % 4096];
        n_read = n_read + 1;
    end
    endtask

    reg [8*48:1] line;
    task read_line;                         // the next text line, without its '\n'
        reg [7:0] b;
    begin
        line = 0;
        next_byte(b);
        while (b != "\n") begin line = {line[8*47:1], b}; next_byte(b); end
    end
    endtask

    function [7:0] hexc(input [3:0] d);     // a lowercase hex digit
        hexc = (d < 10) ? 8'd48 + d : 8'd87 + d;
    endfunction

    // ---- a packet to send: built in pk, then framed by pk_send ----
    reg [7:0] pk [0:1023];
    integer   pk_n;
    task pk_begin; pk_n = 0; endtask
    task pk_str(input [8*200:1] s);         // its characters (leading NULs skipped)
        integer k;
    begin
        for (k = 200; k >= 1; k = k - 1)
            if (s[8*k -: 8] != 8'd0) begin pk[pk_n] = s[8*k -: 8]; pk_n = pk_n + 1; end
    end
    endtask
    task pk_hex(input [7:0] b);
    begin
        pk[pk_n] = hexc(b[7:4]); pk[pk_n + 1] = hexc(b[3:0]); pk_n = pk_n + 2;
    end
    endtask
    task pk_word(input [31:0] w);           // memory order: lowest byte first
    begin
        pk_hex(w[7:0]); pk_hex(w[15:8]); pk_hex(w[23:16]); pk_hex(w[31:24]);
    end
    endtask
    // $<pk>#<checksum>; bad != 0 sends a wrong checksum
    task pk_send(input integer bad);
        integer i;
        reg [7:0] sum;
    begin
        sum = 0;
        u.send("$", 1'b1);
        for (i = 0; i < pk_n; i = i + 1) begin u.send(pk[i], 1'b1); sum = sum + pk[i]; end
        sum = sum + bad;
        u.send("#", 1'b1); u.send(hexc(sum[7:4]), 1'b1); u.send(hexc(sum[3:0]), 1'b1);
    end
    endtask

    // ---- the stub's answer: the next packet it sends ----
    reg [8*600:1] reply, expect;            // right-aligned, as a string literal
    integer       reply_n, expect_n;
    reg           framed;                   // '$' first, checksum right
    task get_reply;
        reg [7:0] b, h, l, sum;
    begin
        reply = 0; reply_n = 0; sum = 0;
        next_byte(b);
        framed = (b == "$");
        next_byte(b);
        while (b != "#") begin
            reply = {reply[8*599:1], b}; reply_n = reply_n + 1; sum = sum + b;
            next_byte(b);
        end
        next_byte(h); next_byte(l);
        framed = framed && h == hexc(sum[7:4]) && l == hexc(sum[3:0]);
    end
    endtask
    task exp_begin; begin expect = 0; expect_n = 0; end endtask
    task exp_hex(input [7:0] b);
    begin
        expect = {expect[8*598:1], hexc(b[7:4]), hexc(b[3:0])}; expect_n = expect_n + 2;
    end
    endtask
    task exp_word(input [31:0] w);
    begin
        exp_hex(w[7:0]); exp_hex(w[15:8]); exp_hex(w[23:16]); exp_hex(w[31:24]);
    end
    endtask

    // One exchange, as GDB does it: send pk, the stub acks '+' and answers, and
    // we ack its answer. ok = '+', framing and checksum all right.
    reg acked;
    task xact;
        reg [7:0] b;
    begin
        pk_send(0);
        next_byte(b);
        acked = (b == "+");
        get_reply;
        u.send("+", 1'b1);
    end
    endtask
    task cmd(input [8*200:1] s);
    begin
        pk_begin; pk_str(s); xact;
    end
    endtask
    function answered(input [8*32:1] s);    // the last exchange went right, answer s
        answered = acked && framed && reply == s;
    endfunction
    function answered_empty(input dummy);
        answered_empty = acked && framed && reply_n == 0;
    endfunction
    function answered_expect(input dummy);  // ... and the answer is `expect`
        answered_expect = acked && framed && reply_n == expect_n && reply == expect;
    endfunction

    // A register value whose 4 bytes all differ, and differ from every other
    // register's: E0^n C0^n A0^n 80^n (n = 32 is pc).
    function [31:0] wv(input integer n);
        wv = 32'h80A0_C0E0 ^ (n * 32'h0101_0101);
    endfunction

    // Bytes for the 240-byte M: none 0, none repeating within 240.
    function [7:0] mb(input integer i);
        mb = (i * 7 + 3) % 251 + 1;
    endfunction

    task bad_frame;                         // RVLD, length 0x10000: "boot: bad length"
    begin
        u.send_text("RVLD");
        u.send(8'h00, 1'b1); u.send(8'h00, 1'b1); u.send(8'h01, 1'b1); u.send(8'h00, 1'b1);
    end
    endtask

    function [3:0] unhexc(input [7:0] c);   // a hex digit's value
        unhexc = (c >= "a") ? c - 8'd87 : c - 8'd48;
    endfunction
    function [31:0] reply_word(input dummy);// the reply as one register value
        integer k;
    begin
        for (k = 0; k < 4; k = k + 1)       // byte k = characters 2k, 2k+1
            reply_word[8*k +: 8] = {unhexc(reply[8*(8-2*k) -: 8]),
                                    unhexc(reply[8*(7-2*k) -: 8])};
    end
    endfunction

    // the probe (header): its 38 instructions
    function [31:0] probe(input integer k);
    begin
        if (k == 0 || k == 32) probe = 32'h0010_0073;                  // ebreak
        else if (k < 32) probe = {12'hFFF, k[4:0], 3'b100, k[4:0], 7'b0010011}; // xori xk,xk,-1
        else case (k)
            33: probe = 32'h0000_0000;      // illegal
            34: probe = 32'h0010_2583;      // lw   a1, 1(x0)
            35: probe = 32'h00B0_2123;      // sw   a1, 2(x0)
            36: probe = 32'h0020_0067;      // jalr x0, 2(x0)
            default: probe = 32'h0000_0073; // ecall
        endcase
    end
    endfunction

    function [31:0] probe2(input integer k);    // the second probe (header)
        reg [31:0] t [0:20];
    begin
        t[0]  = 32'h0400_0893; t[1]  = 32'h0010_0513; t[2]  = 32'h0000_75B7;
        t[3]  = 32'h2005_8593; t[4]  = 32'h0050_0613; t[5]  = 32'h0000_0073;
        t[6]  = 32'h0010_0073; t[7]  = 32'h03F0_0893; t[8]  = 32'h0000_0513;
        t[9]  = 32'h0030_0613; t[10] = 32'h0000_0073; t[11] = 32'h0010_0073;
        t[12] = 32'h0400_0893; t[13] = 32'h0000_0073; t[14] = 32'h0010_0073;
        t[15] = 32'h0000_0073; t[16] = 32'h0420_0893; t[17] = 32'h0000_0073;
        t[18] = 32'h05D0_0893; t[19] = 32'h15A0_0513; t[20] = 32'h0000_0073;
        probe2 = t[k];
    end
    endfunction

    task pk_num(input [31:0] v);            // hex, no leading zeros
        integer k, started;
    begin
        started = 0;
        for (k = 7; k >= 0; k = k - 1)
            if (started || v[4*k +: 4] != 0 || k == 0) begin
                pk[pk_n] = hexc(v[4*k +: 4]); pk_n = pk_n + 1; started = 1;
            end
    end
    endtask
    task exp_text(input [8*16:1] s);        // the hex of a string's characters
        integer k;
    begin
        exp_begin;
        for (k = 16; k >= 1; k = k - 1)
            if (s[8*k -: 8] != 8'd0) exp_hex(s[8*k -: 8]);
    end
    endtask

    // A File-I/O request as the reply: F<call>,<a>,<b>,<c>, fields into fq_*
    reg [8*8:1] fq_call;
    reg [31:0]  fq_a, fq_b, fq_c;
    task get_request;
        integer k, field;
        reg [7:0] c;
    begin
        get_reply;
        fq_call = 0; fq_a = 0; fq_b = 0; fq_c = 0; field = 0;
        for (k = 0; k < reply_n; k = k + 1) begin
            c = reply[8*(reply_n - k) -: 8];
            if (c == ",") field = field + 1;
            else if (field == 0) fq_call = {fq_call[8*7:1], c};
            else if (field == 1) fq_a = {fq_a[27:0], unhexc(c)};
            else if (field == 2) fq_b = {fq_b[27:0], unhexc(c)};
            else                 fq_c = {fq_c[27:0], unhexc(c)};
        end
        u.send("+", 1'b1);
    end
    endtask
    task f_answer(input [8*16:1] s);        // GDB's F answer: '+', then no reply
    begin
        pk_begin; pk_str(s); pk_send(0);
        next_byte(b);
        acked = (b == "+");
    end
    endtask

    task p20_is(input [31:0] w);            // pc, in ok
    begin
        cmd("p20"); exp_begin; exp_word(w); ok = answered_expect(0);
    end
    endtask

    // ---- a program image, as boot_tb sends it ----
    reg [7:0] img [0:32767];
    integer   len;
    function [31:0] crc32(input integer n); // zlib's CRC-32 of img[0..n-1], bit by bit
        integer j, k;
        reg [31:0] c;
    begin
        c = 32'hFFFF_FFFF;
        for (j = 0; j < n; j = j + 1) begin
            c = c ^ {24'd0, img[j]};
            for (k = 0; k < 8; k = k + 1)
                c = c[0] ? (c >> 1) ^ 32'hEDB8_8320 : (c >> 1);
        end
        crc32 = ~c;
    end
    endfunction
    task send_word(input [31:0] w);
    begin
        u.send(w[7:0], 1'b1); u.send(w[15:8], 1'b1); u.send(w[23:16], 1'b1); u.send(w[31:24], 1'b1);
    end
    endtask
    task rvld;                              // img as an RVLD frame
        integer j;
    begin
        u.send_text("RVLD"); send_word(len);
        for (j = 0; j < len; j = j + 1) u.send(img[j], 1'b1);
        send_word(crc32(len));
    end
    endtask
    task m_load;                            // img at LOAD, in M packets as GDB's load
        integer j, k, n;
    begin
        ok = 1;
        for (j = 0; j < len; j = j + 240) begin
            n = (len - j < 240) ? len - j : 240;
            pk_begin; pk_str("M"); pk_hex(8'h00); pk_hex(8'h00);    // 0000 + 4 digits
            pk_hex((LOAD + j) >> 8); pk_hex((LOAD + j) & 8'hFF);
            pk_str(","); pk_hex(n); pk_str(":");
            for (k = 0; k < n; k = k + 1) pk_hex(img[j + k]);
            xact;
            ok = ok & answered("OK");
        end
    end
    endtask

    task load_image(input [8*40:1] file);   // img = a program, len = its length
        integer j;
    begin
        for (j = 0; j < 32768; j = j + 1) img[j] = 8'bx;
        $readmemh(file, img);
        len = 0;
        while (len < 32768 && img[len] !== 8'bx) len = len + 1;
    end
    endtask

    task reset_soc;                         // as KEY[0]
    begin
        @(negedge clk) rst = 1'b1;
        repeat (3) @(negedge clk);
        rst = 1'b0;
    end
    endtask

    integer i, ok, ok_all;
    reg [7:0] b;
    reg [31:0] w0, w1, w2;

    initial begin
        wait (go);
        repeat (2) @(posedge clk);
        @(negedge clk) rst = 1'b0;

        read_line; read_line;
        chk("banner: \"boot: ready\"", line == "boot: ready");

        // ---- 1. the handshake, as GDB 15.1 sent it ----
        u.send("+", 1'b1);                  // GDB's first byte: an ack
        cmd({"qSupported:multiprocess+;swbreak+;hwbreak+;qRelocInsn+;fork-events+;",
             "vfork-events+;exec-events+;vContSupported+;QThreadEvents+;QThreadOptions+;",
             "no-resumed+;memory-tagging+;xmlRegisters=i386"});
        chk("qSupported -> PacketSize=200", answered("PacketSize=200"));
        ok_all = 1;
        cmd("vCont?");          ok_all = ok_all & answered_empty(0);
        cmd("vMustReplyEmpty"); ok_all = ok_all & answered_empty(0);
        cmd("Hg0");             ok_all = ok_all & answered_empty(0);
        cmd("qTStatus");        ok_all = ok_all & answered_empty(0);
        cmd("?");
        chk("? -> S05 (stopped: SIGTRAP)", answered("S05"));
        cmd("qfThreadInfo");    ok_all = ok_all & answered_empty(0);
        cmd("qL11e0000000000000000"); ok_all = ok_all & answered_empty(0);
        cmd("Hc-1");            ok_all = ok_all & answered_empty(0);
        cmd("qC");              ok_all = ok_all & answered_empty(0);
        cmd("qAttached");       ok_all = ok_all & answered_empty(0);
        cmd("qOffsets");        ok_all = ok_all & answered_empty(0);
        cmd("g");
        exp_begin; for (i = 0; i < 32; i = i + 1) exp_word(0); exp_word(LOAD);
        chk("g: x0..x31 = 0, pc = 0x2000 (\"00200000\")", answered_expect(0));
        cmd("qL11e0000000000000000"); ok_all = ok_all & answered_empty(0);
        cmd("m2000,4");                     // GDB reads the code at pc ...
        exp_begin; exp_word(FILL);          // ... nothing loaded there yet
        ok_all = ok_all & answered_expect(0);
        cmd("m1ffc,4");                     // ... and the word before it: the top
        ok_all = ok_all & acked & framed & (reply_n == 8);   // of the stub's own stack
        cmd("qSymbol::");       ok_all = ok_all & answered_empty(0);
        chk("the other 14 handshake packets: 12 empty, 2 m reads", ok_all);

        // ---- 2. registers ----
        cmd("Pa=44332211");
        chk("Pa=44332211 (a0 = 0x11223344) -> OK", answered("OK"));
        cmd("pa");
        chk("pa -> 44332211", answered("44332211"));
        cmd("g");
        exp_begin;
        for (i = 0; i < 32; i = i + 1) exp_word(i == 10 ? 32'h1122_3344 : 32'd0);
        exp_word(LOAD);
        chk("g: a0 in its place (x10), the rest unchanged", answered_expect(0));

        pk_begin; pk_str("G"); for (i = 0; i <= 32; i = i + 1) pk_word(wv(i)); xact;
        chk("G: 33 registers, 264 digits -> OK", answered("OK"));
        cmd("g");
        exp_begin; exp_word(0); for (i = 1; i <= 32; i = i + 1) exp_word(wv(i));
        chk("g: every register as G wrote it, x0 still 0", answered_expect(0));
        cmd("p5");
        exp_begin; exp_word(wv(5));
        chk("p5 -> x5", answered_expect(0));
        cmd("p1f");
        exp_begin; exp_word(wv(31));
        chk("p1f -> x31", answered_expect(0));
        cmd("p20");
        exp_begin; exp_word(wv(32));
        chk("p20 -> pc", answered_expect(0));
        cmd("p21");
        chk("p21 (no register 33) -> E01", answered("E01"));
        cmd("p");
        chk("p with no number -> E01", answered("E01"));
        cmd("P0=ffffffff");
        chk("P0=ffffffff -> OK ...", answered("OK"));
        cmd("p0");
        chk("... but x0 still reads 0", answered("00000000"));
        cmd("P21=00000000");
        chk("P21 (no register 33) -> E01", answered("E01"));
        cmd("P5=1234");
        chk("P5 with 4 digits, not 8 -> E01", answered("E01"));

        // a G one digit short, with values unlike the current ones: refused whole
        pk_begin; pk_str("G"); for (i = 0; i <= 32; i = i + 1) pk_word(~wv(i));
        pk_n = pk_n - 1;
        xact;
        chk("G one digit short -> E01", answered("E01"));
        cmd("g");
        exp_begin; exp_word(0); for (i = 1; i <= 32; i = i + 1) exp_word(wv(i));
        chk("... and no register changed", answered_expect(0));
        pk_begin; pk_str("G"); for (i = 0; i <= 32; i = i + 1) pk_word(~wv(i));
        pk_str("0");
        xact;
        chk("G one digit too many -> E01", answered("E01"));
        cmd("g");
        exp_begin; exp_word(0); for (i = 1; i <= 32; i = i + 1) exp_word(wv(i));
        chk("... and no register changed", answered_expect(0));

        cmd("P20=04210000");                // pc = 0x2104: re-entry must reset it
        chk("P20=04210000 (pc = 0x2104) -> OK", answered("OK"));
        cmd("p20");
        chk("p20 -> 04210000", answered("04210000"));

        // ---- 3. memory ----
        cmd("M2000,8:0123456789abcdef");
        chk("M2000,8 -> OK", answered("OK"));
        chk("... RAM 0x2000 = 67452301 (byte 0 = 01)", dut.g_mem.word(LW) === 32'h6745_2301);
        chk("... RAM 0x2004 = efcdab89", dut.g_mem.word(LW + 1) === 32'hEFCD_AB89);
        cmd("m2000,8");
        chk("m2000,8 -> the same bytes", answered("0123456789abcdef"));
        cmd("m2003,3");
        chk("m2003,3 (odd address, odd length) -> 6789ab", answered("6789ab"));
        cmd("M2009,3:a1b2c3");
        chk("M2009,3 (bytes 1..3 of a word) -> OK", answered("OK"));
        chk("... RAM 0x2008 = c3b2a1 + byte 0 untouched",
            dut.g_mem.word(LW + 2) === {24'hC3B2A1, FILL[7:0]});
        chk("... and the words before it untouched",
            dut.g_mem.word(LW) === 32'h6745_2301 && dut.g_mem.word(LW + 1) === 32'hEFCD_AB89);
        cmd("m2008,1");
        exp_begin; exp_hex(FILL[7:0]);
        chk("m2008,1 -> the byte M2009 did not write", answered_expect(0));

        pk_begin; pk_str("M2100,f0:"); for (i = 0; i < 240; i = i + 1) pk_hex(mb(i)); xact;
        chk("M2100,f0 (240 bytes, 488 characters, as GDB's load) -> OK", answered("OK"));
        ok = 1;
        for (i = 0; i < 60; i = i + 1)
            if (dut.g_mem.word(LW + 64 + i) !== {mb(4*i+3), mb(4*i+2), mb(4*i+1), mb(4*i)})
                ok = 0;
        chk("... all 60 words in RAM", ok);
        cmd("m2100,f0");
        exp_begin; for (i = 0; i < 240; i = i + 1) exp_hex(mb(i));
        chk("m2100,f0 -> the 240 bytes", answered_expect(0));
        cmd("m2100,100");
        exp_begin; for (i = 0; i < 240; i = i + 1) exp_hex(mb(i));
        for (i = 240; i < 256; i = i + 1) exp_hex(FILL[8*(i%4) +: 8]);
        chk("m2100,100 (256 bytes, 512 characters: the whole buffer)", answered_expect(0));

        cmd("m210A,2");
        exp_begin; exp_hex(mb(10)); exp_hex(mb(11));
        chk("m210A,2 (an uppercase digit)", answered_expect(0));

        cmd("m2100,101");
        chk("m2100,101 (more than the buffer holds) -> E01", answered("E01"));
        cmd("m2000");
        chk("m2000 (no length) -> E01", answered("E01"));
        cmd("m2000,4x");
        chk("m2000,4x (junk after it) -> E01", answered("E01"));
        cmd("M2000,101:00");
        chk("M2000,101 (more than the buffer holds) -> E01", answered("E01"));
        cmd("M2000,80000000:");             // 2 * n wraps to 0: "0 digits, all there"
        chk("M2000,80000000 (2 * length wraps round) -> E01", answered("E01"));
        cmd("M2000,2:abc");
        chk("M2000,2 with 3 digits -> E01", answered("E01"));
        cmd("M2000,2:a1zz");
        chk("M2000,2 with a bad digit -> E01", answered("E01"));
        cmd("M2000,2:a1b2c");
        chk("M2000,2 with a digit too many -> E01", answered("E01"));
        cmd("M2000,4");
        chk("M2000,4 (no ':') -> E01", answered("E01"));
        chk("... none of them wrote anything", dut.g_mem.word(LW) === 32'h6745_2301);

        // ---- 4. the protocol's error paths ----
        pk_begin; pk_str("?"); pk_send(1);
        next_byte(b);
        chk("wrong checksum -> '-'", b == "-");
        pk_send(0);
        next_byte(b);
        acked = (b == "+");
        get_reply;
        u.send("+", 1'b1);
        chk("... no answer to it; sent again: '+' and S05", answered("S05"));

        pk_begin; pk_str("?"); pk_send(0);
        next_byte(b);
        acked = (b == "+");
        get_reply;
        u.send("-", 1'b1);                  // as if it arrived garbled
        chk("S05 ...", answered("S05"));
        get_reply;
        u.send("+", 1'b1);
        chk("... '-' from GDB: S05 sent again", framed && reply == "S05");

        pk_begin; pk_str("pa"); pk_send(0);
        next_byte(b); acked = (b == "+");
        get_reply;                          // no '+': straight on to the next packet
        exp_begin; exp_word(wv(10));
        chk("pa ...", answered_expect(0));
        cmd("p5");
        exp_begin; exp_word(wv(5));
        chk("... next packet without '+' first: answered (p5)", answered_expect(0));

        u.send_text("++\njunk");
        cmd("p1");
        exp_begin; exp_word(wv(1));
        chk("junk before '$': skipped (p1)", answered_expect(0));

        u.send_text("$m20");                // cut short: no '#'
        cmd("p2");
        exp_begin; exp_word(wv(2));
        chk("a packet cut short by a new '$': the new one (p2)", answered_expect(0));

        pk_begin; for (i = 0; i < 513; i = i + 1) pk_str("0"); pk_send(0);
        next_byte(b);
        chk("513 characters, longer than the buffer -> '-'", b == "-");
        cmd("p3");
        exp_begin; exp_word(wv(3));
        chk("... then the next packet is fine (p3)", answered_expect(0));

        // ---- 5. not supported ----
        cmd("Z0,2000,4");
        chk("Z0 (breakpoint: GDB writes ebreak itself) -> empty", answered_empty(0));
        cmd("X2000,0:");
        chk("X (binary write: GDB uses M) -> empty", answered_empty(0));

        // ---- 6. detach, kill, and back to the bootloader ----
        cmd("D");
        chk("D -> OK", answered("OK"));
        bad_frame;
        read_line;
        chk("... back in the bootloader: \"boot: bad length\"", line == "boot: bad length");
        u.send("+", 1'b1);                  // a new GDB session
        cmd("g");
        exp_begin; for (i = 0; i < 32; i = i + 1) exp_word(0); exp_word(LOAD);
        chk("in again: every register 0, pc = 0x2000", answered_expect(0));
        pk_begin; pk_str("k"); pk_send(0);
        next_byte(b);
        chk("k -> '+' ...", b == "+");
        bad_frame;
        read_line;
        chk("... no answer, back in the bootloader: \"boot: bad length\"",
            line == "boot: bad length");

        chk("nothing ran so far (no exit)", nexits == 0);

        // ---- 7. running a program: the probe ----
        u.send("+", 1'b1);
        pk_begin; pk_str("M7000,98:"); for (i = 0; i < 38; i = i + 1) pk_word(probe(i)); xact;
        chk("M7000,98: the probe (38 instructions) -> OK", answered("OK"));
        pk_begin; pk_str("G"); for (i = 0; i < 32; i = i + 1) pk_word(wv(i));
        pk_word(32'h7000); xact;
        chk("G: every register wv(n), pc = 0x7000 -> OK", answered("OK"));
        cmd("c");
        chk("c -> '+', then S05 (its ebreak at 0x7000)", answered("S05"));
        cmd("g");
        exp_begin; exp_word(0); for (i = 1; i < 32; i = i + 1) exp_word(wv(i)); exp_word(32'h7000);
        chk("g: every register as G set it, pc = 0x7000", answered_expect(0));
        cmd("c7004");
        chk("c7004 -> S05 (the ebreak at 0x7080)", answered("S05"));
        cmd("g");
        exp_begin; exp_word(0); for (i = 1; i < 32; i = i + 1) exp_word(~wv(i)); exp_word(32'h7080);
        chk("g: all 31 registers inverted by the probe, pc = 0x7080", answered_expect(0));
        cmd("?");
        chk("? -> S05", answered("S05"));

        cmd("c7084");
        chk("c7084: illegal instruction -> S04 (SIGILL)", answered("S04"));
        p20_is(32'h7084);
        chk("... pc = 0x7084", ok);
        cmd("?");
        chk("... and ? -> S04", answered("S04"));
        cmd("c7088");
        chk("c7088: misaligned load -> S0a (SIGBUS)", answered("S0a"));
        p20_is(32'h7088);
        chk("... pc = 0x7088", ok);
        cmd("c708c");
        chk("c708c: misaligned store -> S0a", answered("S0a"));
        p20_is(32'h708C);
        chk("... pc = 0x708c", ok);
        cmd("c7090");
        chk("c7090: jump to 2 (misaligned target) -> S0a", answered("S0a"));
        p20_is(32'h7090);
        chk("... pc = 0x7090: the jump, not its target", ok);
        cmd("c7094");
        chk("c7094: ecall -> S0c (SIGSYS)", answered("S0c"));
        cmd("pb");
        exp_begin; exp_word(~wv(11));
        chk("... a1 untouched by the trapping lw/sw", answered_expect(0));
        cmd("c");
        chk("c (no address): the ecall at pc again -> S0c", answered("S0c"));
        p20_is(32'h7094);
        chk("... pc still 0x7094", ok);
        cmd("C0c");
        chk("C0c (the signal is not delivered): the ecall again -> S0c", answered("S0c"));
        cmd("C05;7080");
        chk("C05;7080 -> S05 (the ebreak at 0x7080)", answered("S05"));
        p20_is(32'h7080);
        chk("... pc = 0x7080", ok);

        cmd("c70zz");
        chk("c70zz -> E01", answered("E01"));
        cmd("C");
        chk("C (no signal) -> E01", answered("E01"));
        cmd("C05;");
        chk("C05; (no address) -> E01", answered("E01"));
        cmd("C05x");
        chk("C05x -> E01", answered("E01"));
        p20_is(32'h7080);
        chk("... none of them ran it: pc still 0x7080", ok);

        cmd("P20=88700000");                // pc = 0x7088: a misaligned load
        cmd("D");
        chk("D (stopped at 0x7088) -> OK", answered("OK"));
        get_reply;
        u.send("+", 1'b1);
        chk("... and the program went on: its lw traps, S0a", framed && reply == "S0a");
        pk_begin; pk_str("k"); pk_send(0);
        next_byte(b);
        chk("k -> '+' ...", b == "+");
        read_line; read_line;
        chk("... no answer, the bootloader starts again: \"boot: ready\"", line == "boot: ready");

        // ---- 8. a C program: under GDB, then not ----
        load_image("build/load/gdb_prog.bytes");
        $display("        %0s gdb_prog: %0d bytes", NAME, len);
        u.send("+", 1'b1);
        m_load;
        chk("gdb_prog loaded with M packets, 240 bytes each -> OK", ok);
        cmd("c");
        chk("c: crt0, main, its ebreak -> S05 (crt0 left mtvec alone)", answered("S05"));
        cmd("p20");
        w0 = reply_word(0);
        chk("... pc in the program, at an ebreak",
            w0 >= LOAD && w0 < LOAD + len && dut.g_mem.word(w0 / 4) === 32'h0010_0073);
        chk("... and its own handler did not run (no exit)", nexits == 0);
        pk_begin; pk_str("k"); pk_send(0);
        next_byte(b);
        read_line; read_line;
        chk("k: the bootloader starts again", line == "boot: ready");
        rvld;
        read_line;
        chk("gdb_prog as an RVLD frame: \"boot: ok\"", line == "boot: ok");
        wait (nexits == 1);
        #1;
        chk("... its own handler got the ebreak: exit 0x600D03", last_code == 32'h0060_0D03);

        reset_soc;                          // KEY[0]: the bootloader waits, to rerun it
        read_line; read_line;
        chk("reset: \"boot: ready\"", line == "boot: ready");
        u.send("+", 1'b1);                  // GDB, inside the wait
        cmd("c");
        chk("GDB in the wait after reset; c -> S05 (gdb_prog's ebreak)", answered("S05"));
        cmd("p20");
        w0 = reply_word(0);
        pk_begin; pk_str("P20="); pk_word(w0 + 4); xact;
        chk("P20 = pc + 4 -> OK", answered("OK"));
        pk_begin; pk_str("c"); pk_send(0);
        next_byte(b);
        chk("c -> '+' ...", b == "+");
        wait (nexits == 2);
        #1;
        chk("... main returned: exit code 1", last_code == 32'd1);

        // ---- 9. console I/O through GDB ----
        reset_soc;                          // (gdb_prog loops at its end)
        read_line; read_line;
        u.send("+", 1'b1);                  // GDB, inside the wait
        pk_begin; pk_str("M7100,54:"); for (i = 0; i < 21; i = i + 1) pk_word(probe2(i)); xact;
        chk("M7100,54: the File-I/O probe -> OK", answered("OK"));
        cmd("M7200,5:68656c6c6f");          // "hello"
        cmd("c7100");
        chk("write(1, 0x7200, 5) -> Fwrite,1,7200,5", answered("Fwrite,1,7200,5"));
        cmd("m7200,5");
        chk("... GDB reads the text: \"hello\"", answered("68656c6c6f"));
        f_answer("F5");
        chk("F5 -> '+' (no answer: the program goes on)", acked);
        get_reply; u.send("+", 1'b1);
        chk("... to its ebreak: S05", framed && reply == "S05");
        cmd("pa");
        chk("... a0 = 5, the result", answered("05000000"));
        p20_is(32'h7118);
        chk("... pc = 0x7118, after the ecall", ok);

        cmd("c711c");
        chk("read(0, 0x7200, 3) -> Fread,0,7200,3", answered("Fread,0,7200,3"));
        cmd("M7200,3:414243");
        chk("... GDB writes the bytes typed (M) -> OK", answered("OK"));
        f_answer("F3");
        get_reply; u.send("+", 1'b1);
        chk("F3 -> S05 at the ebreak", acked && framed && reply == "S05");
        cmd("pa");
        chk("... a0 = 3", answered("03000000"));
        cmd("m7200,3");
        chk("... and the bytes are there: ABC", answered("414243"));

        cmd("c7130");
        chk("write(3, ...) (a0 = read's result) -> Fwrite,3,7200,3", answered("Fwrite,3,7200,3"));
        f_answer("F-1,4");
        get_reply; u.send("+", 1'b1);
        chk("F-1,4 (an error, EINTR) -> S05", acked && framed && reply == "S05");
        cmd("pa");
        chk("... a0 = -1", answered("ffffffff"));
        cmd("c713c");
        chk("write(-1, ...) -> Fwrite,ffffffff,7200,3", answered("Fwrite,ffffffff,7200,3"));
        f_answer("F3,0,C");
        get_reply; u.send("+", 1'b1);
        chk("F3,0,C (Ctrl-C meanwhile) -> S02 (SIGINT)", acked && framed && reply == "S02");
        cmd("pa");
        chk("... a0 = 3: the call was done", answered("03000000"));
        p20_is(32'h7140);
        chk("... pc = 0x7140, after the ecall", ok);
        cmd("?");
        chk("... ? -> S02", answered("S02"));
        cmd("Fzz");
        chk("Fzz -> E01", answered("E01"));
        cmd("F3,0,X");
        chk("F3,0,X -> E01", answered("E01"));
        cmd("F3x");
        chk("F3x -> E01", answered("E01"));
        cmd("F3,");
        chk("F3, -> E01", answered("E01"));
        p20_is(32'h7140);
        chk("... none of them ran it: pc still 0x7140", ok);

        cmd("c");
        chk("ecall with a7 = 66 (not for GDB) -> S0c", answered("S0c"));
        cmd("c7148");
        chk("exit(0x15a) -> W5a (the low byte)", answered("W5a"));
        read_line; read_line;
        chk("... and the bootloader starts again: \"boot: ready\"", line == "boot: ready");

        // gdb_io.c, built for GDB: under GDB, then without
        u.send("+", 1'b1);                  // inside the wait (gdb_prog's record)
        load_image("build/gdb/gdb_io.bytes");
        $display("        %0s gdb_io: %0d bytes", NAME, len);
        m_load;
        chk("gdb_io (built for GDB) loaded with M packets -> OK", ok);
        pk_begin; pk_str("c"); pk_send(0);
        next_byte(b);
        get_request;
        chk("c: its first line -> Fwrite,1,<buf>,6",
            acked && fq_call == "Fwrite" && fq_a == 1 && fq_c == 6);
        w0 = fq_b;
        pk_begin; pk_str("m"); pk_num(fq_b); pk_str(","); pk_num(fq_c); xact;
        exp_text("hi 42\n");
        chk("... the text: \"hi 42\\n\"", answered_expect(0));
        f_answer("F4");                     // GDB wrote only 4 of the 6
        get_request;
        chk("F4 (4 of 6 written) -> the rest: Fwrite,1,<buf + 4>,2",
            acked && fq_call == "Fwrite" && fq_a == 1 && fq_b == w0 + 4 && fq_c == 2);
        pk_begin; pk_str("m"); pk_num(fq_b); pk_str(",2"); xact;
        chk("... \"2\\n\"", answered("320a"));
        f_answer("F2");
        get_request;
        chk("getchar: the prompt first, Fwrite,1,<buf>,2",
            acked && fq_call == "Fwrite" && fq_a == 1 && fq_b == w0 && fq_c == 2);
        pk_begin; pk_str("m"); pk_num(fq_b); pk_str(",2"); xact;
        chk("... \"> \"", answered("3e20"));
        f_answer("F2");
        get_request;
        chk("... then Fread,0,<a byte>,1", fq_call == "Fread" && fq_a == 0 && fq_c == 1);
        pk_begin; pk_str("M"); pk_num(fq_b); pk_str(",1:78"); xact;   // 'x'
        f_answer("F1");
        get_request;
        chk("... 'x' typed: Fwrite,1,<buf>,6", fq_call == "Fwrite" && fq_c == 6);
        pk_begin; pk_str("m"); pk_num(fq_b); pk_str(","); pk_num(fq_c); xact;
        exp_text("got x\n");
        chk("... \"got x\\n\"", answered_expect(0));
        f_answer("F6");
        get_request;
        chk("getchar again -> Fread,0,<a byte>,1", fq_call == "Fread" && fq_c == 1);
        f_answer("F0");                     // end of file: nothing written
        get_request;
        chk("F0 (end of file): getchar -1; exit sends \"eof\" first",
            fq_call == "Fwrite" && fq_a == 1 && fq_c == 3);
        pk_begin; pk_str("m"); pk_num(fq_b); pk_str(",3"); xact;
        chk("... \"eof\"", answered("656f66"));
        f_answer("F3");
        get_reply; u.send("+", 1'b1);
        chk("main returns 3 -> W03", framed && reply == "W03");
        chk("... after the exit store (3)", nexits == 3 && last_code == 32'd3);
        read_line; read_line;
        chk("... the bootloader again", line == "boot: ready");

        rvld;                               // the same build, without GDB
        read_line;
        chk("gdb_io as an RVLD frame: \"boot: ok\"", line == "boot: ok");
        read_line;
        chk("... without GDB it prints on the line: \"hi 42\"", line == "hi 42");
        next_byte(b); next_byte(w1[7:0]);
        chk("... \"> \"", b == ">" && w1[7:0] == " ");
        u.send("y", 1'b1);
        read_line;
        chk("... reads 'y' from the line: \"got y\"", line == "got y");
        u.send("z", 1'b1);
        next_byte(b); next_byte(w1[7:0]); next_byte(w1[15:8]); next_byte(w1[23:16]);
        chk("... and 'z': \"more\"", {b, w1[7:0], w1[15:8], w1[23:16]} == "more");
        wait (nexits == 4);
        #1;
        chk("... exit code 3", last_code == 32'd3);

        repeat (400) @(posedge clk);
        chk("four exits, nothing else sent", nexits == 4 && n_out == n_read);
        done = 1'b1;
    end
endmodule


module gdb_tb;
    reg clk = 1'b0;
    always #5 clk = !clk;

    gdb_check #(.SYNC(1), .LAT(0), .NAME("SR  ")) g_sr (.clk(clk), .go(1'b1));
    gdb_check #(.SYNC(0), .LAT(3), .FILL(32'h0000_0123), .NAME("L3  ")) g_l3 (.clk(clk), .go(1'b1));

    initial begin
        $dumpfile("build/gdb.vcd");
        $dumpvars(1, gdb_tb);
        wait (g_sr.done && g_l3.done);
        $display("--------------------------------------------------");
        if (g_sr.errors + g_l3.errors == 0)
            $display("GDB: ALL TESTS PASSED (%0d checks)", g_sr.checks + g_l3.checks);
        else
            $display("GDB: %0d/%0d CHECKS FAILED", g_sr.errors + g_l3.errors,
                     g_sr.checks + g_l3.checks);
        $display("--------------------------------------------------");
        $finish;
    end

    initial begin
        #40_000_000;                            // 40 ms; the run needs ~27
        $display("GDB: TIMEOUT");
        $finish;
    end
endmodule
