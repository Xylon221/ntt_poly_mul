# Vivado out-of-context synthesis and reports for the integrated RNS top.
set root [file normalize [file join [file dirname [info script]] ../../..]]
set part xc7k325tffg900-2
if {$argc > 0} { set part [lindex $argv 0] }
set out [file join $root runs vivado_final_rns]
file mkdir $out
set fh [open [file join $root rtl/filelists/final_rns.f] r]
set rtl [split [string trim [read $fh]] "\n"]
close $fh
foreach path $rtl { read_verilog -sv [file join $root $path] }
set xdc [file join $out clock.xdc]
set fh [open $xdc w]
puts $fh {create_clock -name clk -period 5.000 [get_ports clk]}
close $fh
read_xdc $xdc
synth_design -mode out_of_context -part $part -top rns_polymul_top
report_utilization -file [file join $out utilization_synth.rpt]
report_timing_summary -file [file join $out timing_synth.rpt]
write_checkpoint -force [file join $out post_synth.dcp]
