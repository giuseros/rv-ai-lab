`timescale 1ns/1ps
// soc_top.v — the RISC-V SoC on the DE10-Nano: a C program, printf to the serial line.
//
// Build and load (PROG = any sw/test/ or tb/ program; default primes):
//   make fpga BOARD=de10-nano TOP=soc PROG=primes && make program BOARD=de10-nano TOP=soc PROG=primes
// On the PC (the adapter wired as for uart_hello_top, see pins.tcl):
//   picocom -b 115200 --imap lfcrlf /dev/serial/by-id/usb-Silicon_Labs_CP2103*
//
// The program is part of the bitstream: it is the initial contents of the RAM
// (ram_sync's block RAMs), so a different program means a new build.
//
//   UART_TX      everything the program prints (115200 8N1)
//   UART_RX      what you type: the program reads it with getchar() (soc.h)
//   LED[7:0]     what SW[1:0] selects (this board has no 7-segment displays):
//     SW = 00    status: LED[0] = the program has exited, LED[7] = serial activity
//                (on for 0.1 s after any bit on UART_TX)
//     SW = 01    the exit code's low byte, bits 7:0
//     SW = 10    its middle byte, bits 15:8
//     SW = 11    its high byte, bits 23:16     (all three are 0 until it exits)
//   KEY[0]       reset, held while pressed: the program runs again on release.
//                The RAM is NOT reloaded: crt0 clears .bss again, but initialised
//                globals keep whatever the last run left in them.
//
// ---- clock: 25 MHz, from a PLL ----
// The DE10-Lite's speed, where the single-cycle core cannot make 50 MHz (its
// critical path is explained in boards/de10-lite/soc_top.v). A PLL halves the
// board's 50 MHz, and everything here runs on that one clock: CPU, RAM, UART,
// reset. The UART's divider follows CPU_HZ.

module soc_top #(
    parameter HEXFILE = "",                 // program image; build.tcl passes it
    parameter CLK_HZ  = 50_000_000,         // the board's oscillator
    parameter BAUD    = 115_200
) (
    input  wire       FPGA_CLK1_50,
    input  wire [1:0] KEY,                  // push buttons: 0 while pressed (KEY[1] unused)
    input  wire [1:0] SW,                   // what the LEDs show
    output wire [7:0] LED,                  // 1 = on
    output wire       UART_TX,              // to the adapter's RXD
    input  wire       UART_RX               // from the adapter's TXD
);
    localparam PLL_DIV = 2;
    localparam CPU_HZ  = CLK_HZ / PLL_DIV;

    wire clk, locked;
    // OUT_FREQ is what the real PLL is set to: change it together with PLL_DIV
    cyclonev_pll #(.IN_FREQ("50.0 MHz"), .OUT_FREQ("25.0 MHz"), .DIV(PLL_DIV)) u_pll (
        .inclk(FPGA_CLK1_50), .clk(clk), .locked(locked));

    // locked comes from the PLL, not from a flip-flop on clk: synchronised.
    reg [1:0] locked_sync = 2'b00;
    always @(posedge clk)
        locked_sync <= {locked_sync[0], locked};

    // ---- reset: at power-up, and while KEY[0] is pressed ----
    // The CPU must see at least one clock edge in reset: that edge sets PC to 0
    // and (through i_next = 0) loads the first instruction into the RAM's output
    // register. Without it the core would start from whatever those registers
    // power up to; FPGA registers start at 0, and instruction word 0 is illegal, so
    // the first real instruction would be skipped. por counts 15 cycles once the
    // PLL has locked; reset is held until it is done (and again if lock is lost).
    reg [3:0] por = 4'd0;
    wire      por_done = (por == 4'hF);
    always @(posedge clk)
        if (!locked_sync[1]) por <= 4'd0;
        else if (!por_done)  por <= por + 4'd1;

    // KEY[0] is asynchronous: two flip-flops synchronise it (as in blinky_top)
    reg [1:0] key0_sync = 2'b11;
    always @(posedge clk)
        key0_sync <= {key0_sync[0], KEY[0]};

    wire rst = !por_done || !key0_sync[1];

    // ---- the SoC, with the clocked RAM (block RAM) ----
    wire        exit_valid;
    wire [31:0] exit_code;

    soc #(
        .HEXFILE  (HEXFILE),
        .SYNC_RAM (1),
        .CLK_HZ   (CPU_HZ),
        .BAUD     (BAUD)
    ) u_soc (
        .clk(clk), .rst(rst),
        .char_valid(), .char_data(),        // printed characters: they go out on serial_tx
        .exit_valid(exit_valid), .exit_code(exit_code),
        .serial_tx(UART_TX), .serial_rx(UART_RX)
    );

    // ---- the exit code, latched for the LEDs ----
    // exit_valid is a one-cycle event (console.v); the code is only valid then.
    reg        done = 1'b0;
    reg [23:0] code = 24'd0;
    always @(posedge clk)
        if (rst) begin
            done <= 1'b0;
            code <= 24'd0;
        end else if (exit_valid) begin
            done <= 1'b1;
            code <= exit_code[23:0];
        end

    // ---- serial activity LED ----
    // A character lasts 87 us at 115200: far too short to see. Any low on the
    // line (a start bit, a 0 data bit) reloads a 0.1 s timer; the LED is on
    // while it runs. If the terminal shows nothing but this LED flashes, the
    // problem is the wiring or the terminal, not the CPU.
    localparam TENTH = CPU_HZ / 10;                     // cycles in 0.1 s
    localparam FW    = $clog2(TENTH);
    localparam [FW-1:0] FLASH = TENTH[FW-1:0] - 1'b1;   // as in uart_hello_top
    reg [FW-1:0] flash = {FW{1'b0}};
    always @(posedge clk)
        if (!UART_TX)          flash <= FLASH;
        else if (flash != 0)   flash <= flash - 1'b1;

    // ---- the LEDs ----
    // SW reaches them through logic only: a glitch while a switch moves lasts
    // nanoseconds and the eye can't see it, so it needs no synchroniser.
    reg [7:0] shown;
    always @* begin
        case (SW)
            2'b01:   shown = code[7:0];
            2'b10:   shown = code[15:8];
            2'b11:   shown = code[23:16];
            default: shown = {flash != 0, 6'd0, done};
        endcase
    end
    assign LED = shown;
endmodule
