// Shared two-endpoint harness, included inside each link-level testbench
// module. Endpoint 0 = A (DP), 1 = B (UP); protocol 0 = CXL.io, 1 = CXL.cachemem.
//
// The includer may define before inclusion:
//   `define H_TIMEOUT <cycles>   capability/Active-entry deadline (default 256)
// Scoreboards never call DUT functions: expected wire and protocol images come
// from reference_pkg; ALMPs on the wire are decoded independently.
// The flit format follows the negotiated result (is68): in Format 2 each queued
// flit is sent as one 64B FDI beat (bytes 2..65 of the 256B fixture) and the
// wire monitor decodes the packed 68B stream, including PDS, on its own. With
// Retry negotiated (is_rt) monitor68r checks sequence numbers and replays too.
import ucie_flit_pkg::*;
import reference_pkg::*;
`ifndef H_TIMEOUT
`define H_TIMEOUT 256
`endif
localparam int T_TIMEOUT=`H_TIMEOUT;
localparam int T_VLSM_NAK=20, T_VLSM_PMTO=400, T_AD_NAK=20, T_HOLDOFF=16,
               T_RETRY=40, T_REPLAY=64, T_RETRY_TO=4000, T_READY=8, T_RETRAIN=16, T_LOSS=16, T_LERR=40;

