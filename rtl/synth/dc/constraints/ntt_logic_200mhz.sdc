# LOGIC BLOCK ONLY. Coefficient RAM is outside this synthesis boundary.
# ram_rdata: assumed RAM clock-to-output budget 0.5 ns relative to core_clk.
# ram_* outputs: assumed RAM input setup budget 0.5 ns.
# These are interface budgets, not measured memory-macro timing arcs.
# The memory's internal read-output register is also excluded from logic area.
# Confirmed clock target: 200 MHz. Initial synchronous interface assumptions.
create_clock -name core_clk -period 5.000 [get_ports clk]
set_clock_uncertainty -setup 0.100 [get_clocks core_clk]
set_clock_uncertainty -hold 0.050 [get_clocks core_clk]
set_clock_transition 0.100 [get_clocks core_clk]
set_operating_conditions ss_v1p08_125c

# 0.5 ns external budgets match the repository's existing DC template.
# These are bring-up assumptions, not measured board/interface constraints.
set data_inputs [remove_from_collection [all_inputs] [get_ports clk]]
set_input_delay -max 0.500 -clock core_clk $data_inputs
set_input_delay -min 0.500 -clock core_clk $data_inputs
set_output_delay -max 0.500 -clock core_clk [all_outputs]
set_output_delay -min 0.500 -clock core_clk [all_outputs]
set_input_transition 0.100 $data_inputs
set_load 0.020 [all_outputs]
# rst_n drives synchronous and asynchronous reset logic in this RTL.
# It is not blanket-false-pathed; reset-related checks remain visible.
