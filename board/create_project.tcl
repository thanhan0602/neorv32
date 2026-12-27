set root_dir [file normalize [file join [file dirname [info script]] ..]]
set project_dir [file join $root_dir build_ebaz_uart]
if {$argc > 0} {set project_dir [file normalize [lindex $argv 0]]}
set tomasulo [expr {$argc > 1 && [lindex $argv 1] eq "tomasulo"}]
if {$argc > 1 && !$tomasulo} {error "Expected profile 'tomasulo'"}
if {$tomasulo && ($argc < 3 || $argc > 4)} {error "Usage: <project-dir> tomasulo <separate-imem-image> ?50|100?"}
set clock_mhz 100
if {$tomasulo && $argc == 4} {set clock_mhz [lindex $argv 3]}
if {$clock_mhz ni {50 100}} {error "Supported FCLK0 frequencies are 50 and 100 MHz"}
set clock_hz [expr {$clock_mhz * 1000000}]
set default_image [file join $root_dir rtl core neorv32_imem_image.vhd]
if {$tomasulo} {
	set test_image [file normalize [lindex $argv 2]]
	if {![file isfile $test_image] || [file tail $test_image] ne "neorv32_imem_image.vhd" || $test_image eq $default_image} {
		error "Expected a separate generated neorv32_imem_image.vhd"
	}
}
create_project ebaz_neorv32 $project_dir -part xc7z010clg400-1
set_property target_language Verilog [current_project]
set core_files [glob [file join $root_dir rtl core *.vhd]]
if {$tomasulo} {
	set core_files [lsearch -all -inline -not -exact $core_files $default_image]
	lappend core_files $test_image
}
add_files -norecurse $core_files
set_property library neorv32 [get_files $core_files]
add_files -norecurse [list [file join $root_dir board ebaz_alu_config.vhd] [file join $root_dir board ebaz_neorv32_core.vhd] [file join $root_dir board ebaz_jtag_tunnel.sv] [file join $root_dir board ebaz_neorv32_platform.sv]]
add_files -fileset constrs_1 -norecurse [file join $root_dir board ebaz_neorv32_lcd.xdc]
set_property file_type {VHDL 2008} [get_files *.vhd]
update_compile_order -fileset sources_1
create_bd_design neorv32_platform
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 processing_system7_0
set_property -dict [list CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41K128M16 JT-125} CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {16 Bit} CONFIG.PCW_USE_M_AXI_GP0 {0} CONFIG.PCW_IO_IO_PLL_FREQMHZ {1400} CONFIG.PCW_EN_CLK0_PORT {1} CONFIG.PCW_FPGA_FCLK0_ENABLE {1} CONFIG.PCW_CLK0_FREQ $clock_hz CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ $clock_mhz] [get_bd_cells processing_system7_0]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 -config {make_external "FIXED_IO, DDR" Master "Disable" Slave "Disable"} [get_bd_cells processing_system7_0]
create_bd_cell -type module -reference ebaz_neorv32_platform neorv32_cpu
if {$tomasulo} {
	set cpu_cell [get_bd_cells neorv32_cpu]
	set_property CONFIG.CPU_TOMASULO_EN 1 $cpu_cell
	set_property CONFIG.CPU_CLOCK_HZ $clock_hz $cpu_cell
	if {![string is true -strict [get_property CONFIG.CPU_TOMASULO_EN $cpu_cell]]} {
		error "Tomasulo was not enabled on the block-design module"
	}
	puts "TOMASULO_PROFILE_ENABLED"
}
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] [get_bd_pins neorv32_cpu/clk]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] [get_bd_pins neorv32_cpu/reset_n]
create_bd_port -dir I button_reset_n
connect_bd_net [get_bd_ports button_reset_n] [get_bd_pins neorv32_cpu/button_reset_n]
create_bd_port -dir I -from 2 -to 0 buttons
connect_bd_net [get_bd_ports buttons] [get_bd_pins neorv32_cpu/buttons]
foreach {n d} {uart0_rxd I uart0_txd O lcd_sclk O lcd_mosi O lcd_cs_n O lcd_dc O lcd_reset_n O} {create_bd_port -dir $d $n; connect_bd_net [get_bd_ports $n] [get_bd_pins neorv32_cpu/$n]}
validate_bd_design
if {$tomasulo} {
	set actual_mhz [get_property CONFIG.PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ [get_bd_cells processing_system7_0]]
	if {abs($actual_mhz - $clock_mhz) > 0.01 || [get_property CONFIG.CPU_CLOCK_HZ $cpu_cell] != $clock_hz} {
		error "Clock mismatch: requested $clock_mhz MHz, PS7 generated $actual_mhz MHz"
	}
	puts "TOMASULO_CLOCK_MHZ=$clock_mhz"
}
save_bd_design
set bd [get_files neorv32_platform.bd]
generate_target all $bd
set wf [make_wrapper -files $bd -top]
add_files -norecurse $wf
set_property top neorv32_platform_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1
close_project
