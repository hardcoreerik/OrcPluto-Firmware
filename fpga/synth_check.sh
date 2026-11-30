set -e
cd /mnt/f/Ai/OrcSDR-FPGA
echo "=== generic synthesis ==="
yosys -q -p "read_verilog rtl/farrow_interp.v; hierarchy -top farrow_interp; proc; opt; memory; opt; fsm; opt; techmap; opt; stat" 2>&1 | grep -E "Number of cells|\\\$|DFF|MUL|ADD" | head -12
echo ""
echo "=== xilinx 7-series mapping ==="
yosys -q -p "read_verilog rtl/farrow_interp.v; synth_xilinx -top farrow_interp -family xc7; stat" 2>&1 | grep -iE "DSP48|LUT|FDRE|CARRY|Number of cells" | head -14