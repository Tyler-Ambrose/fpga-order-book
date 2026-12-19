## Arty A7-100T constraints for arty_top
## Pin locations from Digilent's Arty A7-100 board files / master XDC.

## 100 MHz board clock
set_property -dict { PACKAGE_PIN E3  IOSTANDARD LVCMOS33 } [get_ports CLK100MHZ]
create_clock -period 10.000 -name sys_clk_pin [get_ports CLK100MHZ]

## RESET button (active low)
set_property -dict { PACKAGE_PIN C2  IOSTANDARD LVCMOS33 } [get_ports ck_rst]

## Ethernet PHY (DP83848, MII)
set_property -dict { PACKAGE_PIN G18 IOSTANDARD LVCMOS33 } [get_ports eth_ref_clk]
set_property -dict { PACKAGE_PIN C16 IOSTANDARD LVCMOS33 } [get_ports eth_rstn]
set_property -dict { PACKAGE_PIN F15 IOSTANDARD LVCMOS33 } [get_ports eth_rx_clk]
set_property -dict { PACKAGE_PIN G16 IOSTANDARD LVCMOS33 } [get_ports eth_rx_dv]
set_property -dict { PACKAGE_PIN D18 IOSTANDARD LVCMOS33 } [get_ports {eth_rxd[0]}]
set_property -dict { PACKAGE_PIN E17 IOSTANDARD LVCMOS33 } [get_ports {eth_rxd[1]}]
set_property -dict { PACKAGE_PIN E18 IOSTANDARD LVCMOS33 } [get_ports {eth_rxd[2]}]
set_property -dict { PACKAGE_PIN G17 IOSTANDARD LVCMOS33 } [get_ports {eth_rxd[3]}]
set_property -dict { PACKAGE_PIN C17 IOSTANDARD LVCMOS33 } [get_ports eth_rxerr]

## MII RX_CLK is 25 MHz at 100 Mb/s (2.5 MHz at 10 Mb/s)
create_clock -period 40.000 -name eth_rx_clk [get_ports eth_rx_clk]
## DP83848: RXD/RX_DV/RX_ER change 10..30 ns after the RX_CLK rising edge
set_input_delay -clock eth_rx_clk -max 30.000 [get_ports {eth_rx_dv eth_rxerr eth_rxd[*]}]
set_input_delay -clock eth_rx_clk -min 10.000 [get_ports {eth_rx_dv eth_rxerr eth_rxd[*]}]

## USB-UART, FPGA -> PC
set_property -dict { PACKAGE_PIN D10 IOSTANDARD LVCMOS33 } [get_ports uart_rxd_out]

## LEDs LD4..LD7
set_property -dict { PACKAGE_PIN H5  IOSTANDARD LVCMOS33 } [get_ports {led[0]}]
set_property -dict { PACKAGE_PIN J5  IOSTANDARD LVCMOS33 } [get_ports {led[1]}]
set_property -dict { PACKAGE_PIN T9  IOSTANDARD LVCMOS33 } [get_ports {led[2]}]
set_property -dict { PACKAGE_PIN T10 IOSTANDARD LVCMOS33 } [get_ports {led[3]}]

## Clock domain crossings: RX_CLK -> system clock goes through status_uart's
## toggle/hold handshake; the snapshot bus is held stable for 63 RX_CLK cycles.
set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks sys_clk_pin] \
    -group [get_clocks eth_rx_clk]

## Slow / static outputs and the async reset button
set_false_path -to   [get_ports {led[*] uart_rxd_out eth_rstn}]
set_false_path -from [get_ports ck_rst]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
