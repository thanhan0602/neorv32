# Build the isolated EBAZ Tomasulo smoke-test project. Does not program hardware.
if {$argc < 1 || $argc > 2} {error "Usage: build.tcl <tomasulo-project.xpr> ?50|100?"}
set clock_mhz 100
if {$argc == 2} {set clock_mhz [lindex $argv 1]}
if {$clock_mhz ni {50 100}} {error "Expected 50 or 100 MHz"}
set expected_period [expr {1000.0 / $clock_mhz}]
set project [file normalize [lindex $argv 0]]
if {![file isfile $project]} {error "Project not found: $project"}
open_project $project
set bd [get_files -quiet */neorv32_platform.bd]
if {[llength $bd] != 1} {error "Expected exactly one NEORV32 block design"}
open_bd_design $bd
if {![string is true -strict [get_property CONFIG.CPU_TOMASULO_EN [get_bd_cells neorv32_cpu]]]} {
  error "Refusing to build: Tomasulo is not enabled"
}
if {[get_property CONFIG.CPU_CLOCK_HZ [get_bd_cells neorv32_cpu]] != $clock_mhz * 1000000} {
  error "Refusing to build: CPU clock metadata differs from the requested clock"
}
set run [get_runs impl_1]
launch_runs $run -to_step write_bitstream -jobs 4
wait_on_run $run
if {[get_property STATUS $run] ne "write_bitstream Complete!"} {
  error "Implementation failed: [get_property STATUS $run]"
}
open_run $run
set report_dir [file join [file dirname $project] smoke_reports]
file mkdir $report_dir
report_timing_summary -report_unconstrained -file [file join $report_dir timing_summary.rpt]
report_utilization -file [file join $report_dir utilization.rpt]
report_clocks -file [file join $report_dir clocks.rpt]
set clock [get_clocks -quiet clk_fpga_0]
if {[llength $clock] != 1 || abs([get_property PERIOD $clock] - $expected_period) >= 0.001} {
  error "FCLK0 is not constrained to $expected_period ns"
}
puts "FCLK0_PERIOD_NS=[get_property PERIOD $clock]"
set user4_clock [get_clocks -quiet user4_tck]
if {[llength $user4_clock] != 1 || abs([get_property PERIOD $user4_clock] - 66.667) >= 0.001} {
  error "USER4 TCK is not constrained to 66.667 ns; do not program the FPGA"
}
puts "USER4_TCK_PERIOD_NS=[get_property PERIOD $user4_clock]"
foreach {kind label} {max USER4_WNS min USER4_WHS} {
  set path [get_timing_paths -quiet -from $user4_clock -to $user4_clock -delay_type $kind -max_paths 1]
  if {[llength $path] != 1} {error "No constrained USER4 internal $kind path found"}
  set slack [get_property SLACK $path]
  puts "$label=$slack ns"
  if {![string is double -strict $slack] || $slack < 0} {error "$label failed; do not program the FPGA"}
}
foreach {kind label} {max WNS min WHS} {
  set path [get_timing_paths -quiet -delay_type $kind -max_paths 1]
  if {[llength $path] != 1} {error "No constrained $kind timing path found"}
  set slack [get_property SLACK $path]
  puts "$label=$slack ns"
  if {![string is double -strict $slack] || $slack < 0} {error "$label failed; do not program the FPGA"}
}
set bit [file normalize [file join [get_property DIRECTORY $run] neorv32_platform_wrapper.bit]]
if {![file isfile $bit] || [file size $bit] == 0} {error "No bitstream produced"}
puts "TOMASULO_TIMING_PASS"
puts "BITSTREAM=$bit"
puts "REPORT_DIR=$report_dir"
close_project
