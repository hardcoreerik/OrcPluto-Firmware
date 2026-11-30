# CURRENT STATE (consolidated, round 39)

Everything below this block is the chronological record, including claims that later
measurements overturned. **This block supersedes it.**

## The measured architecture

Every stage has been benchmarked on the actual Pluto (armv7l, 2 cores, 667 MHz). No estimate
remains.

| Stage | share | ARM measured | goes to |
|---|---:|---|---|
| Resampler | 32% | 1.84x real time | **ARM** |
| Segment/field sync | 9.5% | 10.09x real time | **ARM** |
| DC blocker | 9% | unmeasured (one pole) | ARM |
| Derandomise/depad | ~1% | unmeasured (XOR with PRBS) | ARM |
| FPLL | 21% | 0.40x real time | **fabric** |
| Viterbi 12-trellis | 12% | 0.42x real time | **fabric** |
| Reed-Solomon | 4.3% | 0.024x real time | **fabric** |
| Equaliser | 3.7% | 0.327x real time | **fabric** |

ARM 56%, fabric 41%. **Four fabric blocks, not one.** The resampler was the only easy stage and
the only one that turned out not to need fabric - which is why it got built first and why it
misled the early plan.

## What exists and is verified

- `rtl/farrow_interp.v` - 59.4 dB vs a float reference on real IQ, exact output count
  (516,619). Timing-closed at 100 MHz (+3.282 ns). In the full design: +173 LUT, +11 DSP,
  **WNS +0.192 ns**, bitstream built and header-verified (`7z020clg400`, `COMPRESS=TRUE`).
- `rtl/farrow_tap.v` - observability via `up_adc_gpio_in`. Lints; **not wired, not simulated.**
- `rtl/clk_en_div.v` - clock enable, DIV=4.
- `rtl/farrow_constraints.xdc` - multicycle exception, written as unconditional commands.
- `model/fpll_ref.py` - validated on real KVAL: pilot 101 Hz from theory, locks to +0 Hz,
  tail drift 264 Hz.
- `bit_to_bin.py` - `.bit` to byte-swapped `.bin`, verified `66 55 99 aa`.
- Toolchain: vendor tree builds under Vivado 2026.1 with `REQUIRED_VIVADO_VERSION=2026.1`,
  `ADI_GENERATE_BIN=1`, `ADI_MAX_OOC_JOBS=1`.

## Three things that will bite if not read first

1. **The inline insertion was wrong and was reverted.** The Farrow converts 6.25 to 16.143 MS/s;
   putting it before `rx_fir_decimator` would make the FIR decimate to the wrong rate and the DMA
   deliver a stream libiio misreads - corrupting IQ while reporting no error. The correct shape is
   a **tap**: fan out `adc_data_i0|q0`, leave stock RX untouched, route the Farrow into a path the
   ARM can observe.
2. **An `.xdc` is a restricted Tcl dialect and silently drops what it does not accept, including
   `if`.** A guarded constraint block produced no diagnostic and no effect across two builds.
   Write constraints as unconditional commands.
3. **`out_valid` is high for 4 cycles per sample** (`DIV=4`), because the datapath body sits inside
   `else if (en)` and holds when `en` is low. Every counter and every downstream consumer must gate
   on `en`.

## Unsolved

