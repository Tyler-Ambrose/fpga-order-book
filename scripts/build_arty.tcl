# Non-project build of arty_top for the Arty A7-100T.
# Usage (from the project folder):
#   D:\AMD\2025.2.1\Vivado\bin\vivado.bat -mode batch -nojournal -nolog -source scripts/build_arty.tcl
# Output: build/arty_top.bit plus timing/utilization/CDC/DRC reports.
set root [file normalize [file join [file dirname [info script]] ..]]
set src  "$root/Finite State Machine.srcs"
set out  "$root/build"
file mkdir $out
set_part xc7a100tcsg324-1
read_verilog -sv [glob "$src/sources_1/new/*.sv"]
read_xdc [list "$src/constrs_arty/new/arty_a7_100.xdc"]
synth_design -top arty_top -part xc7a100tcsg324-1
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file "$out/timing.rpt"
report_utilization    -file "$out/util.rpt"
report_cdc            -file "$out/cdc.rpt"
report_drc            -file "$out/drc.rpt"
puts "WNS=[get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]"
puts "WHS=[get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]"
write_bitstream -force "$out/arty_top.bit"
