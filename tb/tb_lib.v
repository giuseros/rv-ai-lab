// tb_lib.v — testbench helpers shared by the testbenches
//
//   console_sink  records (and optionally echoes) what a SoC's console printed
//   retire_log    prints one line per retired instruction (tb/annotate.py
//                 formats it)
//   uart_monitor  a model of the PC's end of a serial line: decodes 8N1 bytes
//   uart_driver   the PC's other end: sends 8N1 bytes, as typing or a paste does
`timescale 1ns/1ps

// ===========================================================================
// console_sink -- the testbench end of a SoC's console.
//
// Watches the console's events and records what happened: every character
// printed (newest in the low byte of `text`), how many, and the exit code.
// With ECHO set it also writes the characters to the simulator's output.
// Sampled on the posedge, like retire_log: an event belongs to the store that
// completes on that edge.
// ===========================================================================
module console_sink #(parameter ECHO = 0) (
    input wire        clk, rst,
    input wire        char_valid,
    input wire [7:0]  char_data,
    input wire        exit_valid,
    input wire [31:0] exit_code
);
    reg [8*64:1] text;
    integer      count;
    reg          exited;
    reg [31:0]   code;

    initial begin text = 0; count = 0; exited = 1'b0; code = 32'd0; end

    always @(posedge clk) if (!rst) begin
        if (char_valid) begin
            text  = {text[8*63:1], char_data};
            count = count + 1;
            if (ECHO) $write("%c", char_data);
        end
        if (exit_valid) begin
            exited = 1'b1;
            code   = exit_code;
        end
    end
endmodule


// ===========================================================================
// retire_log -- one line per retired instruction, for one core.
//
// Single-cycle only: on every cycle out of reset the instruction being fetched
// either retires on the closing edge or, if it is a load/store whose target is
// not ready, waits; its architectural effects are exactly the register-file,
// CSR and memory writes on the edge where it retires. Sampling on the posedge
// reads those values before the edge's non-blocking updates land, so they still
// belong to the instruction that is finishing.
//
// Taps the CPU's fetch and data ports, the u_rf write port, the u_csr write
// (csr_we: a CSR really changes) and u_csr's trap input, never cpu.v's other
// internal signals. A trapping instruction has no effect of its own, so its
// line shows only "trap mcause=... mtval=..." (mepc = its pc; the next line is
// the handler's first instruction).
// Watching the CPU's data port rather than the RAM's means stores to any target
// (RAM, console, ...) show up in the log. A pipelined core retires at
// writeback, not at fetch, so it will have to export its own retire signals
// (cf. RISC-V's RVFI).
//
// The log must be the same on every memory and every future core, so a value
// that depends on timing is not printed: a register read from the cycle
// counter (cycle, cycleh, mcycle, mcycleh) shows as "(cycles)", and so does a
// cycle CSR's new value when set/clear computed it from the old one. Values
// computed from those later (e.g. a difference of two reads) still differ:
// such programs (p_csr) can only have their stores compared.
//
// Output is machine-readable ("RETIRE n pc instr effect..."); tb/annotate.py
// formats it and adds the disassembly.
// ===========================================================================
module retire_log #(parameter [8*16:1] NAME = "") (
    input wire        clk, rst,
    input wire [31:0] pc, instr,
    input wire        we,
    input wire [4:0]  rd,
    input wire [31:0] wd,
    input wire [31:0] daddr, dwdata,
    input wire [3:0]  wstrb,
    input wire        valid, ready,
    input wire        csr_we,           // a CSR is written on this edge
    input wire [11:0] csr_addr,
    input wire [31:0] csr_wdata,        // the value the CSR takes (csr.v's wnew)
    input wire        trap,             // this instruction traps (csr.v's trap)
    input wire [31:0] trap_cause, trap_val
);
    reg [8*16:1] want;
    reg          on, halted;
    integer      n, cycles;
    wire [31:0]  base = {daddr[31:2], 2'b00};

    // A CSR instruction on a cycle CSR: its rd value is the time; a set or clear
    // on it (funct3[1:0] != 01) writes a value computed from the time.
    wire is_csr     = (instr[6:0] == 7'b1110011) && (instr[13:12] != 2'b00);
    wire cyc_csr    = (instr[31:20] == 12'hC00) || (instr[31:20] == 12'hC80) ||
                      (instr[31:20] == 12'hB00) || (instr[31:20] == 12'hB80);
    wire rd_timed   = is_csr && cyc_csr;
    wire csr_timed  = rd_timed && (instr[13:12] != 2'b01);

    initial begin
        on = 1'b0; halted = 1'b0; n = 0; cycles = 0;
        if ($value$plusargs("trace=%s", want)) on = (want == NAME);
    end

    // Every clock edge out of reset is a cycle. An instruction retires on this
    // edge unless it is a memory access still waiting for its target
    // (valid && !ready): then the CPU holds it, and it retires on a later edge.
    always @(posedge clk) if (on && !rst && !halted) begin
      cycles = cycles + 1;
      if (!valid || ready) begin
        n = n + 1;
        $write("RETIRE %0d %08h %08h", n, pc, instr);
        if (we && rd != 5'd0) begin
            if (rd_timed) $write(" x%0d <- (cycles)", rd);
            else          $write(" x%0d <- %08h", rd, wd);
        end
        if (csr_we) begin
            if (csr_timed) $write(" csr[%03h] <- (cycles)", csr_addr);
            else           $write(" csr[%03h] <- %08h", csr_addr, csr_wdata);
        end
        if (trap) $write(" trap mcause=%08h mtval=%08h", trap_cause, trap_val);
        // a store happens only on a request (valid): the strobes mean nothing
        // otherwise, e.g. on a misaligned store, which traps instead
        case (valid ? wstrb : 4'b0000)
            4'b1111: $write(" mem32[%08h] <- %08h", base,     dwdata);
            4'b0011: $write(" mem16[%08h] <- %04h", base,     dwdata[15:0]);
            4'b1100: $write(" mem16[%08h] <- %04h", base + 2, dwdata[31:16]);
            4'b0001: $write(" mem8[%08h] <- %02h",  base,     dwdata[7:0]);
            4'b0010: $write(" mem8[%08h] <- %02h",  base + 1, dwdata[15:8]);
            4'b0100: $write(" mem8[%08h] <- %02h",  base + 2, dwdata[23:16]);
            4'b1000: $write(" mem8[%08h] <- %02h",  base + 3, dwdata[31:24]);
            4'b0000: ;                                          // no store
            default: $write(" ?? wstrb=%b", wstrb);
        endcase
        $display("");
        // `jal x0, 0` jumps to itself: the program has finished. Stop logging.
        if (instr == 32'h0000006f) begin
            halted = 1'b1;
            $display("RETIRE halt %0d %0d", n, cycles);   // instructions, cycles
        end
      end
    end
endmodule


// ===========================================================================
// uart_monitor -- decodes an 8N1 serial line, the way the PL2303 on the other
// end of the wire does.
//
// It knows only the nominal baud rate, never the transmitter's cycle count, so
// it checks the transmitter's timing independently: on each falling edge (a
// start bit) it waits half a bit to the middle, then samples every following
// bit in its middle, one bit period apart. If the transmitter's bits were too
// long or too short, the sample points drift into the wrong bits.
//
// Records: bytes[] in order, count, the start-to-start time of each byte
// (period[]; for back-to-back bytes it should be 10 bit periods), framing
// errors (stop bit not 1) and false starts (line low for less than half a bit:
// a glitch). `text` holds the last 64 bytes exactly as console_sink's does
// (newest in the low byte), so the two can be compared directly. With ECHO it
// also writes the characters to the simulator output.
// ===========================================================================
module uart_monitor #(parameter BAUD = 115_200, parameter ECHO = 0) (
    input wire line
);
    real    bit_ns;
    reg [7:0] bytes  [0:255];
    real      period [0:255];       // ns since the previous start bit; 0 = first
    integer count, framing_errors, false_starts, k;
    real    t_start, t_prev;
    reg [7:0] b;
    reg [8*64:1] text;

    initial begin
        bit_ns = 1.0e9 / BAUD;
        count = 0; framing_errors = 0; false_starts = 0; t_prev = -1.0; text = 0;
    end

    always begin
        @(negedge line);
        t_start = $realtime;
        #(bit_ns / 2.0);                        // middle of the start bit
        if (line !== 1'b0)
            false_starts = false_starts + 1;
        else begin
            for (k = 0; k < 8; k = k + 1) begin
                #(bit_ns);
                b[k] = line;                    // d0 first
            end
            #(bit_ns);                          // middle of the stop bit
            if (line !== 1'b1)
                framing_errors = framing_errors + 1;
            bytes[count & 255]  = b;
            period[count & 255] = (t_prev < 0.0) ? 0.0 : t_start - t_prev;
            t_prev = t_start;
            count  = count + 1;
            text   = {text[8*63:1], b};
            if (ECHO) $write("%c", b);
        end
    end
endmodule


// ===========================================================================
// uart_driver -- the PC's sending end of a serial line: drives `line` with
// 8N1 frames in real time (ns), with its own idea of the bit length, unrelated
// to any clock in the design, as a USB-serial adapter does.
//
// Call its tasks hierarchically (<instance>.send(...)), from one process at a
// time. Each returns at the end of the stop bit; the line then stays high
// (idle) until the next call, so consecutive calls are back to back, the
// fastest a sender can be: what a paste or a file transfer looks like.
//   send(b, stop)  one byte; stop = the stop bit's level (0: a framing error)
//   send_text(s)   the characters of a string, first to last. A Verilog string
//                  is right-aligned in its reg, so leading NUL bytes are padding
//                  and skipped (a string can't contain NUL).
//   pause(bits)    hold the line idle for a number of bit times
// To keep line changes off clock edges, call it a few ns after an edge.
// ===========================================================================
module uart_driver #(parameter BAUD = 115_200) (
    output reg line
);
    real bit_ns;
    integer sent;                               // bytes sent so far
    initial begin bit_ns = 1.0e9 / BAUD; line = 1'b1; sent = 0; end

    task send(input [7:0] b, input stop);
        integer k;
    begin
        line = 1'b0; #(bit_ns);                 // start bit
        for (k = 0; k < 8; k = k + 1) begin
            line = b[k]; #(bit_ns);             // d0 first
        end
        line = stop; #(bit_ns);
        line = 1'b1;
        sent = sent + 1;
    end
    endtask

    task send_text(input [8*64:1] s);
        integer k;
    begin
        for (k = 64; k >= 1; k = k - 1)
            if (s[8*k -: 8] != 8'd0) send(s[8*k -: 8], 1'b1);
    end
    endtask

    task pause(input real bits);
    begin
        line = 1'b1; #(bit_ns * bits);
    end
    endtask
endmodule
