// soc_tb.v — system testbench: the core plus its memory, running programs.
// Run: make sim MOD=soc       (waveform: make wave MOD=soc)
//
// Every program in tb/p_*.S runs on its own SoC, and the whole set runs four
// times: with memory answering instantly (latency 0), after 1 extra cycle,
// after 3, and on the clocked RAM an FPGA has (ram_sync: fetch one edge early,
// loads one cycle late). All the SoCs share a clock and reset and run until every one has
// reached its final `loop: jal x0, loop` (or a timeout). They must end in
// exactly the same architectural state, and p_hello must print the same text. Latency may change how long a program takes, never what
// it computes: that is what the CPU's stall on d_ready guarantees.
//
// State is inspected through hierarchical references, so these instance names
// are part of the contract:
//     soc.v:  cpu    -> u_cpu    RAM -> g_mem.u_mem  (word n read as <soc>.g_mem.word(n),
//                                                     whichever RAM it is)
//     cpu.v:  regfile -> u_rf                      (read as <soc>.u_cpu.u_rf.regs[n])
//
// Expected values were derived from the RISC-V spec and cross-checked against
// the disassembly (`make dis PROG=p_arith`). If a check fails, run the retire
// log for that SoC (`make trace PROG=p_mem LAT=3`) and compare it with LAT=0.
`timescale 1ns/1ps

// ---- per-program checks ----
// Each macro checks one SoC, C, and prefixes every message with the tag T.
// `define is plain text substitution, so C can be a hierarchical instance name.
// Do not check u_rf.regs[0]: x0 is a read-mux constant, the array slot is X.
`define CHECK_ARITH(C, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "arith reached its final loop"}); \
    chk(C.u_cpu.u_rf.regs[1], 32'd5, {T, "arith x1  addi 5"}); \
    chk(C.u_cpu.u_rf.regs[2], 32'hFFFFFFFD, {T, "arith x2  addi -3"}); \
    chk(C.u_cpu.u_rf.regs[3], 32'd2, {T, "arith x3  add  5 + -3"}); \
    chk(C.u_cpu.u_rf.regs[4], 32'd8, {T, "arith x4  sub  5 - -3"}); \
    chk(C.u_cpu.u_rf.regs[5], 32'd5, {T, "arith x5  and"}); \
    chk(C.u_cpu.u_rf.regs[6], 32'hFFFFFFFD, {T, "arith x6  or"}); \
    chk(C.u_cpu.u_rf.regs[7], 32'hFFFFFFF8, {T, "arith x7  xor"}); \
    chk(C.u_cpu.u_rf.regs[8], 32'h00000050, {T, "arith x8  slli 5 << 4"}); \
    chk(C.u_cpu.u_rf.regs[9], 32'h0000000F, {T, "arith x9  srli (zero-fill)"}); \
    chk(C.u_cpu.u_rf.regs[10], 32'hFFFFFFFE, {T, "arith x10 srai (sign-fill)"}); \
    chk(C.u_cpu.u_rf.regs[11], 32'd1, {T, "arith x11 slt  -3 < 5 signed"}); \
    chk(C.u_cpu.u_rf.regs[12], 32'd0, {T, "arith x12 sltu not < unsigned"}); \
    chk(C.u_cpu.u_rf.regs[13], 32'd1, {T, "arith x13 slti"}); \
    chk(C.u_cpu.u_rf.regs[14], 32'hFFFFFFFA, {T, "arith x14 xori 5 ^ -1"}); \
    chk(C.u_cpu.u_rf.regs[15], 32'h12345000, {T, "arith x15 lui"}); \
    chk(C.u_cpu.u_rf.regs[17], 32'h0000103C, {T, "arith x17 auipc pc(0x3c) + 0x1000"}); \
    chk(C.u_cpu.u_rf.regs[18], 32'h00000040, {T, "arith x18 auipc pc(0x40) + 0"}); \
    chk(C.u_cpu.u_rf.regs[19], 32'h00000FFC, {T, "arith x19 auipc difference"}); \
    chk(C.u_cpu.u_rf.regs[20], 32'd0, {T, "arith x20 = x0 + x0 after write"});

`define CHECK_MEM(C, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "mem reached its final loop"}); \
    chk(C.u_cpu.u_rf.regs[2], 32'hAABBCCDD, {T, "mem x2  li (lui+addi)"}); \
    chk(C.u_cpu.u_rf.regs[3], 32'hAABBCCDD, {T, "mem x3  lw"}); \
    chk(C.u_cpu.u_rf.regs[4], 32'hFFFFFFDD, {T, "mem x4  lb  byte 0, sign-extended"}); \
    chk(C.u_cpu.u_rf.regs[5], 32'h000000DD, {T, "mem x5  lbu byte 0, zero-extended"}); \
    chk(C.u_cpu.u_rf.regs[6], 32'hFFFFFFAA, {T, "mem x6  lb  byte 3"}); \
    chk(C.u_cpu.u_rf.regs[7], 32'hFFFFAABB, {T, "mem x7  lh  upper half, signed"}); \
    chk(C.u_cpu.u_rf.regs[8], 32'h0000AABB, {T, "mem x8  lhu upper half, unsigned"}); \
    chk(C.u_cpu.u_rf.regs[9], 32'hAABB00DD, {T, "mem x9  after sb x0,1(x1)"}); \
    chk(C.u_cpu.u_rf.regs[10], 32'h000000DD, {T, "mem x10 after sh x0,2(x1)"}); \
    chk(C.g_mem.word(64), 32'h000000DD, {T, "mem mem[0x100] final"}); \
    chk(C.u_cpu.u_rf.regs[12], 32'hFFFFFF80, {T, "mem x12 lb  byte 3 neg, byte 0 pos"}); \
    chk(C.u_cpu.u_rf.regs[13], 32'hFFFF8000, {T, "mem x13 lh  high neg, low pos"}); \
    chk(C.u_cpu.u_rf.regs[15], 32'h0000007F, {T, "mem x15 lb  byte 3 pos, byte 0 neg"}); \
    chk(C.u_cpu.u_rf.regs[16], 32'h00007F00, {T, "mem x16 lh  high pos, low neg"}); \
    chk(C.g_mem.word(67), 32'h1234AB00, {T, "mem mem[0x10C] sb/sh to lanes 1-3"}); \
    chk(C.u_cpu.u_rf.regs[19], 32'h1234AB00, {T, "mem x19 lw after sb/sh"}); \
    chk(C.u_cpu.u_rf.regs[20], 32'h00000100, {T, "mem x20 lw x20,0(x20) (base == dest)"});

`define CHECK_BRANCH(C, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "branch reached its final loop"}); \
    chk(C.u_cpu.u_rf.regs[10], 32'd63, {T, "branch x10 = 1+2+4+8+16+32"});

`define CHECK_JUMP(C, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "jump reached its final loop"}); \
    chk(C.u_cpu.u_rf.regs[10], 32'd57, {T, "jump x10 = 8+1+16+32"}); \
    chk(C.u_cpu.u_rf.regs[1], 32'h00000008, {T, "jump x1  link address from jal"}); \
    chk(C.u_cpu.u_rf.regs[6], 32'h00000031, {T, "jump x6  odd jalr target"});

// p_csr: instret values are exact on every memory; for cycle the program
// leaves only 0/1 answers (x9, x10). x8 (a number of cycles) is not checked.
`define CHECK_CSR(C, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "csr reached its final loop"}); \
    chk(C.u_cpu.u_rf.regs[1],  32'd0,         {T, "csr x1  instret at the first instruction"}); \
    chk(C.u_cpu.u_rf.regs[3],  32'd2,         {T, "csr x3  instret at the third"}); \
    chk(C.u_cpu.u_rf.regs[5],  32'd6,         {T, "csr x5  instret after 3 loads"}); \
    chk(C.u_cpu.u_rf.regs[7],  32'd4,         {T, "csr x7  loads count once, stalls never"}); \
    chk(C.u_cpu.u_rf.regs[9],  32'd0,         {T, "csr x9  cycles >= instructions"}); \
    chk(C.u_cpu.u_rf.regs[10], 32'd1,         {T, "csr x10 cycles < 100 for 6 instructions"}); \
    chk(C.u_cpu.u_rf.regs[12], 32'h00000000,  {T, "csr x12 csrrw returns the old value"}); \
    chk(C.u_cpu.u_rf.regs[14], 32'hF0F0F0F0,  {T, "csr x14 csrrw wrote; csrrs returns it"}); \
    chk(C.u_cpu.u_rf.regs[15], 32'hFFF0F0FF,  {T, "csr x15 csrrs set bits"}); \
    chk(C.u_cpu.u_rf.regs[16], 32'hFFF0F0EE,  {T, "csr x16 csrrci cleared bits"}); \
    chk(C.u_cpu.u_rf.regs[18], 32'h00F0F000,  {T, "csr x18 csrrsi set, csrrc x0 cleared"}); \
    chk(C.u_cpu.u_rf.regs[19], 32'h00000015,  {T, "csr x19 csrrwi, read via instreth"}); \
    chk(C.u_cpu.u_rf.regs[21], 32'd1,         {T, "csr x21 mcycle carried into mcycleh"}); \
    chk(C.u_cpu.u_rf.regs[22], 32'd1,         {T, "csr x22 cycleh = mcycleh"}); \
    chk(C.u_cpu.u_rf.regs[25], 32'hFFFFFFFF,  {T, "csr x25 minstret write beat the count"}); \
    chk(C.u_cpu.u_rf.regs[26], 32'h00000078,  {T, "csr x26 minstret carried into minstreth"}); \
    chk(C.u_cpu.u_rf.regs[28], 32'd4,         {T, "csr x28 instret after the wrap"});

// p_trap: the program checks each trap itself and counts mismatches in x27;
// x28 counts traps. S is its console sink (nothing may print), A its
// align_monitor (no misaligned request may reach the bus).
`define CHECK_TRAP(C, S, A, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "trap reached its final loop"}); \
    chk(C.u_cpu.u_rf.regs[27], 32'd0,        {T, "trap x27 mismatches in the program"}); \
    chk(C.u_cpu.u_rf.regs[28], 32'd14,       {T, "trap x28 traps taken"}); \
    chk(C.u_cpu.u_rf.regs[5],  32'h5A5A5A5A, {T, "trap x5  trapping loads/CSRs wrote no rd"}); \
    chk(C.u_cpu.u_rf.regs[10], 32'h5A5A5A5A, {T, "trap x10 misaligned jal wrote no link"}); \
    chk(C.u_cpu.u_rf.regs[11], 32'h0000600D, {T, "trap x11 jalr to target+1 got there"}); \
    chk(S.count,               32'd0,        {T, "trap misaligned console store printed nothing"}); \
    chk(A.bad,                 32'd0,        {T, "trap no misaligned request on the bus"});

// 0x1000_0000 and 0x1000_0004 alias RAM words 0 and 1 (partial decode), so a
// bus that leaked console stores into the RAM would overwrite the program there.
`define CHECK_HELLO(C, S, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "hello reached its final loop"}); \
    chk_text(S.text,  "hello\n",       {T, "hello printed the expected text"}); \
    chk(S.count,      32'd6,           {T, "hello printed exactly 6 characters"}); \
    chk(S.exited,     32'd1,           {T, "hello wrote the exit register"}); \
    chk(S.code,       32'd42,          {T, "hello exit code"}); \
    chk(C.g_mem.word(0), 32'h100002B7,  {T, "hello console stores left RAM alone"}); \
    chk(C.g_mem.word(1), 32'h02800313,  {T, "hello exit store left RAM alone"});

// The console also sends every character out of the SoC's serial line, and the
// CPU waits for the line when it prints faster than the line sends. A
// uart_monitor M decodes the line; it must carry exactly what the events printed
// (S). The program's exit waits for the line to go idle, so the last character
// has been received by the time of the exit event: A is the monitor's count
// then. (Checking only at the end would not show it: the end is when the
// slowest SoC finishes, long after every other line has gone quiet.)
`define CHECK_SERIAL(M, S, A, T, NAME) \
    chk(M.count, S.count,  {T, NAME, " serial: bytes = chars printed"}); \
    chk(A,       S.count,  {T, NAME, " serial: all received at exit"}); \
    chk_text(M.text, S.text, {T, NAME, " serial: same text as events"}); \
    chk(M.framing_errors + M.false_starts, 32'd0, {T, NAME, " serial: no framing errors"});

// Compiled C: the program checks its own results and exits with its number of
// failures, so exit code 0 is the test. It ends in crt0's final `j .`.
`define CHECK_C(C, S, T, NAME) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, NAME, " reached its final loop"}); \
    chk(S.exited,       32'd1,        {T, NAME, " wrote the exit register"}); \
    chk(S.code,         32'd0,        {T, NAME, " exit code (failures)"});

// c_trap checks the runtime's trap path itself and, if all is well, ends in a
// trap it does not handle: the default report exits 0xBAD000 + mcause 2.
`define CHECK_CTRAP(C, S, T) \
    chk(C.u_cpu.i_data, 32'h0000006F, {T, "c_trap reached its final loop"}); \
    chk(S.exited,       32'd1,        {T, "c_trap wrote the exit register"}); \
    chk(S.code,         32'h00BAD002, {T, "c_trap exit code (BAD002 = all passed)"});

// c_rx reads its serial line: the typist must have typed its whole script
// (the program checks what it received and exits with its failure count).
`define CHECK_RX(C, S, Y, T) \
    `CHECK_C(C, S, T, "c_rx") \
    chk(Y.typed, 32'd5, {T, "c_rx typist typed all 5 items"});

// ---- retire log for one SoC: `TRACE(log name, instance name, soc instance) ----
// It taps the CPU's ports, the register file's write port, the CSR write (a
// CSR instruction that is legal and changes the CSR) and the trap, by
// hierarchical name.
`define TRACE(N, T, C) \
    retire_log #(.NAME(N)) T (.clk(clk), .rst(rst), \
        .pc(C.u_cpu.i_addr), .instr(C.u_cpu.i_data), \
        .we(C.u_cpu.u_rf.we), .rd(C.u_cpu.u_rf.rd), .wd(C.u_cpu.u_rf.wd), \
        .daddr(C.u_cpu.d_addr), .dwdata(C.u_cpu.d_wdata), .wstrb(C.u_cpu.d_wstrb), \
        .valid(C.u_cpu.d_valid), .ready(C.u_cpu.d_ready), \
        .csr_we(C.u_cpu.u_csr.we && !C.u_cpu.u_csr.illegal && !rst), \
        .csr_addr(C.u_cpu.u_csr.addr), .csr_wdata(C.u_cpu.u_csr.wnew), \
        .trap(C.u_cpu.u_csr.trap), .trap_cause(C.u_cpu.u_csr.trap_cause), \
        .trap_val(C.u_cpu.u_csr.trap_val));

// rx_typist -- the user at the other end of c_rx's serial line (tb/c_rx.c has
// the script). It watches what the program prints, and at each prompt (a '>'
// printed) types the next item, starting 3 ns after the edge that printed it,
// so the line never changes on a clock edge. The sim line is 4 cycles a bit:
// a byte every 40 cycles when typing back to back.
module rx_typist #(parameter BAUD = 25_000_000) (
    input  wire       clk, rst,
    input  wire       char_valid,
    input  wire [7:0] char_data,
    output wire       line
);
    uart_driver #(.BAUD(BAUD)) u (.line(line));
    integer prompts = 0;                        // '>' printed so far
    integer typed   = 0;                        // script items finished
    always @(posedge clk)
        if (!rst && char_valid && char_data == ">") prompts = prompts + 1;

    initial begin
        wait (prompts == 1); #3; u.send_text("Hello, RISC-V!\n");   typed = 1;
        wait (prompts == 2); #3; u.send_text("31415926\n");         typed = 2;
        wait (prompts == 3); #3; u.send("z", 1'b1);                 typed = 3;
        wait (prompts == 4); #3; u.send_text("ABCDEFGHIJKLMNOPQ");  typed = 4;
        wait (prompts == 5); #3; u.send("x", 1'b0);                 typed = 5;   // stop bit 0
    end
endmodule

// align_monitor -- counts bus requests with a misaligned address: a halfword
// load/store at an odd address, a word one not at a multiple of 4. The CPU
// must trap on those instead, with d_valid low. A leaked load is otherwise
// invisible (it reads without side effects here), so this watches the port.
// The access size is the instruction's funct3[1:0] (i_data[13:12]).
module align_monitor (
    input wire        clk, rst,
    input wire [31:0] instr,
    input wire        valid,
    input wire [31:0] addr
);
    integer bad = 0;
    wire [1:0] size = instr[13:12];
    always @(posedge clk)
        if (!rst && valid && (((size == 2'd1) && addr[0]) || ((size == 2'd2) && (addr[1:0] != 2'b00)))) begin
            bad = bad + 1;
            $display("align_monitor %m: request at %08h, instruction %08h", addr, instr);
        end
endmodule

module soc_tb;

    localparam WORDS  = 256;     // 1 KiB, enough for these programs
    localparam MAX_CYCLES = 200000;  // timeout: a hung CPU fails instead of waiting forever
    localparam SERIAL_BAUD = 25_000_000;  // soc.v's default line: 4 cycles a bit at 10 ns

    reg clk, rst;
    integer errors = 0;
    integer checks = 0;

    // RAM latency 0 (instant)
    soc #(.WORDS(WORDS), .HEXFILE("build/p_arith.hex"), .RAM_LATENCY(0)) c_arith (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_mem.hex"), .RAM_LATENCY(0)) c_mem (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_branch.hex"), .RAM_LATENCY(0)) c_branch (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_jump.hex"), .RAM_LATENCY(0)) c_jump (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    // RAM latency 1: every load/store waits 1 extra cycle
    soc #(.WORDS(WORDS), .HEXFILE("build/p_arith.hex"), .RAM_LATENCY(1)) l1_arith (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_mem.hex"), .RAM_LATENCY(1)) l1_mem (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_branch.hex"), .RAM_LATENCY(1)) l1_branch (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_jump.hex"), .RAM_LATENCY(1)) l1_jump (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    // RAM latency 3: every load/store waits 3 extra cycles
    soc #(.WORDS(WORDS), .HEXFILE("build/p_arith.hex"), .RAM_LATENCY(3)) l3_arith (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_mem.hex"), .RAM_LATENCY(3)) l3_mem (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_branch.hex"), .RAM_LATENCY(3)) l3_branch (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_jump.hex"), .RAM_LATENCY(3)) l3_jump (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());

    // p_hello: prints on the console, at the same three latencies (RAM and I/O).
    wire        c_hello_cv, c_hello_ev;
    wire [7:0]  c_hello_ch;
    wire [31:0] c_hello_code;
    wire        c_hello_tx;
    soc #(.WORDS(WORDS), .HEXFILE("build/p_hello.hex"), .RAM_LATENCY(0), .IO_LATENCY(0)) c_hello (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(c_hello_cv), .char_data(c_hello_ch),
        .exit_valid(c_hello_ev), .exit_code(c_hello_code), .serial_tx(c_hello_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_c_hello (.line(c_hello_tx));
    console_sink #(.ECHO(1)) s_c_hello (.clk(clk), .rst(rst),
        .char_valid(c_hello_cv), .char_data(c_hello_ch),
        .exit_valid(c_hello_ev), .exit_code(c_hello_code));
    wire        l1_hello_cv, l1_hello_ev;
    wire [7:0]  l1_hello_ch;
    wire [31:0] l1_hello_code;
    wire        l1_hello_tx;
    soc #(.WORDS(WORDS), .HEXFILE("build/p_hello.hex"), .RAM_LATENCY(1), .IO_LATENCY(1)) l1_hello (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l1_hello_cv), .char_data(l1_hello_ch),
        .exit_valid(l1_hello_ev), .exit_code(l1_hello_code), .serial_tx(l1_hello_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l1_hello (.line(l1_hello_tx));
    console_sink #(.ECHO(0)) s_l1_hello (.clk(clk), .rst(rst),
        .char_valid(l1_hello_cv), .char_data(l1_hello_ch),
        .exit_valid(l1_hello_ev), .exit_code(l1_hello_code));
    wire        l3_hello_cv, l3_hello_ev;
    wire [7:0]  l3_hello_ch;
    wire [31:0] l3_hello_code;
    wire        l3_hello_tx;
    soc #(.WORDS(WORDS), .HEXFILE("build/p_hello.hex"), .RAM_LATENCY(3), .IO_LATENCY(3)) l3_hello (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l3_hello_cv), .char_data(l3_hello_ch),
        .exit_valid(l3_hello_ev), .exit_code(l3_hello_code), .serial_tx(l3_hello_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l3_hello (.line(l3_hello_tx));
    console_sink #(.ECHO(0)) s_l3_hello (.clk(clk), .rst(rst),
        .char_valid(l3_hello_cv), .char_data(l3_hello_ch),
        .exit_valid(l3_hello_ev), .exit_code(l3_hello_code));

    // c_basics: compiled C, full 16 KiB, RAM outside the image filled with garbage
    wire        c_cb_cv, c_cb_ev;
    wire [7:0]  c_cb_ch;
    wire [31:0] c_cb_code;
    wire        c_cb_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_basics.hex"), .RAM_LATENCY(0), .IO_LATENCY(0),
          .RAM_FILL(32'hDEAD_BEEF)) c_cb (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(c_cb_cv), .char_data(c_cb_ch),
        .exit_valid(c_cb_ev), .exit_code(c_cb_code), .serial_tx(c_cb_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_c_cb (.line(c_cb_tx));
    console_sink s_c_cb (.clk(clk), .rst(rst),
        .char_valid(c_cb_cv), .char_data(c_cb_ch),
        .exit_valid(c_cb_ev), .exit_code(c_cb_code));
    wire        l1_cb_cv, l1_cb_ev;
    wire [7:0]  l1_cb_ch;
    wire [31:0] l1_cb_code;
    wire        l1_cb_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_basics.hex"), .RAM_LATENCY(1), .IO_LATENCY(1),
          .RAM_FILL(32'hDEAD_BEEF)) l1_cb (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l1_cb_cv), .char_data(l1_cb_ch),
        .exit_valid(l1_cb_ev), .exit_code(l1_cb_code), .serial_tx(l1_cb_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l1_cb (.line(l1_cb_tx));
    console_sink s_l1_cb (.clk(clk), .rst(rst),
        .char_valid(l1_cb_cv), .char_data(l1_cb_ch),
        .exit_valid(l1_cb_ev), .exit_code(l1_cb_code));
    wire        l3_cb_cv, l3_cb_ev;
    wire [7:0]  l3_cb_ch;
    wire [31:0] l3_cb_code;
    wire        l3_cb_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_basics.hex"), .RAM_LATENCY(3), .IO_LATENCY(3),
          .RAM_FILL(32'hDEAD_BEEF)) l3_cb (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l3_cb_cv), .char_data(l3_cb_ch),
        .exit_valid(l3_cb_ev), .exit_code(l3_cb_code), .serial_tx(l3_cb_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l3_cb (.line(l3_cb_tx));
    console_sink s_l3_cb (.clk(clk), .rst(rst),
        .char_valid(l3_cb_cv), .char_data(l3_cb_ch),
        .exit_valid(l3_cb_ev), .exit_code(l3_cb_code));

    // c_rx: compiled C reading its serial line; rx_typist types the script
    wire        c_rx_cv, c_rx_ev;
    wire [7:0]  c_rx_ch;
    wire [31:0] c_rx_code;
    wire        c_rx_tx, c_rx_line;
    soc #(.WORDS(4096), .HEXFILE("build/c_rx.hex"), .RAM_LATENCY(0), .IO_LATENCY(0),
          .RAM_FILL(32'hDEAD_BEEF)) c_rx (
        .clk(clk), .rst(rst), .serial_rx(c_rx_line),
        .char_valid(c_rx_cv), .char_data(c_rx_ch),
        .exit_valid(c_rx_ev), .exit_code(c_rx_code), .serial_tx(c_rx_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_c_rx (.line(c_rx_tx));
    console_sink s_c_rx (.clk(clk), .rst(rst),
        .char_valid(c_rx_cv), .char_data(c_rx_ch),
        .exit_valid(c_rx_ev), .exit_code(c_rx_code));
    rx_typist #(.BAUD(SERIAL_BAUD)) y_c_rx (.clk(clk), .rst(rst),
        .char_valid(c_rx_cv), .char_data(c_rx_ch), .line(c_rx_line));
    wire        l1_rx_cv, l1_rx_ev;
    wire [7:0]  l1_rx_ch;
    wire [31:0] l1_rx_code;
    wire        l1_rx_tx, l1_rx_line;
    soc #(.WORDS(4096), .HEXFILE("build/c_rx.hex"), .RAM_LATENCY(1), .IO_LATENCY(1),
          .RAM_FILL(32'hDEAD_BEEF)) l1_rx (
        .clk(clk), .rst(rst), .serial_rx(l1_rx_line),
        .char_valid(l1_rx_cv), .char_data(l1_rx_ch),
        .exit_valid(l1_rx_ev), .exit_code(l1_rx_code), .serial_tx(l1_rx_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l1_rx (.line(l1_rx_tx));
    console_sink s_l1_rx (.clk(clk), .rst(rst),
        .char_valid(l1_rx_cv), .char_data(l1_rx_ch),
        .exit_valid(l1_rx_ev), .exit_code(l1_rx_code));
    rx_typist #(.BAUD(SERIAL_BAUD)) y_l1_rx (.clk(clk), .rst(rst),
        .char_valid(l1_rx_cv), .char_data(l1_rx_ch), .line(l1_rx_line));
    wire        l3_rx_cv, l3_rx_ev;
    wire [7:0]  l3_rx_ch;
    wire [31:0] l3_rx_code;
    wire        l3_rx_tx, l3_rx_line;
    soc #(.WORDS(4096), .HEXFILE("build/c_rx.hex"), .RAM_LATENCY(3), .IO_LATENCY(3),
          .RAM_FILL(32'hDEAD_BEEF)) l3_rx (
        .clk(clk), .rst(rst), .serial_rx(l3_rx_line),
        .char_valid(l3_rx_cv), .char_data(l3_rx_ch),
        .exit_valid(l3_rx_ev), .exit_code(l3_rx_code), .serial_tx(l3_rx_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l3_rx (.line(l3_rx_tx));
    console_sink s_l3_rx (.clk(clk), .rst(rst),
        .char_valid(l3_rx_cv), .char_data(l3_rx_ch),
        .exit_valid(l3_rx_ev), .exit_code(l3_rx_code));
    rx_typist #(.BAUD(SERIAL_BAUD)) y_l3_rx (.clk(clk), .rst(rst),
        .char_valid(l3_rx_cv), .char_data(l3_rx_ch), .line(l3_rx_line));

    // Clocked RAM (ram_sync), RAM latency 0: what an FPGA build runs.
    soc #(.WORDS(WORDS), .HEXFILE("build/p_arith.hex"), .SYNC_RAM(1)) sr_arith (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_mem.hex"), .SYNC_RAM(1)) sr_mem (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_branch.hex"), .SYNC_RAM(1)) sr_branch (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_jump.hex"), .SYNC_RAM(1)) sr_jump (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    wire        sr_hello_cv, sr_hello_ev;
    wire [7:0]  sr_hello_ch;
    wire [31:0] sr_hello_code;
    wire        sr_hello_tx;
    soc #(.WORDS(WORDS), .HEXFILE("build/p_hello.hex"), .SYNC_RAM(1)) sr_hello (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(sr_hello_cv), .char_data(sr_hello_ch),
        .exit_valid(sr_hello_ev), .exit_code(sr_hello_code), .serial_tx(sr_hello_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_sr_hello (.line(sr_hello_tx));
    console_sink #(.ECHO(0)) s_sr_hello (.clk(clk), .rst(rst),
        .char_valid(sr_hello_cv), .char_data(sr_hello_ch),
        .exit_valid(sr_hello_ev), .exit_code(sr_hello_code));
    wire        sr_cb_cv, sr_cb_ev;
    wire [7:0]  sr_cb_ch;
    wire [31:0] sr_cb_code;
    wire        sr_cb_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_basics.hex"), .SYNC_RAM(1),
          .RAM_FILL(32'hDEAD_BEEF)) sr_cb (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(sr_cb_cv), .char_data(sr_cb_ch),
        .exit_valid(sr_cb_ev), .exit_code(sr_cb_code), .serial_tx(sr_cb_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_sr_cb (.line(sr_cb_tx));
    console_sink s_sr_cb (.clk(clk), .rst(rst),
        .char_valid(sr_cb_cv), .char_data(sr_cb_ch),
        .exit_valid(sr_cb_ev), .exit_code(sr_cb_code));
    wire        sr_rx_cv, sr_rx_ev;
    wire [7:0]  sr_rx_ch;
    wire [31:0] sr_rx_code;
    wire        sr_rx_tx, sr_rx_line;
    soc #(.WORDS(4096), .HEXFILE("build/c_rx.hex"), .SYNC_RAM(1),
          .RAM_FILL(32'hDEAD_BEEF)) sr_rx (
        .clk(clk), .rst(rst), .serial_rx(sr_rx_line),
        .char_valid(sr_rx_cv), .char_data(sr_rx_ch),
        .exit_valid(sr_rx_ev), .exit_code(sr_rx_code), .serial_tx(sr_rx_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_sr_rx (.line(sr_rx_tx));
    console_sink s_sr_rx (.clk(clk), .rst(rst),
        .char_valid(sr_rx_cv), .char_data(sr_rx_ch),
        .exit_valid(sr_rx_ev), .exit_code(sr_rx_code));
    rx_typist #(.BAUD(SERIAL_BAUD)) y_sr_rx (.clk(clk), .rst(rst),
        .char_valid(sr_rx_cv), .char_data(sr_rx_ch), .line(sr_rx_line));

    // p_csr: the counters, at every latency and on the clocked RAM
    soc #(.WORDS(WORDS), .HEXFILE("build/p_csr.hex"), .RAM_LATENCY(0)) c_csr (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_csr.hex"), .RAM_LATENCY(1)) l1_csr (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_csr.hex"), .RAM_LATENCY(3)) l3_csr (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());
    soc #(.WORDS(WORDS), .HEXFILE("build/p_csr.hex"), .SYNC_RAM(1)) sr_csr (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(), .char_data(), .exit_valid(), .exit_code());

    // p_trap: every trap cause, at every latency and on the clocked RAM
    // (4 KiB: its checks are long, 1.4 KiB of code)
    wire        c_trap_cv, c_trap_ev;
    wire [7:0]  c_trap_ch;
    wire [31:0] c_trap_code;
    soc #(.WORDS(1024), .HEXFILE("build/p_trap.hex"), .RAM_LATENCY(0)) c_trap (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(c_trap_cv), .char_data(c_trap_ch),
        .exit_valid(c_trap_ev), .exit_code(c_trap_code));
    console_sink #(.ECHO(0)) s_c_trap (.clk(clk), .rst(rst),
        .char_valid(c_trap_cv), .char_data(c_trap_ch),
        .exit_valid(c_trap_ev), .exit_code(c_trap_code));
    align_monitor a_c_trap (.clk(clk), .rst(rst), .instr(c_trap.u_cpu.i_data),
        .valid(c_trap.u_cpu.d_valid), .addr(c_trap.u_cpu.d_addr));
    wire        l1_trap_cv, l1_trap_ev;
    wire [7:0]  l1_trap_ch;
    wire [31:0] l1_trap_code;
    soc #(.WORDS(1024), .HEXFILE("build/p_trap.hex"), .RAM_LATENCY(1)) l1_trap (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l1_trap_cv), .char_data(l1_trap_ch),
        .exit_valid(l1_trap_ev), .exit_code(l1_trap_code));
    console_sink #(.ECHO(0)) s_l1_trap (.clk(clk), .rst(rst),
        .char_valid(l1_trap_cv), .char_data(l1_trap_ch),
        .exit_valid(l1_trap_ev), .exit_code(l1_trap_code));
    align_monitor a_l1_trap (.clk(clk), .rst(rst), .instr(l1_trap.u_cpu.i_data),
        .valid(l1_trap.u_cpu.d_valid), .addr(l1_trap.u_cpu.d_addr));
    wire        l3_trap_cv, l3_trap_ev;
    wire [7:0]  l3_trap_ch;
    wire [31:0] l3_trap_code;
    soc #(.WORDS(1024), .HEXFILE("build/p_trap.hex"), .RAM_LATENCY(3)) l3_trap (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l3_trap_cv), .char_data(l3_trap_ch),
        .exit_valid(l3_trap_ev), .exit_code(l3_trap_code));
    console_sink #(.ECHO(0)) s_l3_trap (.clk(clk), .rst(rst),
        .char_valid(l3_trap_cv), .char_data(l3_trap_ch),
        .exit_valid(l3_trap_ev), .exit_code(l3_trap_code));
    align_monitor a_l3_trap (.clk(clk), .rst(rst), .instr(l3_trap.u_cpu.i_data),
        .valid(l3_trap.u_cpu.d_valid), .addr(l3_trap.u_cpu.d_addr));
    wire        sr_trap_cv, sr_trap_ev;
    wire [7:0]  sr_trap_ch;
    wire [31:0] sr_trap_code;
    soc #(.WORDS(1024), .HEXFILE("build/p_trap.hex"), .SYNC_RAM(1)) sr_trap (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(sr_trap_cv), .char_data(sr_trap_ch),
        .exit_valid(sr_trap_ev), .exit_code(sr_trap_code));
    console_sink #(.ECHO(0)) s_sr_trap (.clk(clk), .rst(rst),
        .char_valid(sr_trap_cv), .char_data(sr_trap_ch),
        .exit_valid(sr_trap_ev), .exit_code(sr_trap_code));
    align_monitor a_sr_trap (.clk(clk), .rst(rst), .instr(sr_trap.u_cpu.i_data),
        .valid(sr_trap.u_cpu.d_valid), .addr(sr_trap.u_cpu.d_addr));

    // c_counters: the soc.h counter helpers, from C (64-bit reads across a carry)
    wire        c_ct_cv, c_ct_ev;
    wire [7:0]  c_ct_ch;
    wire [31:0] c_ct_code;
    wire        c_ct_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_counters.hex"), .RAM_LATENCY(0), .IO_LATENCY(0),
          .RAM_FILL(32'hDEAD_BEEF)) c_ct (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(c_ct_cv), .char_data(c_ct_ch),
        .exit_valid(c_ct_ev), .exit_code(c_ct_code), .serial_tx(c_ct_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_c_ct (.line(c_ct_tx));
    console_sink #(.ECHO(0)) s_c_ct (.clk(clk), .rst(rst),
        .char_valid(c_ct_cv), .char_data(c_ct_ch),
        .exit_valid(c_ct_ev), .exit_code(c_ct_code));
    wire        l1_ct_cv, l1_ct_ev;
    wire [7:0]  l1_ct_ch;
    wire [31:0] l1_ct_code;
    wire        l1_ct_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_counters.hex"), .RAM_LATENCY(1), .IO_LATENCY(1),
          .RAM_FILL(32'hDEAD_BEEF)) l1_ct (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l1_ct_cv), .char_data(l1_ct_ch),
        .exit_valid(l1_ct_ev), .exit_code(l1_ct_code), .serial_tx(l1_ct_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l1_ct (.line(l1_ct_tx));
    console_sink #(.ECHO(0)) s_l1_ct (.clk(clk), .rst(rst),
        .char_valid(l1_ct_cv), .char_data(l1_ct_ch),
        .exit_valid(l1_ct_ev), .exit_code(l1_ct_code));
    wire        l3_ct_cv, l3_ct_ev;
    wire [7:0]  l3_ct_ch;
    wire [31:0] l3_ct_code;
    wire        l3_ct_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_counters.hex"), .RAM_LATENCY(3), .IO_LATENCY(3),
          .RAM_FILL(32'hDEAD_BEEF)) l3_ct (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l3_ct_cv), .char_data(l3_ct_ch),
        .exit_valid(l3_ct_ev), .exit_code(l3_ct_code), .serial_tx(l3_ct_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l3_ct (.line(l3_ct_tx));
    console_sink #(.ECHO(0)) s_l3_ct (.clk(clk), .rst(rst),
        .char_valid(l3_ct_cv), .char_data(l3_ct_ch),
        .exit_valid(l3_ct_ev), .exit_code(l3_ct_code));
    wire        sr_ct_cv, sr_ct_ev;
    wire [7:0]  sr_ct_ch;
    wire [31:0] sr_ct_code;
    wire        sr_ct_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_counters.hex"), .SYNC_RAM(1),
          .RAM_FILL(32'hDEAD_BEEF)) sr_ct (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(sr_ct_cv), .char_data(sr_ct_ch),
        .exit_valid(sr_ct_ev), .exit_code(sr_ct_code), .serial_tx(sr_ct_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_sr_ct (.line(sr_ct_tx));
    console_sink #(.ECHO(0)) s_sr_ct (.clk(clk), .rst(rst),
        .char_valid(sr_ct_cv), .char_data(sr_ct_ch),
        .exit_valid(sr_ct_ev), .exit_code(sr_ct_code));

    // c_trap: the runtime's trap path (trap.S frame, C handler, nesting, default report)
    wire        c_rt_cv, c_rt_ev;
    wire [7:0]  c_rt_ch;
    wire [31:0] c_rt_code;
    wire        c_rt_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_trap.hex"), .RAM_LATENCY(0), .IO_LATENCY(0),
          .RAM_FILL(32'hDEAD_BEEF)) c_rt (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(c_rt_cv), .char_data(c_rt_ch),
        .exit_valid(c_rt_ev), .exit_code(c_rt_code), .serial_tx(c_rt_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_c_rt (.line(c_rt_tx));
    console_sink #(.ECHO(0)) s_c_rt (.clk(clk), .rst(rst),
        .char_valid(c_rt_cv), .char_data(c_rt_ch),
        .exit_valid(c_rt_ev), .exit_code(c_rt_code));
    wire        l1_rt_cv, l1_rt_ev;
    wire [7:0]  l1_rt_ch;
    wire [31:0] l1_rt_code;
    wire        l1_rt_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_trap.hex"), .RAM_LATENCY(1), .IO_LATENCY(1),
          .RAM_FILL(32'hDEAD_BEEF)) l1_rt (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l1_rt_cv), .char_data(l1_rt_ch),
        .exit_valid(l1_rt_ev), .exit_code(l1_rt_code), .serial_tx(l1_rt_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l1_rt (.line(l1_rt_tx));
    console_sink #(.ECHO(0)) s_l1_rt (.clk(clk), .rst(rst),
        .char_valid(l1_rt_cv), .char_data(l1_rt_ch),
        .exit_valid(l1_rt_ev), .exit_code(l1_rt_code));
    wire        l3_rt_cv, l3_rt_ev;
    wire [7:0]  l3_rt_ch;
    wire [31:0] l3_rt_code;
    wire        l3_rt_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_trap.hex"), .RAM_LATENCY(3), .IO_LATENCY(3),
          .RAM_FILL(32'hDEAD_BEEF)) l3_rt (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(l3_rt_cv), .char_data(l3_rt_ch),
        .exit_valid(l3_rt_ev), .exit_code(l3_rt_code), .serial_tx(l3_rt_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_l3_rt (.line(l3_rt_tx));
    console_sink #(.ECHO(0)) s_l3_rt (.clk(clk), .rst(rst),
        .char_valid(l3_rt_cv), .char_data(l3_rt_ch),
        .exit_valid(l3_rt_ev), .exit_code(l3_rt_code));
    wire        sr_rt_cv, sr_rt_ev;
    wire [7:0]  sr_rt_ch;
    wire [31:0] sr_rt_code;
    wire        sr_rt_tx;
    soc #(.WORDS(4096), .HEXFILE("build/c_trap.hex"), .SYNC_RAM(1),
          .RAM_FILL(32'hDEAD_BEEF)) sr_rt (
        .clk(clk), .rst(rst), .serial_rx(1'b1),
        .char_valid(sr_rt_cv), .char_data(sr_rt_ch),
        .exit_valid(sr_rt_ev), .exit_code(sr_rt_code), .serial_tx(sr_rt_tx));
    uart_monitor #(.BAUD(SERIAL_BAUD)) m_sr_rt (.line(sr_rt_tx));
    console_sink #(.ECHO(0)) s_sr_rt (.clk(clk), .rst(rst),
        .char_valid(sr_rt_cv), .char_data(sr_rt_ch),
        .exit_valid(sr_rt_ev), .exit_code(sr_rt_code));

    // ---- bytes each serial line had delivered when its program exited ----
    integer c_hello_rx_at_exit = -1, l1_hello_rx_at_exit = -1, l3_hello_rx_at_exit = -1;
    integer c_cb_rx_at_exit    = -1, l1_cb_rx_at_exit    = -1, l3_cb_rx_at_exit    = -1;
    integer sr_hello_rx_at_exit = -1, sr_cb_rx_at_exit = -1;
    integer c_rx_rx_at_exit = -1, l1_rx_rx_at_exit = -1, l3_rx_rx_at_exit = -1, sr_rx_rx_at_exit = -1;
    integer c_ct_rx_at_exit = -1, l1_ct_rx_at_exit = -1, l3_ct_rx_at_exit = -1, sr_ct_rx_at_exit = -1;
    integer c_rt_rx_at_exit = -1, l1_rt_rx_at_exit = -1, l3_rt_rx_at_exit = -1, sr_rt_rx_at_exit = -1;
    always @(posedge clk) begin
        if (c_hello_ev)  c_hello_rx_at_exit  = m_c_hello.count;
        if (l1_hello_ev) l1_hello_rx_at_exit = m_l1_hello.count;
        if (l3_hello_ev) l3_hello_rx_at_exit = m_l3_hello.count;
        if (c_cb_ev)     c_cb_rx_at_exit     = m_c_cb.count;
        if (l1_cb_ev)    l1_cb_rx_at_exit    = m_l1_cb.count;
        if (l3_cb_ev)    l3_cb_rx_at_exit    = m_l3_cb.count;
        if (sr_hello_ev) sr_hello_rx_at_exit = m_sr_hello.count;
        if (sr_cb_ev)    sr_cb_rx_at_exit    = m_sr_cb.count;
        if (c_rx_ev)     c_rx_rx_at_exit     = m_c_rx.count;
        if (l1_rx_ev)    l1_rx_rx_at_exit    = m_l1_rx.count;
        if (l3_rx_ev)    l3_rx_rx_at_exit    = m_l3_rx.count;
        if (sr_rx_ev)    sr_rx_rx_at_exit    = m_sr_rx.count;
        if (c_ct_ev)    c_ct_rx_at_exit    = m_c_ct.count;
        if (l1_ct_ev)   l1_ct_rx_at_exit   = m_l1_ct.count;
        if (l3_ct_ev)   l3_ct_rx_at_exit   = m_l3_ct.count;
        if (sr_ct_ev)   sr_ct_rx_at_exit   = m_sr_ct.count;
        if (c_rt_ev)    c_rt_rx_at_exit     = m_c_rt.count;
        if (l1_rt_ev)   l1_rt_rx_at_exit    = m_l1_rt.count;
        if (l3_rt_ev)   l3_rt_rx_at_exit    = m_l3_rt.count;
        if (sr_rt_ev)   sr_rt_rx_at_exit    = m_sr_rt.count;
    end

    // ---- waveform probes for the c_mem walkthrough (tb/soc.gtkw) ----
    // $dumpvars skips arrays, so the register file and memory never show up in
    // the waveform. Mirror the words p_mem uses onto plain wires, which are
    // dumped like any other signal. Memory words are named by BYTE address.
    wire [31:0] c_mem_x1 = c_mem.u_cpu.u_rf.regs[1];
    wire [31:0] c_mem_x2 = c_mem.u_cpu.u_rf.regs[2];
    wire [31:0] c_mem_x3 = c_mem.u_cpu.u_rf.regs[3];
    wire [31:0] c_mem_x4 = c_mem.u_cpu.u_rf.regs[4];
    wire [31:0] c_mem_x5 = c_mem.u_cpu.u_rf.regs[5];
    wire [31:0] c_mem_x6 = c_mem.u_cpu.u_rf.regs[6];
    wire [31:0] c_mem_x7 = c_mem.u_cpu.u_rf.regs[7];
    wire [31:0] c_mem_x8 = c_mem.u_cpu.u_rf.regs[8];
    wire [31:0] c_mem_x9 = c_mem.u_cpu.u_rf.regs[9];
    wire [31:0] c_mem_x10= c_mem.u_cpu.u_rf.regs[10];
    wire [31:0] c_mem_m100 = c_mem.g_mem.u_mem.mem[64];   // byte address 0x100
    wire [31:0] c_mem_m104 = c_mem.g_mem.u_mem.mem[65];   // byte address 0x104
    wire [31:0] c_mem_m108 = c_mem.g_mem.u_mem.mem[66];   // byte address 0x108

    // ---- retire log: `make trace PROG=p_mem [LAT=1|3]` ----
    // Off unless +trace=<name> is given; then only that SoC is logged.
    // Names are the program, plus @<latency> for the slow-RAM SoCs.
    `TRACE("p_arith", t_c_arith, c_arith)
    `TRACE("p_mem", t_c_mem, c_mem)
    `TRACE("p_branch", t_c_branch, c_branch)
    `TRACE("p_jump", t_c_jump, c_jump)
    `TRACE("p_arith@1", t_l1_arith, l1_arith)
    `TRACE("p_mem@1", t_l1_mem, l1_mem)
    `TRACE("p_branch@1", t_l1_branch, l1_branch)
    `TRACE("p_jump@1", t_l1_jump, l1_jump)
    `TRACE("p_arith@3", t_l3_arith, l3_arith)
    `TRACE("p_mem@3", t_l3_mem, l3_mem)
    `TRACE("p_branch@3", t_l3_branch, l3_branch)
    `TRACE("p_jump@3", t_l3_jump, l3_jump)

    `TRACE("p_hello", t_c_hello, c_hello)
    `TRACE("p_hello@1", t_l1_hello, l1_hello)
    `TRACE("p_hello@3", t_l3_hello, l3_hello)

    `TRACE("c_basics", t_c_cb, c_cb)
    `TRACE("c_basics@1", t_l1_cb, l1_cb)
    `TRACE("c_basics@3", t_l3_cb, l3_cb)

    `TRACE("c_rx", t_c_rx, c_rx)
    `TRACE("c_rx@1", t_l1_rx, l1_rx)
    `TRACE("c_rx@3", t_l3_rx, l3_rx)

    // clocked RAM: `make trace PROG=p_mem LAT=sync`
    `TRACE("p_arith@sync", t_sr_arith, sr_arith)
    `TRACE("p_mem@sync", t_sr_mem, sr_mem)
    `TRACE("p_branch@sync", t_sr_branch, sr_branch)
    `TRACE("p_jump@sync", t_sr_jump, sr_jump)
    `TRACE("p_csr", t_c_csr, c_csr)
    `TRACE("p_csr@1", t_l1_csr, l1_csr)
    `TRACE("p_csr@3", t_l3_csr, l3_csr)
    `TRACE("p_csr@sync", t_sr_csr, sr_csr)
    `TRACE("p_trap", t_c_trap, c_trap)
    `TRACE("p_trap@1", t_l1_trap, l1_trap)
    `TRACE("p_trap@3", t_l3_trap, l3_trap)
    `TRACE("p_trap@sync", t_sr_trap, sr_trap)
    `TRACE("p_hello@sync", t_sr_hello, sr_hello)
    `TRACE("c_basics@sync", t_sr_cb, sr_cb)
    `TRACE("c_rx@sync", t_sr_rx, sr_rx)

    `TRACE("c_counters", t_c_ct, c_ct)
    `TRACE("c_counters@1", t_l1_ct, l1_ct)
    `TRACE("c_counters@3", t_l3_ct, l3_ct)
    `TRACE("c_counters@sync", t_sr_ct, sr_ct)
    `TRACE("c_trap", t_c_rt, c_rt)
    `TRACE("c_trap@1", t_l1_rt, l1_rt)
    `TRACE("c_trap@3", t_l3_rt, l3_rt)
    `TRACE("c_trap@sync", t_sr_rt, sr_rt)

    // Every SoC has reached its final `jal x0, 0` (=== so X counts as not yet).
    wire all_done =
        (c_arith.u_cpu.i_data === 32'h0000006F) &&
        (c_mem.u_cpu.i_data === 32'h0000006F) &&
        (c_branch.u_cpu.i_data === 32'h0000006F) &&
        (c_jump.u_cpu.i_data === 32'h0000006F) &&
        (c_hello.u_cpu.i_data === 32'h0000006F) &&
        (l1_arith.u_cpu.i_data === 32'h0000006F) &&
        (l1_mem.u_cpu.i_data === 32'h0000006F) &&
        (l1_branch.u_cpu.i_data === 32'h0000006F) &&
        (l1_jump.u_cpu.i_data === 32'h0000006F) &&
        (l1_hello.u_cpu.i_data === 32'h0000006F) &&
        (l3_arith.u_cpu.i_data === 32'h0000006F) &&
        (l3_mem.u_cpu.i_data === 32'h0000006F) &&
        (l3_branch.u_cpu.i_data === 32'h0000006F) &&
        (l3_jump.u_cpu.i_data === 32'h0000006F) &&
        (l3_hello.u_cpu.i_data === 32'h0000006F) &&
        (c_cb.u_cpu.i_data === 32'h0000006F) &&
        (l1_cb.u_cpu.i_data === 32'h0000006F) &&
        (l3_cb.u_cpu.i_data === 32'h0000006F) &&
        (sr_arith.u_cpu.i_data === 32'h0000006F) &&
        (sr_mem.u_cpu.i_data === 32'h0000006F) &&
        (sr_branch.u_cpu.i_data === 32'h0000006F) &&
        (sr_jump.u_cpu.i_data === 32'h0000006F) &&
        (sr_hello.u_cpu.i_data === 32'h0000006F) &&
        (sr_cb.u_cpu.i_data === 32'h0000006F) &&
        (c_rx.u_cpu.i_data === 32'h0000006F) &&
        (l1_rx.u_cpu.i_data === 32'h0000006F) &&
        (l3_rx.u_cpu.i_data === 32'h0000006F) &&
        (sr_rx.u_cpu.i_data === 32'h0000006F) &&
        (c_csr.u_cpu.i_data === 32'h0000006F) &&
        (l1_csr.u_cpu.i_data === 32'h0000006F) &&
        (l3_csr.u_cpu.i_data === 32'h0000006F) &&
        (sr_csr.u_cpu.i_data === 32'h0000006F) &&
        (c_trap.u_cpu.i_data === 32'h0000006F) &&
        (l1_trap.u_cpu.i_data === 32'h0000006F) &&
        (l3_trap.u_cpu.i_data === 32'h0000006F) &&
        (sr_trap.u_cpu.i_data === 32'h0000006F) &&
        (c_ct.u_cpu.i_data === 32'h0000006F) &&
        (l1_ct.u_cpu.i_data === 32'h0000006F) &&
        (l3_ct.u_cpu.i_data === 32'h0000006F) &&
        (sr_ct.u_cpu.i_data === 32'h0000006F) &&
        (c_rt.u_cpu.i_data === 32'h0000006F) &&
        (l1_rt.u_cpu.i_data === 32'h0000006F) &&
        (l3_rt.u_cpu.i_data === 32'h0000006F) &&
        (sr_rt.u_cpu.i_data === 32'h0000006F);

    initial clk = 0;
    always #5 clk = ~clk;

    task chk(input [31:0] got, input [31:0] exp, input [8*44:1] what);
    begin
        checks = checks + 1;
        if (got !== exp) begin
            $display("FAIL: %0s = 0x%08h, expected 0x%08h", what, got, exp);
            errors = errors + 1;
        end else
            $display("  ok: %0s = 0x%08h", what, got);
    end
    endtask

    task chk_text(input [8*64:1] got, input [8*64:1] exp, input [8*44:1] what);
    begin
        checks = checks + 1;
        if (got !== exp) begin
            $display("FAIL: %0s = \"%0s\", expected \"%0s\"", what, got, exp);
            errors = errors + 1;
        end else
            $display("  ok: %0s", what);
    end
    endtask

    integer cycles;

    initial begin
        $dumpfile("build/soc.vcd");
        $dumpvars(0, soc_tb);

        // Release reset on a NEGEDGE: changing it in the same timestep as a
        // posedge races the DUT's always @(posedge clk). Two clean reset edges
        // (5 ns, 15 ns), reset drops at 20 ns, first real edge at 25 ns.
        rst = 1'b1;
        repeat (2) @(posedge clk);
        @(negedge clk) rst = 1'b0;

        $display("--- p_hello console output (latency 0) ---");
        cycles = 0;
        while (!all_done && cycles < MAX_CYCLES) begin
            @(posedge clk);
            cycles = cycles + 1;
        end
        repeat (2) @(posedge clk);   // let the final loop retire
        #1;
        if (!all_done) begin
            $display("TIMEOUT: not every SoC reached its final loop in %0d cycles", MAX_CYCLES);
            errors = errors + 1;
        end else
            $display("--- all SoCs finished after %0d cycles ---", cycles);

        $display("--- RAM latency 0 -------------------------------------------");
        `CHECK_ARITH(c_arith, "L0 ")
        `CHECK_MEM(c_mem, "L0 ")
        `CHECK_BRANCH(c_branch, "L0 ")
        `CHECK_JUMP(c_jump, "L0 ")
        `CHECK_HELLO(c_hello, s_c_hello, "L0 ")
        `CHECK_SERIAL(m_c_hello, s_c_hello, c_hello_rx_at_exit, "L0 ", "hello")
        `CHECK_C(c_cb, s_c_cb, "L0 ", "c_basics")
        `CHECK_SERIAL(m_c_cb, s_c_cb, c_cb_rx_at_exit, "L0 ", "c_basics")
        `CHECK_RX(c_rx, s_c_rx, y_c_rx, "L0 ")
        `CHECK_SERIAL(m_c_rx, s_c_rx, c_rx_rx_at_exit, "L0 ", "c_rx")
        `CHECK_CSR(c_csr, "L0 ")
        `CHECK_TRAP(c_trap, s_c_trap, a_c_trap, "L0 ")
        `CHECK_C(c_ct, s_c_ct, "L0 ", "c_counters")
        `CHECK_SERIAL(m_c_ct, s_c_ct, c_ct_rx_at_exit, "L0 ", "c_counters")
        `CHECK_CTRAP(c_rt, s_c_rt, "L0 ")
        `CHECK_SERIAL(m_c_rt, s_c_rt, c_rt_rx_at_exit, "L0 ", "c_trap")
        $display("--- RAM latency 1 -------------------------------------------");
        `CHECK_ARITH(l1_arith, "L1 ")
        `CHECK_MEM(l1_mem, "L1 ")
        `CHECK_BRANCH(l1_branch, "L1 ")
        `CHECK_JUMP(l1_jump, "L1 ")
        `CHECK_HELLO(l1_hello, s_l1_hello, "L1 ")
        `CHECK_SERIAL(m_l1_hello, s_l1_hello, l1_hello_rx_at_exit, "L1 ", "hello")
        `CHECK_C(l1_cb, s_l1_cb, "L1 ", "c_basics")
        `CHECK_SERIAL(m_l1_cb, s_l1_cb, l1_cb_rx_at_exit, "L1 ", "c_basics")
        `CHECK_RX(l1_rx, s_l1_rx, y_l1_rx, "L1 ")
        `CHECK_SERIAL(m_l1_rx, s_l1_rx, l1_rx_rx_at_exit, "L1 ", "c_rx")
        `CHECK_CSR(l1_csr, "L1 ")
        `CHECK_TRAP(l1_trap, s_l1_trap, a_l1_trap, "L1 ")
        `CHECK_C(l1_ct, s_l1_ct, "L1 ", "c_counters")
        `CHECK_SERIAL(m_l1_ct, s_l1_ct, l1_ct_rx_at_exit, "L1 ", "c_counters")
        `CHECK_CTRAP(l1_rt, s_l1_rt, "L1 ")
        `CHECK_SERIAL(m_l1_rt, s_l1_rt, l1_rt_rx_at_exit, "L1 ", "c_trap")
        $display("--- RAM latency 3 -------------------------------------------");
        `CHECK_ARITH(l3_arith, "L3 ")
        `CHECK_MEM(l3_mem, "L3 ")
        `CHECK_BRANCH(l3_branch, "L3 ")
        `CHECK_JUMP(l3_jump, "L3 ")
        `CHECK_HELLO(l3_hello, s_l3_hello, "L3 ")
        `CHECK_SERIAL(m_l3_hello, s_l3_hello, l3_hello_rx_at_exit, "L3 ", "hello")
        `CHECK_C(l3_cb, s_l3_cb, "L3 ", "c_basics")
        `CHECK_SERIAL(m_l3_cb, s_l3_cb, l3_cb_rx_at_exit, "L3 ", "c_basics")
        `CHECK_RX(l3_rx, s_l3_rx, y_l3_rx, "L3 ")
        `CHECK_SERIAL(m_l3_rx, s_l3_rx, l3_rx_rx_at_exit, "L3 ", "c_rx")
        `CHECK_CSR(l3_csr, "L3 ")
        `CHECK_TRAP(l3_trap, s_l3_trap, a_l3_trap, "L3 ")
        `CHECK_C(l3_ct, s_l3_ct, "L3 ", "c_counters")
        `CHECK_SERIAL(m_l3_ct, s_l3_ct, l3_ct_rx_at_exit, "L3 ", "c_counters")
        `CHECK_CTRAP(l3_rt, s_l3_rt, "L3 ")
        `CHECK_SERIAL(m_l3_rt, s_l3_rt, l3_rt_rx_at_exit, "L3 ", "c_trap")
        $display("--- clocked RAM (ram_sync) -----------------------------------");
        `CHECK_ARITH(sr_arith, "SR ")
        `CHECK_MEM(sr_mem, "SR ")
        `CHECK_BRANCH(sr_branch, "SR ")
        `CHECK_JUMP(sr_jump, "SR ")
        `CHECK_HELLO(sr_hello, s_sr_hello, "SR ")
        `CHECK_SERIAL(m_sr_hello, s_sr_hello, sr_hello_rx_at_exit, "SR ", "hello")
        `CHECK_C(sr_cb, s_sr_cb, "SR ", "c_basics")
        `CHECK_SERIAL(m_sr_cb, s_sr_cb, sr_cb_rx_at_exit, "SR ", "c_basics")
        `CHECK_RX(sr_rx, s_sr_rx, y_sr_rx, "SR ")
        `CHECK_SERIAL(m_sr_rx, s_sr_rx, sr_rx_rx_at_exit, "SR ", "c_rx")
        `CHECK_CSR(sr_csr, "SR ")
        `CHECK_TRAP(sr_trap, s_sr_trap, a_sr_trap, "SR ")
        `CHECK_C(sr_ct, s_sr_ct, "SR ", "c_counters")
        `CHECK_SERIAL(m_sr_ct, s_sr_ct, sr_ct_rx_at_exit, "SR ", "c_counters")
        `CHECK_CTRAP(sr_rt, s_sr_rt, "SR ")
        `CHECK_SERIAL(m_sr_rt, s_sr_rt, sr_rt_rx_at_exit, "SR ", "c_trap")

        $display("--------------------------------------------------");
        if (errors == 0) $display("SOC: ALL TESTS PASSED (%0d checks)", checks);
        else             $display("SOC: %0d/%0d CHECKS FAILED", errors, checks);
        $display("--------------------------------------------------");
        $finish;
    end

endmodule
