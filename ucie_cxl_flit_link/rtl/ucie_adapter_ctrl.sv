`timescale 1ns/1ps
// Stack 0 Adapter controller: DP/UP parameter exchange (UCIe 3.1.1), the
// Adapter LSM coordinated over sideband {LinkMgmt.Adapter0.*} (Table 53), RDI
// state requests, and lp_linkerror. The ARB/MUX (ucie_arbmux) is the "Protocol
// Layer" of this Adapter LSM and supplies upper_req_i.
//
// The Adapter sends and accepts Adapter messages only (srcid 001b, dstid 101b).
// {LinkMgmt.RDI.*} messages belong to the PHY. A LinkError requested by the
// other chiplet is therefore seen here as pl_state_sts=LinkError.
// linkerror_remote_i only selects the reported cause: it is not an RDI signal,
// but stands for "Remote LinkError received" in the PHY's Error Log 1.
//
// RDI handshakes (8.1.3, 8.1.6): the Adapter requests Active only after
// pl_inband_pres=1, and first shows NOP while lp_wake_req=pl_wake_ack=1. In a
// state where the PHY may be clock gated, lp_wake_req is held until the status
// matches the request, for lp_linkerror, and for sideband transmission (which
// waits for pl_wake_ack). The Adapter itself is never clock gated, so it
// stages pl_clk_req and returns it as lp_clk_ack.
module ucie_adapter_ctrl #(
    parameter bit IS_DP=1,
    parameter int TIMEOUT_CYCLES=800000,
    parameter int PM_NAK_CYCLES=100,
    parameter int PM_HOLDOFF_CYCLES=32,
    parameter int PM_RETRY_CYCLES=200
) (
    input logic clk,rst_n,
    input logic [63:0] adapter_caps_i,cxl_caps_i,
    input logic [3:0] rdi_state_sts_i,
    input logic linkerror_remote_i,
    output logic [3:0] rdi_state_req_o,
    output logic rdi_linkerror_o,
    input logic rdi_inband_pres_i,rdi_clk_req_i,rdi_wake_ack_i,
    input logic clk_hold_i,                  // test control: delay lp_clk_ack
    output logic rdi_clk_ack_o,rdi_wake_req_o,
    input logic [2:0] rdi_speedmode_i,rdi_lnk_cfg_i,
    output logic [2:0] speedmode_o,lnk_cfg_o,
    input logic [3:0] upper_req_i,
    input ucie_flit_pkg::error_t upper_fault_i,datapath_fault_i,
    input logic retrain_req_i,error_clear_i,
    input logic [1:0] tx_boundary_i,
    input logic mb_tx_idle_i,
    output logic tx_block_o,mb_tx_open_o,mb_rx_open_o,abort_o,negotiated_o,
    output logic [3:0] adapter_state_o,
    output logic [63:0] fin_adapter_o,fin_cxl_o,
    output ucie_flit_pkg::error_t error_o,first_error_o,
    output ucie_flit_pkg::sb_packet_t sb_packet_o,
    output logic sb_valid_o,
    input logic sb_ready_i,sb_credit_return_i,
    input ucie_flit_pkg::sb_packet_t sb_packet_i,
    input logic sb_valid_i,
    output logic [1:0] sb_credits_o,
    output logic [31:0] sb_tx_count_o,sb_rx_count_o
);
    import ucie_flit_pkg::*;
    typedef enum logic [4:0] {
        WAIT_PHY,D_ADV_A,D_WAIT_A,D_FIN_A,D_ADV_C,D_WAIT_C,D_FIN_C,
        U_WAIT_A,U_ADV_A,U_WAIT_FA,U_WAIT_C,U_ADV_C,U_WAIT_FC,
        ACTIVE_ENTRY,RUN,PM_REQ,PM_STATE,RETRAIN,LR_REQ,LINKRESET,DIS_REQ,DISABLED,FAILED
    } phase_t;
    // Link-management subcodes (Table 53).
    localparam logic [7:0] SC_ACTIVE=8'h01, SC_PMNAK=8'h02, SC_L1=8'h04, SC_L2=8'h08,
        SC_LINKRESET=8'h09, SC_DISABLE=8'h0c;
    // Retry of a refused RDI PM request, >=2us. With equal times on both sides the
    // two requests could miss each other forever, so the DP waits longer.
    localparam int RDI_PM_RETRY=PM_RETRY_CYCLES+(IS_DP ? PM_NAK_CYCLES/2 : 0);
    phase_t phase,previous_phase;
    sb_packet_t tx_packet;
    logic tx_pending;
    logic [1:0] credits;
    logic [63:0] local_adv,peer_adapter,local_cxl,peer_cxl,fin_adapter,fin_cxl;
    logic negotiated,fin_c_issued,reentry,from_pm,nop_cycle,retrain_pend,clear_req;
    logic peer_req,peer_rsp,req_issued,rsp_issued,req_done,rsp_done;
    logic pm_seen,pm_nak;            // RDI PM request resolved: reached / refused
    logic pmnak,dp_pm_pend,remote_down,remote_down_dis;
    logic [3:0] pm_kind,dp_pm_kind;
    logic [7:0] rsp_sc; logic rsp_due; // queued response subcode
    int unsigned timer,aux;
    wire tx_fire=sb_valid_o && sb_ready_i;
    wire [4:0] opcode=sb_packet_i[4:0];
    wire [7:0] code=sb_packet_i[23:16];
    wire [7:0] subcode=sb_packet_i[39:32];
    wire [15:0] info=sb_packet_i[55:40];
    wire [63:0] rx_data=sb_packet_i[127:64];
    wire header_valid=(opcode==5'h1b || opcode==5'h12) &&
        sb_packet_i[31:29]==SB_SRC_ADAPTER && sb_packet_i[58:56]==SB_DST_REMOTE_ADAPTER;
    wire a_req=opcode==5'h12 && code==8'h03;
    wire a_rsp=opcode==5'h12 && code==8'h04;
    wire a_stall=info==16'hffff;
    wire a_info_ok=info==16'h0 || a_stall;
    wire cap_stall=opcode==5'h1b && (code==1 || code==2) && (subcode==0 || subcode==1) && a_stall;
    wire negotiating=phase inside {D_ADV_A,D_WAIT_A,D_FIN_A,D_ADV_C,D_WAIT_C,D_FIN_C,
                                   U_WAIT_A,U_ADV_A,U_WAIT_FA,U_WAIT_C,U_ADV_C,U_WAIT_FC};
    wire rdi_active=rdi_state_sts_i==ST_ACTIVE;
    wire down_req=upper_req_i==ST_LINKRESET || upper_req_i==ST_DISABLED;
    wire boundary=tx_boundary_i==2'b11;
    wire pm_resolved=pm_seen || (pm_nak && rdi_active);

    logic stall_expected,receive_expected;
    always_comb begin
        stall_expected=0;
        case (phase)
            D_WAIT_A,U_WAIT_A: stall_expected=opcode==5'h1b && code==1 && subcode==0;
            D_WAIT_C,U_WAIT_C: stall_expected=opcode==5'h1b && code==1 && subcode==1;
            U_WAIT_FA: stall_expected=opcode==5'h1b && code==2 && subcode==0;
            U_WAIT_FC: stall_expected=opcode==5'h1b && code==2 && subcode==1;
            ACTIVE_ENTRY: stall_expected=(a_req || a_rsp) && subcode==SC_ACTIVE;
            PM_REQ: stall_expected=a_rsp && (subcode==SC_L1 || subcode==SC_L2);
            default: ;
        endcase
        stall_expected=stall_expected && a_stall;
        receive_expected=0;
        case (phase)
            D_WAIT_A,U_WAIT_A: receive_expected=opcode==5'h1b && code==1 && subcode==0;
            D_WAIT_C,U_WAIT_C: receive_expected=opcode==5'h1b && code==1 && subcode==1;
            U_WAIT_FA: receive_expected=opcode==5'h1b && code==2 && subcode==0;
            U_WAIT_FC: receive_expected=opcode==5'h1b && code==2 && subcode==1;
            default: ;
        endcase
    end

    assign sb_packet_o=tx_packet;
    // Trained speed and width (UCIe 3.1.1.1 and 3.7), relevant only while RDI is
    // Active or Retrain. The PHY must not train above 8 GT/s for an Adapter
    // without Retry; if it does, the link is refused before negotiation.
    wire speed_relevant=rdi_active || rdi_state_sts_i==ST_RETRAIN;
    wire link_reserved=rdi_speedmode_i>SPEED_32GT || rdi_lnk_cfg_i<WIDTH_X8 ||
                       rdi_lnk_cfg_i>WIDTH_X256;
    wire link_too_fast=rdi_speedmode_i>MAX_SPEED_NO_RETRY;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin speedmode_o<='0; lnk_cfg_o<='0; end
        else if (speed_relevant) begin
            speedmode_o<=rdi_speedmode_i; lnk_cfg_o<=rdi_lnk_cfg_i;
        end else if (rdi_state_sts_i==ST_RESET) begin speedmode_o<='0; lnk_cfg_o<='0; end
    end
    logic clk_req_q,wake_need;
    wire rdi_gated=clock_gated_state(rdi_state_sts_i);
    wire rdi_awake=!rdi_gated || (rdi_wake_req_o && rdi_wake_ack_i);
    assign wake_need=rdi_gated && (rdi_state_req_o!=rdi_state_sts_i || rdi_linkerror_o ||
        tx_pending || (phase==WAIT_PHY && rdi_inband_pres_i));
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clk_req_q<=0; rdi_clk_ack_o<=0; rdi_wake_req_o<=0;
        end else begin
            clk_req_q<=rdi_clk_req_i;
            if (!(clk_hold_i && !rdi_clk_ack_o)) rdi_clk_ack_o<=clk_req_q;
            // Four-phase: rise only with pl_wake_ack=0, fall only with it at 1.
            if (!rdi_wake_req_o) rdi_wake_req_o<=wake_need && !rdi_wake_ack_i;
            else if (rdi_wake_ack_i && !wake_need) rdi_wake_req_o<=0;
        end
    end
    assign sb_valid_o=rst_n && tx_pending && credits!=0 && rdi_awake;
    assign sb_credits_o=credits;
    assign fin_adapter_o=fin_adapter;
    assign fin_cxl_o=fin_cxl;
    assign negotiated_o=negotiated;
    assign abort_o=phase==FAILED;
    assign rdi_linkerror_o=rst_n && phase==FAILED && !clear_req;
    assign mb_tx_open_o=rdi_active && (phase==RUN || phase==LR_REQ || phase==DIS_REQ);
    assign mb_rx_open_o=(phase==ACTIVE_ENTRY && rsp_done) ||
        phase inside {RUN,PM_REQ,LR_REQ,DIS_REQ};
    assign tx_block_o=phase inside {LR_REQ,LINKRESET,DIS_REQ,DISABLED,FAILED} ||
        remote_down || (down_req && phase inside {RUN,PM_STATE,RETRAIN,ACTIVE_ENTRY});
    always_comb begin
        case (phase)
            ACTIVE_ENTRY: adapter_state_o=reentry ? ST_RETRAIN : ST_RESET;
            RUN: adapter_state_o=pmnak ? ST_PMNAK : ST_ACTIVE;
            PM_REQ,LR_REQ,DIS_REQ: adapter_state_o=ST_ACTIVE;
            PM_STATE: adapter_state_o=pm_kind;
            RETRAIN: adapter_state_o=ST_RETRAIN;
            LINKRESET: adapter_state_o=ST_LINKRESET;
            DISABLED: adapter_state_o=ST_DISABLED;
            FAILED: adapter_state_o=ST_LINKERROR;
            default: adapter_state_o=ST_RESET;
        endcase
        case (phase)
            WAIT_PHY: rdi_state_req_o=nop_cycle ? ST_NOP : ST_ACTIVE;
            RUN,PM_REQ,LR_REQ,DIS_REQ,ACTIVE_ENTRY:
                rdi_state_req_o=retrain_pend ? ST_RETRAIN : ST_ACTIVE;
            // A PM request stays until the RDI resolves it (8.1.7). After a
            // refusal, Active is requested and PM is retried later.
            PM_STATE: rdi_state_req_o=pm_nak || rdi_state_sts_i==ST_PMNAK ||
                                      (pm_seen && upper_req_i==ST_ACTIVE) ? ST_ACTIVE : pm_kind;
            RETRAIN: rdi_state_req_o=nop_cycle ? ST_NOP : ST_ACTIVE;
            LINKRESET: rdi_state_req_o=(rdi_state_sts_i==ST_LINKRESET && upper_req_i==ST_ACTIVE) ?
                                       ST_ACTIVE : ST_LINKRESET;
            DISABLED: rdi_state_req_o=(rdi_state_sts_i==ST_DISABLED && upper_req_i==ST_ACTIVE) ?
                                      ST_ACTIVE : ST_DISABLED;
            // Active leaves LinkError only; once the PHY is in Reset, restart()
            // repeats the presence and NOP sequence.
            FAILED: rdi_state_req_o=clear_req && rdi_state_sts_i!=ST_RESET ? ST_ACTIVE : ST_NOP;
            default: rdi_state_req_o=ST_ACTIVE;
        endcase
        // The RDI may reach LinkReset/Disabled (requested by the remote PHY)
        // one cycle before this controller follows; an Active request in that
        // cycle would be an exit request, so hold the RDI state instead.
        if ((rdi_state_sts_i==ST_LINKRESET || rdi_state_sts_i==ST_DISABLED) &&
            !(phase inside {LINKRESET,DISABLED}))
            rdi_state_req_o=rdi_state_sts_i;
        if (!rst_n) rdi_state_req_o=ST_NOP;
    end

    task automatic send_packet(input bit data_valid,input logic [7:0] c,s,
        input logic [63:0] d);
        tx_packet<=sb_message(data_valid,c,s,16'b0,d);
        tx_pending<=1;
    endtask
    task automatic fail(input error_t cause);
        error_o<=cause;
        if (first_error_o==ERR_NONE) first_error_o<=cause;
        phase<=FAILED;
        tx_pending<=0; rsp_due<=0;
        clear_req<=0;
    endtask
    task automatic restart();
        phase<=WAIT_PHY; nop_cycle<=1;
        negotiated<=0; fin_c_issued<=0; reentry<=0; from_pm<=0; retrain_pend<=0;
        peer_req<=0; peer_rsp<=0; req_issued<=0; rsp_issued<=0; req_done<=0; rsp_done<=0;
        pmnak<=0; dp_pm_pend<=0; remote_down<=0; remote_down_dis<=0; rsp_due<=0;
        pm_seen<=0; pm_nak<=0;
        tx_pending<=0; fin_adapter<='0; fin_cxl<='0; peer_adapter<='0; peer_cxl<='0;
    endtask
    task automatic begin_entry(input bit re);
        phase<=ACTIVE_ENTRY; reentry<=re;
        peer_rsp<=0; req_issued<=0; rsp_issued<=0; req_done<=0; rsp_done<=0;
    endtask
    // Respond (once the FDI TX is at a flit boundary) and enter the state.
    task automatic accept_down(input bit dis);
        remote_down<=1; remote_down_dis<=dis;
    endtask

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase<=WAIT_PHY; previous_phase<=WAIT_PHY;
            tx_packet<='0; tx_pending<=0; credits<=2;
            local_adv<='0; peer_adapter<='0; local_cxl<='0; peer_cxl<='0;
            fin_adapter<='0; fin_cxl<='0;
            negotiated<=0; fin_c_issued<=0; reentry<=0; from_pm<=0; nop_cycle<=1;
            retrain_pend<=0; clear_req<=0;
            peer_req<=0; peer_rsp<=0; req_issued<=0; rsp_issued<=0; req_done<=0; rsp_done<=0;
            pmnak<=0; dp_pm_pend<=0; remote_down<=0; remote_down_dis<=0;
            pm_seen<=0; pm_nak<=0;
            pm_kind<=ST_L1; dp_pm_kind<=ST_L1; rsp_sc<=0; rsp_due<=0;
            error_o<=ERR_NONE; first_error_o<=ERR_NONE; timer<=0; aux<=0;
            sb_tx_count_o<=0; sb_rx_count_o<=0;
        end else begin
            previous_phase<=phase;
            if (phase!=PM_STATE) begin pm_seen<=0; pm_nak<=0; end
            if (phase!=WAIT_PHY && phase!=RETRAIN) nop_cycle<=1;
            case ({sb_credit_return_i,tx_fire})
                2'b10: credits<=credits+1'b1;
                2'b01: credits<=credits-1'b1;
                default: ;
            endcase
            if (tx_fire) begin
                tx_pending<=0;
                sb_tx_count_o<=sb_tx_count_o+1'b1;
                if (tx_packet[4:0]==5'h12 && tx_packet[23:16]==3 && tx_packet[39:32]==SC_ACTIVE)
                    req_done<=1;
                if (tx_packet[4:0]==5'h12 && tx_packet[23:16]==4 && tx_packet[39:32]==SC_ACTIVE)
                    rsp_done<=1;
            end
            if (sb_valid_i) sb_rx_count_o<=sb_rx_count_o+1'b1;
            if (retrain_req_i && phase==RUN) retrain_pend<=1;
            if (error_clear_i && phase==FAILED) clear_req<=1;

            // One deadline for the complete capability exchange; separate
            // deadlines for Active entry (from the first Active request sent or
            // received) and for each awaited LinkMgmt response.
            if (!(negotiating || phase inside {ACTIVE_ENTRY,PM_REQ,LR_REQ,DIS_REQ}) ||
                (phase!=previous_phase && phase inside {ACTIVE_ENTRY,PM_REQ,LR_REQ,DIS_REQ}) ||
                (sb_valid_i && stall_expected) ||
                (phase==ACTIVE_ENTRY && !req_issued && !peer_req)) timer<=0;
            else if (rdi_active || !negotiating) timer<=timer+1;

            if (phase==FAILED) begin
                // LinkError exit (8.3.2.7): software clears the error status;
                // the PHY enforces minimum residency before reaching Reset.
                if (clear_req && rdi_state_sts_i==ST_RESET && !tx_pending) begin
                    restart(); error_o<=ERR_NONE; clear_req<=0;
                end
            end else if (datapath_fault_i!=ERR_NONE) fail(datapath_fault_i);
            else if (upper_fault_i!=ERR_NONE) fail(upper_fault_i);
            else if (rdi_state_sts_i==ST_LINKERROR)
                fail(linkerror_remote_i ? ERR_REMOTE : ERR_PHY);
            else if (rdi_active && link_reserved) fail(ERR_PHY);
            else if (rdi_active && link_too_fast) fail(ERR_MODE);
            else if (sb_valid_i && !sb_parity_ok(sb_packet_i)) fail(ERR_SB_PARITY);
            else if (sb_valid_i && !header_valid) fail(ERR_SB_PROTOCOL);
            else if ((negotiating || (phase==ACTIVE_ENTRY && !reentry)) &&
                         rdi_state_sts_i==ST_RESET) restart();
            else if ((negotiating || (phase==ACTIVE_ENTRY && !reentry)) && !rdi_active)
                fail(ERR_PHY);
            else if ((negotiating || phase==ACTIVE_ENTRY) && rdi_active &&
                     timer>=TIMEOUT_CYCLES-1 && !(sb_valid_i && stall_expected))
                fail(ERR_TIMEOUT);
            else if (phase inside {RUN,PM_REQ,LR_REQ,DIS_REQ} || (phase==ACTIVE_ENTRY && reentry))
                begin
                case (rdi_state_sts_i)
                    ST_ACTIVE: run_phase();
                    // A LinkReset/Disabled request already sent still stands: enter
                    // as from Retrain, or its response would find RETRAIN.
                    ST_RETRAIN: if (phase inside {LR_REQ,DIS_REQ}) enter_down(phase==DIS_REQ);
                    else begin
                        phase<=RETRAIN; from_pm<=0; retrain_pend<=0; dp_pm_pend<=0;
                    end
                    ST_LINKRESET: enter_down(0);
                    ST_DISABLED: enter_down(1);
                    default: fail(ERR_PHY);
                endcase
            end else begin
                case (phase)
                    WAIT_PHY: begin
                        // Messages before the fresh exchange belong to a previous
                        // activation attempt; they cannot advance this one.
                        // NOP stays until the PHY has sampled it while awake.
                        nop_cycle<=!rdi_inband_pres_i || (nop_cycle && !rdi_awake);
                        // The peer can take a link that never became Active down.
                        if (rdi_state_sts_i==ST_LINKRESET) enter_down(0);
                        else if (rdi_state_sts_i==ST_DISABLED) enter_down(1);
                        else if (rdi_active) begin
                            phase<=IS_DP ? D_ADV_A : U_WAIT_A; timer<=0;
                        end
                    end
                    RETRAIN: begin
                        nop_cycle<=0;
                        // First, so that LinkReset/Disabled or a fault handled in
                        // the same clock wins over the return to Active.
                        if (rdi_active && !nop_cycle) begin_entry(1);
                        if (sb_valid_i) down_or_latch();
                        else if (down_req && !tx_pending) request_down_direct();
                        case (rdi_state_sts_i)
                            ST_ACTIVE,ST_RETRAIN: ;
                            ST_LINKRESET: enter_down(0);
                            ST_DISABLED: enter_down(1);
                            default: fail(ERR_PHY);
                        endcase
                    end
                    PM_STATE: begin
                        // Nothing else is processed until the RDI resolved the PM
                        // request; the peer's LinkReset/Disabled waits as well.
                        // Retrain instead of PM needs NOP->Active, as from Active. It
                        // comes first for the same reason as in RETRAIN.
                        if (rdi_state_sts_i==ST_RETRAIN) begin
                            phase<=RETRAIN; from_pm<=pm_seen; nop_cycle<=!pm_seen;
                        end
                        if (sb_valid_i) down_or_latch();
                        else if (pm_resolved && remote_down && !tx_pending) begin
                            send_after_down(remote_down_dis ? SC_DISABLE : SC_LINKRESET);
                            enter_down(remote_down_dis);
                        end else if (pm_resolved && down_req && !tx_pending) request_down_direct();
                        else if (pm_nak && rdi_active) begin
                            aux<=aux+1;
                            // Back in Active without a PM state in between (L1). A
                            // refused L2 retries first, since L2 exits through Reset.
                            if (pm_kind==ST_L1 && (peer_req || upper_req_i==ST_ACTIVE)) begin_entry(1);
                            else if (aux>=RDI_PM_RETRY) pm_nak<=0;
                        end
                        case (rdi_state_sts_i)
                            ST_L1,ST_L2: pm_seen<=1;
                            ST_ACTIVE,ST_RETRAIN: ;
                            ST_PMNAK: begin pm_nak<=1; aux<=0; end
                            ST_RESET: if (pm_kind==ST_L2) restart(); else fail(ERR_PHY);
                            ST_LINKRESET: enter_down(0);
                            ST_DISABLED: enter_down(1);
                            default: fail(ERR_PHY);
                        endcase
                    end
                    ACTIVE_ENTRY: active_entry();
                    LINKRESET,DISABLED: begin
                        // The peer's Disabled can overtake this LinkReset: follow, or
                        // the RDI would never be asked to leave Disabled.
                        if (rdi_state_sts_i==ST_DISABLED) phase<=DISABLED;
                        // Late responses/duplicate requests are ignored here.
                        if (sb_valid_i) begin
                            if (a_req || a_rsp) begin
                                if (a_req && subcode==SC_DISABLE && phase==LINKRESET) begin
                                    phase<=DISABLED; rsp_sc<=SC_DISABLE; rsp_due<=1;
                                end
                            end else fail(ERR_SB_PROTOCOL);
                        end
                        if (phase==LINKRESET && upper_req_i==ST_DISABLED) phase<=DISABLED;
                        if (rsp_due && !tx_pending) begin
                            send_packet(0,4,rsp_sc,0); rsp_due<=0;
                        end
                        case (rdi_state_sts_i)
                            ST_RESET: if (!tx_pending && !rsp_due) restart();
                            default: ;
                        endcase
                    end
                    default: negotiate();
                endcase
            end
        end
    end

    // ---------------- Adapter LSM while RDI is Active -----------------------
    task automatic run_phase();
        if (phase==ACTIVE_ENTRY) active_entry();
        else begin
            if (phase!=RUN) aux<=0;
            if (sb_valid_i) handle_run_message();
            else begin
                case (phase)
                    RUN,PM_REQ: begin
                        // Destructive requests wait for the FDI flit boundary.
                        if (remote_down) begin
                            if (boundary && !tx_pending) begin
                                send_packet(0,4,remote_down_dis ? SC_DISABLE : SC_LINKRESET,0);
                                enter_down(remote_down_dis);
                            end
                        end else if (phase==PM_REQ) begin
                            if (timer>=TIMEOUT_CYCLES-1) fail(ERR_TIMEOUT);
                        end else if (down_req) begin
                            if (boundary && !tx_pending) request_down();
                        end else if (IS_DP) begin
                            if (dp_pm_pend) begin
                                aux<=aux+1;
                                if (!tx_pending && upper_req_i==dp_pm_kind && mb_tx_idle_i) begin
                                    send_packet(0,4,dp_pm_kind==ST_L2 ? SC_L2 : SC_L1,0);
                                    phase<=PM_STATE; pm_kind<=dp_pm_kind; dp_pm_pend<=0;
                                end else if (!tx_pending && aux>=PM_NAK_CYCLES-1) begin
                                    send_packet(0,4,SC_PMNAK,0); dp_pm_pend<=0;
                                end
                            end
                        end else begin
                            // UP: idle hysteresis, then PM request; >=2us after PMNAK.
                            if (pmnak && upper_req_i==ST_ACTIVE) pmnak<=0;
                            if ((upper_req_i==ST_L1 || upper_req_i==ST_L2) && mb_tx_idle_i) begin
                                if (aux<(pmnak ? PM_RETRY_CYCLES : PM_HOLDOFF_CYCLES)) aux<=aux+1;
                                else if (!tx_pending) begin
                                    send_packet(0,3,upper_req_i==ST_L2 ? SC_L2 : SC_L1,0);
                                    pm_kind<=upper_req_i; phase<=PM_REQ;
                                end
                            end else if (!pmnak) aux<=0;
                        end
                        if (rsp_due && !tx_pending) begin send_packet(0,4,rsp_sc,0); rsp_due<=0; end
                    end
                    LR_REQ,DIS_REQ: begin
                        if (timer>=TIMEOUT_CYCLES-1) enter_down(phase==DIS_REQ);
                        if (rsp_due && !tx_pending) begin send_packet(0,4,rsp_sc,0); rsp_due<=0; end
                    end
                    default: ;
                endcase
            end
        end
    endtask

    task automatic handle_run_message();
        if (!(a_req || a_rsp) || !a_info_ok) fail(ERR_SB_PROTOCOL);
        else if (a_stall) begin end
        else if (a_req) begin
            case (subcode)
                SC_ACTIVE: begin rsp_sc<=SC_ACTIVE; rsp_due<=1; end // repeated request
                SC_L1,SC_L2: if (!IS_DP || dp_pm_pend) fail(ERR_SB_PROTOCOL);
                    else if (phase!=RUN || remote_down) begin rsp_sc<=SC_PMNAK; rsp_due<=1; end
                    else begin dp_pm_pend<=1; dp_pm_kind<=subcode==SC_L2 ? ST_L2 : ST_L1; aux<=0; end
                SC_LINKRESET: if (phase==DIS_REQ) begin end      // Disabled has priority
                    else if (phase==LR_REQ) begin send_after_down(SC_LINKRESET); enter_down(0); end
                    else accept_down(0);
                SC_DISABLE: if (phase inside {LR_REQ,DIS_REQ}) begin
                        send_after_down(SC_DISABLE); enter_down(1);
                    end else accept_down(1);
                default: fail(ERR_SB_PROTOCOL);
            endcase
        end else begin
            case (subcode)
                SC_L1,SC_L2: if (phase==PM_REQ && subcode==(pm_kind==ST_L2 ? SC_L2 : SC_L1))
                        phase<=PM_STATE;
                    else fail(ERR_SB_PROTOCOL);
                SC_PMNAK: if (phase==PM_REQ) begin phase<=RUN; pmnak<=1; aux<=0; end
                    else fail(ERR_SB_PROTOCOL);
                SC_LINKRESET: if (phase==LR_REQ) enter_down(0);
                    else if (phase!=DIS_REQ) fail(ERR_SB_PROTOCOL);
                SC_DISABLE: if (phase==DIS_REQ) enter_down(1);
                    else fail(ERR_SB_PROTOCOL);
                default: fail(ERR_SB_PROTOCOL);
            endcase
        end
    endtask

    task automatic send_after_down(input logic [7:0] sc);
        rsp_sc<=sc; rsp_due<=1;
    endtask
    task automatic request_down();
        send_packet(0,3,upper_req_i==ST_DISABLED ? SC_DISABLE : SC_LINKRESET,0);
        phase<=upper_req_i==ST_DISABLED ? DIS_REQ : LR_REQ;
    endtask
    // From PM or Retrain: announce and enter; the PHY's request carries it as well.
    task automatic request_down_direct();
        send_packet(0,3,upper_req_i==ST_DISABLED ? SC_DISABLE : SC_LINKRESET,0);
        enter_down(upper_req_i==ST_DISABLED);
    endtask
    task automatic enter_down(input bit dis);
        phase<=dis ? DISABLED : LINKRESET;
        remote_down<=0; dp_pm_pend<=0; retrain_pend<=0;
    endtask
    // Sideband while RDI is not Active: only Active-entry and destructive
    // requests are meaningful. Late PM responses are ignored.
    task automatic down_or_latch();
        if (!(a_req || a_rsp) || !a_info_ok) fail(ERR_SB_PROTOCOL);
        else if (a_req && subcode==SC_ACTIVE) peer_req<=1;
        else if (a_req && (subcode==SC_L1 || subcode==SC_L2)) begin
            if (!tx_pending) send_packet(0,4,SC_PMNAK,0);
        end else if (a_req && (subcode==SC_LINKRESET || subcode==SC_DISABLE) &&
                     phase==PM_STATE && !pm_resolved) accept_down(subcode==SC_DISABLE);
        else if (a_req && subcode==SC_LINKRESET) begin
            send_after_down(SC_LINKRESET); enter_down(0);
        end else if (a_req && subcode==SC_DISABLE) begin
            send_after_down(SC_DISABLE); enter_down(1);
        end else if (a_rsp && subcode inside {SC_L1,SC_L2,SC_PMNAK,SC_ACTIVE}) begin end
        else fail(ERR_SB_PROTOCOL);
    endtask

    task automatic active_entry();
        if (sb_valid_i) begin
            if (a_req && a_info_ok && subcode==SC_ACTIVE) begin
                if (!a_stall) peer_req<=1;
            end else if (a_rsp && a_info_ok && subcode==SC_ACTIVE && req_issued) begin
                if (!a_stall) peer_rsp<=1;
            end else if (a_req && info==0 && (subcode==SC_LINKRESET || subcode==SC_DISABLE)) begin
                send_after_down(subcode); enter_down(subcode==SC_DISABLE);
            end else if (IS_DP && a_req && info==0 && (subcode==SC_L1 || subcode==SC_L2) &&
                         rsp_done && !dp_pm_pend) begin
                // The UP is Active since our response and can ask for PM one clock
                // behind its own response: answer from RUN.
                dp_pm_pend<=1; dp_pm_kind<=subcode==SC_L2 ? ST_L2 : ST_L1;
            end else if (reentry && a_rsp && subcode inside {SC_L1,SC_L2,SC_PMNAK}) begin end
            else fail(ERR_SB_PROTOCOL);
        end
        if (!tx_pending) begin
            if (peer_req && !rsp_issued) begin
                send_packet(0,4,SC_ACTIVE,0); rsp_issued<=1;
            // LinkReset and Disabled go down from Active: finish the entry first,
            // as the peer is waiting for it.
            end else if ((reentry || upper_req_i==ST_ACTIVE || down_req) && !req_issued) begin
                send_packet(0,3,SC_ACTIVE,0); req_issued<=1;
            end
        end
        if (req_done && rsp_done && peer_rsp) begin
            phase<=RUN; peer_req<=0; aux<=0; pmnak<=0;
        end
    endtask

    task automatic negotiate();
        if (sb_valid_i && stall_expected) begin end
        else if (sb_valid_i && cap_stall) begin end  // unrelated Stall: no effect
        else if (sb_valid_i && (a_req || a_rsp) && (subcode==SC_LINKRESET || subcode==SC_DISABLE)) begin end
        else if (sb_valid_i && !receive_expected) fail(ERR_SB_PROTOCOL);
        else begin
            case (phase)
                D_ADV_A: if (!tx_pending) begin
                    local_adv<=role_caps(adapter_caps_i & ADAPTER_IMPL_MASK,1);
                    send_packet(1,1,0,role_caps(adapter_caps_i & ADAPTER_IMPL_MASK,1));
                    phase<=D_WAIT_A;
                end
                D_WAIT_A: if (sb_valid_i) begin
                    if (info!=0) fail(ERR_SB_PROTOCOL);
                    else if (!adapter_adv_valid(rx_data,0) ||
                             !adapter_fin_supported(resolve_adapter(local_adv,rx_data)))
                        fail(ERR_MODE);
                    else begin
                        peer_adapter<=rx_data; fin_adapter<=resolve_adapter(local_adv,rx_data);
                        phase<=D_FIN_A;
                    end
                end
                D_FIN_A: if (!tx_pending) begin
                    send_packet(1,2,0,fin_adapter); phase<=D_ADV_C;
                end
                D_ADV_C: if (!tx_pending) begin
                    local_cxl<=cxl_caps_i & CXL_IMPL_MASK;
                    send_packet(1,1,1,cxl_caps_i & CXL_IMPL_MASK); phase<=D_WAIT_C;
                end
                D_WAIT_C: if (sb_valid_i) begin
                    if (info!=0) fail(ERR_SB_PROTOCOL);
                    else if (!cxl_fin_supported(resolve_cxl(local_cxl,rx_data))) fail(ERR_MODE);
                    else begin
                        peer_cxl<=rx_data; fin_cxl<=resolve_cxl(local_cxl,rx_data);
                        phase<=D_FIN_C;
                    end
                end
                D_FIN_C: begin
                    if (!tx_pending && !fin_c_issued) begin
                        send_packet(1,2,1,fin_cxl); fin_c_issued<=1;
                    end
                    if (tx_fire && tx_packet[4:0]==5'h1b && tx_packet[23:16]==2 &&
                        tx_packet[39:32]==1) begin
                        negotiated<=1; begin_entry(0);
                    end
                end
                U_WAIT_A: if (sb_valid_i) begin
                    if (info!=0) fail(ERR_SB_PROTOCOL);
                    else if (!adapter_adv_valid(rx_data,1)) fail(ERR_MODE);
                    else begin peer_adapter<=rx_data; phase<=U_ADV_A; end
                end
                U_ADV_A: if (!tx_pending) begin
                    local_adv<=role_caps(adapter_caps_i & ADAPTER_IMPL_MASK,0);
                    send_packet(1,1,0,role_caps(adapter_caps_i & ADAPTER_IMPL_MASK,0));
                    phase<=U_WAIT_FA;
                end
                U_WAIT_FA: if (sb_valid_i) begin
                    if (info!=0) fail(ERR_SB_PROTOCOL);
                    else if (((rx_data & (ADAPTER_FIELD_MASK | (64'h3<<21)))!=
                              resolve_adapter(peer_adapter,local_adv)) ||
                             !adapter_fin_supported(rx_data)) fail(ERR_MODE);
                    else begin fin_adapter<=rx_data & (ADAPTER_FIELD_MASK | (64'h3<<21)); phase<=U_WAIT_C; end
                end
                U_WAIT_C: if (sb_valid_i) begin
                    if (info!=0) fail(ERR_SB_PROTOCOL);
                    else begin peer_cxl<=rx_data; phase<=U_ADV_C; end
                end
                U_ADV_C: if (!tx_pending) begin
                    local_cxl<=cxl_caps_i & CXL_IMPL_MASK;
                    send_packet(1,1,1,cxl_caps_i & CXL_IMPL_MASK); phase<=U_WAIT_FC;
                end
                U_WAIT_FC: if (sb_valid_i) begin
                    if (info!=0) fail(ERR_SB_PROTOCOL);
                    else if ((rx_data & CXL_FIELD_MASK)!=resolve_cxl(peer_cxl,local_cxl) ||
                             !cxl_fin_supported(rx_data & CXL_FIELD_MASK)) fail(ERR_MODE);
                    else begin
                        fin_cxl<=rx_data & CXL_FIELD_MASK; negotiated<=1; begin_entry(0);
                    end
                end
                default: fail(ERR_SB_PROTOCOL);
            endcase
        end
    endtask
`ifndef SYNTHESIS
    assert property (@(posedge clk) disable iff(!rst_n) credits<=2)
        else $fatal(1,"Sideband credit overflow");
`endif
endmodule