// Bounded wait: the watchdog bound comes from the reference timing contract.
`define WAIT_UNTIL(cond,bound,msg) \
    begin int _w; for (_w=0; _w<(bound) && !(cond); _w++) tick(); \
        if (!(cond)) begin dump_trace(); debug_state(); end \
        if (!(cond)) $fatal(1,"%s: bounded wait expired (%0d cycles): %s",case_name,(bound),msg); end

logic clk=0;
always #5 clk=~clk;
logic rst_n=0;
logic [1:0][1:0][511:0] fdi_lp_data_i='0,fdi_pl_data_o;
logic [1:0][1:0] fdi_lp_valid_i='0,fdi_lp_irdy_i,fdi_pl_trdy_o,fdi_pl_valid_o;
logic [1:0][1:0][3:0] fdi_lp_state_req_i='0,fdi_pl_state_sts_o;
logic [1:0][1:0] fdi_lp_rx_active_sts_i='0,fdi_lp_stallack_i='0,fdi_lp_wake_req_i='0;
logic [1:0][1:0] fdi_lp_clk_ack_i='0,fdi_lp_linkerror_i='0;
logic [1:0][1:0] fdi_pl_inband_pres_o,fdi_pl_protocol_vld_o,fdi_pl_rx_active_req_o;
logic [1:0][1:0] fdi_pl_stallreq_o,fdi_pl_wake_ack_o,fdi_pl_clk_req_o;
logic [1:0][63:0] adapter_caps_i,cxl_caps_i;
logic [1:0][1:0][3:0] arb_weight_i='0;
logic [1:0] retrain_req_i=0,error_clear_i=0,phy_wake_hold_i=0,adapter_clk_hold_i=0;
logic [1:0][2:0] phy_speed_i='{default:3'd1},phy_width_i='{default:3'd4};
logic [1:0][1:0][2:0] fdi_pl_speedmode_o,fdi_pl_lnk_cfg_o;
logic [1:0] phy_enable_i=3,rdi_tx_allow_i=3,phy_retrain_i=0,sb_allow_i=3,sb_drop_i=0,sb_phy_allow_i=3,sb_phy_drop_i=0;
logic [1:0][511:0] mainband_xor_i='0;
logic [1:0] mb_inject_valid_i=0;
logic [1:0][511:0] mb_inject_data_i='0;
logic [1:0][127:0] sideband_xor_i='0,sb_inject_packet_i='0;
logic [1:0] sb_inject_valid_i=0;
logic [1:0][3:0] error_o,first_error_o,adapter_state_o,rdi_state_o;
logic [1:0] negotiated_o,mainband_open_o;
logic [1:0][63:0] fin_adapter_o,fin_cxl_o;
logic [1:0][1:0][3:0] fdi_pl_protocol_flitfmt_o;
logic [1:0][1:0] tx_full_o,rx_full_o;
logic [1:0][1:0][31:0] tx_accept_count_o,tx_sent_count_o,rx_good_count_o;
logic [1:0][1:0][31:0] delivered_count_o,tx_flush_count_o,rx_flush_count_o,tx_partial_count_o;
logic [1:0][31:0] almp_tx_count_o,almp_rx_count_o,almp_discard_count_o,nop_count_o,rx_partial_count_o;
logic [1:0][1:0][1:0] tx_collect_o;
logic [1:0] retry_on_o;
logic [1:0][7:0] retry_unacked_o;
logic [1:0][31:0] replay_count_o,nak_count_o,rx_bad_count_o,rx_duplicate_count_o;
logic [1:0][1:0] rx_collect_o,sb_credits_o;
logic [1:0][31:0] sb_tx_count_o,sb_rx_count_o;
logic [1:0][511:0] wire_data_o;
logic [1:0] wire_valid_o,sb_wire_valid_o;
logic [1:0][127:0] sb_wire_packet_o;
assign fdi_lp_irdy_i=fdi_lp_valid_i;

ucie_cxl_flit_link_top #(.TIMEOUT_CYCLES(T_TIMEOUT),.VLSM_PMNAK_CYCLES(T_VLSM_NAK),
    .VLSM_PM_TIMEOUT_CYCLES(T_VLSM_PMTO),.ADAPTER_PMNAK_CYCLES(T_AD_NAK),
    .PM_HOLDOFF_CYCLES(T_HOLDOFF),.PM_RETRY_CYCLES(T_RETRY),.READY_CYCLES(T_READY),
    .RETRAIN_CYCLES(T_RETRAIN),.LOSS_CYCLES(T_LOSS),.LINKERROR_CYCLES(T_LERR),
    .PHY_PMNAK_CYCLES(T_AD_NAK),.PHY_TIMEOUT_CYCLES(3000),
    .REPLAY_TIMEOUT_BEATS(T_REPLAY),.RETRY_TIMEOUT_CYCLES(T_RETRY_TO)) dut(.*);

typedef logic [2047:0] fl_t;
// Negotiated format by the reference truth table (Table 16).
function automatic bit is68(input int e);
    return ref_format(ref_unpack(fin_adapter_o[e]),fin_cxl_o[e])==FMT2_68B;
endfunction
function automatic bit is_rt(input int e);
    return is68(e) && fin_adapter_o[e][5];
endfunction
function automatic logic [1:0] pid_of(input int p);
    return p==P_IO ? PID_IO : PID_CM;
endfunction
function automatic string sname(input logic [3:0] s);
    case (s)
        ST_RESET: return "Reset"; ST_ACTIVE: return "Active"; ST_PMNAK: return "Active.PMNAK";
        ST_L1: return "L1"; ST_L2: return "L2"; ST_LINKRESET: return "LinkReset";
        ST_LINKERROR: return "LinkError"; ST_RETRAIN: return "Retrain";
        ST_DISABLED: return "Disabled"; default: return $sformatf("?%0h",s);
    endcase
endfunction
function automatic bit gated_state(input logic [3:0] s);
    return s inside {ST_RESET,ST_L1,ST_L2,ST_LINKRESET,ST_DISABLED};
endfunction

// ---------------- fixtures ----------------------------------------------------
fl_t fix_cm_a[256],fix_cm_b[256],fix_io_a[256],fix_io_b[256];
function automatic fl_t fixture(input int e,input int p,input int i);
    i=i%256;
    if (p==P_IO) return e==0 ? fix_io_a[i] : fix_io_b[i];
    return e==0 ? fix_cm_a[i] : fix_cm_b[i];
endfunction
initial begin
    $readmemh("tb/fixtures/a_fdi.hex",fix_cm_a);
    $readmemh("tb/fixtures/b_fdi.hex",fix_cm_b);
    $readmemh("tb/fixtures/io_a_fdi.hex",fix_io_a);
    $readmemh("tb/fixtures/io_b_fdi.hex",fix_io_b);
end

// ---------------- protocol BFM controls ----------------------------------------
logic [3:0] goal[2][2];             // desired FDI state per endpoint/protocol
int clk_ack_delay[2][2],rx_sts_delay[2][2],wake_delay[2][2],stall_ack_delay[2][2];
bit rx_hold[2][2],wake_hold[2][2],gap_random[2][2],bubble[2][2];
fl_t src_q[2][2][$];
fl_t cur_flit[2][2];
bit have_cur[2][2];
int beat[2][2],next_index[2][2];
bit nop_done[2][2];
int clk_cnt[2][2],rx_cnt[2][2],wake_cnt[2][2],stall_cnt[2][2];
int pmnak_seen[2][2];
logic [3:0] last_sts[2][2];
logic [31:0] rng=1;
function automatic logic [31:0] random_word();
    rng^=rng<<13; rng^=rng>>17; rng^=rng<<5;
    return rng;
endfunction

// ---------------- scoreboards --------------------------------------------------
fl_t exp_rx[2][2][$],exp_wire[2][2][$];
int acc[2][2],dlv[2][2],wire_done[2][2],aborted[2][2],uncertain[2][2],partials[2][2];
int base_txf[2][2],base_rxf[2][2],base_rxg[2][2],base_wire[2][2];
fl_t in_part[2][2],out_part[2][2],w_part[2];
int in_idx[2][2],out_idx[2][2],w_idx[2];
fl_t alteration[2],alt_next[2];
bit alt_pending[2];
bit fired[2][2];
int cycle=0,cases=0;
int beats_in[2][2],rx_beats[2],streak[2][2],max_streak[2][2];
bit rdi_random[2];
int stall_beat[2],stall_len[2],stall_left[2];
bit stall_was[2];
bit stall_done[2];
bit saw_trdy;
bit seen_r[2][16];                // RDI states visited since clear_seen()
bit seen_a[2][16];                // Adapter states visited since clear_seen()
task automatic clear_seen();
    for (int e=0;e<2;e++) for (int s=0;s<16;s++) begin seen_a[e][s]=0; seen_r[e][s]=0; end
endtask                     // any FDI trdy/valid seen since last clear
string case_name="reset";
logic [1:0][3:0] grant_state[2];
bit beat_waiting[2];
// ---- Format 2 wire monitor state (per direction) ----
logic [7:0] wq[2][$];             // bytes received and not yet parsed
int zero_left[2];                  // all-zero beats still owed after a PDS
bit hdr_seen[2];
logic [3:0] want_fmt[2];
int beats68[2],pds_wire[2],flits68[2];
int err68_at[2]='{-1,-1};          // beat number to corrupt (one shot)
logic [511:0] err68_mask[2];
// ---- Retry: random damage and the wire monitor's own bookkeeping ----
int err_den[2];                    // damage one beat in err_den (0: never)
logic [511:0] err_rand[2];
int n_damaged[2];                  // beats damaged on the wire
bit lossy=0;                       // damage allowed: relaxes the accounting of reconcile()
logic [513:0] r_hist[2][256];      // {pid, payload} by sequence number
int r_next[2]='{1,1},r_prev[2];     // next new number / number of the last payload flit
bit r_fresh[2],r_acknak[2];
int r_new[2],r_replayed[2],r_nop[2],r_acks[2],r_naks[2],r_wraps[2];
typedef struct {int cyc; bit req; logic [3:0] st; logic [3:0] tgt; logic [7:0] msg;} almp_ev_t;
almp_ev_t almp_log[2][$];
typedef struct {int cyc; logic [127:0] pkt;} sb_ev_t;
sb_ev_t sb_log[2][$];
sb_ev_t sb_txlog[2][$];          // Adapter packets accepted by each transport (before drop)
sb_ev_t phy_log[2][$],phy_txlog[2][$]; // the same for the PHY's RDI messages
sb_ev_t trn_log[2][$];                 // training messages on the wire
int grant_log[2][$];             // per direction: 0 io, 1 cm, 2 ALMP, 3 NOP
int grant_cyc[2][$];
int nop_wire[2];
// coverage: transitions per layer [from][to]
int cov_v[16][16],cov_a[16][16],cov_r[16][16];
bit prev_clk_ok[2][2],prev_rxreq[2][2];
logic [3:0] prev_v[2][2],prev_a[2],prev_r[2],prev2_a[2],prev2_r[2];
string trace[$];
bit check_hierarchy=1;

task automatic reset_scoreboards();
    for (int e=0;e<2;e++) begin
        for (int p=0;p<2;p++) begin
            exp_rx[e][p].delete(); exp_wire[e][p].delete(); src_q[e][p].delete();
            acc[e][p]=0; dlv[e][p]=0; wire_done[e][p]=0; aborted[e][p]=0;
            uncertain[e][p]=0; partials[e][p]=0; in_idx[e][p]=0; out_idx[e][p]=0;
            have_cur[e][p]=0; beat[e][p]=0; next_index[e][p]=0; pmnak_seen[e][p]=0;
            base_txf[e][p]=0; base_rxf[e][p]=0; base_rxg[e][p]=0; base_wire[e][p]=0;
        end
        almp_log[e].delete(); sb_log[e].delete(); sb_txlog[e].delete(); phy_log[e].delete(); trn_log[e].delete(); phy_txlog[e].delete(); grant_log[e].delete(); grant_cyc[e].delete();
        wq[e].delete(); zero_left[e]=0; hdr_seen[e]=0; beats68[e]=0; pds_wire[e]=0; flits68[e]=0;
        err68_at[e]=-1; err68_mask[e]='0; err_den[e]=0; err_rand[e]='0; n_damaged[e]=0;
        r_new[e]=0; r_replayed[e]=0; r_nop[e]=0; r_acks[e]=0; r_naks[e]=0; r_wraps[e]=0;
        w_idx[e]=0; nop_wire[e]=0; alteration[e]='0; alt_pending[e]=0; rx_beats[e]=0;
        rdi_random[e]=0; stall_beat[e]=-1; stall_len[e]=0; stall_left[e]=0; stall_done[e]=0; stall_was[e]=0;
        for (int p=0;p<2;p++) begin beats_in[e][p]=0; streak[e][p]=0; max_streak[e][p]=0; end
    end
    saw_trdy=0;
    trace.delete(); clear_seen();
endtask

// ---------------- BFM (drives at the falling edge) -----------------------------
always @(negedge clk) begin
    cycle++;
    for (int e=0;e<2;e++) begin
        err_rand[e]=err_den[e]>0 && int'(random_word()>>1)%err_den[e]==0 ? random_damage() : '0;
        mainband_xor_i[e]=is68(e) ? (beats68[e]==err68_at[e] ? err68_mask[e] : err_rand[e]) : alteration[e][w_idx[e]*512+:512];
        if (rst_n) begin
            if (stall_left[e]>0) begin rdi_tx_allow_i[e]=0; stall_left[e]--; stall_was[e]=1; end
            else if (stall_was[e]) begin rdi_tx_allow_i[e]=1; stall_was[e]=0; end
            else if (stall_beat[e]>=0 && !stall_done[e] && dut.tx_valid[e] && w_idx[e]==stall_beat[e]) begin
                stall_done[e]=1; stall_left[e]=stall_len[e]-1; rdi_tx_allow_i[e]=0;
            end else if (rdi_random[e]) rdi_tx_allow_i[e]=(random_word()&3)!=0;
            else if (stall_beat[e]>=0) rdi_tx_allow_i[e]=1;
        end
        for (int p=0;p<2;p++) begin
            logic [3:0] st,want;
            bit gated,offer;
            st=fdi_pl_state_sts_o[e][p];
            gated=gated_state(st);
            if (!rst_n) begin
                fdi_lp_valid_i[e][p]=0; fdi_lp_state_req_i[e][p]=ST_NOP;
                fdi_lp_rx_active_sts_i[e][p]=0; fdi_lp_stallack_i[e][p]=0;
                fdi_lp_wake_req_i[e][p]=0; fdi_lp_clk_ack_i[e][p]=0;
                have_cur[e][p]=0; beat[e][p]=0; nop_done[e][p]=0;
                clk_cnt[e][p]=0; rx_cnt[e][p]=0; wake_cnt[e][p]=0; stall_cnt[e][p]=0;
                last_sts[e][p]=ST_RESET;
                continue;
            end
            if (st!=last_sts[e][p]) begin
                nop_done[e][p]=0;
                if (st==ST_PMNAK) pmnak_seen[e][p]++;
            end
            last_sts[e][p]=st;
            // ---- source -------------------------------------------------------
            if (fired[e][p]) begin
                beat[e][p]++;
                if (beat[e][p]==(is68(e) ? 1 : 4)) begin beat[e][p]=0; have_cur[e][p]=0; end
            end
            if (st inside {ST_LINKRESET,ST_DISABLED,ST_LINKERROR} && have_cur[e][p]) begin
                if (beat[e][p]!=0) partials[e][p]++;
                have_cur[e][p]=0; beat[e][p]=0;   // the protocol layer drops unaccepted work
            end
            if (!have_cur[e][p] && src_q[e][p].size()>0 && !fdi_pl_stallreq_o[e][p] &&
                !fdi_lp_stallack_i[e][p] && st==ST_ACTIVE) begin
                offer=!gap_random[e][p] || (random_word()&3)!=0;
                if (offer) begin cur_flit[e][p]=src_q[e][p].pop_front(); have_cur[e][p]=1; end
            end
            fdi_lp_valid_i[e][p]=have_cur[e][p] && !(bubble[e][p] && beat[e][p]!=0);
            fdi_lp_data_i[e][p]=is68(e) ? cur_flit[e][p][16+:512] : cur_flit[e][p][beat[e][p]*512+:512];
            // ---- PM stall acknowledge at a flit boundary ------------------------
            if (fdi_pl_stallreq_o[e][p] && !have_cur[e][p]) begin
                if (stall_cnt[e][p]>=stall_ack_delay[e][p]) fdi_lp_stallack_i[e][p]=1;
                else stall_cnt[e][p]++;
            end else if (!fdi_pl_stallreq_o[e][p]) begin
                fdi_lp_stallack_i[e][p]=0; stall_cnt[e][p]=0;
            end
            // ---- state request policy ----------------------------------------
            want=ST_NOP;
            case (goal[e][p])
                ST_LINKRESET,ST_DISABLED: want=goal[e][p];
                ST_NOP: want=ST_NOP;
                default: begin
                    if (st==ST_RESET) want=(fdi_pl_protocol_vld_o[e][p] && nop_done[e][p]) ? ST_ACTIVE : ST_NOP;
                    else if (st inside {ST_LINKRESET,ST_DISABLED}) want=nop_done[e][p] ? ST_ACTIVE : ST_NOP;
                    else if (st==ST_LINKERROR) want=ST_NOP;
                    else if (st==ST_PMNAK) want=ST_ACTIVE;   // leave PMNAK; PM goal is retried
                    else if ((goal[e][p]==ST_L1 || goal[e][p]==ST_L2) &&
                                 (st==ST_ACTIVE || st==ST_L1 || st==ST_L2))
                        // PM only while idle; new work aborts/exits the PM request.
                        want=(have_cur[e][p] || src_q[e][p].size()>0) ? ST_ACTIVE : goal[e][p];
                    else want=ST_ACTIVE;
                end
            endcase
            fdi_lp_state_req_i[e][p]=want;
            if (want==ST_NOP && fdi_pl_wake_ack_o[e][p] && fdi_lp_wake_req_i[e][p]) nop_done[e][p]=1;
            // ---- wake request: needed to change requests in gated states ------
            if (gated && goal[e][p]!=ST_NOP && !wake_hold[e][p] &&
                !(goal[e][p]==st)) begin
                if (wake_cnt[e][p]>=wake_delay[e][p]) fdi_lp_wake_req_i[e][p]=1;
                else wake_cnt[e][p]++;
            end else if (!gated) begin
                fdi_lp_wake_req_i[e][p]=0; wake_cnt[e][p]=0;
            end else if (goal[e][p]==st || goal[e][p]==ST_NOP) begin
                fdi_lp_wake_req_i[e][p]=0; wake_cnt[e][p]=0;
            end
            // ---- clock request and receiver activation acknowledgements --------
            if (fdi_pl_clk_req_o[e][p]!=fdi_lp_clk_ack_i[e][p]) begin
                if (clk_cnt[e][p]>=clk_ack_delay[e][p]) begin
                    fdi_lp_clk_ack_i[e][p]=fdi_pl_clk_req_o[e][p]; clk_cnt[e][p]=0;
                end else clk_cnt[e][p]++;
            end else clk_cnt[e][p]=0;
            if (rx_hold[e][p]) fdi_lp_rx_active_sts_i[e][p]=0;
            else if (fdi_pl_rx_active_req_o[e][p]!=fdi_lp_rx_active_sts_i[e][p]) begin
                if (rx_cnt[e][p]>=rx_sts_delay[e][p]) begin
                    fdi_lp_rx_active_sts_i[e][p]=fdi_pl_rx_active_req_o[e][p]; rx_cnt[e][p]=0;
                end else rx_cnt[e][p]++;
            end else rx_cnt[e][p]=0;
        end
    end
end

// ---------------- monitors (sample at the rising edge) -------------------------
always @(posedge clk) begin
    for (int e=0;e<2;e++) for (int p=0;p<2;p++)
        fired[e][p]=rst_n && fdi_lp_valid_i[e][p] && fdi_lp_irdy_i[e][p] && fdi_pl_trdy_o[e][p];
    if (!rst_n) begin
        for (int e=0;e<2;e++) begin
            for (int p=0;p<2;p++) begin
                aborted[e][p]+=exp_rx[e][p].size();
                exp_rx[e][p].delete(); exp_wire[e][p].delete();
                in_idx[e][p]=0; out_idx[e][p]=0;
                prev_v[e][p]=ST_RESET;
            end
            beat_waiting[e]=0;
            w_idx[e]=0; wq[e].delete(); zero_left[e]=0; hdr_seen[e]=0; prev_a[e]=ST_RESET; prev_r[e]=ST_RESET; prev2_a[e]=ST_RESET; prev2_r[e]=ST_RESET;
        end
        assert(fdi_pl_trdy_o==0 && fdi_pl_valid_o==0 && wire_valid_o==0)
            else $fatal(1,"%s: reset gating",case_name);
    end else begin
        for (int e=0;e<2;e++) begin
            // ---- FDI transmit acceptance ----------------------------------------
            for (int p=0;p<2;p++) begin
                // The adapter dropped a partial assembly (abrupt abort): resync.
                if (tx_collect_o[e][p]==0 && in_idx[e][p]!=0) begin
                    in_idx[e][p]=0; partials[e][p]++;
                end
                if (fdi_pl_trdy_o[e][p] || fdi_pl_valid_o[e][p]) saw_trdy=1;
                if (fdi_pl_valid_o[e][p]) begin
                    streak[e][p]++;
                    if (streak[e][p]>max_streak[e][p]) max_streak[e][p]=streak[e][p];
                end else streak[e][p]=0;
            end
            if (dut.rx_valid[e]) rx_beats[e]++;
            for (int p=0;p<2;p++) if (fired[e][p]) begin
                beats_in[e][p]++;
                if (is68(e)) begin
                    acc[e][p]++;
                    exp_rx[e][p].push_back(2048'(fdi_lp_data_i[e][p]));
                    exp_wire[e][p].push_back(2048'(ref_format68(fdi_lp_data_i[e][p],pid_of(p))));
                    continue;
                end
                in_part[e][p][in_idx[e][p]*512+:512]=fdi_lp_data_i[e][p];
                if (in_idx[e][p]==3) begin
                    acc[e][p]++;
                    exp_rx[e][p].push_back(reference_protocol_pid(in_part[e][p],pid_of(p)));
                    exp_wire[e][p].push_back(reference_format_pid(in_part[e][p],pid_of(p)));
                end
                in_idx[e][p]=(in_idx[e][p]+1)%4;
            end
            // ---- wire monitor for direction e (independent decode) -------------
            // vLSM states when the current beat was first presented on RDI: a
            // granted flit may wait for a slow link and must still complete.
            if (!beat_waiting[e]) grant_state[e]=fdi_pl_state_sts_o[e];
            beat_waiting[e]=dut.tx_valid[e] && !wire_valid_o[e];
            if (!is_rt(e)) begin r_next[e]=1; r_prev[e]=0; r_fresh[e]=1; r_acknak[e]=0; end
            if (wire_valid_o[e] && mainband_xor_i[e]!=0) n_damaged[e]++;
            if (is_rt(e)) monitor68r(e);
            else if (is68(e)) monitor68(e);
            else if (wire_valid_o[e]) begin
                fl_t full,orig,wanted;
                logic [1:0] pid;
                w_part[e][w_idx[e]*512+:512]=wire_data_o[e];
                if (w_idx[e]==0) begin
                    pid=wire_data_o[e][7:6]^alteration[e][7:6];
                    if (check_hierarchy && pid inside {PID_IO,PID_CM})
                        assert(grant_state[e][pid==PID_IO ? 0 : 1]==ST_ACTIVE)
                            else $fatal(1,"%s: user flit from %0d granted outside vLSM Active",case_name,e);
                    if (check_hierarchy && pid==PID_ALMP)
                        assert(mainband_open_o[e]) else $fatal(1,"%s: ALMP before mainband open",case_name);
                end
                if (w_idx[e]==3) begin
                    full=w_part[e]; orig=full^alteration[e]; pid=orig[7:6];
                    if (pid==PID_IO || pid==PID_CM) begin
                        automatic int p=pid==PID_IO ? 0 : 1;
                        assert(exp_wire[e][p].size()>0)
                            else $fatal(1,"%s: unexpected %s wire flit from %0d",case_name,p!=0 ? "cachemem":"io",e);
                        wanted=exp_wire[e][p].pop_front();
                        assert(full===(wanted^alteration[e]))
                            else $fatal(1,"%s: wire format mismatch dir %0d protocol %0d",case_name,e,p);
                        wire_done[e][p]++;
                        grant_log[e].push_back(p); grant_cyc[e].push_back(cycle);
                    end else if (pid==PID_ALMP) begin
                        almp_t a;
                        almp_ev_t ev;
                        a=ref_almp_decode(orig);
                        assert(alteration[e]!=0 || orig===ref_almp_flit(a.request,a.state,a.target))
                            else $fatal(1,"%s: ALMP wire format/CRC mismatch",case_name);
                        ev.cyc=cycle; ev.req=a.request; ev.st=a.state; ev.tgt=a.target; ev.msg=a.message;
                        almp_log[e].push_back(ev);
                        grant_log[e].push_back(2); grant_cyc[e].push_back(cycle);
                    end else begin
                        nop_wire[e]++; grant_log[e].push_back(3); grant_cyc[e].push_back(cycle);
                    end
                end
                w_idx[e]=(w_idx[e]+1)%4;
            end else if (rdi_state_o[e]!=ST_ACTIVE) w_idx[e]=0;
            if (alt_pending[e] && w_idx[e]==0) begin alteration[e]=alt_next[e]; alt_pending[e]=0; end
            // ---- FDI receive delivery -------------------------------------------
            for (int p=0;p<2;p++) if (fdi_pl_valid_o[e][p]) begin
                if (out_idx[e][p]==0)
                    assert(fdi_pl_rx_active_req_o[e][p] && fdi_lp_rx_active_sts_i[e][p])
                        else $fatal(1,"%s: delivery started outside receiver-active",case_name);
                if (is68(e)) out_part[e][p]=2048'(fdi_pl_data_o[e][p]);
                else out_part[e][p][out_idx[e][p]*512+:512]=fdi_pl_data_o[e][p];
                if (is68(e) || out_idx[e][p]==3) begin
                    fl_t wanted;
                    assert(exp_rx[1-e][p].size()>0)
                        else $fatal(1,"%s: unexpected/duplicate delivery at %0d protocol %0d",case_name,e,p);
                    wanted=exp_rx[1-e][p].pop_front();
                    assert(out_part[e][p]===wanted)
                        else $fatal(1,"%s: protocol data mismatch at %0d protocol %0d",case_name,e,p);
                    dlv[1-e][p]++;
                end
                if (!is68(e)) out_idx[e][p]=(out_idx[e][p]+1)%4;
            end
            // ---- sideband log -----------------------------------------------------
            if (dut.sb_tx_valid[e] && dut.sb_tx_ready[e]) begin
                sb_ev_t ev; ev.cyc=cycle; ev.pkt=dut.sb_tx[e];
                sb_txlog[e].push_back(ev);
            end
            if (dut.sb_phy_tx_valid[e] && dut.sb_phy_tx_ready[e]) begin
                sb_ev_t ev; ev.cyc=cycle; ev.pkt=dut.sb_phy_tx[e];
                phy_txlog[e].push_back(ev);
            end
            if (sb_wire_valid_o[e]) begin
                sb_ev_t ev; ev.cyc=cycle; ev.pkt=sb_wire_packet_o[e];
                if (ev.pkt[58:56]==6 && !(ev.pkt[23:16] inside {1,2})) trn_log[e].push_back(ev);
                else if (ev.pkt[58:56]==6) phy_log[e].push_back(ev); else sb_log[e].push_back(ev);
            end
            // ---- state hierarchy, coverage and invariants ------------------------
            seen_a[e][adapter_state_o[e]]=1; seen_r[e][rdi_state_o[e]]=1;
            // Reported format: the reference result, held until vld drops.
            if (negotiated_o[e]) want_fmt[e]=4'(ref_format(ref_unpack(fin_adapter_o[e]),fin_cxl_o[e]));
            for (int p=0;p<2;p++)
                assert(fdi_pl_protocol_flitfmt_o[e][p]==(fdi_pl_protocol_vld_o[e][p] ? want_fmt[e] : 4'd0))
                    else $fatal(1,"%s: pl_protocol_flitfmt %0d",case_name,fdi_pl_protocol_flitfmt_o[e][p]);
            if (adapter_state_o[e]!=prev_a[e]) begin
                cov_a[prev_a[e]][adapter_state_o[e]]++;
                trace.push_back($sformatf("%0d %s adapter %s->%s",cycle,e!=0?"B":"A",
                    sname(prev_a[e]),sname(adapter_state_o[e])));
            end
            if (rdi_state_o[e]!=prev_r[e]) begin
                cov_r[prev_r[e]][rdi_state_o[e]]++;
                trace.push_back($sformatf("%0d %s RDI %s->%s",cycle,e!=0?"B":"A",
                    sname(prev_r[e]),sname(rdi_state_o[e])));
            end
            for (int p=0;p<2;p++) if (fdi_pl_state_sts_o[e][p]!=prev_v[e][p]) begin
                cov_v[prev_v[e][p]][fdi_pl_state_sts_o[e][p]]++;
                trace.push_back($sformatf("%0d %s %s vLSM %s->%s",cycle,e!=0?"B":"A",p!=0?"cm":"io",
                    sname(prev_v[e][p]),sname(fdi_pl_state_sts_o[e][p])));
            end
            if (check_hierarchy) begin
                for (int p=0;p<2;p++) begin
                    if (fdi_pl_trdy_o[e][p] && in_idx[e][p]==0)
                        assert(fdi_pl_state_sts_o[e][p]==ST_ACTIVE)
                            else $fatal(1,"%s: FDI trdy at %0d/%0d in %s",case_name,e,p,sname(fdi_pl_state_sts_o[e][p]));
                    if (prev_v[e][p] inside {ST_RESET,ST_L1} && fdi_pl_state_sts_o[e][p]!=prev_v[e][p] &&
                        !(fdi_pl_state_sts_o[e][p] inside {ST_RESET,ST_LINKRESET,ST_DISABLED,ST_LINKERROR}))
                        assert(prev_clk_ok[e][p]) else $fatal(1,"%s: %0d/%0d left %s without clock handshake",
                            case_name,e,p,sname(prev_v[e][p]));
                    if (fdi_pl_rx_active_req_o[e][p] && !prev_rxreq[e][p] && fdi_pl_state_sts_o[e][p]==ST_RESET)
                        assert(prev_clk_ok[e][p]) else $fatal(1,"%s: rx_active_req in Reset without clock",case_name);
                end
                // Adapter Active requires RDI Active (one-cycle reaction allowed).
                if (adapter_state_o[e] inside {ST_ACTIVE,ST_PMNAK} && prev_a[e] inside {ST_ACTIVE,ST_PMNAK})
                    assert(rdi_state_o[e]==ST_ACTIVE || prev_r[e]==ST_ACTIVE)
                        else $fatal(1,"%s: Adapter Active while RDI %s",case_name,sname(rdi_state_o[e]));
                for (int p=0;p<2;p++) begin
                    automatic logic [3:0] v=fdi_pl_state_sts_o[e][p];
                    if (v inside {ST_ACTIVE,ST_PMNAK} && prev_v[e][p] inside {ST_ACTIVE,ST_PMNAK})
                        assert(adapter_state_o[e] inside {ST_ACTIVE,ST_PMNAK,ST_RETRAIN} ||
                               prev_a[e] inside {ST_ACTIVE,ST_PMNAK,ST_RETRAIN})
                            else $fatal(1,"%s: vLSM Active above Adapter %s",case_name,sname(adapter_state_o[e]));
                    // Adapter PM entry only after every enabled vLSM is in PM.
                    if (adapter_state_o[e] inside {ST_L1,ST_L2} && !(prev_a[e] inside {ST_L1,ST_L2}) &&
                        fdi_pl_protocol_vld_o[e][p])
                        assert(v inside {ST_L1,ST_L2})
                            else $fatal(1,"%s: Adapter PM while vLSM %s",case_name,sname(v));
                    if (prev2_a[e]==ST_LINKERROR && prev_a[e]==ST_LINKERROR && adapter_state_o[e]==ST_LINKERROR)
                        assert(v==ST_LINKERROR) else $fatal(1,"%s: LinkError not propagated to vLSM",case_name);
                end
                if (rdi_state_o[e] inside {ST_L1,ST_L2} && prev_r[e]==rdi_state_o[e])
                    assert(adapter_state_o[e] inside {ST_L1,ST_L2,ST_LINKRESET,ST_DISABLED,ST_LINKERROR})
                        else $fatal(1,"%s: RDI PM while Adapter %s",case_name,sname(adapter_state_o[e]));
            end
            prev2_a[e]=prev_a[e]; prev2_r[e]=prev_r[e];
            prev_a[e]=adapter_state_o[e]; prev_r[e]=rdi_state_o[e];
            for (int p=0;p<2;p++) begin
                prev_v[e][p]=fdi_pl_state_sts_o[e][p];
                prev_clk_ok[e][p]=fdi_pl_clk_req_o[e][p] && fdi_lp_clk_ack_i[e][p];
                prev_rxreq[e][p]=fdi_pl_rx_active_req_o[e][p];
            end
        end
    end
end

// Independent Format 2 stream decoder for direction e: bytes are parsed from a
// queue by absolute position, with no knowledge of the DUT's shifter. It also
// checks that a PDS closes every stream, that its padding and two following
// beats are zero, and that an open stream never idles while RDI can accept.
task automatic monitor68(input int e);
    logic [511:0] d;
    if (wire_valid_o[e]) begin
        d=wire_data_o[e]^mainband_xor_i[e];
        beats68[e]++;
        if (zero_left[e]>0) begin
            assert(d==0) else $fatal(1,"%s: nonzero beat after PDS from %0d",case_name,e);
            zero_left[e]--;
        end else begin
            for (int b=0;b<64;b++) wq[e].push_back(d[b*8+:8]);
            while (wq[e].size()>0) begin
                logic [543:0] got;
                logic [1:0] pid;
                if (!hdr_seen[e]) begin
                    if (wq[e][0]==8'h10 && wq[e][1]==8'hc0) begin
                        for (int b=2;b<wq[e].size();b++) assert(wq[e][b]==0)
                            else $fatal(1,"%s: nonzero PDS padding from %0d",case_name,e);
                        wq[e].delete(); zero_left[e]=2; pds_wire[e]++;
                        break;
                    end
                    pid=wq[e][0][7:6]; hdr_seen[e]=1;
                    assert(wq[e][0][5:0]==0 && wq[e][1]==0)
                        else $fatal(1,"%s: 68B header %h %h from %0d",case_name,wq[e][0],wq[e][1],e);
                    if (check_hierarchy && pid inside {PID_IO,PID_CM})
                        assert(grant_state[e][pid==PID_IO ? 0 : 1]==ST_ACTIVE)
                            else $fatal(1,"%s: user flit from %0d granted outside vLSM Active",case_name,e);
                    if (check_hierarchy && pid==PID_ALMP)
                        assert(mainband_open_o[e]) else $fatal(1,"%s: ALMP before mainband open",case_name);
                end
                if (wq[e].size()<68) break;
                for (int b=0;b<68;b++) got[b*8+:8]=wq[e].pop_front();
                hdr_seen[e]=0; pid=got[7:6]; flits68[e]++;
                if (pid==PID_IO || pid==PID_CM) begin
                    automatic int p=pid==PID_IO ? 0 : 1;
                    assert(exp_wire[e][p].size()>0)
                        else $fatal(1,"%s: unexpected 68B wire flit from %0d",case_name,e);
                    assert(2048'(got)===exp_wire[e][p].pop_front())
                        else $fatal(1,"%s: 68B wire mismatch dir %0d protocol %0d",case_name,e,p);
                    wire_done[e][p]++;
                    grant_log[e].push_back(p); grant_cyc[e].push_back(cycle);
                end else if (pid==PID_ALMP) begin
                    almp_ev_t ev;
                    // CXL 256B-mode ALMP fields at wire bytes 2..5, rest zero.
                    ev.cyc=cycle; ev.msg=got[31:24]; ev.req=got[39]; ev.st=got[35:32]; ev.tgt=got[43:40];
                    assert(got===ref_format68(512'({4'h0,ev.tgt,ev.req,3'b0,ev.st,8'h08,8'h00}),PID_ALMP))
                        else $fatal(1,"%s: 68B ALMP wire format mismatch",case_name);
                    almp_log[e].push_back(ev);
                    grant_log[e].push_back(2); grant_cyc[e].push_back(cycle);
                end else $fatal(1,"%s: unexpected 68B NOP from %0d",case_name,e);
            end
        end
    end else if (rdi_state_o[e]!=ST_ACTIVE) begin
        // Graceful exits close the stream first; only an abort may cut it.
        if (prev_r[e]==ST_ACTIVE && rdi_state_o[e] inside {ST_RETRAIN,ST_L1,ST_L2,ST_LINKRESET,ST_DISABLED})
            assert(wq[e].size()==0 && zero_left[e]==0)
                else $fatal(1,"%s: RDI left Active for %s with an open 68B stream from %0d",
                    case_name,sname(rdi_state_o[e]),e);
        wq[e].delete(); zero_left[e]=0; hdr_seen[e]=0;
    end else if (dut.tx_ready[e] && error_o[e]==0)
        assert(wq[e].size()==0 && zero_left[e]==0)
            else $fatal(1,"%s: open 68B stream idled from %0d",case_name,e);
endtask

// Format 2 with Retry, decoded the same way. Independent of the DUT's engine:
// flits are kept by sequence number, a replay must repeat the original exactly and
// start a new stream, and no stream may be cut off. The scoreboards at the FDI
// prove that nothing is lost, repeated or reordered.
function automatic int ref_seq_next(input int s); return s==255 ? 1 : s+1; endfunction
function automatic int ref_seq_dist(input int a,input int b); return (b-a+255)%255; endfunction
task automatic monitor68r(input int e);
    logic [511:0] d;
    if (wire_valid_o[e]) begin
        d=wire_data_o[e]^mainband_xor_i[e];
        beats68[e]++;
        if (zero_left[e]>0) begin
            assert(d==0) else $fatal(1,"%s: nonzero beat after PDS from %0d",case_name,e);
            zero_left[e]--;
        end else begin
            for (int b=0;b<64;b++) wq[e].push_back(d[b*8+:8]);
            while (wq[e].size()>0) begin
                logic [543:0] got;
                logic [1:0] pid;
                int seq,kind,own;
                logic [7:0] b0,b1;
                b0=wq[e][0]; b1=wq[e][1];
                seq=int'(b0[3:0])*16+int'(b1[3:0]); kind=int'(b1[5:4]);
                if (b0[7:4]==4'h1 && b1[7:4]==4'hc) begin
                    assert(!r_fresh[e]) else $fatal(1,"%s: PDS for an empty stream from %0d",case_name,e);
                    // The next flit: a new one, or the first of a replay.
                    assert(ref_seq_dist(255-seq,r_next[e])<=32)
                        else $fatal(1,"%s: PDS number %0d after flit %0d",case_name,seq,r_prev[e]);
                    for (int b=2;b<wq[e].size();b++) assert(wq[e][b]==0)
                        else $fatal(1,"%s: nonzero PDS padding from %0d",case_name,e);
                    wq[e].delete(); zero_left[e]=2; pds_wire[e]++; r_fresh[e]=1;
                    break;
                end
                if (wq[e].size()<68) break;
                for (int b=0;b<68;b++) got[b*8+:8]=wq[e][b];
                assert(got[528+:16]==reference_crc(1024'(got[527:0])))
                    else $fatal(1,"%s: damaged or cut flit sent by %0d",case_name,e);
                for (int b=0;b<68;b++) void'(wq[e].pop_front());
                flits68[e]++; pid=got[7:6];
                assert(got===ref_format68_retry(got[16+:512],pid,kind,seq) && kind<3 && seq!=0)
                    else $fatal(1,"%s: retry header %h from %0d",case_name,got[15:0],e);
                if (kind!=0) begin
                    // Never acknowledge what the other side has not sent.
                    assert(ref_seq_dist(seq,r_next[1-e]) inside {[1:33]})
                        else $fatal(1,"%s: Ack/Nak %0d from %0d, next is %0d",case_name,seq,e,r_next[1-e]);
                    if (kind==1) r_acks[e]++; else r_naks[e]++;
                end
                if (pid==PID_NOP) begin
                    assert(kind!=0 && got[16+:512]==0) else $fatal(1,"%s: NOP flit from %0d",case_name,e);
                    r_nop[e]++; r_acknak[e]=1; r_fresh[e]=0;
                    continue;
                end
                assert(kind==0 || (!r_fresh[e] && !r_acknak[e]))
                    else $fatal(1,"%s: flit without an explicit number from %0d",case_name,e);
                own=kind==0 ? seq : ref_seq_next(r_prev[e]);
                assert(r_fresh[e] || own==r_next[e] || ref_seq_dist(r_prev[e],own)<=32)
                    else $fatal(1,"%s: %0d went back from flit %0d to %0d in one stream",case_name,e,r_prev[e],own);
                r_prev[e]=own; r_acknak[e]=kind!=0; r_fresh[e]=0;
                if (own!=r_next[e]) begin
                    assert(ref_seq_dist(own,r_next[e])<=32 && r_hist[e][own]==={pid,got[16+:512]})
                        else $fatal(1,"%s: replay of %0d differs (next %0d) from %0d",case_name,own,r_next[e],e);
                    r_replayed[e]++;
                    continue;
                end
                r_hist[e][own]={pid,got[16+:512]}; r_new[e]++;
                r_next[e]=ref_seq_next(own); if (own==255) r_wraps[e]++;
                if (pid==PID_IO || pid==PID_CM) begin
                    automatic int p=pid==PID_IO ? 0 : 1;
                    logic [543:0] want;
                    assert(exp_wire[e][p].size()>0)
                        else $fatal(1,"%s: unexpected 68B wire flit from %0d",case_name,e);
                    want=544'(exp_wire[e][p].pop_front());
                    assert(got[16+:512]===want[16+:512])
                        else $fatal(1,"%s: 68B wire mismatch dir %0d protocol %0d",case_name,e,p);
                    wire_done[e][p]++;
                    grant_log[e].push_back(p); grant_cyc[e].push_back(cycle);
                end else begin
                    almp_ev_t ev;
                    ev.cyc=cycle; ev.msg=got[31:24]; ev.req=got[39]; ev.st=got[35:32]; ev.tgt=got[43:40];
                    assert(got[16+:512]===512'({4'h0,ev.tgt,ev.req,3'b0,ev.st,8'h08,8'h00}))
                        else $fatal(1,"%s: 68B ALMP wire format mismatch",case_name);
                    almp_log[e].push_back(ev);
                    grant_log[e].push_back(2); grant_cyc[e].push_back(cycle);
                end
            end
        end
    end else if (rdi_state_o[e]!=ST_ACTIVE) begin
        wq[e].delete(); zero_left[e]=0; r_fresh[e]=1; r_acknak[e]=0;
    end
endtask
// One to three flipped bits, or a burst within 16 bits: always caught by the CRC
// when only one beat of a flit is hit.
function automatic logic [511:0] random_damage();
    logic [511:0] m;
    m='0;
    if ((random_word()&3)==0) m=512'(16'(random_word())|16'h1)<<(int'(random_word()>>1)%497);
    else repeat (1+int'(random_word()&32'hff)%3) m[int'(random_word()>>1)%512]=1;
    return m;
endfunction

// ---------------- RDI handshake rules (UCIe 1.0 8.1.3, 8.1.6) -------------------
// Runs in every link-level suite. Index 1 of each history is the older sample.
typedef struct packed {logic sr,sa,wr,wa,cr,ca,ip,en; logic [3:0] st,rq;} rdi_s_t;
rdi_s_t rh[2][2];
bit rdi_rand_hold,phy_sb_random;
always @(negedge clk) if (phy_sb_random)
    for (int e=0;e<2;e++) sb_phy_allow_i[e]=(random_word()&3)==0;
int n_wake[2],n_clk[2],n_sb_gated[2];
always @(negedge clk) if (rdi_rand_hold)
    for (int e=0;e<2;e++) begin
        phy_wake_hold_i[e]=(random_word()&7)!=0; adapter_clk_hold_i[e]=(random_word()&7)!=0;
    end
always @(posedge clk) for (int e=0;e<2;e++) begin
    rdi_s_t n;
    n='{sr:dut.rdi_stallreq[e],sa:dut.rdi_stallack[e],wr:dut.rdi_wake_req[e],wa:dut.rdi_wake_ack[e],cr:dut.rdi_clk_req[e],ca:dut.rdi_clk_ack[e],
        ip:dut.rdi_inband[e],en:phy_enable_i[e],st:rdi_state_o[e],rq:dut.rdi_req[e]};
    if (!rst_n) begin rh[e][0]='0; rh[e][1]='0; n_wake[e]=0; n_clk[e]=0; n_sb_gated[e]=0; end
    else begin
        automatic rdi_s_t q=rh[e][0],q2=rh[e][1];
        automatic bit pwr=n.en && q.en && q2.en;       // ignore abrupt power removal
        if (n.wa && !q.wa) begin
            n_wake[e]++;
            assert(q.wr && q2.wr) else $fatal(1,"%s: pl_wake_ack without a bubble",case_name);
        end
        if (n.ca && !q.ca) begin
            n_clk[e]++;
            assert(q.cr && q2.cr) else $fatal(1,"%s: lp_clk_ack without a bubble",case_name);
        end
        if (n.sr && !q.sr) assert(!q.sa) else $fatal(1,"%s: pl_stallreq rose before lp_stallack fell",case_name);
        if (!n.sr && q.sr) assert(q.sa) else $fatal(1,"%s: pl_stallreq fell before lp_stallack",case_name);
        if (n.sa && !q.sa) assert(q.sr) else $fatal(1,"%s: lp_stallack without pl_stallreq",case_name);
        if (!n.sa && q.sa) assert(!q.sr) else $fatal(1,"%s: lp_stallack fell before pl_stallreq",case_name);
        if (q.st==ST_ACTIVE && n.st inside {ST_RETRAIN,ST_L1,ST_L2,ST_LINKRESET,ST_DISABLED})
            assert(q.sr && q.sa) else $fatal(1,"%s: RDI left Active for %s without a stall",case_name,sname(n.st));
        if (q.st==ST_ACTIVE && q.rq inside {ST_L1,ST_L2} && n.st==ST_ACTIVE)
            assert(n.rq==q.rq) else $fatal(1,"%s: PM request changed before it was resolved",case_name);
        if (n.wr && !q.wr) assert(!q.wa) else $fatal(1,"%s: lp_wake_req rose before pl_wake_ack fell",case_name);
        if (!n.wr && q.wr) assert(q.wa) else $fatal(1,"%s: lp_wake_req fell before pl_wake_ack",case_name);
        if (!n.wa && q.wa) assert(!q.wr) else $fatal(1,"%s: pl_wake_ack fell before lp_wake_req",case_name);
        if (n.cr && !q.cr) assert(!q.ca) else $fatal(1,"%s: pl_clk_req rose before lp_clk_ack fell",case_name);
        if (!n.cr && q.cr) assert(q.ca) else $fatal(1,"%s: pl_clk_req fell before lp_clk_ack",case_name);
        if (!n.ca && q.ca) assert(!q.cr) else $fatal(1,"%s: lp_clk_ack fell before pl_clk_req",case_name);
        if (q.st inside {ST_RESET,ST_L1,ST_L2} && n.st!=q.st && n.st!=ST_LINKERROR && pwr)
            assert(q.cr && q.ca) else $fatal(1,"%s: RDI left %s without pl_clk_req handshake",case_name,sname(q.st));
        if (n.st==ST_RESET && q.st==ST_RESET && n.rq==ST_ACTIVE && q.rq!=ST_ACTIVE)
            assert(q.ip && q.wr && q.wa && q.rq==ST_NOP)
                else $fatal(1,"%s: Active requested in Reset without presence, wake and NOP",case_name);
        if (n.st inside {ST_ACTIVE,ST_RETRAIN,ST_L1,ST_L2} && pwr)
            assert(n.ip) else $fatal(1,"%s: pl_inband_pres low in %s",case_name,sname(n.st));
        if (n.ip && !q.ip) assert(q.cr && q.ca)
            else $fatal(1,"%s: pl_inband_pres rose without clock handshake",case_name);
        if (dut.sb_tx_valid[e] && dut.sb_tx_ready[e] && gated_state(n.st)) begin
            n_sb_gated[e]++;
            assert(n.wr && n.wa) else $fatal(1,"%s: sideband sent in %s without wake",case_name,sname(n.st));
        end
        rh[e][1]=q; rh[e][0]=n;
    end
end

// ---------------- shared sideband: who sends, who receives ------------------------
// Reference for routing, computed from raw bits: good parity and dstid 110b go
// to the PHY in the same clock; all else reaches the Adapter once and in order.
sb_packet_t sb_exp[2][$];
int n_sb_rx_gated[2],n_sb_to_phy[2];
always @(posedge clk) for (int e=0;e<2;e++) begin
    automatic sb_packet_t p=sb_inject_valid_i[e] ? sb_inject_packet_i[e] : sb_wire_packet_o[1-e];
    automatic bit v=sb_inject_valid_i[e] || sb_wire_valid_o[1-e];
    automatic bit phy=($countones(p[62:0])%2)==0 && ($countones(p[127:63])%2)==0 && p[58:56]==6;
    if (!rst_n) begin sb_exp[e].delete(); n_sb_rx_gated[e]=0; n_sb_to_phy[e]=0; end
    else begin
        if (dut.sb_rx_valid[e]) begin
            assert(sb_exp[e].size()>0 && dut.sb_rx[e]===sb_exp[e][0])
                else $fatal(1,"%s: Adapter %0d got a wrong or unexpected sideband message",case_name,e);
            void'(sb_exp[e].pop_front());
            if (gated_state(rdi_state_o[e])) begin
                n_sb_rx_gated[e]++;
                assert(dut.rdi_clk_req[e] && dut.rdi_clk_ack[e])
                    else $fatal(1,"%s: sideband given to a sleeping Adapter in %s",case_name,sname(rdi_state_o[e]));
            end
        end else if (!gated_state(rdi_state_o[e])) assert(sb_exp[e].size()==0)
            else $fatal(1,"%s: sideband held back from an awake Adapter",case_name);
        assert(dut.sb_phy_rx_valid[e]==(v && phy) && (!(v && phy) || dut.sb_phy_rx[e]===p))
            else $fatal(1,"%s: PHY sideband routing at %0d",case_name,e);
        if (v && phy) n_sb_to_phy[e]++;
        if (v && !phy) sb_exp[e].push_back(p);
        assert(!dut.sb_rx_overflow[e]) else $fatal(1,"%s: sideband receive overflow",case_name);
        if (dut.sb_tx_valid[e]) assert(dut.sb_tx[e][31:29]==1 && dut.sb_tx[e][58:56]==5)
            else $fatal(1,"%s: Adapter sent a message that is not its own",case_name);
        if (dut.sb_phy_tx_valid[e]) assert(dut.sb_phy_tx[e][31:29]==2 && dut.sb_phy_tx[e][58:56]==6)
            else $fatal(1,"%s: PHY sent a message that is not its own",case_name);
    end
end

// ---------------- trained speed and width ------------------------------------------
// Reference: lower of both sides at Reset exit; Retrain may only lower it.
// Beat spacing uses plain arithmetic: 64B at lanes*GT/8 bytes per clock-unit.
int ref_spd[2],ref_wid[2],since_beat[2];
logic [3:0] spd_prev[2];
logic [1:0][2:0] spd_q='{default:3'd1},wid_q='{default:3'd4}; // values seen by the last clock edge
function automatic int lo(input int a,b); return a<b ? a : b; endfunction
function automatic int ref_clocks(input int s,w);
    int lanes,gt,n;
    lanes=w==1 ? 8 : w==2 ? 16 : w==3 ? 32 : w==4 ? 64 : w==5 ? 128 : 256;
    gt=s==0 ? 4 : 8;
    n=(64*8)/(lanes*gt);
    return n<1 ? 1 : n;
endfunction
always @(posedge clk) begin
    for (int e=0;e<2;e++) begin
        if (!rst_n) begin ref_spd[e]=0; ref_wid[e]=0; since_beat[e]=1000; spd_prev[e]=ST_RESET; end
        else begin
            automatic logic [3:0] s=rdi_state_o[e];
            if (s==ST_ACTIVE && spd_prev[e]==ST_RESET) begin
                ref_spd[e]=lo(int'(spd_q[0]),int'(spd_q[1])); ref_wid[e]=lo(int'(wid_q[0]),int'(wid_q[1]));
            end else if (s==ST_ACTIVE && spd_prev[e]==ST_RETRAIN) begin
                ref_spd[e]=lo(ref_spd[e],lo(int'(spd_q[0]),int'(spd_q[1])));
                ref_wid[e]=lo(ref_wid[e],lo(int'(wid_q[0]),int'(wid_q[1])));
            end
            if (s inside {ST_ACTIVE,ST_RETRAIN})
                assert(int'(dut.rdi_speedmode[e])==ref_spd[e] && int'(dut.rdi_lnk_cfg[e])==ref_wid[e])
                    else $fatal(1,"%s: RDI speed/width %0d/%0d expected %0d/%0d",case_name,
                        dut.rdi_speedmode[e],dut.rdi_lnk_cfg[e],ref_spd[e],ref_wid[e]);
            for (int p=0;p<2;p++) if (fdi_pl_state_sts_o[e][p] inside {ST_ACTIVE,ST_L1,ST_L2} &&
                    s==spd_prev[e] && s!=ST_RESET)
                assert(int'(fdi_pl_speedmode_o[e][p])==ref_spd[e] && int'(fdi_pl_lnk_cfg_o[e][p])==ref_wid[e])
                    else $fatal(1,"%s: FDI speed/width",case_name);
            since_beat[e]++;
            if (wire_valid_o[e]) begin
                assert(since_beat[e]>=ref_clocks(ref_spd[e],ref_wid[e]))
                    else $fatal(1,"%s: beat after %0d clocks exceeds the link rate",case_name,since_beat[e]);
                since_beat[e]=0;
            end
            spd_prev[e]=s;
        end
    end
    spd_q=phy_speed_i; wid_q=phy_width_i;
end

// ---------------- helper tasks -------------------------------------------------
task automatic tick(int n=1);
    repeat(n) @(negedge clk);
endtask
// Change a direction's wire alteration at the next flit boundary.
task automatic set_alteration(input int e,input fl_t v);
    alt_next[e]=v; alt_pending[e]=1;
    `WAIT_UNTIL(!alt_pending[e], 100, "alteration boundary")
