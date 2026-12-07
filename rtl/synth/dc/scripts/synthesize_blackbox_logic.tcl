# Historical single-modulus DC view with an external coefficient RAM.
proc run_full_ntt_synthesis {} {
    set root $::env(NTT_DC_PROJECT)
    set run $::env(NTT_DC_RUN)
    set top mont_ntt_top_tfg_r24_logic
    set db [file normalize $::env(NTT_DC_TARGET_DB)]
    if {![file isfile $db]} { error "Set NTT_DC_TARGET_DB to the licensed target library" }
    foreach directory {work reports netlist checkpoints} {
        file mkdir [file join $run $directory]
    }
    define_design_lib WORK -path [file join $run work]
    set_app_var search_path [concat [get_app_var search_path] [list [file dirname $db]]]
    set_app_var target_library [list $db]
    set_app_var synthetic_library [list dw_foundation.sldb]
    set_app_var link_library [list * $db dw_foundation.sldb]
    set_app_var verilogout_no_tri true
    set_host_options -max_cores 4
    set_svf [file join $run netlist ${top}.svf]

    set rtl {}
    foreach name {
        rtl/src/core/wide_mult_pipe.v
        rtl/src/core/mont_mult.v
        rtl/src/core/mont_butterfly.v
        rtl/src/core/mont_butterfly_shared.v
        rtl/src/core/mont_twiddle_gen.v
        rtl/src/core/mont_twiddle_gen_shared.v
        rtl/src/core/stored_twiddle_provider.v
        rtl/synth/dc/blackbox_rtl/mont_ntt_top_tfg_r24_logic.v
    } { lappend rtl [file join $root $name] }
    puts "NTT_PHASE ANALYZE"
    if {![analyze -format sverilog -define SYNTHESIS -library WORK $rtl]} {
        error "RTL analysis failed"
    }
    puts "NTT_PHASE ELABORATE_LOGIC_ONLY_DEFAULT_N8192_W64"
    # No overrides: every parameter retains the user's original default value.
    elaborate $top -library WORK
    if {[sizeof_collection [get_designs -quiet $top]] != 1} { error "Elaboration failed" }
    current_design $top
    if {![link]} { error "Link failed; unresolved modules or libraries remain" }
    uniquify
    redirect [file join $run reports check_design_before.rpt] { check_design }
    if {![check_design]} { error "Design check failed before mapping" }
    redirect [file join $run reports resources_before.rpt] { report_resources -hierarchy }
    source [file join $root rtl/synth/dc/constraints ntt_logic_200mhz.sdc]
    set_fix_multiple_port_nets -all -buffer_constants
    redirect [file join $run reports units.rpt] { report_units }
    write -format ddc -hierarchy -output [file join $run checkpoints elaborated.ddc]
    write_sdc [file join $run checkpoints elaborated.sdc]

    puts "NTT_PHASE COMPILE_ULTRA_LOGIC_ONLY"
    if {![compile_ultra -no_autoungroup]} { error "compile_ultra failed" }
    change_names -rules verilog -hierarchy
    redirect [file join $run reports check_design_after.rpt] { check_design }
    if {![check_design]} { error "Design check failed after mapping" }
    set unmapped [get_cells -hierarchical -quiet -filter "is_unmapped == true"]
    if {[sizeof_collection $unmapped] != 0} { error "Unmapped cells remain" }

    puts "NTT_PHASE WRITE_MAPPED_NETLIST"
    write -format verilog -hierarchy -output [file join $run netlist ${top}_mapped.v]
    write -format ddc -hierarchy -output [file join $run netlist ${top}_mapped.ddc]
    write_sdc [file join $run netlist ${top}.sdc]
    write_sdf [file join $run netlist ${top}.sdf]
    set_svf -off

    puts "NTT_PHASE REPORTS"
    redirect [file join $run reports area.rpt] { report_area -hierarchy }
    redirect [file join $run reports timing_setup.rpt] {
        report_timing -delay_type max -max_paths 50 -significant_digits 4 -input_pins -nets -transition_time -capacitance
    }
    redirect [file join $run reports timing_hold.rpt] {
        report_timing -delay_type min -max_paths 50 -significant_digits 4 -input_pins -nets -transition_time -capacitance
    }
    redirect [file join $run reports constraints.rpt] { report_constraint -all_violators }
    redirect [file join $run reports qor.rpt] { report_qor }
    redirect [file join $run reports check_timing.rpt] { check_timing }
    redirect [file join $run reports clocks.rpt] { report_clock }
    redirect [file join $run reports references.rpt] { report_reference -hierarchy }
    redirect [file join $run reports power_vectorless.rpt] { report_power }
    redirect [file join $run reports ram_boundary_setup.rpt] {
        report_timing -delay_type max -max_paths 20 -significant_digits 4 -from [get_ports ram_rdata*]
        report_timing -delay_type max -max_paths 20 -significant_digits 4 -to [get_ports {ram_we ram_waddr* ram_wdata* ram_re ram_raddr*}]
    }
    set count_file [open [file join $run reports sequential_counts.txt] w]
    puts $count_file "sequential_cells=[sizeof_collection [all_registers]]"
    puts $count_file "level_sensitive_cells=[sizeof_collection [all_registers -level_sensitive]]"
    close $count_file
    set complete [open [file join $run SYNTHESIS_COMPLETED] w]
    puts $complete "top=$top"
    puts $complete "parameter_overrides=none"
    puts $complete "memory_implementation=external_synchronous_ram_blackbox"
    puts $complete "coefficient_memory_bits_excluded=1048576"
    puts $complete "ram_boundary_input_delay_ns=0.5"
    puts $complete "ram_boundary_output_delay_ns=0.5"
    puts $complete "clock_period_ns=5.000"
    puts $complete "mapping_complete=1"
    puts $complete "timing_pass_requires_report_review=1"
    close $complete
    puts "NTT_SYNTHESIS_COMPLETED $run"
}

if {[catch {run_full_ntt_synthesis} message]} {
    puts stderr "Error: $message"
    if {[info exists ::errorInfo]} { puts stderr $::errorInfo }
    set failure [open [file join $::env(NTT_DC_RUN) SYNTHESIS_FAILED] w]
    puts $failure $message
    close $failure
    exit 1
}
exit 0
