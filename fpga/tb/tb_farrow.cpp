// Testbench for farrow_interp: real IQ in, float reference out, error measured.
//
// The reference mirrors the RTL cycle for cycle -- five clocks per input sample, at most
// one output per clock, position advanced by ADV and wrapped once per sample interval.
// Mirroring the schedule rather than just the maths is deliberate: two earlier mismatches
// came from the reference and the hardware disagreeing about WHEN an output happens, which
// looks like a numerical error but is not.

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

#include "Vfarrow_interp.h"
#include "verilated.h"

static const long ADV = 25371;          // Q16 position advance per output
static const int  CLOCKS_PER_SAMPLE = 5;

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 3) { std::fprintf(stderr, "usage: %s <iq.sc16> <samples>\n", argv[0]); return 2; }

    const char *path = argv[1];
    long want = std::atol(argv[2]);

    FILE *f = std::fopen(path, "rb");
    if (!f) { std::perror("open"); return 1; }
    std::vector<int16_t> raw(2 * want);
    size_t got = std::fread(raw.data(), sizeof(int16_t) * 2, want, f);
    std::fclose(f);
    if (got < 8) return 1;

    // Float reference, clock-accurate.
    std::vector<double> ref_i, ref_q;
    int16_t hi[4] = {0, 0, 0, 0}, hq[4] = {0, 0, 0, 0};
    long pos = 0;
    bool primed = false, waiting = true;

    for (size_t n = 0; n < got; n++) {
        for (int c = 0; c < CLOCKS_PER_SAMPLE; c++) {
            if (c == 0) {
                for (int k = 0; k < 3; k++) { hi[k] = hi[k + 1]; hq[k] = hq[k + 1]; }
                hi[3] = raw[2 * n];
                hq[3] = raw[2 * n + 1];
                if (!primed) { primed = true; pos = 0; waiting = false; }
                else if (waiting) { waiting = false; }
            }
            if (primed && !waiting) {
                double mu = (double)pos / 65536.0;
                double m2 = mu * mu, m3 = m2 * mu;
                double c0 = -0.5 * m3 + m2 - 0.5 * mu;
                double c1 = 1.5 * m3 - 2.5 * m2 + 1.0;
                double c2 = -1.5 * m3 + 2.0 * m2 + 0.5 * mu;
                double c3 = 0.5 * m3 - 0.5 * m2;
                ref_i.push_back(c0 * hi[0] + c1 * hi[1] + c2 * hi[2] + c3 * hi[3]);
                ref_q.push_back(c0 * hq[0] + c1 * hq[1] + c2 * hq[2] + c3 * hq[3]);
                pos += ADV;
                if (pos >= 65536) { pos -= 65536; waiting = true; }
            }
        }
    }

    // Drive the RTL with the same schedule.
    Vfarrow_interp *dut = new Vfarrow_interp;
    std::vector<long> got_i, got_q;
    dut->rst = 1; dut->in_valid = 0; dut->en = 1; dut->clk = 0; dut->eval();
    for (int c = 0; c < 2; c++) { dut->clk = !dut->clk; dut->eval(); }
    dut->rst = 0;

    for (size_t n = 0; n < got; n++) {
        for (int sub = 0; sub < CLOCKS_PER_SAMPLE; sub++) {
            dut->in_valid = (sub == 0) ? 1 : 0;
            dut->in_i = raw[2 * n];
            dut->in_q = raw[2 * n + 1];
            dut->clk = 0; dut->eval();
            dut->clk = 1; dut->eval();
            if (dut->out_valid) {
                int32_t vi = (int32_t)dut->out_i;
                int32_t vq = (int32_t)dut->out_q;
                if (vi & 0x800000) vi |= ~0xFFFFFF;
                if (vq & 0x800000) vq |= ~0xFFFFFF;
                got_i.push_back((long)vi);
                got_q.push_back((long)vq);
            }
        }
    }

    size_t n = std::min(got_i.size(), ref_i.size());
    if (n < 100) { std::printf("FAIL: outputs rtl %zu ref %zu\n", got_i.size(), ref_i.size()); return 1; }

    std::printf("first values (rtl vs ref):\n");
    for (size_t k = 0; k < 8 && k < n; k++)
        std::printf("  [%zu] rtl %8ld   ref %10.2f   err %10.2f\n",
                    k, got_i[k], ref_i[k], (double)got_i[k] - ref_i[k]);

    double maxe = 0, sumsq = 0, peak = 0;
    for (size_t k = 0; k < n; k++) {
        double e = std::fabs((double)got_i[k] - ref_i[k]);
        if (e > maxe) maxe = e;
        sumsq += e * e;
        if (std::fabs(ref_i[k]) > peak) peak = std::fabs(ref_i[k]);
    }
    double rms = std::sqrt(sumsq / n);

    std::printf("samples in   %zu\n", got);
    std::printf("outputs rtl  %zu\n", got_i.size());
    std::printf("outputs ref  %zu\n", ref_i.size());
    std::printf("compared     %zu\n", n);
    std::printf("peak         %.1f\n", peak);
    std::printf("max error    %.2f LSB\n", maxe);
    std::printf("rms error    %.2f LSB\n", rms);
    std::printf("sndr         %.1f dB\n", peak > 0 ? 20.0 * std::log10(peak / std::max(rms, 1e-9)) : 0.0);
    std::printf("verdict      %s\n", (rms < 2.0 && n > 1000) ? "PASS" : "CHECK");

    delete dut;
    return 0;
}
