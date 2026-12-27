set repo_dir [file normalize [pwd]]
set bitfile [file join $repo_dir board space_invaders uart_game.bit]

if {![file exists $bitfile]} {
  error "Cache-enabled bitstream not found: $bitfile"
}

open_hw_manager
connect_hw_server -allow_non_jtag
set targets [get_hw_targets -quiet]
puts "AVAILABLE_TARGETS=$targets"
if {[llength $targets] != 1} {
  error "Expected exactly one hardware target; found [llength $targets]: $targets"
}

open_hw_target [lindex $targets 0]
set devices [get_hw_devices -quiet -filter {PART =~ "xc7z010*"}]
puts "XC7Z010_DEVICES=$devices"
if {[llength $devices] != 1} {
  error "Expected exactly one xc7z010 device; found [llength $devices]: $devices"
}

set device [lindex $devices 0]
current_hw_device $device
refresh_hw_device $device
set_property PROGRAM.FILE $bitfile $device
set_property PROBES.FILE {} $device
set_property FULL_PROBES.FILE {} $device
program_hw_devices $device
refresh_hw_device $device

set programmed_file [get_property PROGRAM.FILE $device]
puts "PROGRAMMED_DEVICE=$device"
puts "PROGRAMMED_BITSTREAM=$programmed_file"
puts "CACHE_ENABLED_FPGA_PROGRAMMED"

close_hw_target
close_hw_manager
exit
