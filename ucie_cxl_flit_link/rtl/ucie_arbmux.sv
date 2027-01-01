`timescale 1ns/1ps
// CXL ARB/MUX control for UCIe Formats 2 and 4 (CXL 256B Flit Mode ALMP rules
// for both, per UCIe 1.0 section 3.5; CXL 3.0 chapter 5): one vLSM per protocol interface (index 0 = CXL.io, 1 =
// CXL.cachemem), ALMP generation and checking, FDI state/handshake signals,
// and the resolved request to the Adapter LSM.
//
// Implemented FDI handshakes per protocol interface:
//   * pl_rx_active_req/lp_rx_active_sts (UCIe 8.2.6) gates Status{Active}.
//   * pl_stallreq/lp_stallack (UCIe 8.3.1) before PM entry only (flit mode).
//   * lp_wake_req/pl_wake_ack and pl_clk_req/lp_clk_ack: in Reset, PM,
//     LinkReset and Disabled the interface is treated as clock gated, so
//     lp_state_req is only sampled while a wake or clock handshake is complete
//     and the adapter only raises pl_inband_pres, pl_rx_active_req, or leaves
//     a gated state while pl_clk_req=lp_clk_ack=1.
// vLSM Retrain is not used for Active links (256B mode); L1 exit passes
// through Retrain and L2 exit through Reset, also while the Adapter stays
// Active for the other vLSM. PM entry is initiated only by the Upstream Port.
module ucie_arbmux #(
    parameter bit IS_DP=1,
    parameter int PM_NAK_CYCLES=100,
    parameter int PM_TIMEOUT_CYCLES=4000
) (
    input logic clk,rst_n,
    input logic [1:0][3:0] lp_state_req_i,
    input logic [1:0] lp_rx_active_sts_i,lp_stallack_i,lp_wake_req_i,lp_clk_ack_i,
    input logic [1:0] lp_linkerror_i,
    output logic [1:0][3:0] pl_state_sts_o,
    output logic [1:0] pl_inband_pres_o,pl_protocol_vld_o,pl_rx_active_req_o,
    output logic [1:0] pl_stallreq_o,pl_wake_ack_o,pl_clk_req_o,
    input logic [3:0] adapter_state_i,
    input logic adapter_mb_open_i,mb_rx_open_i,negotiated_i,adapter_tx_block_i,
    input logic [63:0] fin_cxl_i,
    output logic [3:0] upper_req_o,
    output ucie_flit_pkg::error_t fault_o,
    output logic [1:0] tx_open_o,tx_eligible_o,rx_open_o,discard_o,
    output logic [1:0] almp_rx_mode_o,
    output logic almp_tx_valid_o,
    output logic [31:0] almp_tx_bytes_o,
    input logic almp_tx_taken_i,
    input logic almp_rx_valid_i,
    input logic [31:0] almp_rx_bytes_i,
    input logic [1:0] tx_boundary_i,tx_empty_i,rx_empty_i,
    output logic [1:0][3:0] pm_phase_o
);
    import ucie_flit_pkg::*;
    typedef enum logic [3:0] {
        PM_IDLE,PM_DECIDE,PM_STALL,PM_UNSTALL,PM_DRAIN,PM_WAIT,PM_CLOSE,PM_CLOSED,PM_SEND
    } pm_t;
    logic [3:0] vst[2],req_seen[2],pm_kind[2];
    pm_t pm[2];
    logic [1:0] enabled,awake,gated,clk_ok,io_up;
    logic [1:0] saw_nop,req_sent,tx_done,rx_req,rx_on,rx_req_q,pm_blocked,l2_wake,l2_exit,exit_nop;
    logic [1:0] sts_act_pend,sts_pmnak_pend,sts_pm_pend,req_act_pend,req_pm_pend;
    logic [1:0] stallreq,wake_ack,clk_req,inband,closing;
    int unsigned pm_timer[2];
    logic adapter_ok_for_tx;
    logic heard_dp,fault_seen;
    error_t fault_q;

    // ---------------- received ALMP decode (complete CRC-checked flits) -----
    wire [7:0] a_msg=almp_rx_bytes_i[15:8];
    wire [7:0] a_b2=almp_rx_bytes_i[23:16];
    wire [3:0] a_inst=almp_rx_bytes_i[27:24];
    wire a_req=a_b2[7];
    wire [3:0] a_state=a_b2[3:0];
    wire a_target_ok=a_inst==VLSM_IO || (a_inst==VLSM_CM && enabled[P_CM]);
    wire a_valid=a_msg==8'h08 && a_target_ok;
    wire [1:0] a_p_sel={a_valid && a_inst==VLSM_CM, a_valid && a_inst==VLSM_IO};
    wire a_req_pm=a_state==ST_L1 || a_state==ST_L2 || a_state==4'h3; // DAPM->L1.0
    wire [3:0] a_req_kind=a_state==ST_L2 ? ST_L2 : ST_L1;

    assign enabled[P_IO]=negotiated_i && fin_cxl_i[1];
    assign enabled[P_CM]=negotiated_i && (fin_cxl_i[2] || fin_cxl_i[3]);
    for (genvar p=0;p<2;p++) begin : gen_comb
        assign gated[p]=vst[p]==ST_RESET || vst[p]==ST_L1 || vst[p]==ST_L2 ||
                        vst[p]==ST_LINKRESET || vst[p]==ST_DISABLED;
        assign clk_ok[p]=clk_req[p] && lp_clk_ack_i[p];
        assign awake[p]=!gated[p] || (lp_wake_req_i[p] && wake_ack[p]) || clk_ok[p];
        // A vLSM in Reset after its own L2 exit does not hold back the other one.
        assign io_up[p]=!((vst[p]==ST_RESET && !l2_exit[p]) || vst[p]==ST_LINKRESET ||
                          vst[p]==ST_DISABLED || vst[p]==ST_LINKERROR);
        assign pl_state_sts_o[p]=vst[p];
        assign pl_inband_pres_o[p]=inband[p];
        assign pl_protocol_vld_o[p]=inband[p];
        assign pl_rx_active_req_o[p]=rx_req_q[p];
        assign pl_stallreq_o[p]=stallreq[p];
        assign pl_wake_ack_o[p]=wake_ack[p];
        assign pl_clk_req_o[p]=clk_req[p];
        assign tx_open_o[p]=vst[p]==ST_ACTIVE && !pm_blocked[p] && adapter_ok_for_tx;
        assign tx_eligible_o[p]=vst[p]==ST_ACTIVE && (p==P_IO || io_up[P_IO]);
        assign rx_open_o[p]=rx_on[p];
        assign discard_o[p]=vst[p]==ST_LINKRESET || vst[p]==ST_DISABLED || vst[p]==ST_LINKERROR;
        assign closing[p]=pm[p] inside {PM_CLOSE,PM_CLOSED,PM_SEND};
        assign pm_phase_o[p]=pm[p];
    end
    // FDI TX is closed (at a flit boundary; mid-flit beats are still accepted)
    // while the adapter negotiates a destructive transition.
    assign adapter_ok_for_tx=!adapter_tx_block_i;
    assign almp_rx_mode_o=(adapter_state_i==ST_LINKRESET || adapter_state_i==ST_DISABLED ||
                           adapter_state_i==ST_LINKERROR) ? 2'd2 :
                          mb_rx_open_i ? 2'd1 : 2'd0;

    // ---------------- request to the Adapter LSM (CXL Table 5-2) ------------
    logic any_dis,any_lr,all_pm,all_l2,any_exit;
    always_comb begin
        any_dis=0; any_lr=0; all_pm=enabled[P_IO]; all_l2=1; any_exit=0;
        for (int p=0;p<2;p++) if (enabled[p] || discard_o[p]) begin
            if (req_seen[p]==ST_DISABLED && vst[p]!=ST_DISABLED) any_dis=1;
            if (req_seen[p]==ST_LINKRESET && vst[p]!=ST_LINKRESET && vst[p]!=ST_DISABLED) any_lr=1;
            // Exit is requested only once the discarded queues are empty, so
            // no flit from before the reset can reach the fresh activation.
            if ((vst[p]==ST_LINKRESET || vst[p]==ST_DISABLED) && exit_nop[p] &&
                req_seen[p]==ST_ACTIVE && tx_empty_i==2'b11 && rx_empty_i==2'b11) any_exit=1;
            if (enabled[p]) begin
                if (!((vst[p]==ST_L1 || vst[p]==ST_L2) && !l2_wake[p])) all_pm=0;
                if (vst[p]!=ST_L2) all_l2=0;
            end
        end
        if (any_dis) upper_req_o=ST_DISABLED;
        else if (any_lr) upper_req_o=ST_LINKRESET;
        else if (any_exit) upper_req_o=ST_ACTIVE;
        else if (adapter_state_i==ST_LINKRESET || adapter_state_i==ST_DISABLED ||
                 adapter_state_i==ST_LINKERROR) upper_req_o=ST_NOP;
        else if (all_pm && !almp_tx_valid_o) upper_req_o=all_l2 ? ST_L2 : ST_L1;
        else if (req_seen[P_IO]==ST_ACTIVE || req_seen[P_CM]==ST_ACTIVE ||
                 io_up!=2'b00) upper_req_o=ST_ACTIVE;
        else upper_req_o=ST_NOP;
    end

    // ---------------- ALMP transmit selection --------------------------------
    // Status obligations first, then requests; CXL.io before cachemem.
    logic [2:0] almp_kind; // 0 sts act,1 sts pmnak,2 sts pm,3 req act,4 req pm
    logic almp_p;
    always_comb begin
        almp_tx_valid_o=0; almp_kind=0; almp_p=0;
        for (int k=4;k>=0;k--) for (int p=1;p>=0;p--) begin
            if ((k==0 && sts_act_pend[p]) || (k==1 && sts_pmnak_pend[p]) ||
                (k==2 && sts_pm_pend[p]) || (k==3 && req_act_pend[p]) ||
                (k==4 && req_pm_pend[p])) begin
                almp_tx_valid_o=adapter_mb_open_i; almp_kind=3'(k); almp_p=p[0];
            end
        end
        case (almp_kind)
            3'd0: almp_tx_bytes_o=almp_bytes(0,ST_ACTIVE,almp_p ? VLSM_CM : VLSM_IO);
            3'd1: almp_tx_bytes_o=almp_bytes(0,4'h2,almp_p ? VLSM_CM : VLSM_IO);
            3'd2: almp_tx_bytes_o=almp_bytes(0,pm_kind[almp_p],almp_p ? VLSM_CM : VLSM_IO);
            3'd3: almp_tx_bytes_o=almp_bytes(1,ST_ACTIVE,almp_p ? VLSM_CM : VLSM_IO);
            default: almp_tx_bytes_o=almp_bytes(1,pm_kind[almp_p],almp_p ? VLSM_CM : VLSM_IO);
        endcase
    end
    wire taken_any=almp_tx_taken_i;

    assign fault_o=(fault_seen && adapter_state_i!=ST_LINKERROR) ? ERR_NONE : fault_q;
    task automatic clear_lsm(input int p);
        saw_nop[p]<=0; req_sent[p]<=0; tx_done[p]<=0; rx_req[p]<=0; rx_on[p]<=0;
        pm_blocked[p]<=0; l2_wake[p]<=0; l2_exit[p]<=0; sts_act_pend[p]<=0; sts_pmnak_pend[p]<=0;
        sts_pm_pend[p]<=0; req_act_pend[p]<=0; req_pm_pend[p]<=0; pm[p]<=PM_IDLE;
        stallreq[p]<=0; pm_timer[p]<=0; rx_req_q[p]<=0;
    endtask

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int p=0;p<2;p++) begin
                vst[p]<=ST_RESET; req_seen[p]<=ST_NOP; pm_kind[p]<=ST_L1; exit_nop[p]<=0;
                wake_ack[p]<=0; clk_req[p]<=0; inband[p]<=0; clear_lsm(p);
            end
            heard_dp<=0; fault_q<=ERR_NONE; fault_seen<=0;
        end else begin
            if (adapter_state_i==ST_RESET && !negotiated_i) heard_dp<=0;
            // A reported fault is consumed once the Adapter has entered LinkError;
            // it clears when the Adapter leaves LinkError (error_clear exit).
            if (fault_q!=ERR_NONE && adapter_state_i==ST_LINKERROR) fault_seen<=1;
            if (fault_seen && adapter_state_i!=ST_LINKERROR) begin
                fault_q<=ERR_NONE; fault_seen<=0;
            end
            for (int p=0;p<2;p++) begin
                logic want_clk;
                wake_ack[p]<=lp_wake_req_i[p];
                if (awake[p]) req_seen[p]<=lp_state_req_i[p];
                if (lp_linkerror_i[p] && fault_q==ERR_NONE) fault_q<=ERR_DIRECTED;
                // Pulses consumed when the datapath grants an ALMP.
                if (taken_any && almp_p==p[0]) begin
                    case (almp_kind)
                        3'd0: begin sts_act_pend[p]<=0; rx_on[p]<=1; end
                        3'd1: sts_pmnak_pend[p]<=0;
                        3'd2: sts_pm_pend[p]<=0;
                        3'd3: begin req_act_pend[p]<=0; req_sent[p]<=1; end
                        default: req_pm_pend[p]<=0;
                    endcase
                end
                want_clk=0;

                // ---- propagation from the Adapter LSM (highest priority) ----
                if (adapter_state_i==ST_LINKERROR) begin
                    if (vst[p]!=ST_LINKERROR) begin vst[p]<=ST_LINKERROR; clear_lsm(p); end
                end else if (adapter_state_i==ST_DISABLED) begin
                    if (vst[p]!=ST_DISABLED) begin
                        vst[p]<=ST_DISABLED; clear_lsm(p); exit_nop[p]<=0;
                    end else if (req_seen[p]==ST_NOP && awake[p]) exit_nop[p]<=1;
                end else if (adapter_state_i==ST_LINKRESET) begin
                    if (vst[p]!=ST_LINKRESET && vst[p]!=ST_DISABLED) begin
                        vst[p]<=ST_LINKRESET; clear_lsm(p); exit_nop[p]<=0;
                    end else if (req_seen[p]==ST_NOP && awake[p]) exit_nop[p]<=1;
                end else if (adapter_state_i==ST_RESET && !negotiated_i) begin
                    if (vst[p]!=ST_RESET || l2_exit[p]) begin
                        vst[p]<=ST_RESET; clear_lsm(p);
                        // The protocol may have shown its NOP in this Reset already.
                        if (vst[p]==ST_RESET) saw_nop[p]<=saw_nop[p];
                    end
                    inband[p]<=0;
                end else begin
                    // ---- pl_inband_pres / pl_protocol_vld ---------------------
                    if (enabled[p] && !inband[p]) begin
                        want_clk=1;
                        if (clk_ok[p]) inband[p]<=1;
                    end
                    // ---- received ALMPs for this vLSM ------------------------
                    if (almp_rx_valid_i && a_p_sel[p]) begin
                        if (a_req && a_state==ST_ACTIVE) begin
                            if (vst[p]==ST_LINKERROR) fault_q<=ERR_ALMP;
                            else rx_req[p]<=1;
                        end else if (a_req && a_req_pm) begin
                            // Status{Active} already sent lets the UP go Active and ask
                            // for PM while this side still waits for its protocol.
                            if (IS_DP && vst[p] inside {ST_RESET,ST_RETRAIN} && rx_on[p])
                                sts_pmnak_pend[p]<=1;
                            else if (!IS_DP || vst[p]!=ST_ACTIVE || pm[p]!=PM_IDLE)
                                fault_q<=ERR_ALMP;
                            else begin
                                pm[p]<=PM_DECIDE; pm_kind[p]<=a_req_kind; pm_timer[p]<=0;
                            end
                        end else if (!a_req && a_state==ST_ACTIVE) begin
                            // A duplicate Status{Active} (the answer to a repeated
                            // Request) is harmless once Active; otherwise a status
                            // without an outstanding request is a protocol error.
                            if (vst[p]==ST_ACTIVE && !req_sent[p]) ;
                            else if (!req_sent[p] || tx_done[p]) fault_q<=ERR_ALMP;
                            else tx_done[p]<=1;
                        end else if (!a_req && (a_state==4'h2 || a_state==ST_L1 ||
                                                a_state==ST_L2)) begin
                            if (IS_DP || pm[p]!=PM_WAIT || req_pm_pend[p] ||
                                (a_state!=4'h2 && a_state!=pm_kind[p])) fault_q<=ERR_ALMP;
                            else if (a_state==4'h2) begin
                                vst[p]<=ST_PMNAK; pm[p]<=PM_IDLE;
                            end else pm[p]<=PM_CLOSE;
                        end else fault_q<=ERR_ALMP;
                    end
                    // ---- receiver activation handshake ------------------------
                    if ((vst[p]==ST_RESET || vst[p]==ST_RETRAIN) && enabled[p] &&
                        (rx_req[p] || req_seen[p]==ST_ACTIVE) && !rx_req_q[p] &&
                        !lp_rx_active_sts_i[p]) begin
                        if (vst[p]==ST_RESET) want_clk=1;
                        if (vst[p]!=ST_RESET || clk_ok[p]) rx_req_q[p]<=1;
                    end
                    // While closing for PM the request waits: it wakes the vLSM after.
                    if (rx_req[p] && rx_req_q[p] && lp_rx_active_sts_i[p] && !closing[p] &&
                        !sts_act_pend[p] && !(vst[p] inside {ST_L1,ST_L2})) begin
                        sts_act_pend[p]<=1; rx_req[p]<=0;
                    end
                    // ---- per-state behaviour ----------------------------------
                    case (vst[p])
                        ST_RESET, ST_RETRAIN: begin
                            if (vst[p]==ST_RESET && req_seen[p]==ST_NOP && awake[p]) saw_nop[p]<=1;
                            if (enabled[p] && adapter_mb_open_i && req_seen[p]==ST_ACTIVE &&
                                !req_sent[p] && !req_act_pend[p] &&
                                (vst[p]==ST_RETRAIN || saw_nop[p]) &&
                                (p==P_IO || io_up[P_IO]) && (IS_DP || heard_dp))
                                req_act_pend[p]<=1;
                            if (tx_done[p] && rx_on[p] && req_seen[p]==ST_ACTIVE) begin
                                if (vst[p]==ST_RESET) want_clk=1;
                                if (vst[p]!=ST_RESET || clk_ok[p]) begin
                                    vst[p]<=ST_ACTIVE; req_sent[p]<=0; tx_done[p]<=0;
                                    saw_nop[p]<=0; pm_blocked[p]<=0; l2_exit[p]<=0;
                                end
                            end
                        end
                        ST_ACTIVE: begin
                            if (rx_req[p] && !sts_act_pend[p] && !closing[p]) begin
                                sts_act_pend[p]<=1; rx_req[p]<=0; // repeated Request
                            end
                            case (pm[p])
                                PM_IDLE: if (!IS_DP && (req_seen[p]==ST_L1 || req_seen[p]==ST_L2)) begin
                                    pm_kind[p]<=req_seen[p]; pm[p]<=PM_STALL; stallreq[p]<=1;
                                end
                                PM_DECIDE: begin
                                    pm_timer[p]<=pm_timer[p]+1;
                                    if (req_seen[p]==pm_kind[p]) begin
                                        pm[p]<=PM_STALL; stallreq[p]<=1;
                                    end else if (pm_timer[p]>=PM_NAK_CYCLES-1) begin
                                        sts_pmnak_pend[p]<=1; pm[p]<=PM_IDLE;
                                    end
                                end
                                PM_STALL: if (lp_stallack_i[p]) begin
                                    stallreq[p]<=0; pm_blocked[p]<=1; pm[p]<=PM_UNSTALL;
                                end
                                PM_UNSTALL: if (!lp_stallack_i[p]) pm[p]<=PM_DRAIN;
                                PM_DRAIN: if (tx_empty_i[p]) begin
                                    if (IS_DP) pm[p]<=PM_CLOSE;
                                    else begin
                                        req_pm_pend[p]<=1; pm[p]<=PM_WAIT; pm_timer[p]<=0;
                                    end
                                end
                                PM_WAIT: begin
                                    if (adapter_mb_open_i) pm_timer[p]<=pm_timer[p]+1;
                                    if (pm_timer[p]>=PM_TIMEOUT_CYCLES-1 && fault_q==ERR_NONE)
                                        fault_q<=ERR_TIMEOUT;
                                end
                                PM_CLOSE: if (rx_empty_i[p] && !sts_act_pend[p]) begin
                                    rx_req_q[p]<=0; rx_on[p]<=0; pm[p]<=PM_CLOSED;
                                end
                                PM_CLOSED: if (!lp_rx_active_sts_i[p]) begin
                                    if (IS_DP) begin sts_pm_pend[p]<=1; pm[p]<=PM_SEND; end
                                    else begin vst[p]<=pm_kind[p]; pm[p]<=PM_IDLE; end
                                end
                                PM_SEND: if (!sts_pm_pend[p]) begin
                                    vst[p]<=pm_kind[p]; pm[p]<=PM_IDLE;
                                end
                                default: pm[p]<=PM_IDLE;
                            endcase
                        end
                        ST_PMNAK: begin
                            if (rx_req[p] && !sts_act_pend[p]) begin
                                sts_act_pend[p]<=1; rx_req[p]<=0;
                            end
                            if (req_seen[p]==ST_ACTIVE) begin vst[p]<=ST_ACTIVE; pm_blocked[p]<=0; end
                        end
                        ST_L1, ST_L2: begin
                            // Exit locally or on Request{Active}: L1 through Retrain, L2
                            // through Reset. An Adapter in L2 is woken first and resets
                            // every vLSM itself.
                            if (vst[p]==ST_L2 && adapter_state_i==ST_L2) begin
                                if (req_seen[p]==ST_ACTIVE) l2_wake[p]<=1;
                            end else if (rx_req[p] || req_seen[p]==ST_ACTIVE) begin
                                want_clk=1;
                                if (clk_ok[p]) begin
                                    vst[p]<=vst[p]==ST_L2 ? ST_RESET : ST_RETRAIN;
                                    l2_exit[p]<=vst[p]==ST_L2; l2_wake[p]<=0;
                                    req_sent[p]<=0; tx_done[p]<=0; saw_nop[p]<=0;
                                end
                            end
                        end
                        default: ;
                    endcase
                end
                // pl_clk_req: four-phase; held while a gated-state change waits.
                if (want_clk && gated[p] && (clk_req[p] || !lp_clk_ack_i[p])) clk_req[p]<=1;
                else if (!want_clk && clk_req[p]) clk_req[p]<=0;
            end
            if (almp_rx_valid_i) heard_dp<=1;
            if (almp_rx_valid_i && (a_msg!=8'h08 || !a_target_ok) && fault_q==ERR_NONE)
                fault_q<=ERR_ALMP;
        end
    end
`ifndef SYNTHESIS
    for (genvar p=0;p<2;p++) begin : gen_assert
        assert property (@(posedge clk) disable iff(!rst_n)
            $rose(rx_req_q[p]) |-> $past(!lp_rx_active_sts_i[p]))
            else $fatal(1,"pl_rx_active_req rose while lp_rx_active_sts=1");
        assert property (@(posedge clk) disable iff(!rst_n)
            $rose(stallreq[p]) |-> $past(!lp_stallack_i[p]))
            else $fatal(1,"pl_stallreq rose while lp_stallack=1");
        assert property (@(posedge clk) disable iff(!rst_n)
            $fell(stallreq[p]) |-> $past(lp_stallack_i[p]) || vst[p]!=ST_ACTIVE ||
                                   $past(vst[p])!=ST_ACTIVE)
            else $fatal(1,"pl_stallreq fell before lp_stallack");
    end
`endif
endmodule