endtask
task automatic defaults();
    for (int e=0;e<2;e++) begin
        adapter_caps_i[e]=ADAPTER_CAPS; cxl_caps_i[e]=CXL_CAPS;
        for (int p=0;p<2;p++) begin
            goal[e][p]=ST_ACTIVE; clk_ack_delay[e][p]=1; rx_sts_delay[e][p]=1;
            wake_delay[e][p]=0; stall_ack_delay[e][p]=0;
            rx_hold[e][p]=0; wake_hold[e][p]=0; gap_random[e][p]=0; bubble[e][p]=0;
            arb_weight_i[e][p]=4'd1;
        end
    end
    phy_enable_i=3; rdi_tx_allow_i=3; phy_retrain_i=0; sb_allow_i=3; sb_drop_i=0; sb_phy_allow_i=3; sb_phy_drop_i=0;
    mainband_xor_i='0; mb_inject_valid_i=0; sideband_xor_i='0; sb_inject_valid_i=0;
    retrain_req_i=0; error_clear_i=0; phy_wake_hold_i=0; adapter_clk_hold_i=0;
    phy_speed_i='{default:3'd1}; phy_width_i='{default:3'd4}; fdi_lp_linkerror_i='0; check_hierarchy=1;
endtask
function automatic bit all_active(input bit with_cm=1);
    for (int e=0;e<2;e++) begin
        if (fdi_pl_state_sts_o[e][P_IO]!=ST_ACTIVE) return 0;
        if (with_cm && fdi_pl_state_sts_o[e][P_CM]!=ST_ACTIVE) return 0;
    end
    return 1;