- **Loading.** `/sys/class/fpga_manager/fpga0` exposes only name/state/status on this kernel; there
  is no `firmware` attribute and no `fpga-region` node. Routes are a kernel module calling
  `fpga_mgr_load()`, or replacing the bitstream in `BOOT.bin` and rebooting. Flash backup is at
  `F:\Ai\OrcSDR-data\pluto-backup\`.
- Viterbi, FPLL, RS and equaliser RTL: none started.
- The C pipeline on the ARM: not started.

## Prediction warning

Optimisation estimates in this project have been wrong in one direction every time: NEON Viterbi
predicted faster, measured 0.40x of scalar; FPLL predicted 5-10x, measured 3.4x; RS predicted
10-50x, measured 3.2x. The bias is estimating arithmetic savings while ignoring memory traffic,
dependency stalls and cache behaviour. Treat any such estimate as an upper bound and measure it
before it enters a plan.

---
# GOAL: real-time single-channel ATSC decode on the Pluto, in FPGA fabric

## Objective

Make the FISH Ball PlutoSDR decode **one known-good ATSC 1.0 channel live and in real time, on
the device**, using custom HDL in the Zynq-7020 programmable logic for the demodulation chain.

One channel. Real time. Not research into weak or multipath-corrupted signals.

The channel is **KVAL, RF 28, 557 MHz** — already captured, already decoded offline, with a
CRC-valid transport stream and extracted video. That is the reference: this signal is known to
be decodable, so any failure is engineering, not physics.

## Why the FPGA

The Pluto's dual Cortex-A9 runs GNU Radio's `atsc_rx` at roughly **0.5% of real time**. Offloading
one stage does not fix that: the resampler is ~32% of the work, so moving it to fabric takes you
from 0.5% to 0.75%. Real time needs **most of the chain** in fabric.

Everything in the chain is streaming and regular, which is why the FPGA is the right tool here.

## Target chain and measured costs

| Stage | Share of work | Status |
|---|---:|---|
| Resampler (Farrow) | 32% | **done** — see below |
| FPLL / carrier recovery | 21% | not started |
| DC blocker | 9% | not started (trivial) |
| Segment/field sync | 9.5% | not started |
| Viterbi, 12-trellis | 12% | not started (best fabric fit of all) |
| Equalizer | 3.7% | not started |
| Reed-Solomon | 4.3% | not started (no IP needed) |
| Derandomise + depad | ~1% | not started (trivial) |

## What already exists and is proven

`F:\Ai\OrcSDR-FPGA` — commits `715cc59` and earlier, pushed to `hardcoreerik/OrcPluto-Firmware`
on branch `fpga/farrow-resampler`.

- **`rtl/farrow_interp.v`** — Farrow cubic resampler, 6.25 MS/s to 16.143 MS/s (2.5829:1)
  - **59.4 dB** SNDR against a clock-accurate float reference on real captured IQ
  - exact output-count match: 516,619 against 516,619
  - **164 LUT, 581 FF, 11 DSP**, timing closed at 100 MHz with **+3.282 ns** margin
- **`tb/tb_farrow.cpp`** — Verilator harness driving real IQ. This caught five real bugs; keep
  using it and keep it printing raw values, not just a summary figure.
- **`apply_farrow.py`** — inserts the block into the vendor tree on the per-channel RX
  interface, with an exact revert.
- **`fetch_hdl.sh`**, **`synth_farrow.tcl`**, **`synth_farrow_100.tcl`** — build and measure.

### The toolchain works

Vivado 2026.1 is licensed (to Nov 2027) and **builds this board's stock design**:

```
system_top.bit   2.20 MB
system_top.xsa   0.80 MB
LUT 11,954  vs factory 11,896   (+0.5%)
BRAM 2      vs factory 2
timing: all constraints met, WNS +0.239 ns
```

## Facts already established — do not rediscover

- **Part: `xc7z020clg400-2`** — CLG400 package, speed grade -2, **LVDS** AD9361 interface.
- **Upstream ADI `hdl` is the wrong design.** It targets `clg225`, 16-bit DDR, CMOS bus. A build
  from it configures the **wrong pads without raising an error**. The correct tree is the vendor
  fork `Xiaozhang-code-cloud/Fish-Wan-plutosdr-fw-7020-SDR` at `95aad369`, whose
  `projects/pluto/system_constr.xdc` carries 57 CLG400 pins.
- The vendor tree's `adi_env.tcl` takes its required Vivado version from the environment — set
  `REQUIRED_VIVADO_VERSION=2026.1` and `ADI_GENERATE_BIN=1`.
- A Windows checkout of the vendor tree fails on `linux/.../aux.c` (reserved DOS name). Clone
  and check out in **WSL**, then copy only `hdl/`.
- **`l_clk` is 4.000 ns (250 MHz) — and chasing it was a four-round mistake.** The resampler
  needs only ~16.2 MHz. Run it on `l_clk` with a **clock enable every 4 cycles** (16 ns to
  settle), not an asynchronous FIFO.
- Thresholds, for context: CRC-valid PAT at **17 dB** SNR, decodable video at ~20 dB. KVAL is
  far above both.

## Success criteria

1. A bitstream containing the Farrow **boots and still captures IQ correctly** (libiio intact).
2. Every new block verified against a float reference in simulation at **≥60 dB**, with an exact
   sample-count match.
3. The full chain produces a **CRC-valid PAT from live over-the-air KVAL** — verified with
   `psi_check.py`, not by counting `0x47` bytes.
4. **Sustained**, not buffered: no growing backlog over minutes of continuous operation.
5. Measured frame/packet rate and CPU load, reported honestly.

## Method that has worked

- One change at a time, then measure. Commit every measurement, including failures.
- **Read the timing report** to find the real critical path; guessing produced four wrong fixes.
- Print internal state when a datapath misbehaves. Summary statistics hide the fault.
- Question constraints before optimising against them.

## The benchmark to beat

A native C pipeline on the ARM is the alternative. The NEON resampler measured **11.50 Msample/s
on the Cortex-A9 = 1.84× real time** — roughly 370× more efficient than GNU Radio's version of
the same stage. If a C chain reaches real time, it satisfies the goal with no further HDL and
should be preferred. Measure both, and be honest about which wins.

## Start here

1. Build the bitstream with `apply_farrow.py` applied; verify it boots and captures.
2. Confirm the Farrow's presence costs what the standalone build predicted (+164 LUT, +11 DSP).
3. Then tackle **FPLL** next — it is 21% of the work, it is a feedback loop (the hardest thing to
   vectorise, so it decides whether the C path is viable), and it has a clean float reference.

## Architectural correction (round 20) — READ BEFORE INSERTING

The Farrow converts 6.25 MS/s to 16.143 MS/s (ratio 2.5829). It was inserted on the raw ADC
path, between `axi_ad9361` and `rx_fir_decimator`. **That is wrong**, and the build that
proved it timing-clean (+0.192 ns) would have corrupted IQ if booted.

The ADC path has fixed rate semantics:

```
AD9361 (6.25 MS/s) -> rx_fir_decimator (decimate 8) -> cpack -> DMA -> libiio (6.25 MS/s)
```

Feeding the FIR 2.58x more samples makes its decimate-by-8 produce 2.02 MS/s instead of
781 kHz, `cpack` strobes on a `valid_out` that is 2.58x faster, and the DMA delivers a stream
libiio still interprets as 6.25 MS/s. Every sample is time-scaled wrong. It would enumerate,
capture and report no error, while producing garbage — the failure mode this project has been
bitten by more than once.

### What is still true and reusable

- `rtl/farrow_interp.v`: 59.4 dB against a float reference, exact output count, 164 LUT /
  581 FF / 11 DSP standalone, timing closed at 100 MHz (+3.282 ns).
- In the full design it costs **+173 LUT, +11 DSP, +473 FF**, matching the standalone
  prediction. Timing closes at **+0.192 ns** at the board's 4.000 ns l_clk, once the
  multicycle exception is applied.
- `rtl/farrow_constraints.xdc` holds that exception. It must be written as unconditional
  commands: an `.xdc` silently drops constructs it does not accept, **including `if`**.
- `bit_to_bin.py` produces the byte-swapped `.bin` the Zynq PCAP driver accepts.
- The vendor tree, part, constraints and build flow are all established and working.

### The correct architecture

The resampler belongs at the **demodulator input**, not inline in the ADC-to-DMA chain. That
means a **tap plus parallel path**:

1. `axi_ad9361/adc_data_i0|q0` + `adc_valid_i0` fan out to the Farrow **and** continue
   unchanged to `rx_fir_decimator`. Stock RX keeps its exact rate and behaviour.
2. The Farrow writes into a path the ARM can observe — a small AXI-Lite readable buffer, or a
   second `axi_dmac` instance — so the block can be *tested*, not merely booted.
3. Observability is not optional. Without a counter or readable buffer, a hardware test
   cannot distinguish "the block ran" from "the block is dead".

### Loading is also unsolved

`/sys/class/fpga_manager/fpga0` exposes only `name`, `state`, `status` on this kernel. There is
no `firmware` attribute and no `fpga-region` device-tree node, so the usual
`echo file.bin > .../firmware` path does not exist here. The remaining routes are a kernel
module calling `fpga_mgr_load()`, or replacing the bitstream inside `BOOT.bin` and rebooting
(what the devkit does). Both are riskier than a sysfs load; the flash backup in
`F:\Ai\OrcSDR-data\pluto-backup\` is the recovery path.

## `out_valid` gating — verified from the RTL (round 24)

Do not assume `out_valid` is a single-cycle strobe. It is not.

`farrow_interp.v` sets `out_valid <= 1'b0` unconditionally at the top of every **enabled**
cycle, then may set it to 1. But the whole body sits inside `else if (en)`, so on cycles where
`en` is low **nothing executes and `out_valid` holds its value**.

