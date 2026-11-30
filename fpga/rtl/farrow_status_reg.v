// Read-only AXI-Lite status register for observing fabric state from Linux.
//
// Why this exists: round 51 established there is no free observability path on this board.
// `axi_ad9361/up_adc_gpio_in` is free to drive but lives in the ADC interface core, which no
// IIO device exposes, and a scratch register on the DMA core is software-only so nothing in
// the fabric can drive it. Round 50 confirmed the device does expose `direct_reg_access` on
// the DMA and DDS cores, but neither is the core that holds the register we want.
//
// So the tap needs its own slave. This is that slave: one read-only 32-bit word at address 0.
//
// Interface contract for the register bus (from library/common/up_axi.v, recorded round 53):
//   up_addr is a WORD address (AXI_ADDRESS_WIDTH-3 bits): 0x00 -> word 0, 0x04 -> word 1.
//   There are no byte strobes on this bus.
//   On up_rreq, drive up_rdata from the selected register and pulse up_rack for one up_clk.
//   On up_wreq, latch up_wdata and pulse up_wack for one up_clk. Unhandled addresses still ack.
//
// Reads are then a single `devmem <mapped_base> 32` - no libiio, no driver, no kernel change.
//
// NOT YET SIMULATED OR SYNTHESISED. The register bus handling follows the contract above, but
// it has not been exercised. Treat the first use as a bring-up test, not a known-good block.

module farrow_status_reg #(
    parameter integer AXI_ADDRESS_WIDTH = 16
) (
    input  wire                             up_rstn,
    input  wire                             up_clk,

    // AXI-Lite slave
    input  wire                             up_axi_awvalid,
    input  wire [(AXI_ADDRESS_WIDTH-1):0]   up_axi_awaddr,
    output wire                             up_axi_awready,
    input  wire                             up_axi_wvalid,
    input  wire [31:0]                      up_axi_wdata,
    input  wire [3:0]                       up_axi_wstrb,
    output wire                             up_axi_wready,
    output wire                             up_axi_bvalid,
    output wire [1:0]                       up_axi_bresp,
    input  wire                             up_axi_bready,
    input  wire                             up_axi_arvalid,
    input  wire [(AXI_ADDRESS_WIDTH-1):0]   up_axi_araddr,
    output wire                             up_axi_arready,
    output wire                             up_axi_rvalid,
    output wire [1:0]                       up_axi_rresp,
    output wire [31:0]                      up_axi_rdata,
    input  wire                             up_axi_rready,

    // Status word from the fabric, and a free-running heartbeat so a dead datapath is obvious
    input  wire [31:0]                      status_in,
    input  wire                             heartbeat_in
);

    // ---------------------------------------------------------------- register bus
    wire                                  up_wreq;
    wire [(AXI_ADDRESS_WIDTH-3):0]        up_waddr;
    wire [31:0]                           up_wdata;
    wire                                  up_wack;
    wire                                  up_rreq;
    wire [(AXI_ADDRESS_WIDTH-3):0]        up_raddr;
    reg  [31:0]                           up_rdata;
    reg                                   up_rack;

    up_axi #(
        .AXI_ADDRESS_WIDTH (AXI_ADDRESS_WIDTH)
    ) i_up_axi (
        .up_rstn        (up_rstn),
        .up_clk         (up_clk),
        .up_axi_awvalid (up_axi_awvalid),
        .up_axi_awaddr  (up_axi_awaddr),
        .up_axi_awready (up_axi_awready),
        .up_axi_wvalid  (up_axi_wvalid),
        .up_axi_wdata   (up_axi_wdata),
        .up_axi_wstrb   (up_axi_wstrb),
        .up_axi_wready  (up_axi_wready),
        .up_axi_bvalid  (up_axi_bvalid),
        .up_axi_bresp   (up_axi_bresp),
        .up_axi_bready  (up_axi_bready),
        .up_axi_arvalid (up_axi_arvalid),
        .up_axi_araddr  (up_axi_araddr),
        .up_axi_arready (up_axi_arready),
        .up_axi_rvalid  (up_axi_rvalid),
        .up_axi_rresp   (up_axi_rresp),
        .up_axi_rdata   (up_axi_rdata),
        .up_axi_rready  (up_axi_rready),
        .up_wreq        (up_wreq),
        .up_waddr       (up_waddr),
        .up_wdata       (up_wdata),
        .up_wack        (up_wack),
        .up_rreq        (up_rreq),
        .up_raddr       (up_raddr),
        .up_rdata       (up_rdata),
        .up_rack        (up_rack)
    );

    // ---------------------------------------------------------------- read registers
    // Word 0: the tap status (sample count, output count, live state)
    // Word 1: a heartbeat so a stalled fabric is distinguishable from a broken read
    reg [31:0] hb_count;
    always @(posedge up_clk) begin
        if (!up_rstn)
            hb_count <= 32'd0;
        else if (heartbeat_in)
            hb_count <= hb_count + 32'd1;
    end

    always @(posedge up_clk) begin
        if (!up_rstn) begin
            up_rdata <= 32'd0;
            up_rack  <= 1'b0;
        end else begin
            up_rack  <= up_rreq;
            up_rdata <= 32'd0;
            if (up_rreq) begin
                case (up_raddr[1:0])
                    2'd0:    up_rdata <= status_in;
                    2'd1:    up_rdata <= hb_count;
                    default: up_rdata <= 32'd0;
                endcase
            end
        end
    end

    // ---------------------------------------------------------------- write ack
    // Nothing is writable yet, but every write must be acknowledged or the AXI master hangs.
    reg up_wack_d;
    always @(posedge up_clk) begin
        if (!up_rstn)
            up_wack_d <= 1'b0;
        else
            up_wack_d <= up_wreq;
    end
    assign up_wack = up_wack_d;

endmodule
