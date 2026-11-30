"""Insert the Farrow resampler into the vendor Pluto block design.

Adapted from fishball-devit patch 0003, which inserts a custom module on the per-channel
RX interface. That patch cannot be applied here -- it targets the 2022-era vendor fork's
context -- so this performs the same six edits programmatically and idempotently.

The insertion point is between axi_ad9361 and rx_fir_decimator, on the 16-bit per-channel
wires, in the l_clk domain. That is the only full-rate, un-decimated complex stream in the
RX path, and it needs no new clock, no new reset and no AXI register space.

Vendor tree wiring being replaced (system_bd.tcl:265-270):

    ad_connect axi_ad9361/adc_valid_i0 rx_fir_decimator/valid_in_0
    ad_connect axi_ad9361/adc_enable_i0 rx_fir_decimator/enable_in_0
    ad_connect axi_ad9361/adc_data_i0 rx_fir_decimator/data_in_0
    ad_connect axi_ad9361/adc_valid_q0 rx_fir_decimator/valid_in_1
    ad_connect axi_ad9361/adc_enable_q0 rx_fir_decimator/enable_in_1
    ad_connect axi_ad9361/adc_data_q0 rx_fir_decimator/data_in_1

After insertion the I/Q pair is processed jointly (the block needs both), the single
valid_out drives both filter channels, and the enables stay static configuration lines
passed straight through.

Usage: apply_farrow.py [--revert]
"""
import os
import re
import shutil
import sys

HDL = r"F:\Ai\OrcSDR-FPGA\vendor-fw\hdl"
PROJ = os.path.join(HDL, r"projects\pluto")
BD = os.path.join(PROJ, "system_bd.tcl")
SRC = r"F:\Ai\OrcSDR-FPGA\rtl\farrow_interp.v"
DST = os.path.join(PROJ, "farrow_interp.v")
SRC_EN = r"F:\Ai\OrcSDR-FPGA\rtl\clk_en_div.v"
DST_EN = os.path.join(PROJ, "clk_en_div.v")
MARK = "# ---- OrcSDR Farrow resampler insertion ----"
BACKUP = BD + ".orcsdr-pristine"

ORIGINAL = """ad_connect axi_ad9361/adc_valid_i0 rx_fir_decimator/valid_in_0
ad_connect axi_ad9361/adc_enable_i0 rx_fir_decimator/enable_in_0
ad_connect axi_ad9361/adc_data_i0 rx_fir_decimator/data_in_0
ad_connect axi_ad9361/adc_valid_q0 rx_fir_decimator/valid_in_1
ad_connect axi_ad9361/adc_enable_q0 rx_fir_decimator/enable_in_1
ad_connect axi_ad9361/adc_data_q0 rx_fir_decimator/data_in_1"""

PATCHED = """# ---- OrcSDR Farrow resampler insertion ----
# Custom block on the per-channel RX interface, l_clk domain. Ported from the
# fishball devkit's 0003-wbfm-channelizer pattern: source lives beside system_top.v and
# is add_files'd here, because system_bd.tcl is sourced from inside adi_project_create
# and the file is not in the fileset yet at that point.
add_files -norecurse $ad_hdl_dir/projects/pluto/farrow_interp.v
add_files -norecurse $ad_hdl_dir/projects/pluto/clk_en_div.v
create_bd_cell -type module -reference farrow_interp rx_farrow
ad_connect axi_ad9361/l_clk rx_farrow/clk
ad_connect axi_ad9361/rst rx_farrow/rst
# Clock enable every 4 l_clk cycles: 16 ns per operation instead of 4 ns. The resampler
# closes timing at 100 MHz but not at l_clk 250 MHz, and it only needs about 16.2 MHz.
create_bd_cell -type module -reference clk_en_div rx_en_div
ad_connect axi_ad9361/l_clk rx_en_div/clk
ad_connect axi_ad9361/rst rx_en_div/rst
ad_connect rx_en_div/en rx_farrow/en
# Sample side: both components of RX1 feed one block, since the interpolator needs I and Q
# together and emits them in step.
ad_connect axi_ad9361/adc_valid_i0 rx_farrow/in_valid
ad_connect axi_ad9361/adc_data_i0 rx_farrow/in_i
ad_connect axi_ad9361/adc_data_q0 rx_farrow/in_q
# Filter side: one valid drives both filter channels. The enables are static
# configuration, not per-sample strobes, so they pass through unchanged below.
ad_connect rx_farrow/out_valid rx_fir_decimator/valid_in_0
ad_connect rx_farrow/out_valid rx_fir_decimator/valid_in_1
ad_connect rx_farrow/out_i rx_fir_decimator/data_in_0
ad_connect rx_farrow/out_q rx_fir_decimator/data_in_1
# ---- end OrcSDR insertion ----
ad_connect axi_ad9361/adc_enable_i0 rx_fir_decimator/enable_in_0
ad_connect axi_ad9361/adc_enable_q0 rx_fir_decimator/enable_in_1"""


def main():
    revert = "--revert" in sys.argv
    text = open(BD).read()

    if revert:
        if MARK not in text:
            print("nothing to revert")
            return
        new = re.sub(re.escape(MARK) + r".*?# ---- end OrcSDR insertion ----",
                     ORIGINAL, text, flags=re.S)
        open(BD, "w").write(new)
        if os.path.exists(DST):
            os.remove(DST)
        print("reverted system_bd.tcl and removed farrow_interp.v")
        return

    if MARK in text:
        print("already inserted; nothing to do")
        return

    if ORIGINAL not in text:
        sys.exit("original RX wiring not found verbatim -- aborting rather than guessing")

    shutil.copyfile(SRC, DST)
    shutil.copyfile(SRC_EN, DST_EN)
    # Append the multicycle constraints to the board constraint file. They must be
    # unconditional: an .xdc silently drops constructs it does not accept, including "if".
    cons = os.path.join(PROJ, "system_constr.xdc")
    xdc = open(r"F:\Ai\OrcSDR-FPGA\rtl\farrow_constraints.xdc").read()
    if "rx_farrow" not in open(cons).read():
        with open(cons, "a") as fh:
            fh.write("\n" + xdc + "\n")
    open(BD, "w").write(text.replace(ORIGINAL, PATCHED))
    print("copied %s -> %s" % (os.path.basename(SRC), os.path.basename(DST)))
    print("patched %s: 6 connections re-routed through rx_farrow" % os.path.basename(BD))
    print("revert with: python apply_farrow.py --revert")


if __name__ == "__main__":
    main()