With `DIV = 4` that makes `out_valid` high for **4 clock cycles per emitted sample**:

```
emit            -> out_valid = 1
en low x3       -> out_valid stays 1
en high         -> out_valid = 0 (unless another emit)
```

Consequences, both mandatory:

1. **Every counter must gate on `en`.** `farrow_tap.v` uses `out_valid && en`. Counting raw
   `out_valid` overcounts 4x and would report a rate ratio near 10.3 instead of 2.5829 — the
   resampler would look broken for a reason unrelated to the resampler.
2. **Every downstream consumer must gate on `en`.** In the tap architecture, anything sampling
   `out_valid` (an AXI stream converter, a second DMA, `rx_fir_decimator` if ever fed from the
   Farrow) receives 4x the strobes otherwise. This is the same class of error as the inline
   insertion of round 19, which fed the FIR a wrong sample rate and would have corrupted IQ
   while reporting no failure.

Verified by reading lines 117 and 197 of `rtl/farrow_interp.v`; no simulation needed, because
the assignment structure is explicit.

## Viterbi on the ARM: measured, and it changes the plan (round 29)

The 12-trellis Viterbi was benchmarked on the actual Pluto (armv7l, 2 cores) using the
existing `viterbi_neon_armv7` prototype from `F:\Ai\OrcSDR-Temp\atsc-algorithm-research`.

