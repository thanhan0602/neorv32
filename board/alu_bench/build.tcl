# Run from a staged variant directory with the benchmark image under rtl/core.
set argc 1
set argv [list [file normalize p]]
source board/create_project.tcl
open_project p/ebaz_neorv32.xpr
launch_runs impl_1 -to_step write_bitstream -jobs 2
wait_on_run impl_1
if {[get_property STATUS [get_runs impl_1]] ne "write_bitstream Complete!"} {error "implementation failed"}
open_run impl_1
report_timing_summary -file timing.rpt
report_utilization -file utilization.rpt
file copy -force [file join [get_property DIRECTORY [get_runs impl_1]] neorv32_platform_wrapper.bit] alu.bit
close_project
