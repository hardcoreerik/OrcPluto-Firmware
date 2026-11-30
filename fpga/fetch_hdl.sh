set -e
cd /mnt/f/Ai/OrcSDR-FPGA
rm -rf /tmp/vfw
git clone -q --depth 1 --no-checkout https://github.com/Xiaozhang-code-cloud/Fish-Wan-plutosdr-fw-7020-SDR.git /tmp/vfw
cd /tmp/vfw
git sparse-checkout init --cone
git sparse-checkout set hdl
git checkout -q
echo "hdl files: $(find hdl -type f | wc -l)"
rm -rf /mnt/f/Ai/OrcSDR-FPGA/vendor-fw/hdl
mkdir -p /mnt/f/Ai/OrcSDR-FPGA/vendor-fw
cp -r hdl /mnt/f/Ai/OrcSDR-FPGA/vendor-fw/
echo "copied"