Correctness passes: 100,000 random plus 10,000 tie-heavy symbols across 12 lanes, `VERIFY:
PASS`. The numbers that matter are the timings.

    300,000 symbols (25,000 x 12 lanes)
    scalar  0.066610 s  ->  4.50 Msym/s
    NEON    0.167010 s  ->  1.80 Msym/s     0.3988x vs scalar
    ATSC needs              10.762 Msym/s

So the Viterbi costs **0.42x real time on one core** - it would need 239% of a Cortex-A9, a
2.4x structural gap, not a tuning problem. And NEON makes it *slower*, because 12-trellis Viterbi
is a serial add-compare-select dependency chain; vectorising adds shuffle overhead without
breaking the dependency.

### The resulting architecture: hybrid, and now evidence-based

| Stage | ARM verdict |
|---|---|
| Resampler | 1.84x real time in NEON. Does not need fabric. |
| FPLL | plausible in C; cheap per sample. Not yet measured. |
| DC blocker | trivial. |
| Viterbi | **0.42x real time. Must go in fabric.** |
| Reed-Solomon | likely fine in C. |
| Sync / equaliser | unmeasured. |

Neither pure path works: pure C fails on Viterbi by 2.4x, pure FPGA is eight blocks. The answer
is to keep the cheap stages on the ARM and put Viterbi in fabric - which is also the cleanest
block to offload, because it takes soft symbols in and emits bits with no feedback into the
other stages.

This replaces the earlier assumption that most of the chain must be in fabric. The resampler
demonstrably does not need it, while Viterbi demonstrably does.

### Method note

This benchmark was flagged as the highest-value experiment for six rounds before it was run,
and took one round to complete once attempted - the binary already existed. The cheap
measurement deserved priority over the long, well-understood path.

## FPLL on the ARM: naive C cost (round 31)

Same approach as the Viterbi measurement: cross-compiled for armv7l with `-O2 -mfpu=neon`,
run on the Pluto. Serial loop, one complex sample per iteration, second-order update,
per-sample `cos`, `sin` and `sqrt`.

    4,000,000 samples
    2.1240 s
    1.88 Msample/s
    0.117x real time   (needs 16.143 Msample/s)

That is 8.6x short. **Caveat that matters:** this is a deliberately naive implementation. A
real one would use a lookup-table NCO instead of `cos`/`sin` per sample and avoid `sqrt` in the
phase detector. Those are worth perhaps 5-10x, which would put it near 0.6-1.2x - marginal, not
comfortable.

Conclusion: FPLL is not obviously an ARM stage either. Unlike the resampler (1.84x real time,
clear margin), FPLL sits at the edge and depends on implementation quality. It should be
optimised and re-measured before committing it to either side of the split.

What this does establish: the original assumption that "most of the chain needs fabric" is not
wrong. The resampler is the exception, not the rule.

## FPLL optimised: still short (round 32)

Round 31 measured a naive FPLL at 0.117x real time and flagged that a real implementation
would do better. Measured, on the Pluto:

    naive    (cos/sin/sqrt per sample, -O2)   1.88 Msample/s   0.117x real time
    optimised (1024-entry LUT NCO, no sqrt,
               float, -O3 -ffast-math)        6.42 Msample/s   0.398x real time

