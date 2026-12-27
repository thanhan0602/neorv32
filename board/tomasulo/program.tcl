# Program the volatile PL configuration only. Run from the isolated smoke-test staging directory.
if {$argc != 0} {error "Usage: run program.tcl from the Tomasulo staging directory"}
set root [file normalize [pwd]]
set bit [file join $root build ebaz_neorv32.runs impl_1 neorv32_platform_wrapper.bit]
set timing [file join $root build smoke_reports timing_summary.rpt]
foreach {path marker} [list [file join $root project.out] TOMASULO_PROFILE_ENABLED [file join $root build.out] TOMASULO_TIMING_PASS $timing {All user specified timing constraints are met}] {
  if {![file isfile $path] || [file size $path] == 0} {error "Missing verification evidence: $path"}
  set fd [open $path r]
  set text [read $fd]
  close $fd
  if {$path eq $timing} {
    if {[string first $marker $text] < 0} {error "Routed timing report did not pass"}
  } elseif {[lsearch -exact [split $text "\n"] $marker] < 0} {
    error "Missing verification marker $marker in $path"
  }
}
if {![file isfile $bit] || [file size $bit] == 0} {error "Missing Tomasulo bitstream: $bit"}
open_hw_manager
try {
  connect_hw_server -allow_non_jtag
  set targets [get_hw_targets -quiet]
  if {[llength $targets] != 1} {error "Expected exactly one JTAG target, found: $targets"}
  set target [lindex $targets 0]
  open_hw_target $target
  try {
    set devices [get_hw_devices -quiet -filter {PART =~ "xc7z010*"}]
    if {[llength $devices] != 1} {error "Expected exactly one XC7Z010, found: $devices"}
    set device [lindex $devices 0]
    current_hw_device $device
    refresh_hw_device $device
    set_property PROGRAM.FILE $bit $device
    set_property PROBES.FILE {} $device
    set_property FULL_PROBES.FILE {} $device
    program_hw_devices $device
    refresh_hw_device $device
    puts "PROGRAMMED_DEVICE=$device"
    puts "PROGRAMMED_BITSTREAM=[get_property PROGRAM.FILE $device]"
    puts "TOMASULO_FPGA_PROGRAMMED"
  } finally {
    close_hw_target
  }
} finally {
  close_hw_manager
}
