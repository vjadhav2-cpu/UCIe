`timescale 1ns/1ps
// Two endpoints: index 0 = A (Downstream Port), 1 = B (Upstream Port).
// Each endpoint has two FDI protocol interfaces of one CXL stack (Stack 0):
// protocol index 0 = CXL.io, 1 = CXL.cachemem. Configuration inputs model
// local strap/CSR values; the remaining controls are simulation fault and
// delay injectors. There are no receive-ready signals on FDI or RDI.
module ucie_cxl_flit_link_top #(
    parameter int FIFO_DEPTH=4,
    parameter int TIMEOUT_CYCLES=800000,      // 8 ms at 100 MHz
    parameter int VLSM_PMNAK_CYCLES=100,      // DP ARB/MUX waits >=1 us
    parameter int VLSM_PM_TIMEOUT_CYCLES=4000,
    parameter int ADAPTER_PMNAK_CYCLES=100,   // 1 us
    parameter int PM_HOLDOFF_CYCLES=32,
    parameter int PM_RETRY_CYCLES=200,        // >= 2 us
    parameter int READY_CYCLES=8,
    parameter int RETRAIN_CYCLES=16,          // each pass of mainband training
    parameter int LOSS_CYCLES=16,
    parameter int LINKERROR_CYCLES=800000,    // 8 ms minimum residency
    parameter int PHY_PMNAK_CYCLES=100,       // 1 us
    parameter int PHY_TIMEOUT_CYCLES=800000,  // 8 ms without a PHY response
    parameter int RETRY_DEPTH=32,             // 68B flits kept for a replay
    parameter int REPLAY_TIMEOUT_BEATS=255,   // beat times without Ack progress
    parameter int MAX_REPLAYS=4,              // replays without progress before Retrain
    parameter int RETRY_TIMEOUT_CYCLES=800000 // 8 ms without any Ack or Nak
) (
    input logic clk,rst_n,
    input logic [1:0][1:0][511:0] fdi_lp_data_i,
    input logic [1:0][1:0] fdi_lp_valid_i,fdi_lp_irdy_i,
    output logic [1:0][1:0] fdi_pl_trdy_o,
    output logic [1:0][1:0][511:0] fdi_pl_data_o,
    output logic [1:0][1:0] fdi_pl_valid_o,
    input logic [1:0][1:0][3:0] fdi_lp_state_req_i,
    input logic [1:0][1:0] fdi_lp_rx_active_sts_i,fdi_lp_stallack_i,fdi_lp_wake_req_i,
    input logic [1:0][1:0] fdi_lp_clk_ack_i,fdi_lp_linkerror_i,
    output logic [1:0][1:0][3:0] fdi_pl_state_sts_o,
    output logic [1:0][1:0] fdi_pl_inband_pres_o,fdi_pl_protocol_vld_o,fdi_pl_rx_active_req_o,
    output logic [1:0][1:0][3:0] fdi_pl_protocol_flitfmt_o, // 2: 68B, 4: 256B; with protocol_vld
    output logic [1:0][1:0] fdi_pl_stallreq_o,fdi_pl_wake_ack_o,fdi_pl_clk_req_o,
    output logic [1:0][1:0][2:0] fdi_pl_speedmode_o,fdi_pl_lnk_cfg_o,
    input logic [1:0][63:0] adapter_caps_i,cxl_caps_i,
    input logic [1:0][1:0][3:0] arb_weight_i,
    input logic [1:0] retrain_req_i,error_clear_i,phy_wake_hold_i,adapter_clk_hold_i,
    input logic [1:0][2:0] phy_speed_i,phy_width_i, // best speed/width each PHY can train to
    input logic [1:0] phy_enable_i,rdi_tx_allow_i,phy_retrain_i,sb_allow_i,sb_drop_i,
    input logic [1:0] sb_phy_allow_i,sb_phy_drop_i, // the same for PHY messages
    input logic [1:0][511:0] mainband_xor_i,
    input logic [1:0] mb_inject_valid_i,
    input logic [1:0][511:0] mb_inject_data_i,
    input logic [1:0][127:0] sideband_xor_i,
    input logic [1:0] sb_inject_valid_i,
    input logic [1:0][127:0] sb_inject_packet_i,
    output logic [1:0][3:0] error_o,first_error_o,adapter_state_o,rdi_state_o,
    output logic [1:0] negotiated_o,mainband_open_o,
    output logic [1:0][63:0] fin_adapter_o,fin_cxl_o,
    output logic [1:0][1:0] tx_full_o,rx_full_o,
    output logic [1:0][1:0][31:0] tx_accept_count_o,tx_sent_count_o,rx_good_count_o,
    output logic [1:0][1:0][31:0] delivered_count_o,tx_flush_count_o,rx_flush_count_o,
    output logic [1:0][1:0][31:0] tx_partial_count_o,
    output logic [1:0][31:0] almp_tx_count_o,almp_rx_count_o,almp_discard_count_o,
    output logic [1:0][31:0] nop_count_o,rx_partial_count_o,
    output logic [1:0] retry_on_o,                       // Retry negotiated (68B only)
    output logic [1:0][7:0] retry_unacked_o,
    output logic [1:0][31:0] replay_count_o,nak_count_o, // correctable error statistics
    output logic [1:0][31:0] rx_bad_count_o,rx_duplicate_count_o,
    output logic [1:0][1:0][1:0] tx_collect_o,
    output logic [1:0][1:0] rx_collect_o,
    output logic [1:0][1:0] sb_credits_o,
    output logic [1:0][31:0] sb_tx_count_o,sb_rx_count_o,
    output logic [1:0][511:0] wire_data_o,
    output logic [1:0] wire_valid_o,
    output logic [1:0][127:0] sb_wire_packet_o,
    output logic [1:0] sb_wire_valid_o
);
    import ucie_flit_pkg::*;
    logic [1:0][511:0] tx_data,rx_data,line_data,arriving_data,channel_data;
    logic [1:0] tx_valid,tx_irdy,tx_ready,rx_valid,line_valid,arriving_valid,channel_valid;
    logic [1:0][3:0] rdi_req,rdi_sts;
    logic [1:0] rdi_linkerror,rdi_stallreq,rdi_stallack;
    logic [1:0] rdi_inband,rdi_clk_req,rdi_clk_ack,rdi_wake_req,rdi_wake_ack;
    logic [1:0][2:0] rdi_speedmode,rdi_lnk_cfg;
    logic [1:0] line_clk_on,channel_clk_on;       // forwarded clocks
    // Sideband: Adapter and PHY transmit into one link per direction; the far
    // PHY routes by destination (sb_link -> sb_rx for the Adapter, or sb_phy_rx).
    sb_packet_t sb_tx[2],sb_phy_tx[2],sb_link[2],sb_rx[2],sb_phy_rx[2];
    logic [1:0] sb_tx_valid,sb_tx_ready,sb_credit_return,sb_phy_tx_valid,sb_phy_tx_ready;
    logic [1:0] sb_link_valid,sb_rx_valid,sb_phy_rx_valid,sb_rx_pending,sb_rx_awake,sb_rx_overflow;
    logic [1:0] linkerror_remote;
    error_t dp_fault[2],am_fault[2],error_code[2],first_code[2];
    for (genvar e=0;e<2;e++) begin : gen_endpoint
        logic [3:0] upper_req;
        logic tx_block,mb_tx_open,mb_rx_open,abort,negotiated,almp_tx_valid,almp_tx_taken;
        logic almp_rx_valid,mb_tx_idle,flit68,retry,retry_retrain;
        logic [3:0] format_q;
        logic [2:0] speedmode,lnk_cfg;
        assign fdi_pl_speedmode_o[e]={2{speedmode}};
        assign fdi_pl_lnk_cfg_o[e]={2{lnk_cfg}};
        logic [31:0] almp_tx_bytes,almp_rx_bytes;
        logic [1:0] tx_open,tx_eligible,rx_open,discard,almp_rx_mode,tx_boundary,tx_empty,rx_empty;
        logic [1:0][3:0] pm_phase;
        assign error_o[e]=error_code[e];
        assign first_error_o[e]=first_code[e];
        assign flit68=flit68_selected(fin_adapter_o[e]);
        assign retry=retry_selected(fin_adapter_o[e]);
        assign retry_on_o[e]=retry;
        for (genvar p=0;p<2;p++) begin : gen_fmt
            assign fdi_pl_protocol_flitfmt_o[e][p]=!fdi_pl_protocol_vld_o[e][p] ? 4'd0 :
                format_q;
        end
        // Held after negotiated drops, so the format stays stable for as long
        // as pl_protocol_vld is still asserted.
        always_ff @(posedge clk or negedge rst_n)
            if (!rst_n) format_q<='0;
            else if (negotiated) format_q<=flit68 ? FMT_CXL68 : FMT_CXL256;
        assign negotiated_o[e]=negotiated;
        assign mainband_open_o[e]=mb_tx_open;
        assign rdi_state_o[e]=rdi_sts[e];
        ucie_adapter_ctrl #(.IS_DP(e==0),.TIMEOUT_CYCLES(TIMEOUT_CYCLES),
            .PM_NAK_CYCLES(ADAPTER_PMNAK_CYCLES),.PM_HOLDOFF_CYCLES(PM_HOLDOFF_CYCLES),
            .PM_RETRY_CYCLES(PM_RETRY_CYCLES)) u_ctrl (
            .clk(clk),.rst_n(rst_n),.adapter_caps_i(adapter_caps_i[e]),.cxl_caps_i(cxl_caps_i[e]),
            .rdi_state_sts_i(rdi_sts[e]),.linkerror_remote_i(linkerror_remote[e]),
            .rdi_state_req_o(rdi_req[e]),
            .rdi_inband_pres_i(rdi_inband[e]),.rdi_clk_req_i(rdi_clk_req[e]),
            .clk_hold_i(adapter_clk_hold_i[e]),.rdi_clk_ack_o(rdi_clk_ack[e]),.rdi_wake_req_o(rdi_wake_req[e]),
            .rdi_wake_ack_i(rdi_wake_ack[e]),
            .rdi_speedmode_i(rdi_speedmode[e]),.rdi_lnk_cfg_i(rdi_lnk_cfg[e]),
            .speedmode_o(speedmode),.lnk_cfg_o(lnk_cfg),
            .rdi_linkerror_o(rdi_linkerror[e]),.upper_req_i(upper_req),
            .upper_fault_i(am_fault[e]),.datapath_fault_i(dp_fault[e]),
            .retrain_req_i(retrain_req_i[e] || retry_retrain),.error_clear_i(error_clear_i[e]),
            .tx_boundary_i(tx_boundary),.mb_tx_idle_i(mb_tx_idle),
            .tx_block_o(tx_block),.mb_tx_open_o(mb_tx_open),.mb_rx_open_o(mb_rx_open),
            .abort_o(abort),.negotiated_o(negotiated),.adapter_state_o(adapter_state_o[e]),
            .fin_adapter_o(fin_adapter_o[e]),.fin_cxl_o(fin_cxl_o[e]),
            .error_o(error_code[e]),.first_error_o(first_code[e]),
            .sb_packet_o(sb_tx[e]),.sb_valid_o(sb_tx_valid[e]),.sb_ready_i(sb_tx_ready[e]),
            .sb_credit_return_i(sb_credit_return[e]),
            .sb_packet_i(sb_rx[e]),.sb_valid_i(sb_rx_valid[e]),
            .sb_credits_o(sb_credits_o[e]),.sb_tx_count_o(sb_tx_count_o[e]),
            .sb_rx_count_o(sb_rx_count_o[e])
        );
        ucie_arbmux #(.IS_DP(e==0),.PM_NAK_CYCLES(VLSM_PMNAK_CYCLES),
            .PM_TIMEOUT_CYCLES(VLSM_PM_TIMEOUT_CYCLES)) u_arbmux (
            .clk(clk),.rst_n(rst_n),
            .lp_state_req_i(fdi_lp_state_req_i[e]),.lp_rx_active_sts_i(fdi_lp_rx_active_sts_i[e]),
            .lp_stallack_i(fdi_lp_stallack_i[e]),.lp_wake_req_i(fdi_lp_wake_req_i[e]),
            .lp_clk_ack_i(fdi_lp_clk_ack_i[e]),.lp_linkerror_i(fdi_lp_linkerror_i[e]),
            .pl_state_sts_o(fdi_pl_state_sts_o[e]),.pl_inband_pres_o(fdi_pl_inband_pres_o[e]),
            .pl_protocol_vld_o(fdi_pl_protocol_vld_o[e]),.pl_rx_active_req_o(fdi_pl_rx_active_req_o[e]),
            .pl_stallreq_o(fdi_pl_stallreq_o[e]),.pl_wake_ack_o(fdi_pl_wake_ack_o[e]),
            .pl_clk_req_o(fdi_pl_clk_req_o[e]),
            .adapter_state_i(adapter_state_o[e]),.adapter_mb_open_i(mb_tx_open),
            .mb_rx_open_i(mb_rx_open),.negotiated_i(negotiated),.adapter_tx_block_i(tx_block),
            .fin_cxl_i(fin_cxl_o[e]),.upper_req_o(upper_req),.fault_o(am_fault[e]),
            .tx_open_o(tx_open),.tx_eligible_o(tx_eligible),.rx_open_o(rx_open),.discard_o(discard),
            .almp_rx_mode_o(almp_rx_mode),.almp_tx_valid_o(almp_tx_valid),
            .almp_tx_bytes_o(almp_tx_bytes),.almp_tx_taken_i(almp_tx_taken),
            .almp_rx_valid_i(almp_rx_valid),.almp_rx_bytes_i(almp_rx_bytes),
            .tx_boundary_i(tx_boundary),.tx_empty_i(tx_empty),.rx_empty_i(rx_empty),
            .pm_phase_o(pm_phase)
        );
        ucie_adapter_datapath #(.FIFO_DEPTH(FIFO_DEPTH),.RETRY_DEPTH(RETRY_DEPTH),
            .REPLAY_TIMEOUT_BEATS(REPLAY_TIMEOUT_BEATS),.MAX_REPLAYS(MAX_REPLAYS),
            .RETRY_TIMEOUT_CYCLES(RETRY_TIMEOUT_CYCLES)) u_data (
            .clk(clk),.rst_n(rst_n),.flit68_i(flit68),.retry_i(retry),
            .beat_shift_i(beat_shift(speedmode,lnk_cfg)),
            .retrain_req_o(retry_retrain),.unacked_o(retry_unacked_o[e]),
            .replay_count_o(replay_count_o[e]),.nak_count_o(nak_count_o[e]),
            .bad_count_o(rx_bad_count_o[e]),.duplicate_count_o(rx_duplicate_count_o[e]),
            .tx_open_i(tx_open),.tx_eligible_i(tx_eligible),
            .rx_open_i(rx_open),.discard_i(discard),.mb_tx_open_i(mb_tx_open),.abort_i(abort),
            .almp_rx_mode_i(almp_rx_mode),.weight_i(arb_weight_i[e]),
            .almp_tx_valid_i(almp_tx_valid),.almp_tx_bytes_i(almp_tx_bytes),
            .almp_tx_taken_o(almp_tx_taken),.almp_rx_valid_o(almp_rx_valid),
            .almp_rx_bytes_o(almp_rx_bytes),
            .fdi_lp_data_i(fdi_lp_data_i[e]),.fdi_lp_valid_i(fdi_lp_valid_i[e]),
            .fdi_lp_irdy_i(fdi_lp_irdy_i[e]),.fdi_pl_trdy_o(fdi_pl_trdy_o[e]),
            .fdi_pl_data_o(fdi_pl_data_o[e]),.fdi_pl_valid_o(fdi_pl_valid_o[e]),
            .rdi_lp_data_o(tx_data[e]),.rdi_lp_valid_o(tx_valid[e]),.rdi_lp_irdy_o(tx_irdy[e]),
            .rdi_pl_trdy_i(tx_ready[e]),.rdi_pl_data_i(rx_data[e]),.rdi_pl_valid_i(rx_valid[e]),
            .rdi_active_i(rdi_sts[e]==ST_ACTIVE),.rdi_pl_stallreq_i(rdi_stallreq[e]),
            .rdi_lp_stallack_o(rdi_stallack[e]),
            .fault_o(dp_fault[e]),.tx_boundary_o(tx_boundary),.tx_empty_o(tx_empty),
            .rx_empty_o(rx_empty),.mb_tx_idle_o(mb_tx_idle),
            .tx_full_o(tx_full_o[e]),.rx_full_o(rx_full_o[e]),
            .tx_collect_o(tx_collect_o[e]),.rx_collect_o(rx_collect_o[e]),
            .tx_accept_count_o(tx_accept_count_o[e]),.tx_sent_count_o(tx_sent_count_o[e]),
            .rx_good_count_o(rx_good_count_o[e]),.delivered_count_o(delivered_count_o[e]),
            .tx_flush_count_o(tx_flush_count_o[e]),.rx_flush_count_o(rx_flush_count_o[e]),
            .tx_partial_count_o(tx_partial_count_o[e]),
            .almp_tx_count_o(almp_tx_count_o[e]),.almp_rx_count_o(almp_rx_count_o[e]),
            .almp_discard_count_o(almp_discard_count_o[e]),.nop_count_o(nop_count_o[e]),
            .rx_partial_count_o(rx_partial_count_o[e])
        );
        ucie_phy_model #(.READY_CYCLES(READY_CYCLES),.RETRAIN_CYCLES(RETRAIN_CYCLES),
            .LOSS_CYCLES(LOSS_CYCLES),.LINKERROR_CYCLES(LINKERROR_CYCLES),
            .PM_NAK_CYCLES(PHY_PMNAK_CYCLES),.HS_TIMEOUT_CYCLES(PHY_TIMEOUT_CYCLES)) u_phy (
            .clk(clk),.rst_n(rst_n),.enable_i(phy_enable_i[e]),.tx_allow_i(rdi_tx_allow_i[e]),
            .wake_hold_i(phy_wake_hold_i[e]),.lp_wake_req_i(rdi_wake_req[e]),
            .lp_clk_ack_i(rdi_clk_ack[e]),.pl_wake_ack_o(rdi_wake_ack[e]),
            .pl_clk_req_o(rdi_clk_req[e]),.pl_inband_pres_o(rdi_inband[e]),
            .speed_i(phy_speed_i[e]),.width_i(phy_width_i[e]),
            .pl_speedmode_o(rdi_speedmode[e]),.pl_lnk_cfg_o(rdi_lnk_cfg[e]),
            .retrain_i(phy_retrain_i[e]),.lp_state_req_i(rdi_req[e]),
            .lp_linkerror_i(rdi_linkerror[e]),.pl_state_sts_o(rdi_sts[e]),
            .pl_stallreq_o(rdi_stallreq[e]),.lp_stallack_i(rdi_stallack[e]),
            .lp_data_i(tx_data[e]),.lp_valid_i(tx_valid[e]),.lp_irdy_i(tx_irdy[e]),.pl_trdy_o(tx_ready[e]),
            .pl_data_o(rx_data[e]),.pl_valid_o(rx_valid[e]),
            .channel_data_o(line_data[e]),.channel_valid_o(line_valid[e]),
            .channel_data_i(arriving_data[e]),.channel_valid_i(arriving_valid[e]),
            .sb_packet_i(sb_phy_rx[e]),.sb_valid_i(sb_phy_rx_valid[e]),
            .sb_fault_i(sb_rx_overflow[e]),.sb_packet_o(sb_phy_tx[e]),
            .sb_valid_o(sb_phy_tx_valid[e]),.sb_ready_i(sb_phy_tx_ready[e]),
            .sb_pending_i(sb_rx_pending[e]),.sb_adapter_awake_o(sb_rx_awake[e]),
            .linkerror_remote_o(linkerror_remote[e]),
            .clk_on_o(line_clk_on[e]),.clk_on_i(channel_clk_on[e])
        );
        ucie_mainband_channel u_mainband (
            .clk(clk),.rst_n(rst_n),.data_i(line_data[e]),.valid_i(line_valid[e]),
            .xor_mask_i(mainband_xor_i[e]),.data_o(channel_data[1-e]),.valid_o(channel_valid[1-e]),
            .clk_on_i(line_clk_on[e]),.clk_on_o(channel_clk_on[1-e])
        );
        // Mainband injector at this endpoint's receiver (negative tests).
        assign arriving_data[e]=mb_inject_valid_i[e] ? mb_inject_data_i[e] : channel_data[e];
        assign arriving_valid[e]=mb_inject_valid_i[e] || channel_valid[e];
        ucie_sideband_transport u_sideband (
            .clk(clk),.rst_n(rst_n),.allow_i(sb_allow_i[e]),.drop_i(sb_drop_i[e]),
            .packet_i(sb_tx[e]),.valid_i(sb_tx_valid[e]),.ready_o(sb_tx_ready[e]),
            .credit_return_o(sb_credit_return[e]),.xor_mask_i(sideband_xor_i[e]),
            .phy_packet_i(sb_phy_tx[e]),.phy_valid_i(sb_phy_tx_valid[e]),
            .phy_allow_i(sb_phy_allow_i[e]),.phy_drop_i(sb_phy_drop_i[e]),
            .phy_ready_o(sb_phy_tx_ready[e]),
            .packet_o(sb_link[1-e]),.valid_o(sb_link_valid[1-e])
        );
        // Sideband injector at this endpoint's receiver (negative tests).
        ucie_sideband_router u_router (
            .clk(clk),.rst_n(rst_n),
            .packet_i(sb_inject_valid_i[e] ? sb_inject_packet_i[e] : sb_link[e]),
            .valid_i(sb_link_valid[e] || sb_inject_valid_i[e]),
            .adapter_awake_i(sb_rx_awake[e]),.pending_o(sb_rx_pending[e]),
            .overflow_o(sb_rx_overflow[e]),
            .adapter_packet_o(sb_rx[e]),.adapter_valid_o(sb_rx_valid[e]),
            .phy_packet_o(sb_phy_rx[e]),.phy_valid_o(sb_phy_rx_valid[e])
        );
        assign wire_data_o[e]=line_data[e] ^ mainband_xor_i[e];
        assign wire_valid_o[e]=line_valid[e];
        assign sb_wire_packet_o[e]=sb_link[1-e];
        assign sb_wire_valid_o[e]=sb_link_valid[1-e];
    end
endmodule
