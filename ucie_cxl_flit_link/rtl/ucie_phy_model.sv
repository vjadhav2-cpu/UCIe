`timescale 1ns/1ps
// Behavioral RDI state machine of one PHY. ucie_phy_ltsm trains the link, also
// with sideband messages. Electrical behavior is not modeled. Every RDI state
// change is agreed with the other PHY through
// {LinkMgmt.RDI.Req/Rsp.*} sideband messages (UCIe 1.0 8.1.6, 8.1.7, 8.3.2).
//
// Message rules:
//   * At most one request is outstanding (own_out); every request gets a
//     response. LinkError is the exception and preempts everything.
//   * Responses to Retrain, LinkReset, and Disabled, and PM requests and
//     responses, leave only after this side has stalled its Adapter and drained,
//     so no mainband beat is still in flight when a state is left.
//   * When requests cross, both are answered and both sides take the higher:
//     Disabled > LinkReset > Retrain > PM. A lower PM request gets PMNAK.
//   * A state is left once the own request is answered and the answer to the
//     peer's request has been sent.
//   * Reset/Retrain->Active: each side sends Req.Active after it sampled Active
//     from its Adapter and answers the peer's only then (in Retrain, once retrained).
//     Before the link is trained no such exchange exists.
//   * PM needs a request and a response in both directions. If the local Adapter
//     stays Active for PM_NAK_CYCLES, the answer is PMNAK and the requester
//     shows Active.PMNAK until its Adapter requests Active.
//   * PM exit: Req.Active wakes the peer; L1 -> Retrain, L2 -> Reset. After L2
//     the request was only the wake-up: the link trains again and both sides
//     ask again.
//   * No response within HS_TIMEOUT_CYCLES gives LinkError. Only the exchange
//     that leaves Reset may wait without limit, for a slow Adapter.
//   * Entering LinkError on lp_linkerror or an internal cause sends
//     Req.LinkError once; receiving it forces LinkError from any state.
//     The response is not waited for, as the sideband may be what failed.
//   * Unsupported or impossible messages and a receive-queue overflow
//     (sb_fault_i) are internal errors. Unsolicited responses are ignored.
//
// Nothing is known about the other PHY except its messages, its data, and whether
// its forwarded clock runs (clk_on_i). The link is lost, which gives LinkError, if
//   * that clock stops for LOSS_CYCLES in Active or Retrain, or
//   * {SBINIT Out of Reset} arrives in Active, Retrain, or L1: the peer restarted.
// Neither counts once going down has been agreed. The clock is off in L1 and L2,
// so a peer that dies there silently is noticed only at the next wake-up, when
// the exchange times out. enable_i=0 models power removal.
//
// RDI clock-gating handshakes (8.1.3). Clocks are never really gated, but the
// model behaves as if they were, so a missing handshake is a visible failure:
//   * In a gated state lp_state_req and lp_linkerror are sampled only while
//     lp_wake_req=pl_wake_ack=1.
//   * pl_inband_pres rises when training is complete, and falls when the link
//     goes down (Reset, LinkError, power removal). Both edges are covered by
//     pl_clk_req; during bring-up pl_clk_req stays high until Reset is left.
//   * Every exit from a gated state waits for pl_clk_req=lp_clk_ack=1, except
//     LinkError directed by the Adapter and power removal.
//
// Speed and width: speed_i/width_i are the best result this side can train to.
// Training settles on the lower of both sides. Retrain can only
// lower it further; raising it needs a pass through Reset. The outputs carry a
// reserved code outside Active/Retrain, where the Adapter must ignore them.
// pl_trdy is throttled so beats leave no faster than the trained link carries
// them, relative to one 64B beat per clock at x64 and 8 GT/s. Wider or faster
// links are limited by the 64B RDI to one beat per clock.
module ucie_phy_model #(
    parameter int READY_CYCLES=8,
    parameter int RETRAIN_CYCLES=16,
    parameter int DRAIN_CYCLES=4,
    parameter int LOSS_CYCLES=16,
    parameter int LINKERROR_CYCLES=64,
    parameter int PM_NAK_CYCLES=100,
    parameter int HS_TIMEOUT_CYCLES=800000          // also limits each training step
) (
    input logic clk,rst_n,enable_i,tx_allow_i,retrain_i,
    input logic wake_hold_i,        // test control: delay pl_wake_ack
    input logic lp_wake_req_i,lp_clk_ack_i,
    output logic pl_wake_ack_o,pl_clk_req_o,pl_inband_pres_o,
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
    input logic [2:0] speed_i,width_i,
    output logic [2:0] pl_speedmode_o,pl_lnk_cfg_o,
    input ucie_flit_pkg::sb_packet_t sb_packet_i,   // messages routed to this PHY
    input logic sb_valid_i,sb_fault_i,
    output ucie_flit_pkg::sb_packet_t sb_packet_o,
    output logic sb_valid_o,
    input logic sb_ready_i,
    input logic sb_pending_i,                       // a message waits for the Adapter
    output logic sb_adapter_awake_o,
    output logic linkerror_remote_o,                // cause of the current LinkError
    output logic clk_on_o,                          // forwarded clock runs
    input logic clk_on_i
);
    import ucie_flit_pkg::*;
    // Ordered by priority when requests cross.
    typedef enum logic [2:0] {K_NONE,K_ACT,K_L1,K_L2,K_RT,K_LR,K_DIS} kind_t;
    logic [3:0] st;
    logic saw_nop,from_pm,rt_latch,pm_l2,pmnak;
    int unsigned timer,drain,hs_timer,nak_timer;
    logic [2:0] speed,width;
    logic [3:0] gap;                 // clocks until the next beat fits
    wire [2:0] link_width,link_speed;                // result of the last training
    wire lt_up,lt_fail,lt_lost,lt_known,rx_oor;
    // The PHY's one-message transmit slots: RDI state changes and training.
    sb_packet_t rdi_packet,lt_packet;
    logic rdi_v,lt_v,hold,hold_lt;
    wire speed_valid=st==ST_ACTIVE || st==ST_RETRAIN;
    assign pl_speedmode_o=speed_valid ? speed : 3'd7;
    assign pl_lnk_cfg_o=speed_valid ? width : 3'd7;
    // Extra clocks per 64B beat: x8 8, x16 4, x32 2, x64 1; doubled at 4 GT/s.
    function automatic logic [3:0] beat_gap(input logic [2:0] s,w);
        int lanes_log,gt_log;
        lanes_log=int'(w)+2; gt_log=s==SPEED_4GT ? 2 : 3;
        return lanes_log+gt_log>=9 ? 4'd0 : 4'((1<<(9-lanes_log-gt_log))-1);
    endfunction
    // LinkError wanted by a received message, until the state is reached.
    typedef enum logic [1:0] {E_NONE,E_REMOTE,E_INTERNAL} err_rx_t;
    err_rx_t err_rx;
    logic send_req,send_rsp;
    function automatic kind_t kind_of(input logic [7:0] sc);
        case (sc)
            SB_SC_ACTIVE: return K_ACT;
            SB_SC_L1: return K_L1;
            SB_SC_L2: return K_L2;
            SB_SC_RETRAIN: return K_RT;
            SB_SC_LINKRESET: return K_LR;
            SB_SC_DISABLE: return K_DIS;
            default: return K_NONE;
        endcase
    endfunction
    function automatic logic [7:0] code_of(input kind_t k);
        case (k)
            K_ACT: return SB_SC_ACTIVE;
            K_L1: return SB_SC_L1;
            K_L2: return SB_SC_L2;
            K_RT: return SB_SC_RETRAIN;
            K_LR: return SB_SC_LINKRESET;
            default: return SB_SC_DISABLE;
        endcase
    endfunction
    function automatic bit is_pm(input kind_t k); return k==K_L1 || k==K_L2; endfunction
    function automatic bit is_down(input kind_t k); return k==K_LR || k==K_DIS; endfunction
    function automatic kind_t kmax(input kind_t a,b); return a>b ? a : b; endfunction
    wire [7:0] sb_code=sb_packet_i[23:16];
    wire [7:0] sb_sc=sb_packet_i[39:32];
    wire sb_form=sb_valid_i && sb_packet_i[4:0]==5'h12 && sb_packet_i[31:29]==SB_SRC_PHY;
    wire rx_any_req=sb_form && sb_code==SB_RDI_REQ;
    wire rx_any_rsp=sb_form && sb_code==SB_RDI_RSP;
    wire rx_stall=rx_any_rsp && sb_packet_i[55:40]==16'hffff;
    wire rx_req=rx_any_req && sb_sc==SB_SC_LINKERROR;
    wire rx_rsp=rx_any_rsp && sb_sc==SB_SC_LINKERROR;
    wire kind_t rx_kind=kind_of(sb_sc);
    wire rx_nak=rx_any_rsp && sb_sc==SB_SC_PMNAK;
    wire rx_known=lt_known || rx_req || rx_rsp || rx_nak || ((rx_any_req || rx_any_rsp) && rx_kind!=K_NONE);
    wire rx_bad=sb_fault_i || (sb_valid_i && !rx_known);
    // Handshake state. act_*/pm_*: answered by us / answered by the peer.
    kind_t peer_req,own_out,agreed,slot_kind;
    kind_t settled;                                 // next value of agreed
    logic act_ans,act_got,pm_ans,pm_got,slot_rsp,slot_nak;
    logic wake_q,clk_req,inband,inband_unseen,exit_want;
    wire gated=clock_gated_state(pl_state_sts_o);
    wire awake=!gated || (lp_wake_req_i && pl_wake_ack_o);
    wire clk_ok=clk_req && lp_clk_ack_i;
    assign sb_adapter_awake_o=!gated || clk_ok;
    wire link_up=enable_i && st==ST_RESET && lt_up;
    wire req_active=awake && lp_state_req_i==ST_ACTIVE;
    wire req_lr=awake && lp_state_req_i==ST_LINKRESET;
    wire req_dis=awake && lp_state_req_i==ST_DISABLED;
    wire req_down=req_lr || req_dis;
    wire leave_ok=!gated || clk_ok;
    logic stall_need;
    wire quiet=st!=ST_ACTIVE || (pl_stallreq_o && lp_stallack_i && drain>=DRAIN_CYCLES-1);
    // Active may be requested / confirmed.
    wire entry_req=(st==ST_RESET && inband && clk_ok && saw_nop && req_active) ||
                   (st==ST_RETRAIN && (from_pm || saw_nop) && req_active);
    wire entry_rsp=(st==ST_RESET && entry_req) || (st==ST_RETRAIN && lt_up &&
                   (entry_req || (own_out==K_ACT && req_down))); // finish, then go down from Active
    kind_t loc,ask,answer;      // local wish, request to send, request to answer
    logic answer_nak,illegal;
    always_comb begin
        loc=K_NONE;
        case (st)
            ST_ACTIVE:
                if (pm_ans || pm_got) loc=pm_l2 ? K_L2 : K_L1; // committed
                else if (lp_state_req_i==ST_DISABLED) loc=K_DIS;
                else if (lp_state_req_i==ST_LINKRESET) loc=K_LR;
                else if (lp_state_req_i==ST_RETRAIN || rt_latch) loc=K_RT;
                else if (lp_state_req_i==ST_L1 && !pmnak) loc=K_L1;
                else if (lp_state_req_i==ST_L2 && !pmnak) loc=K_L2;
            ST_RETRAIN:
                if (req_down && !act_ans) loc=req_dis ? K_DIS : K_LR;
                else if (entry_req || (act_ans && req_down)) loc=K_ACT;
            ST_L1:
                if (req_down) loc=req_dis ? K_DIS : K_LR;
                else if (pm_l2 && req_active) loc=K_ACT;
            ST_LINKRESET: if (req_dis) loc=K_DIS;
            ST_RESET: if (entry_req) loc=K_ACT;
            default: ;
        endcase
        stall_need=st==ST_ACTIVE && (loc!=K_NONE || peer_req>=K_RT || agreed!=K_NONE ||
                    own_out!=K_NONE || (rdi_v && slot_rsp && !slot_nak));
        // Answer to the peer's request, if it can be given now. A finished Active
        // entry comes first: the peer may already be in Active.
        answer=K_NONE; answer_nak=0; illegal=0;
        if (!(act_ans && act_got)) case (peer_req)
            K_NONE: ;
            K_ACT: if (entry_rsp && !act_ans && agreed==K_NONE && (own_out==K_NONE || own_out==K_ACT)) answer=K_ACT;
            K_L1,K_L2:
                if (st==ST_L1) answer=peer_req;
                else if (st==ST_RETRAIN) begin answer=peer_req; answer_nak=1; end
                else if (st!=ST_ACTIVE) illegal=1;
                else if (loc==peer_req && agreed==K_NONE && own_out<K_RT) begin
                    if (quiet) answer=peer_req;
                end else if (loc>=K_RT || own_out>=K_RT || agreed!=K_NONE || nak_timer>=PM_NAK_CYCLES-1) begin
                    answer=peer_req; answer_nak=1;
                end
            K_RT: if (st==ST_ACTIVE || st==ST_RETRAIN) begin
                    if (quiet) answer=K_RT;
                end else illegal=1;
            default: if (quiet && leave_ok) answer=peer_req;
        endcase
        ask=own_out==K_NONE && agreed==K_NONE && quiet && !(is_pm(loc) && pm_got) &&
            !(loc==K_ACT && act_got) ? loc : K_NONE;
    end
    // ------------------------- training ------------------------------------------
    lt_mode_t lt_mode;
    always_comb case (st)
        ST_RESET: lt_mode=LT_INIT;
        ST_ACTIVE: lt_mode=LT_ACTIVE;
        ST_RETRAIN: lt_mode=LT_RETRAIN;
        ST_L1: lt_mode=pm_l2 ? LT_OFF : LT_PM;
        default: lt_mode=LT_OFF;
    endcase
    // Going down is agreed, or will be once the waiting answer is sent. The peer
    // may already be there, so a stopped clock or a restart is no loss.
    wire leaving=agreed!=K_NONE || (rdi_v && slot_rsp && is_down(slot_kind));
    // Training messages go first; a message on offer is not replaced by another.
    wire pick_lt=hold && (hold_lt ? lt_v : rdi_v) ? hold_lt : lt_v;
    wire rdi_taken=sb_ready_i && !pick_lt;
    ucie_phy_ltsm #(.READY_CYCLES(READY_CYCLES),.TRAIN_CYCLES(RETRAIN_CYCLES),
        .LOSS_CYCLES(LOSS_CYCLES),.TIMEOUT_CYCLES(HS_TIMEOUT_CYCLES)) u_ltsm (
        .clk(clk),.rst_n(rst_n),.enable_i(enable_i),.mode_i(lt_mode),.monitor_i(!leaving),
        .speed_i(speed_i),.width_i(width_i),.clk_on_i(clk_on_i),.clk_on_o(clk_on_o),
        .sb_packet_i(sb_packet_i),.sb_valid_i(sb_valid_i),.rx_known_o(lt_known),.rx_oor_o(rx_oor),
        .sb_packet_o(lt_packet),.sb_valid_o(lt_v),.sb_ready_i(sb_ready_i && pick_lt),
        .up_o(lt_up),.fail_o(lt_fail),.lost_o(lt_lost),.speed_o(link_speed),.width_o(link_width)
    );
    assign sb_valid_o=lt_v || rdi_v;
    assign sb_packet_o=pick_lt ? lt_packet : rdi_packet;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin hold<=0; hold_lt<=0; end
        else begin hold<=sb_valid_o && !sb_ready_i; hold_lt<=pick_lt; end
    assign pl_state_sts_o=st==ST_L1 && pm_l2 ? ST_L2 : st==ST_ACTIVE && pmnak ? ST_PMNAK : st;
    assign pl_clk_req_o=clk_req;
    assign pl_inband_pres_o=inband;
    // Gated-state exits that need the Adapter's clock first.
    always_comb begin
        case (st)
            ST_L1: exit_want=req_down || req_active || own_out!=K_NONE || peer_req!=K_NONE;
            ST_LINKRESET: exit_want=req_dis || req_active || own_out!=K_NONE || peer_req!=K_NONE;
            ST_DISABLED: exit_want=req_active || peer_req!=K_NONE;
            default: exit_want=is_down(peer_req);
        endcase
        // Also while the answer itself waits to be sent: the state change follows it.
        if (gated && (agreed!=K_NONE || (rdi_v && slot_rsp && is_down(slot_kind)))) exit_want=1;
        if (gated && err_rx!=E_NONE) exit_want=1;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wake_q<=0; pl_wake_ack_o<=0; clk_req<=0; inband<=0; inband_unseen<=0;
        end else begin
            // Two stages: one clock of bubble between request and acknowledge.
            wake_q<=lp_wake_req_i;
            if (!(wake_hold_i && !pl_wake_ack_o)) pl_wake_ack_o<=wake_q && lp_wake_req_i;
            if (inband && (!enable_i || st==ST_LINKERROR ||
                           (st==ST_RESET && !link_up))) begin
                inband<=0; inband_unseen<=1;
            end else begin
                if (clk_ok) inband_unseen<=0;
                if (st==ST_RESET && link_up && clk_ok) inband<=1;
            end
            // Four-phase: rise only with lp_clk_ack=0, fall only with it at 1.
            if (!clk_req) clk_req<=!lp_clk_ack_i && (inband_unseen || exit_want || sb_pending_i ||
                                                    link_up);
            else if (lp_clk_ack_i && !inband_unseen && !exit_want && !sb_pending_i &&
                     !link_up) clk_req<=0;
        end
    end
    // Four-phase stall (8.3.1): rise only with lp_stallack=0, fall only with it at 1.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin pl_stallreq_o<=0; drain<=0; end
        else begin
            if (!pl_stallreq_o) pl_stallreq_o<=stall_need && !lp_stallack_i;
            else if (lp_stallack_i && !stall_need) pl_stallreq_o<=0;
            if (!(pl_stallreq_o && lp_stallack_i)) drain<=0;
            else if (drain<DRAIN_CYCLES) drain<=drain+1;
        end
    end

    task automatic go(input logic [3:0] s);
        st<=s; timer<=0; saw_nop<=0; pmnak<=0; agreed<=K_NONE;
        act_ans<=0; act_got<=0; pm_ans<=0; pm_got<=0;
        // A wake-up request stays open through L1->Retrain and L2->Reset. Going
        // down cancels an Active exchange on both sides.
        if (s==ST_LINKRESET || s==ST_DISABLED) begin
            if (own_out==K_ACT) own_out<=K_NONE;
            if (peer_req==K_ACT) peer_req<=K_NONE;
        end
    endtask
    task automatic clear_handshake();
        own_out<=K_NONE; peer_req<=K_NONE; agreed<=K_NONE; rdi_v<=0;
        act_ans<=0; act_got<=0; pm_ans<=0; pm_got<=0;
        slot_kind<=K_NONE; slot_rsp<=0; slot_nak<=0;
    endtask
    // Announce the error unless the other chiplet asked for it. A request that
    // arrived first or in this same clock still gets its response.
    task automatic go_error(input bit remote);
        go(ST_LINKERROR); clear_handshake(); rt_latch<=0; err_rx<=E_NONE;
        linkerror_remote_o<=remote; send_req<=!remote;
        send_rsp<=remote || rx_req || err_rx==E_REMOTE;
    endtask
    // Unsent messages die with the state they belong to: a late request would
    // push a recovered peer back into LinkError.
    task automatic flush_messages();
        send_req<=0; send_rsp<=0; linkerror_remote_o<=0; clear_handshake();
    endtask
    task automatic load(input bit rsp,nak,input kind_t k);
        rdi_v<=1; slot_rsp<=rsp; slot_nak<=nak; slot_kind<=k;
        rdi_packet<=sb_message(0,rsp ? SB_RDI_RSP : SB_RDI_REQ,nak ? SB_SC_PMNAK : code_of(k),0,0,1);
    endtask
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st<=ST_RESET; timer<=0; hs_timer<=0; nak_timer<=0; pmnak<=0;
            saw_nop<=0; from_pm<=0; rt_latch<=0; pm_l2<=0; speed<=0; width<=0;
            err_rx<=E_NONE; rdi_packet<='0; flush_messages();
        end else if (!enable_i) begin
            // Power removed: back to Reset. A NOP already presented while the
            // PHY sat in Reset still counts for the next Reset exit.
            go(ST_RESET); rt_latch<=0; err_rx<=E_NONE; flush_messages();
            saw_nop<=st==ST_RESET && (saw_nop || (awake && lp_state_req_i==ST_NOP));
        end else begin
            hs_timer<=(own_out!=K_NONE && (own_out!=K_ACT || st==ST_RETRAIN)) || pm_got!=pm_ans ?
                      hs_timer+1 : 0;
            nak_timer<=st==ST_ACTIVE && is_pm(peer_req) ? nak_timer+1 : 0;
            settled=agreed; // both answers may complete in one clock
            // ---- one transmit slot; its content holds still until it is taken ----
            if (rdi_v && rdi_taken) begin
                rdi_v<=0;
                if (slot_rsp && !slot_nak) case (slot_kind)
                    K_NONE: ;
                    K_ACT: act_ans<=1;
                    K_L1,K_L2: if (st==ST_ACTIVE) begin pm_ans<=1; pm_l2<=slot_kind==K_L2; end
                    default: settled=kmax(settled,slot_kind);
                endcase
            end else if (!rdi_v) begin
                if (send_rsp || send_req) begin
                    rdi_v<=1; slot_rsp<=send_rsp; slot_nak<=0; slot_kind<=K_NONE;
                    rdi_packet<=sb_message(0,send_rsp ? SB_RDI_RSP : SB_RDI_REQ,SB_SC_LINKERROR,0,0,1);
                    if (send_rsp) send_rsp<=0; else send_req<=0;
                end else if (answer!=K_NONE) begin
                    load(1,answer_nak,answer); peer_req<=K_NONE;
                end else if (ask!=K_NONE) begin
                    load(0,0,ask); own_out<=ask;
                    if (is_pm(ask)) pm_l2<=ask==K_L2;
                end
            end
            // ---- received messages ----
            if (st==ST_LINKERROR) begin
                if (rx_req) send_rsp<=1;             // both sides failed at once
            end else if (rx_req) err_rx<=E_REMOTE;
            else if ((rx_bad || illegal) && err_rx==E_NONE) err_rx<=E_INTERNAL;
            else if (rx_any_req) begin
                if (peer_req!=K_NONE) err_rx<=E_INTERNAL; // second open request
                else peer_req<=rx_kind;
            end else if (rx_stall) hs_timer<=0;
            else if (rx_any_rsp && !rx_rsp && own_out!=K_NONE) begin
                if (rx_nak ? !is_pm(own_out) : rx_kind!=own_out) err_rx<=E_INTERNAL;
                else begin
                    own_out<=K_NONE;
                    if (rx_nak) pmnak<=settled==K_NONE && peer_req<K_RT && !pm_ans &&
                                       !(rdi_v && slot_rsp); // unless a higher state is next
                    else case (own_out)
                        K_ACT: act_got<=1;
                        K_L1,K_L2: pm_got<=1;
                        default: settled=kmax(settled,own_out);
                    endcase
                end
            end
            if ((lt_fail || (rx_oor && st!=ST_RESET)) && !leaving && err_rx==E_NONE) case (st)
                ST_ACTIVE,ST_RETRAIN: err_rx<=E_INTERNAL;
                // The L2 exit starts training on both sides anyway: follow the peer.
                ST_L1: if (!pm_l2) err_rx<=E_INTERNAL;
                    else if (peer_req==K_NONE) peer_req<=K_ACT;
                default: ;
            endcase
            agreed<=settled;
            // No Active exchange exists before the link is trained (again).
            if (st==ST_RESET && !lt_up) begin
                act_ans<=0; act_got<=0;
                if (own_out==K_ACT) own_out<=K_NONE;
                if (peer_req==K_ACT) peer_req<=K_NONE;
                if (rdi_v && slot_kind==K_ACT) begin rdi_v<=0; slot_kind<=K_NONE; end
            end
            // ---- state changes ----
            if (retrain_i && st==ST_ACTIVE) rt_latch<=1;
            if (awake && lp_state_req_i==ST_NOP) saw_nop<=1;
            if (pmnak && lp_state_req_i==ST_ACTIVE) pmnak<=0;
            if (lp_linkerror_i && awake && st!=ST_LINKERROR) go_error(0);
            else if (err_rx!=E_NONE && leave_ok) go_error(err_rx==E_REMOTE);
            else if (lt_lost && !leaving && (st==ST_ACTIVE || st==ST_RETRAIN)) go_error(0);
            else if (hs_timer>=HS_TIMEOUT_CYCLES && leave_ok && st!=ST_LINKERROR) go_error(0);
            else if (st==ST_LINKERROR) begin
                // Never waits for the sideband: unsent messages are dropped.
                if (timer<LINKERROR_CYCLES) timer<=timer+1;
                else if (!lp_linkerror_i && lp_state_req_i==ST_ACTIVE) begin
                    go(ST_RESET); flush_messages();
                end
            end else if (agreed!=K_NONE && !rdi_v && leave_ok && peer_req<=K_ACT &&
                     (own_out==K_NONE || (own_out==K_ACT && is_down(agreed)))) begin
                agreed<=K_NONE;
                case (agreed)
                    K_RT: if (st==ST_ACTIVE) begin go(ST_RETRAIN); from_pm<=0; rt_latch<=0; end
                    K_LR: if (st!=ST_LINKRESET && st!=ST_DISABLED) begin go(ST_LINKRESET); rt_latch<=0; end
                    default: if (st!=ST_DISABLED) begin go(ST_DISABLED); rt_latch<=0; end
                endcase
            end else if (agreed==K_NONE && !rdi_v) case (st)
                ST_RESET: if (lt_up && act_ans && act_got && leave_ok) begin
                    go(ST_ACTIVE); from_pm<=0; speed<=link_speed; width<=link_width;
                end
                ST_ACTIVE: if (pm_ans && pm_got) begin go(ST_L1); rt_latch<=0; end
                    else if (timer<DRAIN_CYCLES) timer<=timer+1;
                ST_RETRAIN: if (act_ans && act_got) begin
                    go(ST_ACTIVE); speed<=link_speed; width<=link_width;
                end
                ST_L1: if (clk_ok && !is_down(peer_req) && !is_down(own_out)) begin
                    if (pm_l2) begin
                        // The wake-up request leaves before this side enters Reset.
                        if (own_out==K_ACT || (peer_req==K_ACT && !req_down)) go(ST_RESET);
                    end else if ((req_active && !req_down) || peer_req==K_ACT) begin
                        go(ST_RETRAIN); from_pm<=1;
                    end
                end
                ST_LINKRESET: if (clk_ok && req_active && peer_req==K_NONE && own_out==K_NONE) go(ST_RESET);
                ST_DISABLED: if (clk_ok && req_active && peer_req==K_NONE) go(ST_RESET);
                default: go(ST_RESET);
            endcase
            else if (st==ST_ACTIVE && timer<DRAIN_CYCLES) timer<=timer+1;
        end
    end
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) gap<=0;
        else if (channel_valid_o) gap<=beat_gap(speed,width);
        else if (gap!=0) gap<=gap-1'b1;
    // The peer enters Active when the last response arrives. Waiting DRAIN_CYCLES
    // keeps the first beat behind that response with some margin.
    assign pl_trdy_o=rst_n && st==ST_ACTIVE && timer>=DRAIN_CYCLES && !pmnak && tx_allow_i && gap==0;
    assign channel_data_o=lp_data_i;
    assign channel_valid_o=pl_trdy_o && lp_valid_i && lp_irdy_i;
    assign pl_data_o=channel_data_i;
    assign pl_valid_o=rst_n && st==ST_ACTIVE && channel_valid_i;
endmodule