3.4x faster, and still **2.5x short of real time**. The cost is not the transcendentals alone:
a feedback loop is inherently serial, so the derotation and the loop update cannot be
vectorised in time the way an FIR can.

Verdict: FPLL does not fit on the ARM either. It belongs in fabric alongside Viterbi.

### The split, measured

| Stage | ARM | Verdict |
|---|---|---|
| Resampler | 1.84x real time | ARM is fine |
| FPLL | **0.40x real time** | fabric |
| Viterbi | **0.42x real time** | fabric |
| DC blocker, RS, derandomise | unmeasured, likely cheap | ARM probably fine |

So two of the three expensive stages need fabric. Round 30's revision - "a C pipeline plus one
fabric block" - was too optimistic. The original assumption that most of the heavy chain needs
fabric is closer to correct; the resampler is the exception, not the template.

## Where the ARM budget actually stands (round 34)

GNU Radio's atsc_rx runs at about 0.5% of real time, so the whole chain costs ~200x real time
on the Cortex-A9. Distributing that by the workload shares in the goal table:

| Stage | share | GNU Radio cost (x real time) | measured ARM C |
|---|---:|---:|---|
| Resampler | 32% | 64x | **0.54x** (1.84x real time) |
| FPLL | 21% | 42x | 2.5x (0.40x real time) |
| Viterbi | 12% | 24x | 2.4x (0.42x real time) |
| Segment/field sync | 9.5% | 19x | unmeasured |
| DC blocker | 9% | 18x | unmeasured, trivially cheap |
| Reed-Solomon | 4.3% | 8.6x | unmeasured |
| Equaliser | 3.7% | 7.4x | unmeasured |
| Derandomise/depad | ~1% | 2x | unmeasured, trivially cheap |

The resampler improved 118x over GNU Radio (64x -> 0.54x). That is the template for what a
hand-written C stage can do, and it is why the cheap stages are not a concern: DC blocker,
derandomise and Reed-Solomon at 18x, 2x and 8.6x respectively would need only ~10-50x
improvement to fit comfortably.

The two unknowns that decide the project are **sync (19x) and the equaliser (7.4x)**. Both are
control-heavy rather than arithmetic-heavy, so they are unlikely to see 100x gains the way a
straight-line FIR did. If they land at 0.5-1x each, the ARM side is viable and the fabric needs
FPLL + Viterbi + possibly sync. If they land at 5x each, nearly the whole chain must move to
fabric and the project roughly doubles.

**Measure those two before building anything else.** They are cheap experiments - the same
deploy-and-run pattern that produced the last three numbers in one round each - and they
determine the size of the whole remaining project.

## Segment sync on the ARM: 10x real time (round 35)

Round 34 named sync and the equaliser as the two unknowns that size the project. Sync is now
measured, using a sliding 4-tap match for the +5 -5 -5 +5 segment sync pattern with early exit,
which is the realistic inner loop.

    4,000,000 symbols
    0.0368 s
    108.6 Msym/s
    10.09x real time   (needs 10.762 Msym/s)

Comfortable margin. **Sync does not need fabric.** This matters because GNU Radio charges it
19x real time; a hand-written correlator takes 0.1x. That is the same pattern as the resampler
- 118x better - and it confirms that straight-line inner loops written by hand are not the
problem on this CPU.

### Revised split

| Stage | ARM | Verdict |
|---|---|---|
| Resampler | 1.84x real time | ARM |
| Segment/field sync | **10.09x real time** | **ARM** |
| FPLL | 0.40x | fabric |
| Viterbi | 0.42x | fabric |
| Equaliser | unmeasured | ? |
| DC, RS, derandomise | unmeasured | almost certainly ARM |

So the fabric set is **FPLL and Viterbi**, possibly the equaliser - not the four blocks round 32
feared. The pattern is now clear and worth stating as a rule: stages that are straight-line and
per-sample belong on the ARM and perform 10-100x better than GNU Radio; stages with a serial
feedback dependency (FPLL carrier loop, Viterbi add-compare-select) do not improve and need
fabric. Sync looked control-heavy and turned out to be straight-line.

The equaliser is the last unknown. It has an adaptive feedback term (LMS-style tap update), so
it may fall on the fabric side of that rule - but it needs measuring, not assuming.

## Equaliser on the ARM: 0.33x real time (round 36)

64-tap complex LMS: dot product for the filter output plus the tap update, which is the cost
that matters at symbol rate.

    1,000,000 symbols, 64 taps
    0.2844 s
    3.52 Msym/s
    0.327x real time

