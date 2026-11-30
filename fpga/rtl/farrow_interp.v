// Farrow cubic interpolating resampler -- first block of the OrcSDR FPGA demodulator.
//
// Seven-stage pipeline. The five-stage version recovered WNS from -16.744 to -4.051 ns but
// still missed the board's 4.000 ns l_clk. The residual sat in two stages: P3 computed m^3
// and all four coefficient combinations in one cycle, and P5 summed four 48-bit products in
// a single adder chain. Both are split here.
//
//   P1  latch this output's four samples, its mu, and its valid
//   P2  m2 = m*m
//   P3  m3 = m2*m
//   P4  the four Q16 coefficients from m, m2, m3
//   P5  the four coefficient x sample products (32x16, one DSP48E1 each)
//   P6  partial sums (y0+y1), (y2+y3)
//   P7  final sum, shift right 16, register out
//
// Coefficients derive from the top 8 bits of mu: error of order (1/256)^3, far below the
// 12-bit converter floor, and every term stays inside 32 bits.
//     c0 = -(m^3)/512 + m^2        - 128*m
//     c1 = (3*m^3)/512 - (5*m^2)/2 + 65536
//     c2 = -(3*m^3)/512 + 2*m^2   + 128*m
//     c3 = (m^3)/512 - (m^2)/2
//
// Rate handling is output-driven: position advances per OUTPUT and wraps once per input
// sample, so mu stays inside [0, 65536). One output per clock at most, with five clocks per
// input sample, so the pipeline never stalls for throughput.

