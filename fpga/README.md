# OrcSDR FPGA — Zynq-7020 programmable logic for the FISH Ball PlutoSDR

Custom PL blocks for the Pluto clone's Zynq-7020, aimed at moving ATSC demodulation out of
the ARM cores.

## Hardware facts, verified

| Item | Value | How established |
|---|---|---|
| Board | FISH Ball PlutoSDR Rev.A (Z7020/AD9361) | `/proc/device-tree/model` |
| Part | **xc7z020clg400-2** | devkit `import_xsa.sh` guard; `docs/hardware.md` U1 |
| `l_clk` | 250 MHz (4.000 ns) | vendor `system_constr.xdc` |
| Stock design usage | LUT 11896, DSP 72, BRAM 2 | factory XSA `system.hwh` |
| Budget left | ~41k LUT, **148 DSP** | XC7Z020 total minus stock |

## The board's HDL tree is NOT upstream ADI `hdl`

Upstream ADI `pluto` targets the original ADALM-Pluto: `clg225`, 16-bit DDR, CMOS AD9361
bus, `ADC_INIT_DELAY 21`. This board is `clg400`, 32-bit DDR, **LVDS**, delay 30. A build
from the upstream tree configures the wrong pads *without raising an error*.

The correct tree is the vendor fork `Xiaozhang-code-cloud/Fish-Wan-plutosdr-fw-7020-SDR`
at commit `95aad369` (what the devkit's `fetch_common.sh` pins). Its
`hdl/projects/pluto/system_constr.xdc` has 57 `PACKAGE_PIN`s, LVDS `rx_clk_in_p` at U18,
`create_clock -period 4.000`.

Note: a full checkout fails on Windows (reserved names like `aux.c` in the Linux tree).
Either use WSL, or read files from the object store, or check out only `hdl/`.

## What is built so far

**`rtl/farrow_interp.v` — Farrow cubic resampler.** Replaces a 32-phase × 24-tap polyphase
bank with a 4-tap interpolator, roughly 6× less arithmetic. ATSC 6.25 MS/s → 16.143 MS/s
(2.5829:1).

- Output-driven phase accumulation, so `mu` stays inside one sample period. An
  input-driven version let `mu` exceed 65536 and silently duplicated outputs.
- Q30 coefficients. In Q16 the per-term truncation put `c1` ~5% off at mid-interval and
  capped SNDR near 17 dB.
- **Verified:** 516,622 outputs vs 516,622 reference; max error 1.00 LSB, RMS 0.58 LSB,
  **SNDR 67.3 dB**, against a clock-accurate float reference on real KVAL IQ.
- **Synthesises** for Xilinx 7-series: **31 DSP48E1**, ~750 LUT, 243 FF (Yosys).

Not yet: Vivado synthesis, timing closure at 250 MHz, or any board build.

## Tools

Simulation needs no Vivado (which is licence-blocked on this machine):

    wsl -d Ubuntu -e bash build_sim.sh      # Verilator, real IQ, prints SNDR
    wsl -d Ubuntu -e bash synth_check.sh    # Yosys -> Xilinx 7-series resources

Build for the board needs Vivado **2022.2** ML Standard (free, no licence file for a
7-series part) plus the vendor tree.

## Integration

`apply_farrow.py` inserts the block into the vendor tree on the per-channel RX interface:
`axi_ad9361/adc_data_i0|q0` + `adc_valid_i0` → block → `rx_fir_decimator/data_in_0|1`,
`l_clk` domain, `axi_ad9361/rst`. Ported from the devkit's `0003-wbfm-channelizer` pattern.

Apply with `python apply_farrow.py`; revert with `git checkout` **in the vendor tree**, not
the script's `--revert` (the regex revert is not byte-exact).

## Baseline to compare against

`F:\Ai\PlutoSDR\firmware-v2.3\` holds the factory image: `system_top.xsa`
(sha256 `47f8310…f7e0b`, matches the devkit pin), `BOOT.bin`, `uImage`, devicetree, rootfs.
Flash backups of the device itself are in `F:\Ai\OrcSDR-data\pluto-backup\` and
`C:\pluto-firmware-backup\`, hashes verified against the device.

## Integration: how the resampler reaches `l_clk` (added round 32)

The kernel closes timing at **100 MHz** (WNS +3.282 ns, zero failing endpoints, 164 LUT /
581 FF / 11 DSP). It does *not* need the board's 250 MHz `l_clk`: it emits at most one output
per clock and must produce 16.143 MS/s, so ~16.2 MHz is the real requirement.

At 100 MHz that is 16 clocks per 6.25 MS/s input sample to produce the 2.58 outputs each
sample needs — six times margin.

### The integration pattern: clock enable, not a clock domain

Do **not** build an asynchronous FIFO. Run the kernel on `l_clk` itself and gate its registers
with a **clock enable** that pulses every N cycles:

```
assign en = (div_count == 0);        // N = 4 or 5
always @(posedge l_clk) if (en) div_count <= N-1; else div_count <= div_count - 1;
```

With `N = 4` the logic has 4 x 4.000 ns = 16 ns to settle instead of 4 ns, and the measured
critical path (about 5.2 ns, since 100 MHz closed with 10 ns) fits with large margin. This is a
multi-cycle path, and it needs no CDC, no FIFO and no second clock.

The waveform plumbing is then trivial: `adc_valid_i0` becomes the kernel's `in_valid`, and
`out_valid` drives `rx_fir_decimator/valid_in_0|1` exactly as `apply_farrow.py` already wires.

### Why this matters

Four rounds were spent trying to close 250 MHz by making the logic shallower: -16.744 ns
improved to -1.058 ns across five attempts, and never closed. The last nanosecond dissolved
when the question changed from "how do I make this faster?" to "what clock does this actually
need?". 250 MHz was inherited from the bus, not from the arithmetic.

Recorded so it is not relearned.