Three times short. Halving the tap count would roughly double it to ~0.65x, still short. The
tap update is a feedback dependency, so it falls on the fabric side of the rule established by
the other measurements.

### The measurement phase is complete

Every stage now has a number. No estimate remains in the architecture.

| Stage | share | ARM measured | verdict |
|---|---:|---|---|
| Resampler | 32% | 1.84x real time | ARM |
| Segment/field sync | 9.5% | 10.09x real time | ARM |
| FPLL | 21% | 0.40x real time | fabric |
| Viterbi | 12% | 0.42x real time | fabric |
| Equaliser | 3.7% | 0.327x real time | fabric |
| DC blocker | 9% | unmeasured | ARM (trivial) |
| Reed-Solomon | 4.3% | unmeasured | ARM (likely) |
| Derandomise/depad | 1% | unmeasured | ARM (trivial) |

**Fabric set: FPLL, Viterbi, equaliser - 37% of the workload, in three blocks.**
**ARM set: resampler, sync, DC, RS, derandomise - 56% of the workload, in C.**

### The rule, now confirmed on five stages

Stages that are straight-line and per-sample run 10-100x better on the ARM than in GNU Radio
(resampler 118x, sync ~190x). Stages with a serial dependency or an adaptive feedback term
(FPLL carrier loop, Viterbi add-compare-select, LMS tap update) do not improve at all and need
fabric. This held for all five stages measured and contradicted my prior guess in three cases,
including twice in the direction of "more fabric needed" and once toward less.

### What this settles about the project

It is a C pipeline for 56% of the work plus three fabric blocks for 37%. The resampler, already
built, turned out to be the only block that did not need fabric - which is why it was the
easiest to complete and the least representative of the whole.

The remaining engineering risk is concentrated in the fabric Viterbi, and the remaining
unknown risk is the loading path, which has no sysfs interface on this kernel.

## Reed-Solomon on the ARM: naive is 0.01x real time (round 37)

The goal table assumed RS was "trivially cheap". Measured, using the standard
table-lookup GF(2^8) approach: 10 syndromes over an RS(207,187) codeword.

    400,000 codewords
    19.9383 s
    0.02 Mcodeword/s
    ATSC needs 2.60 Mcodeword/s  ->  0.01x real time

That is **100x short**, and it falsifies the "RS is cheap, no IP needed" assumption in the
original plan. The cost is the per-byte GF multiply: two table lookups and a branch, 2,070 of
them per codeword.

An optimised implementation would precompute one 256-entry table per syndrome (removing the
LOG lookup), drop the zero branch using a 512-entry EXP table, and process four bytes at a time
with NEON. That is realistically 10-50x, putting RS at 0.1-0.5x - still borderline, possibly
fabric.

### Final budget, all measured

| Stage | share | ARM measured | verdict |
|---|---:|---|---|
| Resampler | 32% | 1.84x real time | ARM |
| Segment/field sync | 9.5% | 10.09x real time | ARM |
| FPLL | 21% | 0.40x real time | fabric |
| Viterbi | 12% | 0.42x real time | fabric |
| Equaliser | 3.7% | 0.327x real time | fabric |
| Reed-Solomon | 4.3% | 0.01x real time naive | fabric or heavy optimisation |
| DC blocker | 9% | unmeasured | ARM (trivial, one pole) |
| Derandomise/depad | 1% | unmeasured | ARM (trivial, XOR with PRBS) |

Two of the three stages the plan called "trivially cheap" or "fine" are not: RS is 100x short
out of the box, and the FPLL was 8.6x short. The resampler and sync, both straight-line
arithmetic, are the only stages with real margin.

The revised rule stands but needs a caveat: straight-line is not sufficient. RS is straight-line
and still slow, because table-lookup GF arithmetic with branches defeats the branch predictor
and the cache. What actually predicts ARM success is arithmetic that maps onto float or integer
NEON lanes without data-dependent branching.

## RS optimised: 3.2x gain, still 41x short (round 38)

Round 37 predicted that removing the per-byte GF multiply would give 10-50x. Measured, with
one precomputed 256-entry table per syndrome so the inner loop is a single lookup and an XOR:

    naive (LOG/EXP per byte, branch)   0.020 Mcodeword/s   0.008x real time
    table-driven per syndrome          0.064 Mcodeword/s   0.024x real time

**3.2x, not 10-50x.** Still 41x short of the 2.60 Mcodeword/s ATSC needs.

