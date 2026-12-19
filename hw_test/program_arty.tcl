# Program the Arty A7-100T over JTAG.  Usage: vivado -mode batch -source program_arty.tcl -tclargs <bitfile>
set bit [lindex $argv 0]
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target [lindex [get_hw_targets] 0]
set dev [lindex [get_hw_devices xc7a100t*] 0]
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
puts "PROGRAMMED [get_property PART $dev] DONE=[get_property REGISTER.IR.BIT5_DONE $dev]"
close_hw_target
disconnect_hw_server
close_hw_manager
