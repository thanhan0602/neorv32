if {$argc != 1} {error "Pass the benchmark bitstream path as the only argument"}
set bit [file normalize [lindex $argv 0]]
if {![file isfile $bit]} {error "Missing $bit"}
open_hw_manager
connect_hw_server
set t [get_hw_targets -quiet]
if {[llength $t] != 1} {error "Expected one cable, found $t"}
open_hw_target $t
set d [get_hw_devices -quiet -filter {PART =~ "xc7z010*"}]
if {[llength $d] != 1} {error "Expected one XC7Z010, found $d"}
set_property PROGRAM.FILE $bit $d
program_hw_devices $d
puts "PROGRAMMED $bit"
close_hw_target
close_hw_manager