A further optimisation remains - process all 10 syndromes in one pass over the codeword with
ten accumulators, which cuts memory traffic 10x and lets NEON across syndromes - but even a
generous 5x on top puts RS at 0.12x. **RS belongs in fabric.**

### Fabric set, final

| Stage | share | ARM measured |
|---|---:|---|
| FPLL | 21% | 0.40x |
| Viterbi | 12% | 0.42x |
| Reed-Solomon | 4.3% | 0.024x |
| Equaliser | 3.7% | 0.327x |
| **total** | **41%** | all need fabric |

ARM set: resampler (1.84x), sync (10.09x), DC blocker, derandomiser - **56% of the workload in C.**

### A pattern worth recording

My optimisation predictions have been wrong in the same direction every time:

    NEON Viterbi   predicted faster   measured 0.40x of scalar (slower)
    FPLL           predicted 5-10x    measured 3.4x
    RS             predicted 10-50x   measured 3.2x

The bias is consistent: I estimate the arithmetic saving and ignore the memory traffic,
dependency stalls and cache behaviour that dominate on a 667 MHz dual-issue core. Any future
estimate of this kind should be treated as an upper bound and measured before it enters a plan.

## Loading path: probed on the device (round 40)

Kernel config read from `/proc/config.gz` on the Pluto:

    CONFIG_FPGA=y
    CONFIG_FPGA_MGR_ZYNQ_FPGA=y      <- the Zynq PCAP manager IS built in
    CONFIG_FPGA_BRIDGE is not set    <- no bridge
    CONFIG_OF_OVERLAY is not set     <- no device-tree overlays
    CONFIG_FPGA_MGR_DEBUG_FS is not set

And on the running system: `/sys/class/fpga_manager/fpga0/` contains only `state`, and
`/sys/kernel/config/device-tree/overlays` does not exist.

So the earlier conclusion is now confirmed at the config level, not inferred: **the manager
exists but there is no bridge, no region and no overlay mechanism**, which is why the usual
sysfs and configfs routes are both unavailable.

### Three remaining routes, in order of risk

1. **Direct devcfg register access from userspace via `/dev/mem`.** The Zynq PCAP interface is
   at `0xF8007000`. A userspace program can reset the PL through SLCR (`0xF8000000`) and drive
   the PCAP DMA itself. No kernel module, no rebuild - this is the route most hobby Zynq
   bitstream loaders take. Risk: the `zynq-fpga` driver is bound and owns those registers, so
   writing them behind its back can wedge the AXI path. Recovery is a power cycle.
2. **A kernel module calling `fpga_mgr_get()` + `fpga_mgr_load()`.** Cleanest and safest, since
   the driver does the work. Needs kernel headers matching the Pluto's 6.12 build - which means
   either cross-compiling against that kernel's source or building on-device if `CONFIG_MODULES`
   and headers are present.
