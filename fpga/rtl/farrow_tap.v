// Farrow tap: observe the resampler from Linux without adding AXI-Lite logic.
//
// A hardware test needs to distinguish "the block ran" from "the block is dead". Reading a
// counter is the cheapest way to do that, and it does not require a new AXI peripheral: the
// ADI axi_ad9361 core already exposes `up_adc_gpio_in[31:0]`, an input register the ARM can
// read back through the ad9361 IIO device. Driving a few bits of it costs one slice.
//
// Contents of the 32-bit word:
//   [15:0]   samples accepted (in_valid), free running
//   [23:16]  outputs emitted (out_valid), free running
//   [31:24]  live state: bit0 primed, bit1 waiting, bit2 enable seen
//
// Each field wraps independently, which is enough to see movement. A frozen word means the
// tap is not running; a word whose output count advances at 2.58x the input count means the
// resampler is doing the rate conversion it was built for.

module farrow_tap (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,
    input  wire        out_valid,
    input  wire        primed,
    input  wire        waiting,
    input  wire        en,
    output reg  [31:0] status
);

    reg [15:0] n_in;
    reg [7:0]  n_out;

    always @(posedge clk) begin
        if (rst) begin
            n_in   <= 16'd0;
            n_out  <= 8'd0;
            status <= 32'd0;
        end else begin
            if (in_valid)
                n_in <= n_in + 16'd1;

            // Counted on the enable, because out_valid is registered and may be held for a
            // cycle after the emit.
            if (out_valid && en)
                n_out <= n_out + 8'd1;

            status <= {en, waiting, primed, 5'b0, n_out, n_in};
        end
    end

endmodule
