set -e
cd /mnt/f/Ai/OrcSDR-FPGA
rm -rf obj_dir
verilator --cc --exe --build -O2 -Wno-fatal --top-module farrow_interp \
  rtl/farrow_interp.v tb/tb_farrow.cpp -o farrow_tb 2>&1 | tail -4
echo "=== run on real IQ (200k samples of KVAL) ==="
./obj_dir/farrow_tb /mnt/f/Ai/RSA-Sandbox/missions/atsc/takeover-20261129/kernel/kval-1s.sc16 200000