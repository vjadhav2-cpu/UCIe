`timescale 1ns/1ps
module ucie_phy_model #(
    parameter int READY_CYCLES=8
) (
    input logic clk,rst_n,enable_i,tx_allow_i,
    input logic [3:0] lp_state_req_i,
    output logic [3:0] pl_state_sts_o,
    input logic [511:0] lp_data_i,
    input logic lp_valid_i,lp_irdy_i,
    output logic pl_trdy_o,
    output logic [511:0] pl_data_o,
    output logic pl_valid_o,
    output logic [511:0] channel_data_o,
    output logic channel_valid_o,
    input logic [511:0] channel_data_i,
    input logic channel_valid_i
);
    import ucie_flit_pkg::*;
    int unsigned timer;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin timer<=0; pl_state_sts_o<=ST_RESET; end
        else if (!enable_i) begin timer<=0; pl_state_sts_o<=ST_RESET; end
        else if (lp_state_req_i==ST_LINKERROR) pl_state_sts_o<=ST_LINKERROR;
        else if (timer<READY_CYCLES) timer<=timer+1;
        else if (lp_state_req_i==ST_ACTIVE && pl_state_sts_o!=ST_LINKERROR)
            pl_state_sts_o<=ST_ACTIVE;
    end
    assign pl_trdy_o=rst_n && pl_state_sts_o==ST_ACTIVE && tx_allow_i;
    assign channel_data_o=lp_data_i;
    assign channel_valid_o=pl_trdy_o && lp_valid_i && lp_irdy_i;
    assign pl_data_o=channel_data_i;
    assign pl_valid_o=rst_n && pl_state_sts_o==ST_ACTIVE && channel_valid_i;
endmodule
