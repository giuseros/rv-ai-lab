`timescale 1ns/1ps
// cyclonev_pll.v — a clock divided down by one of the Cyclone V's PLLs
//
// clk = inclk / DIV, on the FPGA's clock network. locked goes high once the PLL has
// settled; until then clk is not to be trusted, so whoever uses it holds its logic
// in reset. The same ports as the DE10-Lite's max10_pll.v; the primitive differs.
//
// Two implementations, chosen by who reads the file:
//   - Quartus: altera_pll, instantiated directly (no IP wizard). It is told the
//     output frequency, as text, not a divider: OUT_FREQ must be inclk / DIV
//   - iverilog: a behavioural model (`__ICARUS__ is predefined by iverilog only)
// So the real PLL is never simulated, nor is OUT_FREQ: the timing report's clock
// period (derive_pll_clocks in timing.sdc) shows what the PLL was really set to.

module cyclonev_pll #(
    parameter IN_FREQ  = "50.0 MHz",
    parameter OUT_FREQ = "25.0 MHz",
    parameter DIV      = 2             // for the model; it needs it even
) (
    input  wire inclk,
    output wire clk,
    output wire locked
);
`ifdef __ICARUS__
    // Model: the divided clock, and locked rising after 16 input cycles.
    reg       c = 1'b0;
    reg [7:0] n = 8'd0;                // input cycles since the last toggle
    reg [4:0] settle = 5'd0;
    always @(posedge inclk) begin
        if (n == DIV / 2 - 1) begin
            c <= !c;
            n <= 8'd0;
        end else
            n <= n + 8'd1;
        if (!settle[4]) settle <= settle + 5'd1;
    end
    assign clk    = c;
    assign locked = settle[4];
`else
    altera_pll #(
        .fractional_vco_multiplier ("false"),       // an exact, integer ratio
        .reference_clock_frequency (IN_FREQ),
        .operation_mode            ("direct"),      // no phase alignment with inclk:
        .number_of_clocks          (1),             // nothing crosses between the two
        .output_clock_frequency0   (OUT_FREQ),
        .phase_shift0              ("0 ps"),
        .duty_cycle0               (50)
    ) u_pll (
        .refclk (inclk), .rst (1'b0),
        .outclk (clk),   .locked (locked),
        .fboutclk (),    .fbclk (1'b0)
    );
`endif
endmodule
