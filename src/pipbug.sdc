# 27 MHz board oscillator
create_clock -name clk_27mhz -period 37.037 [get_ports {clk}]

# pixel clock made by the PLL and CLKDIV in dvi_output (25.2 MHz)
# the net name has to be taken from your design: @@@ check it in the netlist
create_clock -name pixel_clk -period 39.683 [get_nets {pixel_clk}]

set_clock_groups -asynchronous -group {pixel_clk} -group {clk_27mhz}