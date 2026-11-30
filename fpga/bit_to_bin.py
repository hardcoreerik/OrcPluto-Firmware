"""Convert a Xilinx .bit to the byte-swapped .bin the Zynq fpga-manager requires.

zynq_fpga_has_sync() in drivers/fpga/zynq-fpga.c expects the stream to begin with
66 55 99 AA: the 32-bit sync word 0xAA995566 with every 32-bit quantity byte-reversed.
A .bit still carries its ASCII header, so it is rejected outright.

Method: find the sync word in the .bit payload, take everything from there, and reverse
each 4-byte word. Verify the result starts with 66 55 99 AA.
"""
import sys

src = r"F:\Ai\OrcSDR-FPGA\vendor-fw\hdl\projects\pluto\pluto.runs\impl_1\system_top.bit"
dst = r"F:\Ai\OrcSDR-FPGA\farrow_system_top.bin"

data = bytearray(open(src, "rb").read())
sync = bytes([0xAA, 0x99, 0x55, 0x66])
off = data.find(sync)
if off < 0:
    sys.exit("no sync word found - not a valid .bit")

payload = data[off:]
payload = payload[: len(payload) - (len(payload) % 4)]

out = bytearray(len(payload))
for i in range(0, len(payload), 4):
    out[i:i+4] = payload[i:i+4][::-1]

open(dst, "wb").write(out)
print("source   ", src, len(data), "bytes")
print("sync at  ", off)
print("payload  ", len(payload), "bytes")
print("wrote    ", dst, len(out), "bytes")
print("first 4  ", " ".join("%02x" % b for b in out[:4]))
print("valid    ", out[:4] == bytes([0x66, 0x55, 0x99, 0xAA]))