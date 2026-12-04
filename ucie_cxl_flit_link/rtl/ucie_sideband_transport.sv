`timescale 1ns/1ps
// Packet-level PHY transport. Two local RDI message credits, followed by a
// fixed two-clock channel. Serial sideband pins/training are not modeled.
module ucie_sideband_transport (
    input logic clk,rst_n,allow_i,drop_i,
    input ucie_flit_pkg::sb_packet_t packet_i,xor_mask_i,
    input logic valid_i,
    output logic ready_o,credit_return_o,
    output ucie_flit_pkg::sb_packet_t packet_o,
    output logic valid_o
);
    import ucie_flit_pkg::*;
    sb_packet_t head,stage0,stage1;
    logic head_valid,consume;
    logic [1:0] valid_q;
    assign consume=allow_i && head_valid;
    assign credit_return_o=rst_n && consume;
    ucie_sync_fifo #(.DATA_WIDTH(128),.DEPTH(2)) u_queue (
        .clk(clk),.rst_n(rst_n),.push_v(rst_n && valid_i),.push_data(packet_i),
        .push_r(ready_o),.pop_r(allow_i),.pop_v(head_valid),.pop_data(head),
        .full(),.empty(),.occupancy()
    );
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin stage0<='0; stage1<='0; valid_q<='0; end
        else begin
            stage0<=head ^ xor_mask_i;
            stage1<=stage0;
            valid_q[0]<=consume && !drop_i;
            valid_q[1]<=valid_q[0];
        end
    end
    assign packet_o=stage1;
    assign valid_o=rst_n && valid_q[1];
endmodule
