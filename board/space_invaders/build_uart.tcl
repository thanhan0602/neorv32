set game_image [file normalize sw/example/space_invaders/neorv32_imem_image.vhd]
if {![file isfile $game_image]} {
  error "Missing Space Invaders firmware image: $game_image (run make image first)"
}
if {![file exists build_ebaz_uart/ebaz_neorv32.xpr]} {source board/create_project.tcl}
open_project build_ebaz_uart/ebaz_neorv32.xpr
foreach image [get_files -quiet -of_objects [get_filesets sources_1] */neorv32_imem_image.vhd] {
  if {[file normalize [get_property NAME $image]] ne $game_image} {
    remove_files -fileset sources_1 $image
  }
}
if {![llength [get_files -quiet $game_image]]} {
  add_files -fileset sources_1 -norecurse $game_image
}
set image [get_files $game_image]
set_property library neorv32 $image
set_property file_type {VHDL 2008} $image
puts "SPACE_INVADERS_IMEM=$game_image"
# Projects generated before the CPU tuning profiles need the board package too.
if {![llength [get_files -quiet */ebaz_alu_config.vhd]]} {
  add_files -norecurse [file normalize board/ebaz_alu_config.vhd]
  set_property file_type {VHDL 2008} [get_files */ebaz_alu_config.vhd]
}
update_compile_order -fileset sources_1
reset_run impl_1
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set r [get_runs impl_1]
if {[get_property STATUS $r] ne "write_bitstream Complete!"} {error "implementation failed"}
open_run impl_1
report_timing_summary -file board/space_invaders/uart_timing.rpt
report_utilization -file board/space_invaders/uart_utilization.rpt
file copy -force [file join [get_property DIRECTORY $r] neorv32_platform_wrapper.bit] board/space_invaders/uart_game.bit
close_project
