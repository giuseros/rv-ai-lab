# pins.tcl — DE10-Nano pin assignments (sourced by build.tcl)
#
# From the Terasic DE10-Nano user manual's pin tables, cross-checked against
# Terasic's own Quartus project for the board (DE10_NANO_SoC_GHRD.qsf). Names are
# Terasic's, so a port called LED[3] lands on the LED the manual calls LED3. Every
# pin here is 3.3 V LVTTL. Only the FPGA's pins: the ARM side (HPS) is not used.
#
# A top only has to declare the ports it uses: assignments to ports that don't
# exist are ignored by Quartus (with a warning).

proc pin {port loc} {
    set_location_assignment $loc -to $port
    set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to $port
}
proc bus {name locs} {
    set i 0
    foreach loc $locs { pin "${name}\[$i\]" $loc; incr i }
}

pin FPGA_CLK1_50 PIN_V11                    ;# 50 MHz oscillator

bus KEY {PIN_AH17 PIN_AH16}                 ;# push buttons, 0 = pressed (debounced)
bus SW  {PIN_Y24 PIN_W24 PIN_W21 PIN_W20}   ;# slide switches, 1 = up
bus LED {PIN_W15 PIN_AA24 PIN_V16 PIN_V15 PIN_AF26 PIN_AE26 PIN_Y16 PIN_AA23}  ;# 1 = on

# ---- serial port on the GPIO 0 header (JP1) ----
# Not part of the board: our own wiring to a USB-serial adapter (SparkFun CP2103,
# 3.3 V signals; its 3.3 V pin is left unconnected). Header and FPGA pins from the
# manual's Figure 3-20, checked against the schematic (GPIO_0_D29, D27, D25):
#   JP1 pin 34  GPIO_0[29]  UART_RX  FPGA input  <- adapter TXO
#   JP1 pin 32  GPIO_0[27]  UART_TX  FPGA output -> adapter RXI
#   JP1 pin 30  GND                  ground      -- adapter GND
#   JP1 pin 28  GPIO_0[25]  PIN_W11  not used, but the 4-wire plug joins it to the
#               adapter's GPIO0, which may drive it: never make it an output
# The weak pull-up holds UART_RX at idle (high) when nothing is plugged in.
pin UART_RX PIN_Y17
pin UART_TX PIN_W14
set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to UART_RX
