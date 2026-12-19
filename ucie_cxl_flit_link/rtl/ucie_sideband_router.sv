`timescale 1ns/1ps
// Receive side of the shared sideband link, inside the PHY. Messages with
// dstid=110b (remote PHY) and good parity stay in the PHY. Everything else is
// queued for the Adapter, including packets whose parity is bad (their dstid
// cannot be trusted) and reserved destinations: the Adapter refuses those, so
// nothing is lost silently.
//
// pending_o asks the PHY for its pl_clk_req handshake. The Adapter sees a
// message only while adapter_awake_i=1 (8.1.3.2 rule 9) and takes it in that
// clock, so lp_cfg_crd is not modeled. The PHY never waits for the Adapter's
// clock. The link has no backpressure: a full queue raises overflow_o.
module ucie_sideband_router #(parameter int DEPTH=8) (
    input logic clk,rst_n,
    input ucie_flit_pkg::sb_packet_t packet_i,
    input logic valid_i,
    input logic adapter_awake_i,
    output logic pending_o,overflow_o,
    output ucie_flit_pkg::sb_packet_t adapter_packet_o,
    output logic adapter_valid_o,
    output ucie_flit_pkg::sb_packet_t phy_packet_o,
    output logic phy_valid_o
);
    import ucie_flit_pkg::*;
    logic space;
    wire to_phy=sb_parity_ok(packet_i) && packet_i[58:56]==SB_DST_REMOTE_PHY;
    wire push=rst_n && valid_i && !to_phy;
    assign phy_packet_o=packet_i;
    assign phy_valid_o=rst_n && valid_i && to_phy;
    assign adapter_valid_o=pending_o && adapter_awake_i;
    assign overflow_o=push && !space;
    ucie_sync_fifo #(.DATA_WIDTH(128),.DEPTH(DEPTH)) u_queue (
        .clk(clk),.rst_n(rst_n),.push_v(push),.push_data(packet_i),
        .push_r(space),.pop_r(adapter_awake_i),.pop_v(pending_o),.pop_data(adapter_packet_o),
        .full(),.empty(),.occupancy()
    );
endmodule
