// Farrow cubic interpolating resampler -- first block of the OrcSDR FPGA demodulator.
//
// Output-driven phase accumulation: the position advances by a fixed increment per OUTPUT
// and wraps once per input sample, so mu is always inside [0, 65536) regardless of the rate
// ratio. An earlier version accumulated per input and let mu exceed a full sample period,
// which silently duplicated outputs.
//
// Coefficients are computed in Q30 rather than Q16. In Q16 the per-term integer division
// truncated enough to put c1 about 5% off at mid-interval, capping SNDR near 17 dB. Q30
// costs one wider multiplier and buys roughly 84 dB of coefficient resolution.
//
// With m = mu in Q16 and coefficients in Q30:
//   mu^3 * 2^30 = m^3 >> 18         mu^2 * 2^30 = m^2 >> 2         mu * 2^30 = m << 14
//   c0 = -(m^3 >> 19) + (m^2 >> 2) - (m << 14)
//   c1 =  (3m^3 >> 19) - (5m^2 >> 3) + 2^30
//   c2 = -(3m^3 >> 19) + (m^2 >> 2) + (m << 14)
//   c3 =  (m^3 >> 19) - (m^2 >> 3)
//   y  = (sum a_k x_k) >> 30

module farrow_interp #(
    // Position advance per output, Q16: 65536 / (10.762238e6 * 1.5 / 6.25e6) = 25371
    parameter [31:0] ADV_Q16 = 32'd25371
) (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [15:0] in_i,
    input  wire signed [15:0] in_q,
    input  wire               in_valid,
    output reg  signed [23:0] out_i,
    output reg  signed [23:0] out_q,
    output reg                out_valid
);

    localparam signed [63:0] ONE_Q30 = 64'sd1073741824;   // 2^30

    reg signed [15:0] hi0, hi1, hi2, hi3;
    reg signed [15:0] hq0, hq1, hq2, hq3;

    reg [31:0] pos;
    reg        primed;
    reg        waiting;
    integer    dbg;

    function signed [63:0] c0_q30(input [16:0] mu);
        reg signed [63:0] m, m2, m3;
        begin
            m = mu; m2 = m * m; m3 = m2 * m;
            c0_q30 = -(m3 >>> 19) + (m2 >>> 2) - (m <<< 13);
        end
    endfunction

    function signed [63:0] c1_q30(input [16:0] mu);
        reg signed [63:0] m, m2, m3;
        begin
            m = mu; m2 = m * m; m3 = m2 * m;
            c1_q30 = (3 * (m3 >>> 19)) - (5 * (m2 >>> 3)) + ONE_Q30;
        end
    endfunction

    function signed [63:0] c2_q30(input [16:0] mu);
        reg signed [63:0] m, m2, m3;
        begin
            m = mu; m2 = m * m; m3 = m2 * m;
            c2_q30 = -(3 * (m3 >>> 19)) + (m2 >>> 1) + (m <<< 13);
        end
    endfunction

    function signed [63:0] c3_q30(input [16:0] mu);
        reg signed [63:0] m, m2, m3;
        begin
            m = mu; m2 = m * m; m3 = m2 * m;
            c3_q30 = (m3 >>> 19) - (m2 >>> 3);
        end
    endfunction

    task emit_at;
        input [16:0] mu;
        reg signed [63:0] a0, a1, a2, a3;
        reg signed [63:0] yi, yq;
        begin
            a0 = c0_q30(mu);
            a1 = c1_q30(mu);
            a2 = c2_q30(mu);
            a3 = c3_q30(mu);
            yi = (a0 * hi0 + a1 * hi1 + a2 * hi2 + a3 * hi3) >>> 30;
            yq = (a0 * hq0 + a1 * hq1 + a2 * hq2 + a3 * hq3) >>> 30;
            if (dbg < 8) begin
                $display("EMIT %0d mu=%0d y=%0d", dbg, mu, yi);
                dbg = dbg + 1;
            end
            out_i <= yi;
            out_q <= yq;
            out_valid <= 1'b1;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            hi0 = 0; hi1 = 0; hi2 = 0; hi3 = 0;
            hq0 = 0; hq1 = 0; hq2 = 0; hq3 = 0;
            pos = 0;
            primed = 1'b0;
            waiting = 1'b1;
            dbg = 0;
            out_valid <= 1'b0;
            out_i <= 0;
            out_q <= 0;
        end else begin
            out_valid <= 1'b0;

            if (in_valid) begin
                hi0 = hi1; hi1 = hi2; hi2 = hi3; hi3 = in_i;
                hq0 = hq1; hq1 = hq2; hq2 = hq3; hq3 = in_q;
                if (!primed) begin
                    primed = 1'b1;
                    pos = 0;
                    waiting = 1'b0;
                end else if (waiting) begin
                    waiting = 1'b0;
                end
            end

            if (primed && !waiting) begin
                emit_at(pos[16:0]);
                pos = pos + ADV_Q16;
                if (pos >= 32'd65536) begin
                    pos = pos - 32'd65536;
                    waiting = 1'b1;
                end
            end
        end
    end

endmodule
