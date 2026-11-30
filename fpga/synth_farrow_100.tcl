set part xc7z020clg400-2
read_verilog "F:/Ai/OrcSDR-FPGA/rtl/farrow_interp.v"
synth_design -top farrow_interp -part $part -retiming
# The resampler emits at most one output per clock and must produce 16.143 MS/s, so it needs
# only ~16.2 MHz of clock -- not the 250 MHz l_clk. Running it in a slower domain is an
# architectural answer, not a compromise: 100 MHz gives 16 clocks per 6.25 MS/s input sample
# for the 2.58 outputs each sample requires.
create_clock -period 10.000 -name clk_100m [get_ports clk]
opt_design
place_design
phys_opt_design -directive AggressiveExplore
route_design
report_utilization -file "F:/Ai/OrcSDR-FPGA/util100.rpt"
report_timing_summary -file "F:/Ai/OrcSDR-FPGA/timing100.rpt"
puts "DONE_MARKER"