endfunction
task automatic bring_up(input bit with_cm=1, input int bound=2000);
    `WAIT_UNTIL(all_active(with_cm) || error_o!=0, bound, "bring-up to all vLSMs Active")
    assert(error_o==0) else $fatal(1,"%s: bring-up error A=%0d B=%0d",case_name,error_o[0],error_o[1]);
    tick(2);                          // let the monitors record the final transitions
endtask
task automatic snapshot_counters();
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin
        base_txf[e][p]=tx_flush_count_o[e][p]; base_rxf[e][p]=rx_flush_count_o[e][p];
        base_rxg[e][p]=rx_good_count_o[e][p]; base_wire[e][p]=wire_done[e][p];
    end
endtask
task automatic start_case(input string name, input bit start=1);
    tick(); case_name=name; rst_n=0;
    defaults(); reset_scoreboards();
    tick(4); rst_n=1;
    snapshot_counters();
    if (start) bring_up();
endtask
task automatic queue_flits(input int e,input int p,input int n);
    for (int i=0;i<n;i++) begin
        src_q[e][p].push_back(fixture(e,p,next_index[e][p])); next_index[e][p]++;
    end
endtask
function automatic bit drained();
    for (int e=0;e<2;e++) for (int p=0;p<2;p++)
        if (src_q[e][p].size()!=0 || have_cur[e][p] || exp_rx[e][p].size()!=0 ||
            exp_wire[e][p].size()!=0) return 0;
    return 1;
endfunction
task automatic wait_drained(input int bound=40000);
    `WAIT_UNTIL(drained() || error_o!=0, bound, "traffic drain")
    assert(error_o==0) else $fatal(1,"%s: error during traffic A=%0d B=%0d",case_name,error_o[0],error_o[1]);
