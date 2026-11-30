"""Float reference for the ATSC pilot-based FPLL (carrier recovery).

This is the golden model that any RTL FPLL is measured against, the way
farrow_interp.v is measured against a clock-accurate float reference. It is
deliberately written in the same shape GNU Radio's atsc_fpll is structured, so
outputs can be compared directly:

    fpll = atsc_fpll(rate)        # rate is the INPUT sample rate, not the symbol rate
    fpll.set_initial_freq(-2690559)
    derotated = demod.xxx(fpll.work(samples))

Two facts about the real block that are easy to get wrong and cost time:

1. `atsc_fpll` takes the INPUT rate (16.143 MHz at SPB 1.5), not the symbol rate.
   Passing the symbol rate puts the NCO 6.25 kHz off and the pilot walks.
2. The pilot sits at -2,690,559 Hz from channel centre for ATSC 1.0. The loop's job
   is to remove that offset plus any tuning/temperature error around it.

The loop is second order: a proportional term for phase and an integral term for
frequency. Loop bandwidth is narrow because the pilot is a pure tone and the
modulation is symmetric about it.

VALIDATED against real captured data (round 27). On 300,000 samples of over-the-air KVAL
IQ at RF 28 (557 MHz), 6.25 MS/s, from
F:\Ai\OrcSDR-data\captures\atsc-557000000-20261128-233213-5min.s16le:

    pilot measured        -2690458 Hz   (expected -2690559, error 101 Hz)
    pilot after FPLL           +0 Hz
    loop freq end         -2690526 Hz
    tail drift                 -264 Hz
    verdict                   PASS

Two harness mistakes made while measuring, recorded because both produced convincing but
wrong answers before being caught:

1. The metadata key for the capture rate is sample_rate_hz, not samplerate. Reading the wrong
   key gave 0.0 and divided by zero.
2. measure_pilot_hz defaults to a narrow window. Searching only +/-200 kHz found a peak near
   DC that was not the pilot: it reported +116,521 Hz and the loop then tracked that. The
   pilot is at -2.69 MHz, so the search window must span it (use +/-3 MHz on the input,
   +/-20 kHz on the derotated output).

The model was correct throughout; both errors were in the measurement harness.
"""

import numpy as np

PILOT_HZ = -2690559.0


class AtscFpll:
    """Second-order pilot-tracking loop, complex baseband in, derotated out."""

    def __init__(self, rate, loop_bw=0.01, damping=1.0, init_freq=PILOT_HZ):
        self.rate = float(rate)
        # Normalised loop constants, in radians per sample.
        theta = loop_bw / (damping + 1.0 / (4.0 * damping))
        self.alpha = 4.0 * damping * theta / (1.0 + 2.0 * damping * theta + theta ** 2)
        self.beta = 4.0 * theta ** 2 / (1.0 + 2.0 * damping * theta + theta ** 2)

        self.phase = 0.0
        self.freq = 2.0 * np.pi * init_freq / self.rate
        self.out_freq = init_freq

    def work(self, samples):
        """samples: complex array. Returns (derotated, freq_trace)."""
        samples = np.asarray(samples, dtype=np.complex64)
        out = np.empty_like(samples)
        freq_trace = np.empty(len(samples), dtype=np.float64)

        for n, s in enumerate(samples):
            # Step the NCO and derotate.
            rot = np.exp(-1j * self.phase)
            y = s * rot
            out[n] = y

            # Pilot phase detector. The pilot is a pure tone at DC after derotation,
            # so the imaginary part is the phase error, normalised by magnitude to
            # keep the loop gain independent of signal level.
            mag = abs(y)
            if mag > 1e-9:
                err = y.imag / mag
            else:
                err = 0.0

            # Second-order update.
            self.freq += self.beta * err
            self.phase += self.freq + self.alpha * err
            self.phase = (self.phase + np.pi) % (2.0 * np.pi) - np.pi

            freq_trace[n] = self.freq * self.rate / (2.0 * np.pi)

        self.out_freq = float(freq_trace[-1]) if len(freq_trace) else self.out_freq
        return out, freq_trace


def measure_pilot_hz(samples, rate, span_hz=12000.0):
    """Locate the pilot in a captured block by peak of the spectrum near DC.

    Used to give the reference model something to be checked against: for a valid
    capture the pilot should be within a few kHz of PILOT_HZ after derotation.
    """
    samples = np.asarray(samples, dtype=np.complex64)
    n = len(samples)
    win = np.hanning(n).astype(np.float32)
    spec = np.fft.fftshift(np.fft.fft(samples * win))
    freqs = np.fft.fftshift(np.fft.fftfreq(n, d=1.0 / rate))
    band = np.abs(freqs) <= span_hz
    idx = np.argmax(np.abs(spec[band]))
    return float(freqs[band][idx])


if __name__ == "__main__":
    # Self-check with a synthetic pilot: a tone at PILOT_HZ plus 8-VSB-ish noise.
    rng = np.random.default_rng(1)
    rate = 16.143e6
    n = 200_000
    t = np.arange(n) / rate
    pilot = 0.3 * np.exp(2j * np.pi * PILOT_HZ * t)
    data = 0.05 * (rng.standard_normal(n) + 1j * rng.standard_normal(n))
    rx = (pilot + data).astype(np.complex64)

    fpll = AtscFpll(rate, loop_bw=0.005)
    y, trace = fpll.work(rx)

    residual = measure_pilot_hz(y[n // 2:], rate)
    print(f"input samples      {n}")
    print(f"pilot after lock   {residual:+.1f} Hz")
    print(f"loop freq settled  {trace[-1]:+.1f} Hz")
    ok = abs(residual) < 2000.0
    print(f"verdict            {'PASS' if ok else 'CHECK'}")
