`timescale 1ns/1ps
// blinky_top.v — DE10-Nano smoke test: is the board alive and are the pins right?
//
// Build and load:  make fpga BOARD=de10-nano TOP=blinky && make program BOARD=de10-nano TOP=blinky
//
// What you should see, and what each thing proves:
//   LED[0]       blinks: on 0.5 s, off 0.5 s    the clock pin, and that it is 50 MHz
//   LED[4:1]     follow SW[3:0]                 every switch, and those LED pins
//   LED[7:5]     seconds since reset, binary    the other LEDs: LED[5] changes every
//                (0 to 7, then 0 again)         second, LED[6] every 2, LED[7] every 4
//   KEY[1] held  all eight LEDs on              KEY[1]
//   KEY[0] held  LED[0] and LED[7:5] off;       KEY[0], and the reset synchroniser
//                released: counts from 0
//
// Port names are Terasic's (the board manual's names), so they can be looked up.
// Unlike the DE10-Lite there are no 7-segment displays.

module blinky_top #(
    parameter CLK_HZ = 50_000_000       // the testbench shrinks this to a few cycles
) (
    input  wire       FPGA_CLK1_50,
    input  wire [1:0] KEY,              // push buttons: 0 while pressed (debounced on the board)
    input  wire [3:0] SW,               // slide switches: 1 = up
    output wire [7:0] LED               // 1 = on
);
    wire clk = FPGA_CLK1_50;

    // ---- reset ----
    // KEY[0] is unrelated to the clock: two flip-flops re-time it, and only the
    // second one's output is used. The initial values are the FPGA's power-up state,
    // so the design runs without anyone pressing reset.
    reg [1:0] key0_sync = 2'b11;
    always @(posedge clk)
        key0_sync <= {key0_sync[0], KEY[0]};
    wire rst = !key0_sync[1];           // pressed = 0 = reset

    // ---- half-second tick ----
    localparam HALF = CLK_HZ / 2;       // cycles in half a second
    localparam W    = $clog2(HALF);     // counter bits: 25 at 50 MHz
    reg [W-1:0] count = {W{1'b0}};
    wire tick = (count == HALF - 1);

    reg       led  = 1'b0;
    reg [2:0] secs = 3'd0;
    always @(posedge clk) begin
        if (rst) begin
            count <= {W{1'b0}};
            led   <= 1'b0;
            secs  <= 3'd0;
        end else begin
            count <= tick ? {W{1'b0}} : count + 1'b1;
            if (tick) begin
                led <= !led;
                if (led)                // on -> off: one full second has passed
                    secs <= secs + 3'd1;
            end
        end
    end

    // SW and KEY[1] reach the LEDs through logic only (no flip-flops), so they need
    // no synchroniser: a glitch lasts nanoseconds and the eye can't see it.
    assign LED = {secs, SW, led} | {8{!KEY[1]}};
endmodule
