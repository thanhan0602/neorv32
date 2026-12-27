set_property -dict {PACKAGE_PIN R19 IOSTANDARD LVCMOS33} [get_ports lcd_sclk]
set_property -dict {PACKAGE_PIN P20 IOSTANDARD LVCMOS33} [get_ports lcd_mosi]
set_property -dict {PACKAGE_PIN T20 IOSTANDARD LVCMOS33} [get_ports lcd_cs_n]
set_property -dict {PACKAGE_PIN R18 IOSTANDARD LVCMOS33} [get_ports lcd_dc]
set_property -dict {PACKAGE_PIN N17 IOSTANDARD LVCMOS33} [get_ports lcd_reset_n]
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33} [get_ports uart0_rxd]
set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS33} [get_ports uart0_txd]
set_property PULLUP true [get_ports button_reset_n]
set_property -dict {PACKAGE_PIN U20 IOSTANDARD LVCMOS33} [get_ports button_reset_n]
# Game inputs in order: left (KEY2), right (KEY5), fire (KEY1).
set_property -dict {PACKAGE_PIN P19 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {buttons[0]}]
set_property -dict {PACKAGE_PIN V20 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {buttons[1]}]
set_property -dict {PACKAGE_PIN T19 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {buttons[2]}]

# Time the USER4 tunnel at the observed 15 MHz adapter clock. Keep both
# setup and hold checks active on the paths inside the TCK domain.
create_clock -name user4_tck -period 66.667 [get_pins -of_objects [get_cells -hier -filter {REF_NAME == BSCANE2 && NAME =~ */tunnel/user_scan}] -filter {REF_PIN_NAME == TCK}]