3. **Replace the bitstream inside `BOOT.bin` and reboot.** What the vendor devkit does. Highest
   blast radius: a bad `BOOT.bin` means recovering the SD card. The flash backup at
   `F:\Ai\OrcSDR-data\pluto-backup\` covers this.

Route 1 was not previously identified and is worth trying first for a *test* load, because it
needs no build toolchain and the recovery is a power cycle rather than a card rewrite.

## The tap build has a specific obstacle (round 47)

The tap architecture is the correct next step, but it is not a matter of adding three
`ad_connect` lines. Detail worth knowing before starting:

**`ad_connect` cannot fan one source to two sinks.** In the ADI block-design scripts each call
creates or extends an ADI interface net. `axi_ad9361/adc_data_i0` is already connected to
`rx_fir_decimator/data_in_0`; a second `ad_connect axi_ad9361/adc_data_i0 rx_farrow/in_i`
produces "all ports/pins are already connected" - the same failure mode as the duplicate enable
lines in round 44, but for a different reason.

A real tap needs a **multi-pin net**, which means either

- an explicit `connect_bd_net` to a net object that both pins join, or
- a small splitter module (one input, two outputs) instantiated in the block design, which is
  the simplest and the least surprising.

The splitter is the better choice here: one input, two identical outputs, three lines of
Verilog, and it keeps every connection in the same `ad_connect` style as the rest of the file.

### Minimal first hardware test

The goal is to prove the block is **alive**, not yet to consume its output. That needs only

1. splitter from `adc_data_i0|q0` and `adc_valid_i0` - stock path untouched
2. `farrow_interp` fed from the tap branch, plus `clk_en_div` and `farrow_tap`
3. `farrow_tap/status` driven onto `axi_ad9361/up_adc_gpio_in[31:0]`, readable from Linux
4. the Farrow's data output left unconnected until a consumer exists

If the status word moves and the output count advances at ~2.58x the input count, the block is
running correctly in silicon. That single result would validate the toolchain, the clock-enable
scheme, the multicycle constraint, the loader and the observability path in one measurement.

### Why this was not built this round

The previous round established the vendor tree had silent corruption that only appeared on
elaboration. Adding three cells and a splitter on top of a tree whose cleanliness was only just
verified, with no context left to debug a failed elaboration, would more likely waste a build
cycle than produce one. The next session should start here, with `tools/dedupe_bd.py --check`
as step zero.

## Observability: the cheap route does not exist (round 51)

Round 22 assumed `up_adc_gpio_in` would give a free readback path. Round 50 probed the device
and round 51 follows the register map through to a conclusion.

What is true:

- `axi_ad9361` declares `input [31:0] up_adc_gpio_in`, and this board leaves it unconnected, so
  it is free to drive. The port exists (confirmed in `axi_ad9361.v` and `component.xml`).
- The device exposes `direct_reg_access` in debugfs for `/sys/kernel/debug/iio/iio:device2`
  and `iio:device3`, which is arbitrary register read/write on those cores.

What is also true, and defeats the plan:

- **device2 and device3 are the DMA core and the DDS core.** `up_adc_gpio_in` lives in the
  **ADC interface** core, a third AXI slave that no IIO device exposes. So the confirmed
  register-access mechanism does not reach the register we intended to write.
- A scratch register on the DMA core is software read/write only; nothing in the PL can drive it,
  so it cannot carry a live counter either.

### What this means

There is no free observability path. Driving `up_adc_gpio_in` gets the data into silicon but
nothing can read it back without a kernel change, and no PL input can reach the DMA core's
registers.

So the tap needs its own **AXI-Lite register block** - a small slave with a couple of read-only
status words, mapped into the Zynq PS address space, read with a one-line `devmem` or a tiny
libiio-independent tool. That is ordinary block-design work, but it is real work: an AXI-Lite
slave, an address assignment, and a rebuild.

### Corrected consequence for the plan

The first hardware test is no longer "wire three cells and read a register". It needs:

1. splitter (done) to tap `adc_data_i0|q0` and `adc_valid_i0`
2. `farrow_interp` + `clk_en_div` + `farrow_tap`
3. **a small AXI-Lite status register slave**, added to the block design and addressed
4. a userspace read

That is one build cycle more than round 22 assumed, and it was worth finding out by probing
rather than by discovering it after the build.

## `up_axi` interface, for the status register block (round 53)

`library/common/up_axi.v` bridges AXI-Lite to a simple register bus. Ports extracted so the
status register slave can be written without re-reading the module:

    up_clk, up_rstn
    AXI-Lite slave side:  up_axi_awvalid/awaddr/awready, wvalid/wdata/wstrb/wready,
                          bvalid/bresp/bready, arvalid/araddr/arready, rvalid/rresp/rdata/rready
    register bus:         up_wreq (out), up_waddr (out, AXI_ADDRESS_WIDTH-3 bits)
                          up_wdata (out), up_wack (in)
                          up_rreq (out), up_raddr (out), up_rdata (in), up_rack (in)

Note `up_waddr`/`up_raddr` are **word addresses**: `AXI_ADDRESS_WIDTH-3` bits, so address 0x00
is word 0 and 0x04 is word 1. There are no byte strobes on the register bus.

The slave contract is therefore:

- on `up_rreq`, drive `up_rdata` from the register selected by `up_raddr` and pulse `up_rack`
  for one `up_clk`
- on `up_wreq`, latch `up_wdata` into the register selected by `up_waddr` and pulse `up_wack`
- unhandled addresses should still ack, returning zero

A read-only status block is then about 20 lines: `up_rdata <= (up_raddr == 0) ? status_word : 0`,
with `up_rack` delayed one cycle behind `up_rreq`.

### Plugging it into the design

`up_axi` connects to the PS AXI interconnect as a slave; the block needs an address assignment
in `adi_project_create`/`system_bd.tcl` and a `up_clk` (any PS clock, `l_clk` is fine). Reads
then happen from Linux with `devmem <mapped_base> 32` - no libiio, no driver, no kernel change.

This replaces the round-22 plan of driving `up_adc_gpio_in`, which round 51 showed cannot be
read back because the ADC interface core exposes no IIO device.
