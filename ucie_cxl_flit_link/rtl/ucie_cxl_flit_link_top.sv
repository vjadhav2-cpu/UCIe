`timescale 1ns/1ps
// Public interface: two FDI data/state subsets. Remaining inputs are model/test
// controls; no receive-ready signals exist on FDI or RDI mainband.
module ucie_cxl_flit_link_top #(
    parameter int FIFO_DEPTH=4,
    parameter int TIMEOUT_CYCLES=800000
) (
    input logic clk,rst_n,
    input logic [1:0][511:0] fdi_lp_data_i,
    input logic [1:0] fdi_lp_valid_i,fdi_lp_irdy_i,
    output logic [1:0] fdi_pl_trdy_o,
    output logic [1:0][511:0] fdi_pl_data_o,
    output logic [1:0] fdi_pl_valid_o,
    input logic [1:0][3:0] fdi_lp_state_req_i,
    input logic [1:0] fdi_lp_rx_active_sts_i,
    output logic [1:0][3:0] fdi_pl_state_sts_o,
    output logic [1:0] fdi_pl_inband_pres_o,fdi_pl_protocol_vld_o,fdi_pl_rx_active_req_o,
    input logic [1:0][63:0] adapter_caps_i,cxl_caps_i,
    input logic [1:0] phy_enable_i,rdi_tx_allow_i,sb_allow_i,sb_drop_i,
    input logic [1:0][511:0] mainband_xor_i,
    input logic [1:0][127:0] sideband_xor_i,
    input logic [1:0] sb_inject_valid_i,
    input logic [1:0][127:0] sb_inject_packet_i,
    output logic [1:0] active_o,
    output logic [1:0][3:0] error_o,
    output logic [1:0] tx_full_o,rx_full_o,
    output logic [1:0][31:0] tx_count_o,rx_count_o,nop_count_o,
    output logic [1:0][1:0] tx_collect_o,rx_collect_o,
    output logic [1:0][1:0] sb_credits_o,
    output logic [1:0][31:0] sb_tx_count_o,sb_rx_count_o,
    output logic [1:0][511:0] wire_data_o,
    output logic [1:0] wire_valid_o,
    output logic [1:0][127:0] sb_wire_packet_o,
    output logic [1:0] sb_wire_valid_o
);
    import ucie_flit_pkg::*;
    logic [1:0][511:0] tx_data,rx_data,line_data,arriving_data;
    logic [1:0] tx_valid,tx_irdy,tx_ready,rx_valid,line_valid,arriving_valid;
    logic [1:0][3:0] rdi_req,rdi_sts;
    sb_packet_t sb_tx[2],sb_rx[2];
    logic [1:0] sb_tx_valid,sb_tx_ready,sb_rx_valid,sb_credit_return;
    error_t fault[2],error_code[2];
    for (genvar e=0;e<2;e++) begin : gen_endpoint
        assign error_o[e]=error_code[e];
        ucie_adapter_ctrl #(.IS_DP(e==0),.TIMEOUT_CYCLES(TIMEOUT_CYCLES)) u_ctrl (
            .clk(clk),.rst_n(rst_n),.adapter_caps_i(adapter_caps_i[e]),.cxl_caps_i(cxl_caps_i[e]),
            .rdi_state_sts_i(rdi_sts[e]),.rdi_state_req_o(rdi_req[e]),
            .fdi_state_req_i(fdi_lp_state_req_i[e]),.fdi_rx_active_sts_i(fdi_lp_rx_active_sts_i[e]),
            .fdi_state_sts_o(fdi_pl_state_sts_o[e]),.fdi_inband_pres_o(fdi_pl_inband_pres_o[e]),
            .fdi_protocol_vld_o(fdi_pl_protocol_vld_o[e]),.fdi_rx_active_req_o(fdi_pl_rx_active_req_o[e]),
            .datapath_fault_i(fault[e]),.active_o(active_o[e]),.error_o(error_code[e]),
            .sb_packet_o(sb_tx[e]),.sb_valid_o(sb_tx_valid[e]),.sb_ready_i(sb_tx_ready[e]),
            .sb_credit_return_i(sb_credit_return[e]),
            .sb_packet_i(sb_inject_valid_i[e] ? sb_inject_packet_i[e] : sb_rx[e]),
            .sb_valid_i(sb_rx_valid[e] || sb_inject_valid_i[e]),
            .sb_credits_o(sb_credits_o[e]),.sb_tx_count_o(sb_tx_count_o[e]),.sb_rx_count_o(sb_rx_count_o[e])
        );
        ucie_adapter_datapath #(.FIFO_DEPTH(FIFO_DEPTH)) u_data (
            .clk(clk),.rst_n(rst_n),.active_i(active_o[e]),
            .fdi_lp_data_i(fdi_lp_data_i[e]),.fdi_lp_valid_i(fdi_lp_valid_i[e]),
            .fdi_lp_irdy_i(fdi_lp_irdy_i[e]),.fdi_pl_trdy_o(fdi_pl_trdy_o[e]),
            .fdi_pl_data_o(fdi_pl_data_o[e]),.fdi_pl_valid_o(fdi_pl_valid_o[e]),
            .rdi_lp_data_o(tx_data[e]),.rdi_lp_valid_o(tx_valid[e]),.rdi_lp_irdy_o(tx_irdy[e]),
            .rdi_pl_trdy_i(tx_ready[e]),.rdi_pl_data_i(rx_data[e]),.rdi_pl_valid_i(rx_valid[e]),
            .fault_o(fault[e]),.tx_full_o(tx_full_o[e]),.rx_full_o(rx_full_o[e]),
            .tx_count_o(tx_count_o[e]),.rx_count_o(rx_count_o[e]),.nop_count_o(nop_count_o[e]),
            .tx_collect_o(tx_collect_o[e]),.rx_collect_o(rx_collect_o[e])
        );
        ucie_phy_model u_phy (
            .clk(clk),.rst_n(rst_n),.enable_i(phy_enable_i[e]),.tx_allow_i(rdi_tx_allow_i[e]),
            .lp_state_req_i(rdi_req[e]),.pl_state_sts_o(rdi_sts[e]),
            .lp_data_i(tx_data[e]),.lp_valid_i(tx_valid[e]),.lp_irdy_i(tx_irdy[e]),.pl_trdy_o(tx_ready[e]),
            .pl_data_o(rx_data[e]),.pl_valid_o(rx_valid[e]),
            .channel_data_o(line_data[e]),.channel_valid_o(line_valid[e]),
            .channel_data_i(arriving_data[e]),.channel_valid_i(arriving_valid[e])
        );
        ucie_mainband_channel u_mainband (
            .clk(clk),.rst_n(rst_n),.data_i(line_data[e]),.valid_i(line_valid[e]),
            .xor_mask_i(mainband_xor_i[e]),.data_o(arriving_data[1-e]),.valid_o(arriving_valid[1-e])
        );
        ucie_sideband_transport u_sideband (
            .clk(clk),.rst_n(rst_n),.allow_i(sb_allow_i[e]),.drop_i(sb_drop_i[e]),
            .packet_i(sb_tx[e]),.valid_i(sb_tx_valid[e]),.ready_o(sb_tx_ready[e]),
            .credit_return_o(sb_credit_return[e]),.xor_mask_i(sideband_xor_i[e]),
            .packet_o(sb_rx[1-e]),.valid_o(sb_rx_valid[1-e])
        );
        assign wire_data_o[e]=line_data[e] ^ mainband_xor_i[e];
        assign wire_valid_o[e]=line_valid[e];
        assign sb_wire_packet_o[e]=sb_rx[1-e];
        assign sb_wire_valid_o[e]=sb_rx_valid[1-e];
    end
endmodule
