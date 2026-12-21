`timescale 1ns/1ps
// Link training state machine of one PHY (UCIe 1.0 4.5.3), reduced to the
// sideband exchanges that let two PHYs find each other and agree on speed and
// width. It knows its partner only through sideband messages and the partner's
// forwarded clock.
//
// Bring-up (RDI in Reset):
//   RESET   minimum residency
//   OOR     {SBINIT Out of Reset} repeated until the partner's is heard, then
//           once more, as the partner may have started listening late
//   DONE    {SBINIT done req/resp}
//   PARAM   {MBINIT.PARAM configuration req/resp}: the lower maximum speed wins
//   REPAIR  {MBTRAIN.REPAIR Apply degrade req/resp}: the lower width wins
//   TRAIN   mainband training, a fixed time; clocks and lanes are not modeled
//   LS      {MBTRAIN.LINKSPEED ...}: done, exit to repair, or exit to speed
//           degrade. The highest of both sides' results wins; a lower request
//           that crosses it is ignored (4.5.3.4.12 steps 3c and 4c)
//   UP      LINKINIT and ACTIVE
// Retrain from Active starts with RSTART {PHYRETRAIN.retrain start req/resp} and
// its retrain encoding; L1 exit starts at TRAIN. Speed drops one step per pass
// through TRAIN and LS. Neither can rise again without a pass through RESET.
//
// Every wait for the partner is limited to TIMEOUT_CYCLES. During bring-up a
// failure goes through {TRAINERROR Entry req/resp} (not from SBINIT) back to
// RESET and training starts over. After that it is reported on fail_o.
//
// A partner that lost its state shows itself with Out of Reset messages, a dead
// one by a forwarded clock that stopped for LOSS_CYCLES (lost_o). The clock mode
// requested in MBINIT.PARAM is therefore "continuous".
//
// Deviation: the width message carries the pl_lnk_cfg code of this model in
// MsgInfo[2:0] instead of a lane map, as it covers x8 to x256.
module ucie_phy_ltsm #(
    parameter int READY_CYCLES=8,
    parameter int TRAIN_CYCLES=16,
    parameter int LOSS_CYCLES=16,
    parameter int TIMEOUT_CYCLES=800000,
    parameter int OOR_GAP_CYCLES=16
) (
    input logic clk,rst_n,enable_i,
    input ucie_flit_pkg::lt_mode_t mode_i,     // what the RDI state asks for
    input logic monitor_i,                     // a running partner clock is expected
    input logic [2:0] speed_i,width_i,         // best result this side can train to
    input logic clk_on_i,                      // the partner's forwarded clock runs
    output logic clk_on_o,
    input ucie_flit_pkg::sb_packet_t sb_packet_i,
    input logic sb_valid_i,
    output logic rx_known_o,rx_oor_o,          // training message / Out of Reset
    output ucie_flit_pkg::sb_packet_t sb_packet_o,
    output logic sb_valid_o,
    input logic sb_ready_i,
    output logic up_o,fail_o,lost_o,
    output logic [2:0] speed_o,width_o
);
    import ucie_flit_pkg::*;
    typedef enum logic [3:0] {
        S_RESET,S_OOR,S_DONE,S_PARAM,S_REPAIR,S_TRAIN,S_LS,S_UP,S_PM,S_RSTART,S_ERROR
    } state_t;
    // The three LINKSPEED results are ordered by priority.
    typedef enum logic [2:0] {
        X_NONE,X_DONE,X_PARAM,X_REPAIR,X_RSTART,X_LSDONE,X_LSREPAIR,X_LSSPEED
    } kind_t;
    typedef enum logic [1:0] {T_OTHER,T_OOR,T_RSP} tx_t;
    localparam logic [2:0] ENC_OK=3'b001,ENC_SPEED=3'b010,ENC_REPAIR=3'b100;
    state_t state;
    int unsigned timer,loss;
    logic [2:0] speed,width;
    assign speed_o=speed;
    assign width_o=width;

    // ------------------------- message formats ---------------------------------
    function automatic logic [15:0] code_of(input kind_t k,input bit rsp); // {code,subcode}
        case (k)
            X_DONE: return rsp ? 16'h9a01 : 16'h9501;
            X_PARAM: return rsp ? 16'haa00 : 16'ha500;
            X_REPAIR: return rsp ? 16'hb51e : 16'hba1e;
            X_RSTART: return rsp ? 16'hca01 : 16'hc501;
            X_LSDONE: return rsp ? 16'hb519 : 16'hba19;
            X_LSREPAIR: return rsp ? 16'hb517 : 16'hba17;
            X_LSSPEED: return rsp ? 16'hb518 : 16'hba18;
            default: return 16'h0;
        endcase
    endfunction
    function automatic sb_packet_t msg(input kind_t k,input bit rsp,input logic [2:0] v,input bit cont);
        logic [15:0] c;
        c=code_of(k,rsp);
        return sb_message(k==X_PARAM,c[15:8],c[7:0],
            k==X_RSTART || (k==X_REPAIR && !rsp) ? 16'(v) : 16'h0,
            {54'b0,cont,5'b0,1'b0,v},1);
    endfunction
    localparam logic [15:0] C_OOR=16'h9100,C_ERR_REQ=16'he500,C_ERR_RSP=16'hea00;
    wire [15:0] rx_code={sb_packet_i[23:16],sb_packet_i[39:32]};
    wire rx_form=sb_valid_i && sb_packet_i[31:29]==SB_SRC_PHY;
    wire rx_short=rx_form && sb_packet_i[4:0]==5'h12;
    kind_t rx_req,rx_rsp;
    always_comb begin
        rx_req=X_NONE; rx_rsp=X_NONE;
        for (int i=1;i<8;i++) if (rx_form && sb_packet_i[4:0]==(kind_t'(i)==X_PARAM ? 5'h1b : 5'h12)) begin
            if (rx_code==code_of(kind_t'(i),0)) rx_req=kind_t'(i);
            if (rx_code==code_of(kind_t'(i),1)) rx_rsp=kind_t'(i);
        end
    end
    assign rx_oor_o=rx_short && rx_code==C_OOR;
    wire rx_err_req=rx_short && rx_code==C_ERR_REQ;
    wire rx_err_rsp=rx_short && rx_code==C_ERR_RSP;
    wire rx_stall=rx_rsp!=X_NONE && sb_packet_i[55:40]==16'hffff;
    assign rx_known_o=rx_oor_o || rx_err_req || rx_err_rsp || rx_req!=X_NONE || rx_rsp!=X_NONE;
    function automatic logic [2:0] value_of(input sb_packet_t p,input kind_t k);
        return k==X_PARAM ? p[66:64] : p[42:40];
    endfunction

    // ------------------------- one exchange --------------------------------------
    // Each side sends one request and answers the partner's. Own request first:
    // the response then tells that the partner's request was already seen.
    logic rq_loaded,rs_loaded,rs_sent,rs_got,peer_v,peer_cont;
    logic [2:0] own_val,peer_val,got_val,val;
    kind_t own_q,own,peer;
    logic heard,extra,peer_done,fresh,live,err_rsp,err_sent;
    logic [1:0] oor_count;
    int unsigned gap;
    tx_t tx;
    logic is_exchange,legal,got,sent;             // got/sent/val: including this clock
    function automatic logic [2:0] resolve(input kind_t k,input logic [2:0] a,b);
        if (k!=X_RSTART) return min3b(a,b);
        return a==ENC_SPEED || b==ENC_SPEED ? ENC_SPEED : a==ENC_REPAIR || b==ENC_REPAIR ? ENC_REPAIR : ENC_OK;
    endfunction
    always_comb begin
        is_exchange=state inside {S_DONE,S_PARAM,S_REPAIR,S_LS,S_RSTART};
        case (state)
            S_DONE: own=X_DONE;
            S_PARAM: own=X_PARAM;
            S_REPAIR: own=X_REPAIR;
            S_RSTART: own=X_RSTART;
            S_LS: own=rq_loaded ? own_q : speed_i<speed ? X_LSSPEED : width_i<width ? X_LSREPAIR : X_LSDONE;
            default: own=X_NONE;
        endcase
        // Requests the partner may send now; it can be ahead of this side.
        case (state)
            S_OOR: legal=heard && rx_req==X_DONE;
            S_TRAIN,S_LS,S_PM: legal=rx_req>=X_LSDONE;
            S_UP: legal=rx_req==X_RSTART && (mode_i==LT_ACTIVE || (mode_i==LT_RETRAIN && fresh));
            default: legal=rx_req==own;
        endcase
    end
    assign up_o=state==S_UP && (mode_i==LT_INIT || (mode_i==LT_RETRAIN && !fresh));
    assign clk_on_o=enable_i && state inside {S_TRAIN,S_REPAIR,S_LS,S_UP,S_RSTART};
    wire supervised=monitor_i && live && (state==S_UP || (mode_i==LT_RETRAIN && state!=S_PM)) &&
                    mode_i inside {LT_INIT,LT_ACTIVE,LT_RETRAIN};
    assign lost_o=loss>=LOSS_CYCLES;

    task automatic clear_exchange();
        rq_loaded<=0; rs_loaded<=0; rs_sent<=0; rs_got<=0; peer_v<=0;
    endtask
    task automatic enter(input state_t s,input logic [2:0] v);
        state<=s; timer<=0; own_val<=v; clear_exchange();
    endtask
    // Back to the start. An answer to a TRAINERROR request survives.
    task automatic restart(input state_t s,input bit partner_heard);
        enter(s,0); heard<=partner_heard; extra<=0; peer_done<=0; oor_count<=0; gap<=0;
        sb_valid_o<=0; live<=0; fresh<=0; err_sent<=0;
    endtask
    task automatic failure();
        if (mode_i!=LT_INIT) begin fail_o<=1; timer<=0; end
        else if (state inside {S_RESET,S_OOR,S_DONE,S_ERROR}) restart(S_RESET,0);
        else restart(S_ERROR,0);
    endtask
    task automatic lower_speed();
        if (speed==0) failure();
        else begin speed<=speed-1'b1; enter(S_TRAIN,0); end
    endtask
    task automatic load(input tx_t t,input sb_packet_t p);
        sb_valid_o<=1; tx<=t; sb_packet_o<=p;
    endtask
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            speed<=0; width<=0; own_q<=X_NONE; peer<=X_NONE; peer_val<=0; peer_cont<=0; got_val<=0;
            tx<=T_OTHER; sb_packet_o<='0; fail_o<=0; err_rsp<=0; loss<=0; restart(S_RESET,0);
        end else if (!enable_i) begin
            fail_o<=0; err_rsp<=0; loss<=0; restart(S_RESET,0);
        end else begin
            fail_o<=0; timer<=timer+1; gap<=gap==0 ? 0 : gap-1;
            got=rs_got; sent=rs_sent; val=got_val;
            loss<=supervised && !clk_on_i ? (lost_o ? loss : loss+1) : 0;
            // ---- transmit slot ----
            if (sb_valid_o && sb_ready_i) begin
                sb_valid_o<=0;
                if (tx==T_OOR && heard) extra<=1;
                if (tx==T_RSP) sent=1;
            end else if (!sb_valid_o) begin
                if (err_rsp) begin load(T_OTHER,sb_message(0,8'hea,8'h00,0,0,1)); err_rsp<=0; end
                else if (state==S_ERROR && !err_sent) begin
                    load(T_OTHER,sb_message(0,8'he5,8'h00,0,0,1)); err_sent<=1;
                end else if (state==S_OOR && (heard ? !extra : gap==0)) begin
                    load(T_OOR,sb_message(0,8'h91,8'h00,16'h1,0,1)); gap<=OOR_GAP_CYCLES-1;
                end else if (is_exchange && !rq_loaded && !(peer_v && peer>own)) begin
                    load(T_OTHER,msg(own,0,own_val,1)); rq_loaded<=1; own_q<=own;
                end else if (is_exchange && peer_v && !rs_loaded && peer>=own) begin
                    load(T_RSP,msg(peer,1,resolve(peer,own_val,peer_val),peer_cont)); rs_loaded<=1;
                end
            end
            // ---- responses ----
            if (rx_stall) timer<=0;
            else if (is_exchange && rq_loaded && rx_rsp==own) begin
                got=1; val=value_of(sb_packet_i,own);
            end
            rs_got<=got; rs_sent<=sent; got_val<=val;
            // ---- progress ----
            if (mode_i==LT_OFF) begin
                timer<=0;
                if (state!=S_RESET) restart(S_RESET,0);
            end
            else case (state)
                S_RESET: if (mode_i!=LT_INIT) timer<=0;
                    else if (timer>=READY_CYCLES) restart(S_OOR,0);
                S_OOR: if (heard && extra) begin
                    state<=S_DONE; timer<=0;
                end
                S_DONE: if (got && sent) enter(S_PARAM,speed_i);
                S_PARAM: if (got && sent) begin
                    if (val!=min3b(own_val,peer_val)) failure();
                    else begin speed<=val; width<=3'd7; enter(S_REPAIR,width_i); end
                end
                S_REPAIR: if (got && sent) begin
                    width<=min3b(width,min3b(own_val,peer_val)); enter(S_TRAIN,0);
                end
                S_RSTART: if (got && sent) begin
                    if (val!=resolve(X_RSTART,own_val,peer_val)) failure();
                    else if (val==ENC_SPEED) lower_speed();
                    else if (val==ENC_REPAIR) enter(S_REPAIR,width_i);
                    else enter(S_TRAIN,0);
                end
                S_TRAIN: if (timer>=TRAIN_CYCLES-1) begin state<=S_LS; timer<=0; end // keep an early request
                S_LS: if (peer_v && peer>own ? sent :
                          got && (sent || (own!=X_LSDONE && !(peer_v && peer==own))))
                    case (peer_v && peer>own ? peer : own)
                        X_LSSPEED: lower_speed();
                        X_LSREPAIR: enter(S_REPAIR,width_i);
                        default: begin enter(S_UP,0); live<=1; end
                    endcase
                S_UP: begin
                    timer<=0;
                    if (mode_i==LT_ACTIVE) fresh<=1;
                    else if (mode_i==LT_PM) begin enter(S_PM,0); live<=0; end
                    else if (mode_i==LT_RETRAIN && fresh) begin
                        // Keep the partner's request if it came first.
                        state<=S_RSTART; fresh<=0;
                        own_val<=speed_i<speed ? ENC_SPEED : width_i<width ? ENC_REPAIR : ENC_OK;
                    end else if (mode_i==LT_INIT && lost_o) restart(S_RESET,0);
                end
                S_PM: begin
                    timer<=0; fresh<=0;
                    if (mode_i==LT_RETRAIN) state<=S_TRAIN;
                end
                S_ERROR: if (rx_err_rsp) restart(S_RESET,0);
                default: restart(S_RESET,0);
            endcase
            // ---- requests; they override the steps above ----
            if (mode_i!=LT_OFF && state!=S_RESET) begin
                if ((is_exchange || state==S_OOR || state==S_ERROR) && timer>=TIMEOUT_CYCLES) failure();
                if (rx_req!=X_NONE && !(state==S_ERROR || (state==S_OOR && !legal))) begin
                    if (!legal || peer_v) failure();
                    else begin
                        peer_v<=1; peer<=rx_req; peer_val<=value_of(sb_packet_i,rx_req);
                        peer_cont<=sb_packet_i[73]; live<=1;
                        if (rx_req==X_DONE) peer_done<=1;
                    end
                end
                if (rx_oor_o && mode_i==LT_INIT && state!=S_ERROR) begin
                    // What came before the latest Out of Reset is void.
                    if (state==S_OOR) begin heard<=1; peer_v<=0; peer_done<=0; end
                    // Up to three can still belong to the same start of the partner.
                    else if (state==S_DONE && !peer_done && oor_count!=3) oor_count<=oor_count+1'b1;
                    else restart(S_OOR,1);
                end
                if (rx_err_req) begin
                    if (mode_i==LT_INIT) restart(S_RESET,0); else fail_o<=1;
                end
            end
            if (rx_err_req) err_rsp<=1;
        end
    end
endmodule