endtask
// Every accepted complete flit is delivered or explicitly accounted for.
task automatic check_conservation();
    for (int e=0;e<2;e++) for (int p=0;p<2;p++)
        assert(acc[e][p]==dlv[e][p]+aborted[e][p]+uncertain[e][p] &&
               exp_rx[e][p].size()==0 && exp_wire[e][p].size()==0)
            else $fatal(1,"%s: conservation %0d/%0d acc=%0d dlv=%0d abort=%0d unc=%0d pend=%0d",
                case_name,e,p,acc[e][p],dlv[e][p],aborted[e][p],uncertain[e][p],exp_rx[e][p].size());
endtask
// After a destructive transition: the undelivered suffix of each stream must
// equal the flits the DUT reports as flushed at the sender (never completed on
// the wire) plus those discarded at the receiver. "Uncertain" (sent completely
// but neither delivered nor counted) is permitted only for abrupt faults.
task automatic reconcile(input bit abrupt);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin
        int dtx,drx,n,unc;
        n=exp_rx[e][p].size();
        dtx=tx_flush_count_o[e][p]-base_txf[e][p];
        drx=rx_flush_count_o[1-e][p]-base_rxf[1-e][p];
        unc=n-dtx-drx;
        // With damage a flit may be on its way again: it was sent, but neither
        // delivered nor flushed. What was delivered is still checked in order.
        if (lossy) begin
            aborted[e][p]+=n;
            exp_rx[e][p].delete(); exp_wire[e][p].delete(); src_q[e][p].delete();
            continue;
        end
        if (exp_wire[e][p].size()!=dtx) begin
            dump_trace(); debug_state();
            $display("acc %0d sent %0d flush %0d base %0d wire_done %0d partial %0d",tx_accept_count_o[e][p],
                tx_sent_count_o[e][p],tx_flush_count_o[e][p],base_txf[e][p],wire_done[e][p],tx_partial_count_o[e][p]);
        end
        assert(exp_wire[e][p].size()==dtx)
            else $fatal(1,"%s: %0d/%0d sender flush %0d but %0d never reached the wire",
                case_name,e,p,dtx,exp_wire[e][p].size());
        assert(unc>=0 && (abrupt || unc==0))
            else $fatal(1,"%s: %0d/%0d unaccounted work: pending %0d tx_flush %0d rx_flush %0d",
                case_name,e,p,n,dtx,drx);
        if (unc>0) assert(unc<=(wire_done[e][p]-base_wire[e][p])-(rx_good_count_o[1-e][p]-base_rxg[1-e][p]))
            else $fatal(1,"%s: uncertain work exceeds wire-complete minus received",case_name);
        aborted[e][p]+=n-unc; uncertain[e][p]+=unc;
        exp_rx[e][p].delete(); exp_wire[e][p].delete(); src_q[e][p].delete();
    end
    snapshot_counters();