module farrow_interp #(
    // Position advance per output, Q16: 65536 / (10.762238e6 * 1.5 / 6.25e6) = 25371
    parameter [31:0] ADV_Q16 = 32'd25371
) (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [15:0] in_i,
    input  wire signed [15:0] in_q,
    input  wire               in_valid,
    input  wire               en,          // clock enable: 1 of every N l_clk cycles
    output reg  signed [23:0] out_i,
    output reg  signed [23:0] out_q,
    output reg                out_valid,
    // Exposed for farrow_tap: internal loop state is useful to observe from Linux.
    output wire               primed_o,
    output wire               waiting_o
);

    reg signed [15:0] h0i, h1i, h2i, h3i;      // h0 oldest
    reg signed [15:0] h0q, h1q, h2q, h3q;

    // pos never exceeds 65536 (it wraps every sample), so 17 bits suffice. It was 32 bits,
    // and that 32-bit add-compare-mux was the critical path: 8 logic levels, 6 CARRY4.
    reg [16:0] pos;
    reg        primed;
    reg        waiting;

    reg v1, v2, v3, v4, v5, v6, v7;
    reg [17:0] pos_sum;

    // P1
    reg signed [15:0] q1_a_i, q1_b_i, q1_c_i, q1_d_i;
    reg signed [15:0] q1_a_q, q1_b_q, q1_c_q, q1_d_q;
    reg [7:0]         q1_m;

    // P2
    reg signed [31:0] q2_m2;
    reg [7:0]         q2_m;
    reg signed [15:0] q2_a_i, q2_b_i, q2_c_i, q2_d_i;
    reg signed [15:0] q2_a_q, q2_b_q, q2_c_q, q2_d_q;

    // P3
    reg signed [31:0] q3_t1, q3_t2, q3_t3;   // m3>>9, m2>>1, m<<7
    reg signed [31:0] q3_m2;
    reg [7:0]         q3_m;
    reg signed [15:0] q3_a_i, q3_b_i, q3_c_i, q3_d_i;
    reg signed [15:0] q3_a_q, q3_b_q, q3_c_q, q3_d_q;

    // P4
    // Coefficients are Q16 and bounded by 65536, so 18 signed bits suffice. At 32 bits
    // each 32x16 product needed two DSP48E1 and the cascade became the critical path.
    reg signed [17:0] q4_c0, q4_c1, q4_c2, q4_c3;
    reg signed [15:0] q4_a_i, q4_b_i, q4_c_i, q4_d_i;
    reg signed [15:0] q4_a_q, q4_b_q, q4_c_q, q4_d_q;

    // P5
    reg signed [33:0] q5_y0_i, q5_y1_i, q5_y2_i, q5_y3_i;
    reg signed [33:0] q5_y0_q, q5_y1_q, q5_y2_q, q5_y3_q;

    // P6
    reg signed [35:0] q6_s01_i, q6_s23_i;
    reg signed [35:0] q6_s01_q, q6_s23_q;

    // combinational inputs to the coefficient stage
    // Coefficients are now pure adds of pre-shifted subterms, so this stage carries no
    // multiplier. The m^3 multiply and its shifts happened in P3.
    wire signed [31:0] c0_w = -q3_t1 + q3_m2 - q3_t3;
    wire signed [31:0] c1_w = (q3_t1 + q3_t1 + q3_t1) - (q3_t2 + (q3_t2 <<< 2)) + 32'sd65536;
    wire signed [31:0] c2_w = -(q3_t1 + q3_t1 + q3_t1) + (q3_m2 <<< 1) + q3_t3;
    wire signed [31:0] c3_w = q3_t1 - q3_t2;

    always @(posedge clk) begin
        if (rst) begin
            h0i <= 0; h1i <= 0; h2i <= 0; h3i <= 0;
            h0q <= 0; h1q <= 0; h2q <= 0; h3q <= 0;
            pos <= 0; primed <= 1'b0; waiting <= 1'b1;
            v1 <= 0; v2 <= 0; v3 <= 0; v4 <= 0; v5 <= 0; v6 <= 0; v7 <= 0;
            q1_a_i <= 0; q1_b_i <= 0; q1_c_i <= 0; q1_d_i <= 0;
            q1_a_q <= 0; q1_b_q <= 0; q1_c_q <= 0; q1_d_q <= 0; q1_m <= 0;
            q2_m2 <= 0; q2_m <= 0;
            q2_a_i <= 0; q2_b_i <= 0; q2_c_i <= 0; q2_d_i <= 0;
            q2_a_q <= 0; q2_b_q <= 0; q2_c_q <= 0; q2_d_q <= 0;
            q3_t1 <= 0; q3_t2 <= 0; q3_t3 <= 0; q3_m2 <= 0; q3_m <= 0;
            q3_a_i <= 0; q3_b_i <= 0; q3_c_i <= 0; q3_d_i <= 0;
            q3_a_q <= 0; q3_b_q <= 0; q3_c_q <= 0; q3_d_q <= 0;
            q4_c0 <= 0; q4_c1 <= 0; q4_c2 <= 0; q4_c3 <= 0;
            q4_a_i <= 0; q4_b_i <= 0; q4_c_i <= 0; q4_d_i <= 0;
            q4_a_q <= 0; q4_b_q <= 0; q4_c_q <= 0; q4_d_q <= 0;
            q5_y0_i <= 0; q5_y1_i <= 0; q5_y2_i <= 0; q5_y3_i <= 0;
            q5_y0_q <= 0; q5_y1_q <= 0; q5_y2_q <= 0; q5_y3_q <= 0;
            q6_s01_i <= 0; q6_s23_i <= 0; q6_s01_q <= 0; q6_s23_q <= 0;
            out_i <= 0; out_q <= 0; out_valid <= 1'b0;
        end else if (en) begin
            out_valid <= 1'b0;

            if (in_valid) begin
                h0i <= h1i; h1i <= h2i; h2i <= h3i; h3i <= in_i;
                h0q <= h1q; h1q <= h2q; h2q <= h3q; h3q <= in_q;
                if (!primed) begin
                    primed <= 1'b1; pos <= 0; waiting <= 1'b0;
                end else if (waiting) begin
                    waiting <= 1'b0;
                end
            end

            // P1 latch samples and mu
            v1 <= 1'b0;
            if (primed && !waiting) begin
                q1_a_i <= h0i; q1_b_i <= h1i; q1_c_i <= h2i; q1_d_i <= h3i;
                q1_a_q <= h0q; q1_b_q <= h1q; q1_c_q <= h2q; q1_d_q <= h3q;
                q1_m   <= pos[15:8];
                v1     <= 1'b1;
                // 18-bit sum, one add, then a conditional subtract. The wrap is detected by
                // bit 16 rather than a 32-bit comparison.
                pos_sum = {1'b0, pos} + {2'b0, ADV_Q16[15:0]};
                if (pos_sum[16]) begin
                    pos     <= pos_sum[15:0];
                    waiting <= 1'b1;
                end else begin
                    pos     <= pos_sum[16:0];
                end
            end

            // P2 m squared
            v2 <= v1;
            if (v1) begin
                q2_m2  <= $signed({1'b0, q1_m}) * $signed({1'b0, q1_m});
                q2_m   <= q1_m;
                q2_a_i <= q1_a_i; q2_b_i <= q1_b_i; q2_c_i <= q1_c_i; q2_d_i <= q1_d_i;
                q2_a_q <= q1_a_q; q2_b_q <= q1_b_q; q2_c_q <= q1_c_q; q2_d_q <= q1_d_q;
            end

            // P3 m cubed
            v3 <= v2;
            if (v2) begin
                q3_t1  <= (q2_m2 * $signed({1'b0, q2_m})) >>> 9;
                q3_t2  <= q2_m2 >>> 1;
                q3_t3  <= $signed({1'b0, q2_m}) <<< 7;
                q3_m2  <= q2_m2;
                q3_m   <= q2_m;
                q3_a_i <= q2_a_i; q3_b_i <= q2_b_i; q3_c_i <= q2_c_i; q3_d_i <= q2_d_i;
                q3_a_q <= q2_a_q; q3_b_q <= q2_b_q; q3_c_q <= q2_c_q; q3_d_q <= q2_d_q;
            end

            // P4 coefficients
            v4 <= v3;
            if (v3) begin
                q4_c0  <= c0_w; q4_c1 <= c1_w; q4_c2 <= c2_w; q4_c3 <= c3_w;
                q4_a_i <= q3_a_i; q4_b_i <= q3_b_i; q4_c_i <= q3_c_i; q4_d_i <= q3_d_i;
                q4_a_q <= q3_a_q; q4_b_q <= q3_b_q; q4_c_q <= q3_c_q; q4_d_q <= q3_d_q;
            end

            // P5 products
            v5 <= v4;
            if (v4) begin
                q5_y0_i <= q4_c0 * q4_a_i; q5_y1_i <= q4_c1 * q4_b_i;
                q5_y2_i <= q4_c2 * q4_c_i; q5_y3_i <= q4_c3 * q4_d_i;
                q5_y0_q <= q4_c0 * q4_a_q; q5_y1_q <= q4_c1 * q4_b_q;
                q5_y2_q <= q4_c2 * q4_c_q; q5_y3_q <= q4_c3 * q4_d_q;
            end

            // P6 partial sums
            v6 <= v5;
            if (v5) begin
                q6_s01_i <= q5_y0_i + q5_y1_i; q6_s23_i <= q5_y2_i + q5_y3_i;
                q6_s01_q <= q5_y0_q + q5_y1_q; q6_s23_q <= q5_y2_q + q5_y3_q;
            end

            // P7 final sum and scale
            v7 <= v6;
            if (v6) begin
                out_i     <= (q6_s01_i + q6_s23_i) >>> 16;
                out_q     <= (q6_s01_q + q6_s23_q) >>> 16;
                out_valid <= 1'b1;
            end
        end
    end


    assign primed_o  = primed;
    assign waiting_o = waiting;
endmodule
