# Out-of-context implementation of hft_top (pipeline without board I/O) at a
# 100 MHz clock, to see how fast the order-processing logic itself can run.
# Usage: vivado -mode batch -nojournal -nolog -source scripts/fmax_hft_top.tcl
set root [file normalize [file join [file dirname [info script]] ..]]
set src  "$root/Finite State Machine.srcs"
set out  "$root/build/fmax"
file mkdir $out
read_verilog -sv [glob "$src/sources_1/new/*.sv"]
read_xdc [list "$src/constrs_1/new/TimingClosure.xdc"]
synth_design -top hft_top -part xc7a100tcsg324-1 -mode out_of_context
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file "$out/timing.rpt"
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "WNS_10NS=$wns"
puts [format "FMAX_MHZ=%.1f" [expr {1000.0 / (10.0 - $wns)}]]
report_timing -max_paths 1 -file "$out/worst_path.rpt"
