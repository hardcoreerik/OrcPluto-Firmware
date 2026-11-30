## ---- OrcSDR Farrow multicycle paths ----
## Appended to the vendor tree's projects/pluto/system_constr.xdc by the integration step.
##
## The resampler is gated by a clock enable every 4 l_clk cycles, so its datapath has 16 ns
## to settle rather than 4 ns. Without this exception the timing engine analyses it at the
## full clock rate and reports failures that do not exist in operation.
##
## Written as single unconditional commands on purpose: an .xdc is a restricted Tcl dialect
## and silently drops constructs it does not accept, including "if". A guarded version of
## this block produced no diagnostic and no effect across two builds.
set_multicycle_path 4 -setup -to [get_cells -hierarchical -quiet -filter {NAME =~ *rx_farrow*}]
set_multicycle_path 4 -setup -to [get_cells -hierarchical -quiet -filter {NAME =~ *rx_en_div*}]
set_multicycle_path 3 -hold  -to [get_cells -hierarchical -quiet -filter {NAME =~ *rx_farrow*}]
set_multicycle_path 3 -hold  -to [get_cells -hierarchical -quiet -filter {NAME =~ *rx_en_div*}]
