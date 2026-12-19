`timescale 1ns/1ps
// Transmit side of the one sideband link each chiplet has, shared by two
// sources. Adapter messages enter a two-deep queue (two local RDI credits,
// returned when the message leaves). The PHY's own messages wait in the PHY.
// When both wait, the sources alternate, so neither can block the other.
// A fixed two-clock channel follows; pins and serialization are not modeled.
module ucie_sideband_transport (
    input logic clk,rst_n,allow_i,drop_i,
    input ucie_flit_pkg::sb_packet_t packet_i,xor_mask_i,
    input logic valid_i,
    output logic ready_o,credit_return_o,
    input ucie_flit_pkg::sb_packet_t phy_packet_i,
    input logic phy_valid_i,
    input logic phy_allow_i,phy_drop_i,          // test controls for PHY messages only
    output logic phy_ready_o,
    output ucie_flit_pkg::sb_packet_t packet_o,
    output logic valid_o
);
    import ucie_flit_pkg::*;
    sb_packet_t head,stage0,stage1;
    logic head_valid,last_phy;
    logic [1:0] valid_q;
    // allow_i/drop_i act on Adapter messages only.
    wire can_adapter=head_valid && allow_i;
    wire can_phy=phy_valid_i && phy_allow_i;
    wire take_phy=can_phy && (!can_adapter || !last_phy);
    wire take_adapter=can_adapter && !take_phy;
    assign credit_return_o=rst_n && take_adapter;
    assign phy_ready_o=rst_n && take_phy;
    ucie_sync_fifo #(.DATA_WIDTH(128),.DEPTH(2)) u_queue (
        .clk(clk),.rst_n(rst_n),.push_v(rst_n && valid_i),.push_data(packet_i),
        .push_r(ready_o),.pop_r(take_adapter),.pop_v(head_valid),.pop_data(head),
        .full(),.empty(),.occupancy()
    );
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin stage0<='0; stage1<='0; valid_q<='0; last_phy<=0; end
        else begin
            if (take_adapter || take_phy) last_phy<=take_phy;
            stage0<=(take_phy ? phy_packet_i : head) ^ xor_mask_i;
            stage1<=stage0;
            valid_q[0]<=(take_adapter && !drop_i) || (take_phy && !phy_drop_i);
            valid_q[1]<=valid_q[0];
        end
    end
    assign packet_o=stage1;
    assign valid_o=rst_n && valid_q[1];
endmodule
