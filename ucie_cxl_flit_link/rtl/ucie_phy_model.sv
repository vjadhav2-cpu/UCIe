`timescale 1ns/1ps
// Behavioral RDI state model. Lane training and electrical behavior are not
// modeled. The two PHY models exchange an abstract link_o/peer_i bundle that
// stands in for the PHY-originated {LinkMgmt.RDI.*} handshakes:
//   * Reset->Active needs both sides trained, NOP->Active seen, and Active
//     requested (8.3.2.1); Retrain->Active likewise (NOP needed when entered
//     from Active, not from L1).
//   * Graceful exits from Active (Retrain, PM, LinkReset, Disabled) assert
//     pl_stallreq; once both adapters acknowledged at a flit boundary the
//     channel drains for DRAIN_CYCLES and both sides change state together.
//     Priority Disabled > LinkReset > Retrain > PM; PM needs both requests.
//   * PM exit: L1 -> Retrain, L2 -> Reset (either side may wake the link).
//   * LinkError is entered on lp_linkerror or after LOSS_CYCLES of peer link
//     loss, and left after LINKERROR_CYCLES residency on an Active request.
//   * enable_i=0 models power removal: the PHY returns to Reset.
module ucie_phy_model #(
    parameter int READY_CYCLES=8,
    parameter int RETRAIN_CYCLES=16,
    parameter int DRAIN_CYCLES=4,
    parameter int LOSS_CYCLES=16,
    parameter int LINKERROR_CYCLES=64
) (
    input logic clk,rst_n,enable_i,tx_allow_i,retrain_i,
    input logic [3:0] lp_state_req_i,
    input logic lp_linkerror_i,
    output logic [3:0] pl_state_sts_o,
    output logic pl_stallreq_o,
    input logic lp_stallack_i,
    input logic [511:0] lp_data_i,
    input logic lp_valid_i,lp_irdy_i,
    output logic pl_trdy_o,
    output logic [511:0] pl_data_o,
    output logic pl_valid_o,
    output logic [511:0] channel_data_o,
    output logic channel_valid_o,
    input logic [511:0] channel_data_i,
    input logic channel_valid_i,
    output logic [10:0] link_o,
    input logic [10:0] peer_i
);
    import ucie_flit_pkg::*;
    localparam logic [2:0] T_NONE=0, T_PM=1, T_RT=2, T_LR=3, T_DIS=4;
    logic [3:0] st;
    logic [2:0] tgt;
    logic saw_nop,from_pm,rt_latch,pm_l2;
    int unsigned timer,drain,loss;
    wire [3:0] peer_st=peer_i[3:0];
    wire [2:0] peer_tgt=peer_i[6:4];
    wire peer_quiet=peer_i[7];
    wire peer_ready=peer_i[8];
    wire peer_present=peer_i[9];
    wire peer_want_pm=peer_i[10];
    wire want_pm=lp_state_req_i==ST_L1 || lp_state_req_i==ST_L2;
    logic [2:0] loc_tgt,cand,final_tgt;
    logic ready;
    function automatic logic [2:0] tmax(input logic [2:0] a,b);
        return a>b ? a : b;
    endfunction
    always_comb begin
        loc_tgt=T_NONE;
        if (lp_state_req_i==ST_DISABLED) loc_tgt=T_DIS;
        else if (lp_state_req_i==ST_LINKRESET) loc_tgt=T_LR;
        else if (lp_state_req_i==ST_RETRAIN || rt_latch) loc_tgt=T_RT;
        else if (want_pm) loc_tgt=T_PM;
        // Adopt the peer's coordinated request except PM, which needs both.
        cand=tmax(loc_tgt==T_PM ? T_NONE : loc_tgt, peer_tgt==T_PM ? T_NONE : peer_tgt);
        if (cand==T_NONE && loc_tgt==T_PM && peer_want_pm) cand=T_PM;
        final_tgt=tmax(tgt,peer_tgt);
        if (final_tgt==T_PM && !(tgt==T_PM && peer_tgt==T_PM)) final_tgt=T_NONE;
        ready=enable_i && lp_state_req_i==ST_ACTIVE &&
              ((st==ST_RESET && timer>=READY_CYCLES && saw_nop) ||
               (st==ST_RETRAIN && timer>=RETRAIN_CYCLES && (from_pm || saw_nop)));
    end
    assign link_o={want_pm && st==ST_ACTIVE,enable_i,ready,lp_stallack_i && st==ST_ACTIVE,
                   st==ST_ACTIVE ? tgt : T_NONE,pl_state_sts_o};
    assign pl_state_sts_o=st==ST_L1 && pm_l2 ? ST_L2 : st;
    assign pl_stallreq_o=rst_n && st==ST_ACTIVE && tgt!=T_NONE;

    task automatic go(input logic [3:0] s);
        st<=s; timer<=0; drain<=0; loss<=0; tgt<=T_NONE; saw_nop<=0;
    endtask
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st<=ST_RESET; tgt<=T_NONE; timer<=0; drain<=0; loss<=0;
            saw_nop<=0; from_pm<=0; rt_latch<=0; pm_l2<=0;
        end else if (!enable_i) begin
            // Power removed: back to Reset. A NOP already presented while the
            // PHY sat in Reset still counts for the next Reset exit.
            go(ST_RESET); rt_latch<=0;
            saw_nop<=st==ST_RESET && (saw_nop || lp_state_req_i==ST_NOP);
        end else if (lp_linkerror_i && st!=ST_LINKERROR) begin
            go(ST_LINKERROR); rt_latch<=0;
        end else begin
            if (retrain_i && st==ST_ACTIVE) rt_latch<=1;
            if (lp_state_req_i==ST_NOP) saw_nop<=1;
            if ((st==ST_ACTIVE || st==ST_RETRAIN) &&
                (!peer_present || peer_st==ST_RESET || peer_st==ST_LINKERROR))
                loss<=loss+1;
            else loss<=0;
            if ((st==ST_ACTIVE || st==ST_RETRAIN) && loss>=LOSS_CYCLES-1) go(ST_LINKERROR);
            else case (st)
                ST_RESET: begin
                    if (timer<READY_CYCLES) timer<=timer+1;
                    if (ready && peer_ready) begin go(ST_ACTIVE); from_pm<=0; end
                end
                ST_ACTIVE: begin
                    tgt<=tmax(tgt,cand);
                    if (tgt==T_PM && cand!=T_PM) tgt<=cand; // PM withdrawn or overridden
                    if (tgt!=T_NONE && lp_stallack_i && peer_quiet) drain<=drain+1;
                    else drain<=0;
                    if (drain>=DRAIN_CYCLES-1 && final_tgt!=T_NONE) begin
                        case (final_tgt)
                            T_DIS: go(ST_DISABLED);
                            T_LR: go(ST_LINKRESET);
                            T_RT: begin go(ST_RETRAIN); from_pm<=0; rt_latch<=0; end
                            default: begin go(ST_L1); pm_l2<=lp_state_req_i==ST_L2; end
                        endcase
                    end
                end
                ST_RETRAIN: begin
                    if (timer<RETRAIN_CYCLES) timer<=timer+1;
                    if (lp_state_req_i==ST_DISABLED || peer_tgt==T_DIS || peer_st==ST_DISABLED)
                        go(ST_DISABLED);
                    else if (lp_state_req_i==ST_LINKRESET || peer_tgt==T_LR || peer_st==ST_LINKRESET)
                        go(ST_LINKRESET);
                    else if (ready && peer_ready) go(ST_ACTIVE);
                end
                ST_L1: begin
                    if (lp_state_req_i==ST_DISABLED || peer_st==ST_DISABLED) go(ST_DISABLED);
                    else if (lp_state_req_i==ST_LINKRESET || peer_st==ST_LINKRESET) go(ST_LINKRESET);
                    else if (pm_l2) begin
                        if (lp_state_req_i==ST_ACTIVE || peer_st==ST_RESET) go(ST_RESET);
                    end else if (peer_st==ST_RESET || peer_st==ST_LINKERROR) go(ST_LINKERROR);
                    else if (lp_state_req_i==ST_ACTIVE || peer_st==ST_RETRAIN) begin
                        go(ST_RETRAIN); from_pm<=1;
                    end
                end
                ST_LINKRESET: begin
                    if (lp_state_req_i==ST_DISABLED || peer_st==ST_DISABLED) go(ST_DISABLED);
                    else if (lp_state_req_i==ST_ACTIVE) go(ST_RESET);
                end
                ST_DISABLED: if (lp_state_req_i==ST_ACTIVE) go(ST_RESET);
                ST_LINKERROR: begin
                    if (timer<LINKERROR_CYCLES) timer<=timer+1;
                    if (timer>=LINKERROR_CYCLES && !lp_linkerror_i &&
                        lp_state_req_i==ST_ACTIVE) go(ST_RESET);
                end
                default: go(ST_RESET);
            endcase
        end
    end
    assign pl_trdy_o=rst_n && st==ST_ACTIVE && tx_allow_i;
    assign channel_data_o=lp_data_i;
    assign channel_valid_o=pl_trdy_o && lp_valid_i && lp_irdy_i;
    assign pl_data_o=channel_data_i;
    assign pl_valid_o=rst_n && st==ST_ACTIVE && channel_valid_i;
endmodule
