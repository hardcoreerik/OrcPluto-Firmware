// Clock enable divider for blocks that need more than one l_clk period per operation.
//
// The resampler closes timing at 100 MHz but is clocked from l_clk at 250 MHz when inserted
// into the board design. Rather than build a second clock domain or an asynchronous FIFO, this
// produces a one-cycle enable every DIV cycles, giving the datapath DIV x 4 ns to settle while
// everything stays in the l_clk domain.
//
// With DIV = 4 the resampler gets 16 ns per operation. It needs one output per clock at
// 16.143 MS/s, and at 6.25 MS/s input with 5 clocks per sample there is ample margin.

module clk_en_div #(
    parameter integer DIV = 4
) (
    input  wire clk,
    input  wire rst,
    output wire en
);

    reg [7:0] cnt;

    assign en = (cnt == 8'd0);

    always @(posedge clk) begin
        if (rst)
            cnt <= 8'd0;
        else if (cnt == DIV - 1)
            cnt <= 8'd0;
        else
            cnt <= cnt + 8'd1;
    end

endmodule
