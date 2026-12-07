set N          8192
set WIDTH      64
set LOGN       13
set part_name  "xc7k325tffg900-2"
set clk_period 5.000
set enable_2n_storage 1
set enable_activity_gating 1
set enable_mm_sharing 1
set place_directive "Explore"
set enable_r24_forward 1
set use_stored_twiddle 0
set twiddle_rom_file ""
set share_tfg_mm 0

if {$argc >= 1} { set N          [lindex $argv 0] }
if {$argc >= 2} { set WIDTH      [lindex $argv 1] }
if {$argc >= 3} { set LOGN       [lindex $argv 2] }
if {$argc >= 4} { set part_name  [lindex $argv 3] }
if {$argc >= 5} { set clk_period [lindex $argv 4] }
if {$argc >= 6} { set enable_2n_storage [lindex $argv 5] }
if {$argc >= 7} { set enable_activity_gating [lindex $argv 6] }
if {$argc >= 8} { set enable_mm_sharing [lindex $argv 7] }
if {$argc >= 9} { set place_directive [lindex $argv 8] }
if {$argc >= 10} { set enable_r24_forward [lindex $argv 9] }
if {$argc >= 11} { set use_stored_twiddle [lindex $argv 10] }
if {$argc >= 12} { set twiddle_rom_file [file normalize [lindex $argv 11]] }
if {$argc >= 13} { set share_tfg_mm [lindex $argv 12] }

# Vivado 2019.2's parallel synthesis helper is unreliable in the current
# Windows/WSL setup. A fixed single-thread synthesis flow is also preferable
# for repeatable ablation comparisons.
set_param general.maxThreads 1

set script_dir [file dirname [file normalize [info script]]]
set repo       [file normalize [file join $script_dir ../../..]]
set config_tag "2n${enable_2n_storage}_gate${enable_activity_gating}_share${enable_mm_sharing}_r24${enable_r24_forward}_rom${use_stored_twiddle}_tfgshare${share_tfg_mm}_place${place_directive}"
set out_dir    [file join $repo runs impl_200m_N${N}_W${WIDTH}_${config_tag}]
file mkdir $out_dir

set sources [list \
    [file join $repo rtl/src/core/wide_mult_pipe.v] \
    [file join $repo rtl/src/core/mont_mult.v] \
    [file join $repo rtl/src/core/mont_butterfly.v] \
    [file join $repo rtl/src/core/mont_butterfly_shared.v] \
    [file join $repo rtl/src/core/mont_twiddle_gen.v] \
    [file join $repo rtl/src/core/mont_twiddle_gen_shared.v] \
    [file join $repo rtl/src/core/stored_twiddle_provider.v] \
    [file join $repo rtl/src/ntt/mont_ntt_top_tfg_r24.v] \
]

read_verilog -sv $sources
set generic_args "N=$N WIDTH=$WIDTH LOGN=$LOGN ENABLE_2N_STORAGE=$enable_2n_storage ENABLE_ACTIVITY_GATING=$enable_activity_gating ENABLE_MM_SHARING=$enable_mm_sharing ENABLE_R24_FORWARD=$enable_r24_forward USE_STORED_TWIDDLE=$use_stored_twiddle SHARE_TFG_MM=$share_tfg_mm"
if {$use_stored_twiddle != 0} {
    if {$twiddle_rom_file eq ""} {
        error "TWIDDLE_ROM_FILE is required for the stored-twiddle baseline"
    }
    append generic_args " TWIDDLE_ROM_FILE=$twiddle_rom_file"
}
synth_design -top mont_ntt_top_tfg_r24 -part $part_name \
    -generic $generic_args \
    -mode out_of_context \
    -flatten_hierarchy rebuilt \
    -directive PerformanceOptimized
create_clock -period $clk_period -name clk [get_ports clk]
write_checkpoint -force [file join $out_dir post_synth.dcp]
report_utilization -file [file join $out_dir utilization_synth.rpt]
report_timing_summary -delay_type max -max_paths 20 \
    -file [file join $out_dir timing_synth.rpt]

opt_design -directive Explore
place_design -directive $place_directive
phys_opt_design -directive AggressiveExplore
write_checkpoint -force [file join $out_dir post_place.dcp]
report_timing_summary -delay_type max -max_paths 20 \
    -file [file join $out_dir timing_place.rpt]

route_design -directive Explore
phys_opt_design -directive AggressiveExplore
write_checkpoint -force [file join $out_dir post_route.dcp]
report_utilization -file [file join $out_dir utilization_route.rpt]
report_timing_summary -delay_type min_max -max_paths 50 \
    -file [file join $out_dir timing_route.rpt]
report_clock_utilization -file [file join $out_dir clock_utilization.rpt]

catch { set_operating_conditions -ambient_temp 25.0 }
catch { set_operating_conditions -airflow 250 }
report_power -file [file join $out_dir power_route.rpt]

set worst_path [get_timing_paths -delay_type max -max_paths 1]
set wns [get_property SLACK $worst_path]
puts "IMPLEMENTATION_DONE N=$N WIDTH=$WIDTH PERIOD=$clk_period CONFIG=$config_tag PLACE=$place_directive WNS=$wns"
