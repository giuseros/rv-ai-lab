// blinky_top_tb.v — simulate the DE10-Nano blinky before building it.
// Run: make fpga-sim BOARD=de10-nano TOP=blinky
//
// The testbench is the board: it drives the clock, switches and keys and reads the
// LEDs, through the top's pins only. CLK_HZ is shrunk to 10, so half a second is 5
// cycles and a "second" is 10.
`timescale 1ns/1ps

module blinky_top_tb;

    localparam CLK_HZ = 10;
    localparam HALF   = CLK_HZ / 2;

    reg        clk = 0;
    reg  [1:0] KEY = 2'b11;             // not pressed
    reg  [3:0] SW  = 4'd0;
    wire [7:0] LED;

    blinky_top #(.CLK_HZ(CLK_HZ)) dut (.FPGA_CLK1_50(clk), .KEY(KEY), .SW(SW), .LED(LED));

    always #10 clk = !clk;              // 20 ns period, like the real 50 MHz

    integer errors = 0;
    task chk(input [8*48:1] what, input ok);
        if (ok === 1'b1) $display("  ok: %0s", what);
        else begin
            $display("FAIL: %0s  (LED=%b)", what, LED);
            errors = errors + 1;
        end
    endtask

    integer i, bad, t_on, t_off;

    initial begin
        // ---- power-up: no reset pressed, it must run on its own ----
        @(negedge clk);
        chk("power-up: every LED off", LED === 8'd0);

        // ---- blink: exactly HALF cycles on, HALF off ----
        @(posedge LED[0]); t_on = $time;
        chk("still second 0 when it first lights", LED[7:5] === 3'd0);
        @(negedge LED[0]); t_off = $time;
        chk("LED[0] on for half a second", (t_off - t_on) == HALF * 20);
        #1 chk("second 1 when it goes off", LED[7:5] === 3'd1);
        @(posedge LED[0]);
        chk("LED[0] off for half a second", ($time - t_off) == HALF * 20);

        // ---- seconds: 2..7, then 0 and 1 again, one per blink ----
        bad = 0;
        for (i = 2; i < 10; i = i + 1) begin
            @(negedge LED[0]); #1;
            if (LED[7:5] !== i[2:0]) bad = bad + 1;
        end
        chk("LED[7:5] counts seconds and wraps", bad == 0);

        // ---- switches: all 16 settings; the other LEDs don't react ----
        @(negedge clk);
        bad = 0;
        for (i = 0; i < 16; i = i + 1) begin
            SW = i[3:0]; #0.1;
            if (LED[4:1] !== i[3:0] || LED[7:5] !== 3'd1 || LED[0] !== 1'b0) bad = bad + 1;
        end
        chk("LED[4:1] follow SW[3:0], and only they", bad == 0);

        // ---- KEY[1]: all on while held, and nothing is reset ----
        SW = 4'b0101; KEY[1] = 1'b0; #0.1;
        chk("KEY[1] held: all LEDs on", LED === 8'hFF);
        KEY[1] = 1'b1; #0.1;
        chk("KEY[1] released: back as before", LED === 8'b001_0101_0);

        // ---- KEY[0]: reset, through the 2-flop synchroniser ----
        @(negedge clk); KEY[0] = 1'b0;
        repeat (3) @(negedge clk);
        chk("KEY[0] held: count 0, switches still work", LED === 8'b000_0101_0);
        repeat (4 * HALF) @(negedge clk);
        chk("still held: stays 0", LED === 8'b000_0101_0);
        KEY[0] = 1'b1;
        repeat (3 * HALF) @(negedge clk);   // 1.5 s, less the synchroniser's delay
        chk("released: second 1", LED[7:5] === 3'd1);

        $display("--------------------------------------------------");
        if (errors == 0) $display("BLINKY_TOP: ALL TESTS PASSED");
        else             $display("BLINKY_TOP: %0d FAILURE(S)", errors);
        $display("--------------------------------------------------");
        $finish;
    end

    initial begin                       // watchdog
        #100_000;
        $display("BLINKY_TOP: TIMEOUT");
        $finish;
    end
endmodule
