// soc_top_tb.v — simulate the DE10-Nano SoC top before building it.
// Run: make fpga-sim BOARD=de10-nano TOP=soc      (runs sw/test/primes.c)
//
// The testbench is the board plus the PC: it drives the clock, KEY[0] and SW, and a
// uart_monitor (tb_lib.v) decodes UART_TX knowing only the baud rate. Rates are
// shrunk so a run is short: 1 MHz board clock, 50000 baud (10 SoC cycles a bit).
//
// The SoC itself is soc_tb's job. What this top adds, and how it is checked:
//   - power-up reset: the program runs with nobody touching KEY[0]
//   - UART_TX is serial_tx: every byte decoded from the line equals, in order, the
//     character the console emitted (tapped inside the SoC as the reference)
//   - the program's answer: the output ends "168 primes, sum 76127" and the LEDs
//     read 01, 29, 5F for the three bytes of the exit code. Three different bytes,
//     so a wrong or swapped one gives a different reading
//   - until exit: the status shows LED[0] off, and the three code bytes read 0
//   - LED[7]: steadily on from the first byte to exit, still on just under 0.1 s
//     after, off just over
//   - KEY[0]: held, nothing is sent and the code is gone; released, the program runs
//     again with the same text and result
//   - the clock: the SoC runs at half the board clock and the UART is told so (the
//     PLL here is the model in cyclonev_pll.v)
`timescale 1ns/1ps

module soc_top_tb;

    localparam CLK_HZ = 1_000_000;                  // board clock; the SoC gets half
    localparam BAUD   = 50_000;
    localparam CYC    = 1_000;                      // ns per board clock cycle

    reg        clk = 0;
    reg  [1:0] KEY = 2'b11;                         // not pressed
    reg  [1:0] SW  = 2'b00;                         // LEDs show the status
    wire [7:0] LED;
    wire       UART_TX;

    soc_top #(.HEXFILE("build/primes.hex"), .CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut (
        .FPGA_CLK1_50(clk), .KEY(KEY), .SW(SW), .LED(LED),
        .UART_TX(UART_TX), .UART_RX(1'b1));         // nothing typed: primes doesn't read
    uart_monitor #(.BAUD(BAUD)) mon (.line(UART_TX));

    always #(CYC / 2) clk = !clk;

    integer errors = 0;
    task chk(input [8*56:1] what, input ok);
        if (ok === 1'b1) $display("  ok: %0s", what);
        else begin $display("FAIL: %0s  (LED=%b)", what, LED); errors = errors + 1; end
    endtask

    // ---- reference: the characters the console emitted, tapped in the SoC ----
    reg [7:0] sent [0:4095];
    integer   nsent = 0, nexit = 0, mismatches = 0;
    always @(posedge dut.clk) begin
        if (dut.u_soc.char_valid) begin
            sent[nsent & 4095] = dut.u_soc.char_data;
            nsent = nsent + 1;
        end
        if (dut.u_soc.exit_valid) nexit = nexit + 1;
    end
    always @(mon.count)                             // each byte off the line, as it arrives
        if (mon.count > 0 && mon.bytes[(mon.count - 1) & 255] !== sent[(mon.count - 1) & 4095])
            mismatches = mismatches + 1;

    // The exit code as a person reads it: flip the switches, look at the LEDs.
    reg [23:0] code;
    task read_code;
    begin
        SW = 2'b11; #1 code[23:16] = LED;
        SW = 2'b10; #1 code[15:8]  = LED;
        SW = 2'b01; #1 code[7:0]   = LED;
        SW = 2'b00; #1;
    end
    endtask

    localparam [8*22:1] TAIL = "168 primes, sum 76127\n";

    // ---- one run of the program, from reset release to exit ----
    reg     quiet_leds, led7_on;
    integer base;
    task one_run(input [8*8:1] which);
    begin
        base = mon.count; quiet_leds = 1'b1; led7_on = 1'b1;
        wait (mon.count > base);                    // in mid-run: no code yet
        read_code;
        chk("running: the three code bytes read 0", code === 24'd0);
        while (!LED[0]) begin                       // the watchdog ends a hang
            @(negedge clk);
            if (LED[6:1] !== 6'd0) quiet_leds = 1'b0;
            if (LED[7] !== 1'b1)   led7_on    = 1'b0;   // gaps are far under 0.1 s
        end
        $display("  [%0s] exited after %0d bytes", which, mon.count - base);
        chk("status LEDs 6:1 off",                           quiet_leds);
        chk("LED[7] steadily on while printing",             led7_on);
        chk("every serial byte = the console's, in order",   mismatches == 0);
        chk("all bytes received at exit",                    mon.count == nsent);
        chk("no framing errors, no false starts",            mon.framing_errors == 0 && mon.false_starts == 0);
        chk("output ends \"168 primes, sum 76127\"",         mon.text[8*22:1] == TAIL);
        read_code;
        chk("exit code reads 01 29 5F (the sum, in hex)",    code === 24'h01295F);
    end
    endtask

    integer first;
    initial begin
        #1;
        chk("power-up: UART_TX idle, LEDs off", UART_TX === 1'b1 && LED === 8'd0);
        one_run("power-up");
        chk("exactly one exit event",                        nexit == 1);

        // the last low bit was about 2 bit times before exit
        repeat (CLK_HZ / 10 - 100) @(negedge clk);
        chk("LED[7] still on just under 0.1 s later",        LED[7] === 1'b1);
        repeat (200) @(negedge clk);
        chk("LED[7] off after 0.1 s; still exited",          LED === 8'b0000_0001);

        first = mon.count;
        KEY[0] = 1'b0;
        repeat (10) @(negedge clk);                 // synchroniser: 3 SoC cycles
        read_code;
        chk("KEY[0] pressed: status and code cleared",       LED === 8'd0 && code === 24'd0);
        repeat (2000) @(negedge clk);
        chk("held: nothing sent, line idle",
            mon.count == first && nsent == first && UART_TX === 1'b1);
        KEY[0] = 1'b1;
        one_run("rerun");
        chk("rerun printed as many bytes as the first run",  mon.count - first == first);
        chk("exactly one more exit event",                   nexit == 2);

        $display("--------------------------------------------------");
        if (errors == 0) $display("SOC_TOP: ALL TESTS PASSED");
        else             $display("SOC_TOP: %0d FAILURE(S)", errors);
        $display("--------------------------------------------------");
        $finish;
    end

    initial begin                                   // watchdog
        #3_000_000_000;                             // 3 s; a run takes ~0.2
        $display("SOC_TOP: TIMEOUT");
        $finish;
    end
endmodule