endtask
task automatic pass_case(input string note="");
    cases++;
    $display("PASS %-40s io:%0d/%0d cm:%0d/%0d dlv io:%0d/%0d cm:%0d/%0d abort:%0d unc:%0d %s",
        case_name,acc[0][0],acc[1][0],acc[0][1],acc[1][1],dlv[0][0],dlv[1][0],dlv[0][1],dlv[1][1],
        aborted[0][0]+aborted[0][1]+aborted[1][0]+aborted[1][1],
        uncertain[0][0]+uncertain[0][1]+uncertain[1][0]+uncertain[1][1],note);
endtask
task automatic finish_good(input bit with_cm=1);
    wait_drained();
    tick(8);
    assert(error_o==0 && all_active(with_cm)) else $fatal(1,"%s: final state",case_name);
    check_conservation();
    for (int e=0;e<2;e++) assert(sb_credits_o[e]==2) else $fatal(1,"%s: sideband credits",case_name);
    pass_case();
endtask
task automatic expect_error(input int e,input error_t cause,input bit peer_remote=1,input int bound=400);
    `WAIT_UNTIL(error_o[e]!=0, bound, "expected error")
    assert(error_o[e]==cause) else $fatal(1,"%s: error %0d expected %0d",case_name,error_o[e],cause);
    tick(30);
    assert(error_o[e]==cause && first_error_o[e]==cause && adapter_state_o[e]==ST_LINKERROR &&
           fdi_pl_state_sts_o[e][0]==ST_LINKERROR && fdi_pl_valid_o[e]==0 && fdi_pl_trdy_o[e]==0)
        else $fatal(1,"%s: sticky error / hierarchy / gating",case_name);
    if (peer_remote) assert(error_o[1-e]==ERR_REMOTE)
        else $fatal(1,"%s: peer LinkError not coordinated: %0d",case_name,error_o[1-e]);
endtask
function automatic int count_almp(input int dir,input bit req,input logic [3:0] st,input logic [3:0] tgt);
    int n=0;
    foreach (almp_log[dir][i]) if (almp_log[dir][i].req==req && almp_log[dir][i].st==st &&
                                   almp_log[dir][i].tgt==tgt) n++;
    return n;
endfunction
function automatic int count_sb(input int dir,input logic [7:0] code,input logic [7:0] sub);
    int n=0;
    foreach (sb_log[dir][i]) if (sb_log[dir][i].pkt[23:16]==code && sb_log[dir][i].pkt[39:32]==sub) n++;
    return n;
endfunction
function automatic int count_phy(input int dir,input logic [7:0] code,input logic [7:0] sub);
    int n=0;
    foreach (phy_log[dir][i]) if (phy_log[dir][i].pkt[23:16]==code && phy_log[dir][i].pkt[39:32]==sub) n++;
    return n;
endfunction
// The injector replaces the packet arriving in the same clock: pick a free one.
task automatic inject_sb(input int e,input sb_packet_t pkt);
    while (sb_wire_valid_o[1-e]) tick();
    sb_inject_packet_i[e]=pkt; sb_inject_valid_i[e]=1; tick(); sb_inject_valid_i[e]=0;
endtask
// Inject a complete 4-beat mainband flit at receiver e (no stalls on RX).
task automatic inject_mb(input int e,input fl_t f);
    for (int b=0;b<4;b++) begin
        mb_inject_data_i[e]=f[b*512+:512]; mb_inject_valid_i[e]=1; tick();
    end
    mb_inject_valid_i[e]=0;
endtask
// Inject one raw 64B beat at receiver e.
task automatic inject_beat(input int e,input logic [511:0] d);
    mb_inject_data_i[e]=d; mb_inject_valid_i[e]=1; tick(); mb_inject_valid_i[e]=0;
endtask
// Corrupt one 68B wire beat of direction e: n=0 is the next beat sent.
task automatic corrupt68(input int e,input int n,input logic [511:0] mask);
    err68_at[e]=beats68[e]+n; err68_mask[e]=mask;
endtask
task automatic print_coverage(input string suite);
    int nv=0,na=0,nr=0;
    string sv="",sa="",sr="";
    for (int f=0;f<16;f++) for (int t=0;t<16;t++) begin
        if (cov_v[f][t]>0) begin nv++; sv={sv,$sformatf(" %s>%s",sname(f[3:0]),sname(t[3:0]))}; end
        if (cov_a[f][t]>0) begin na++; sa={sa,$sformatf(" %s>%s",sname(f[3:0]),sname(t[3:0]))}; end
        if (cov_r[f][t]>0) begin nr++; sr={sr,$sformatf(" %s>%s",sname(f[3:0]),sname(t[3:0]))}; end
    end
    $display("COVERAGE %s vLSM transitions (%0d):%s",suite,nv,sv);
    $display("COVERAGE %s Adapter transitions (%0d):%s",suite,na,sa);
    $display("COVERAGE %s RDI transitions (%0d):%s",suite,nr,sr);
endtask
task automatic debug_state();
    $display("error A %0d B %0d first A %0d B %0d am_fault A %0d B %0d dp_fault A %0d B %0d",error_o[0],error_o[1],
        first_error_o[0],first_error_o[1],dut.am_fault[0],dut.am_fault[1],dut.dp_fault[0],dut.dp_fault[1]);
    $display("ctrl phase A %0d B %0d  upper_req A %0h B %0h rdi_req A %0h B %0h",
        dut.gen_endpoint[0].u_ctrl.phase, dut.gen_endpoint[1].u_ctrl.phase,
        dut.gen_endpoint[0].upper_req, dut.gen_endpoint[1].upper_req, dut.rdi_req[0], dut.rdi_req[1]);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++)
        $display(" %0d/%0d sts %0h req %0h wake %0b/%0b clk %0b/%0b rxa %0b/%0b vld %0b goal %0h nop_done %0b",
            e,p,fdi_pl_state_sts_o[e][p],fdi_lp_state_req_i[e][p],fdi_lp_wake_req_i[e][p],
            fdi_pl_wake_ack_o[e][p],fdi_pl_clk_req_o[e][p],fdi_lp_clk_ack_i[e][p],
            fdi_pl_rx_active_req_o[e][p],fdi_lp_rx_active_sts_i[e][p],fdi_pl_protocol_vld_o[e][p],
            goal[e][p],nop_done[e][p]);
endtask
task automatic dump_trace();
    foreach (trace[i]) $display("  %s",trace[i]);
endtask
// Randomized legal transitions under mixed traffic (E2E-08 / LSM-13 style).
task automatic mixed_round(input int n);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,n+int'(random_word()%8));
endtask
task automatic seeded_transitions(input int iterations,input int min_flits);
        automatic int n_rt=0,n_pm=0,n_lr=0,n_dis=0;
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) gap_random[e][p]=1;
        for (int it=0;it<iterations;it++) begin
            int kind;
            mixed_round(16);
            kind=int'(random_word()%5);
            tick(int'(random_word()%40));
            case (kind)
                0: begin                                       // graceful Retrain under traffic
                    retrain_req_i[random_word()%2]=1; tick(); retrain_req_i=0; n_rt++;
                    tick(30);
                end
                1: begin                                       // L1 after drain, wake from random side
                    wait_drained();
                    for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_L1;
                    `WAIT_UNTIL(rdi_state_o[0]==ST_L1 && rdi_state_o[1]==ST_L1, 6000, "L1")
                    goal[random_word()%2][random_word()%2]=ST_ACTIVE; tick(5);
                    for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
                    n_pm++;
                end
                2,3: begin                                     // LinkReset / Disabled under traffic
                    automatic int e=int'(random_word()%2);
                    automatic logic [3:0] g=kind==2 ? ST_LINKRESET : ST_DISABLED;
                    `WAIT_UNTIL(all_active(), 4000, "Active before destructive request")
                    snapshot_counters(); clear_seen();
                    goal[e][int'(random_word()%2)]=g;
                    // RDI follows only after the last flit has left, however slow the link.
                    `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g] && seen_r[0][g] && seen_r[1][g], 1000, "destructive state")
                    tick(10);
                    reconcile(0);
                    for (int x=0;x<2;x++) for (int p=0;p<2;p++) goal[x][p]=ST_ACTIVE;
                    if (kind==2) n_lr++; else n_dis++;
                end
                default: ;
            endcase
            bring_up(1,6000);
            wait_drained(60000);
            check_conservation();
        end
        for (int e=0;e<2;e++) for (int p=0;p<2;p++)
            assert(acc[e][p]>=min_flits) else $fatal(1,"%s: volume %0d/%0d only %0d",case_name,e,p,acc[e][p]);
        finish_good();
        $display("  transitions: retrain=%0d pm=%0d linkreset=%0d disabled=%0d",n_rt,n_pm,n_lr,n_dis);
endtask
