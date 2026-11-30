set part xc7z020clg400-2
read_verilog "F:/Ai/OrcSDR-FPGA/rtl/farrow_interp.v"
synth_design -top farrow_interp -part $part -retiming
create_clock -period 4.000 -name l_clk [get_ports clk]
opt_design
place_design
phys_opt_design -directive AggressiveExplore
route_design
report_utilization -file "F:/Ai/OrcSDR-FPGA/util.rpt"
report_timing_summary -file "F:/Ai/OrcSDR-FPGA/timing.rpt"
puts "DONE_MARKER"
