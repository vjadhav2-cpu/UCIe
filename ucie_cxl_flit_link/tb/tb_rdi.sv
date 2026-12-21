`timescale 1ns/1ps
// RDI clock/wake handshake and pl_inband_pres suite (UCIe 1.0 8.1.3, 8.1.6).
// RDI-09..14 cover pl_speedmode/pl_lnk_cfg reporting and the 8 GT/s limit.
// RDI-15..21 cover the sideband shared by Adapter and PHY.
// RDI-22..26 cover RDI state changes agreed by PHY messages; tb_phy.sv tests the
// message rules themselves with two PHYs alone.
// The rule checkers live in link_harness.svh and run in every suite; the cases
// here delay the handshakes and check the resulting ordering. Run with +SEED=<n>.
module tb_rdi;
`include "link_harness.svh"
int unsigned seed=1;
task automatic all_goal(input logic [3:0] g);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=g;
endtask
task automatic all_queue(input int n);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,n);
endtask
task automatic sleep_link(input logic [3:0] g);
    all_goal(g);
    `WAIT_UNTIL(rdi_state_o[0]==g && rdi_state_o[1]==g, 6000, "PM entry")
    tick(20);
    for (int e=0;e<2;e++)
        assert(!dut.rdi_wake_req[e] && !dut.rdi_wake_ack[e] && !dut.rdi_clk_req[e] &&
               !dut.rdi_clk_ack[e] && dut.rdi_inband[e])
            else $fatal(1,"%s: %0d not quiet in %s",case_name,e,sname(g));
endtask
task automatic finish_width(input int w);
    wait_drained(); tick(8);
    for (int e=0;e<2;e++)
        assert(fdi_pl_lnk_cfg_o[e]=={2{3'(w)}}) else $fatal(1,"%s: width %0d",case_name,fdi_pl_lnk_cfg_o[e][0]);
    all_queue(16); wait_drained(); check_conservation();
endtask
// Both adapters refuse the trained link before any capability message.
task automatic refused(input error_t cause);
    `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 200, "link refused")
    assert(error_o[0]==cause && error_o[1]==cause && !saw_trdy && acc[0][0]+acc[0][1]+acc[1][0]+acc[1][1]==0 &&
           count_sb(0,1,0)+count_sb(1,1,0)==0 && negotiated_o==0)
        else $fatal(1,"%s: errors %0d/%0d",case_name,error_o[0],error_o[1]);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) src_q[e][p].delete();
endtask
task automatic clear_errors();
    tick(T_LERR+20); error_clear_i=3; tick(); error_clear_i=0;
    `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
    bring_up(1,4000);
endtask
// PHY LinkError messages on the wire from endpoint e.
function automatic int le(input int e,input bit rsp);
    return count_phy(e,rsp ? 8'h02 : 8'h01,8'h0a);
endfunction
// All PHY messages of endpoint e so far, as "code.subcode" in hex.
function automatic string phy_seq(input int e);
    string t="";
    foreach (phy_log[e][i]) begin
        if (i>0) t={t," "};
        t={t,$sformatf("%0h.%0h",phy_log[e][i].pkt[23:16],phy_log[e][i].pkt[39:32])};
    end
    return t;
endfunction
task automatic drop_phy_log(); phy_log[0].delete(); phy_log[1].delete(); endtask
task automatic recover(input logic [3:0] g=ST_ACTIVE);
    all_goal(g); tick(20); reconcile(1); clear_errors(); all_queue(8); finish_good();
endtask
initial begin
    if (!$value$plusargs("SEED=%d",seed)) seed=1;
    rng=seed==0 ? 1 : seed;
    $display("RDI HANDSHAKE seed=%0d",seed);
    // ---------------- RDI-01 bring-up order -------------------------------------
    begin
        int t_clk[2],t_ip[2],t_wake[2],t_act[2],t_up[2];
        start_case("RDI-01_bringup_order",0);
        t_clk='{0,0}; t_ip='{0,0}; t_wake='{0,0}; t_act='{0,0}; t_up='{0,0};
        for (int c=1;c<200;c++) begin
            tick();
            for (int e=0;e<2;e++) begin
                if (dut.rdi_clk_ack[e] && t_clk[e]==0) t_clk[e]=c;
                if (dut.rdi_inband[e] && t_ip[e]==0) t_ip[e]=c;
                if (dut.rdi_wake_ack[e] && t_wake[e]==0) t_wake[e]=c;
                if (dut.rdi_req[e]==ST_ACTIVE && t_act[e]==0) t_act[e]=c;
                if (rdi_state_o[e]==ST_ACTIVE && t_up[e]==0) t_up[e]=c;
            end
        end
        for (int e=0;e<2;e++)
            assert(t_clk[e]>0 && t_clk[e]<t_ip[e] && t_ip[e]<t_wake[e] && t_wake[e]<t_act[e] &&
                   t_act[e]<t_up[e])
                else $fatal(1,"RDI-01 order clk %0d pres %0d wake %0d req %0d up %0d",
                    t_clk[e],t_ip[e],t_wake[e],t_act[e],t_up[e]);
        bring_up(); all_queue(16); finish_good();
    end
    // ---------------- RDI-02 slow pl_wake_ack at bring-up --------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-02_slow_wake_ack_%s",e!=0?"B":"A"),0); phy_wake_hold_i[e]=1;
        `WAIT_UNTIL(dut.rdi_wake_req[e], 100, "wake request")
        repeat(60) begin
            tick();
            assert(dut.rdi_wake_req[e] && dut.rdi_req[e]==ST_NOP && rdi_state_o==0)
                else $fatal(1,"RDI-02 progressed without pl_wake_ack");
        end
        phy_wake_hold_i[e]=0; bring_up(); all_queue(8); finish_good();
    end
    // ---------------- RDI-03 presence needs both chiplets ---------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-03_%s_powers_up_late",e!=0?"B":"A"),0); phy_enable_i[e]=0;
        repeat(80) begin
            tick();
            assert(dut.rdi_inband==0 && dut.rdi_req=='0 && dut.rdi_wake_req==0)
                else $fatal(1,"RDI-03 activity without presence");
        end
        phy_enable_i[e]=1; bring_up(); finish_good();
    end
    start_case("RDI-03_presence_lost_before_Active",0); phy_wake_hold_i[0]=1;
    `WAIT_UNTIL(dut.rdi_wake_req==2'b11 && dut.rdi_req[1]==ST_ACTIVE, 200, "B requesting Active")
    phy_enable_i[0]=0; tick(26);       // B misses A's clock for T_LOSS
    // B saw presence drop: request back to NOP. A's pending wake must still finish.
    assert(dut.rdi_inband==0 && dut.rdi_req=='0 && rdi_state_o==0 && error_o==0)
        else $fatal(1,"RDI-03 presence loss");
    phy_wake_hold_i=0; tick(20);
    assert(dut.rdi_wake_req==0 && dut.rdi_wake_ack==0) else $fatal(1,"RDI-03 wake stuck");
    phy_enable_i=3; bring_up(); all_queue(8); finish_good();
    // ---------------- RDI-04 low-power exit -------------------------------------------
    for (int k=0;k<4;k++) begin
        logic [3:0] g;
        int e;
        g=k<2 ? ST_L1 : ST_L2; e=k%2;
        start_case($sformatf("RDI-04_%s_exit_slow_wake_from_%s",sname(g),e!=0?"B":"A"));
        all_queue(8); sleep_link(g);
        phy_wake_hold_i[e]=1; n_clk[1-e]=0; n_wake='{0,0};
        for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
        `WAIT_UNTIL(dut.rdi_wake_req[e], 200, "wake request")
        repeat(50) begin
            tick();
            assert(rdi_state_o[0]==g && rdi_state_o[1]==g) else $fatal(1,"RDI-04 left PM without wake");
        end
        phy_wake_hold_i=0;
        `WAIT_UNTIL(rdi_state_o[1-e]!=g, 200, "peer wake")
        // The sleeping peer is woken by its own PHY through pl_clk_req.
        assert(n_clk[1-e]>=1 && n_wake[e]>=1) else $fatal(1,"RDI-04 peer not clocked");
        all_goal(ST_ACTIVE); bring_up(1,4000); all_queue(16); finish_good();
    end
    // ---------------- RDI-05 LinkError while asleep ------------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-05_linkerror_in_L1_from_%s",e!=0?"B":"A"));
        sleep_link(ST_L1); phy_wake_hold_i[e]=1;
        fdi_lp_linkerror_i[e][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
        `WAIT_UNTIL(error_o[e]==ERR_DIRECTED, 100, "adapter LinkError")
        repeat(30) begin
            tick();
            assert(rdi_state_o[e]==ST_L1 && n_sb_gated[e]==0)
                else $fatal(1,"RDI-05 PHY or sideband used while asleep");
        end
        phy_wake_hold_i=0;
        `WAIT_UNTIL(rdi_state_o[0]==ST_LINKERROR && rdi_state_o[1]==ST_LINKERROR &&
                    error_o[1-e]!=0, 200, "both LinkError")
        tick(2);
        assert(dut.rdi_inband==0) else $fatal(1,"RDI-05 presence kept in LinkError");
        tick(20); all_goal(ST_ACTIVE); reconcile(1);
        error_clear_i=3; tick(); error_clear_i=0;
        `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
        bring_up(1,4000); all_queue(16); finish_good();
    end
    start_case("RDI-05_linkerror_in_Reset",0); phy_wake_hold_i=3;
    `WAIT_UNTIL(dut.rdi_wake_req==2'b11, 200, "wake requests")
    fdi_lp_linkerror_i[0][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
    `WAIT_UNTIL(error_o[0]==ERR_DIRECTED, 100, "adapter LinkError")
    tick(30);
    assert(rdi_state_o==0 && n_sb_gated[0]==0) else $fatal(1,"RDI-05 PHY used while asleep in Reset");
    phy_wake_hold_i=0;
    `WAIT_UNTIL(rdi_state_o[0]==ST_LINKERROR && rdi_state_o[1]==ST_LINKERROR, 200, "both LinkError")
    tick(T_LERR+20); error_clear_i=3; tick(); error_clear_i=0;
    `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
    bring_up(1,4000); all_queue(16); finish_good();
    // Nothing else asks for a wake here: the peer is off, so there is no presence.
    start_case("RDI-05_linkerror_in_Reset_without_peer",0); phy_enable_i[1]=0;
    tick(40);
    assert(!dut.rdi_wake_req[0] && !dut.rdi_inband[0]) else $fatal(1,"RDI-05 not asleep");
    fdi_lp_linkerror_i[0][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
    `WAIT_UNTIL(rdi_state_o[0]==ST_LINKERROR, 20, "wake for LinkError")
    assert(n_wake[0]>0 && error_o[0]==ERR_DIRECTED) else $fatal(1,"RDI-05 wake");
    phy_enable_i=3; clear_errors(); all_queue(16); finish_good();
    // ---------------- RDI-06 LinkReset / Disabled requested while asleep ----------------
    for (int k=0;k<4;k++) begin
        logic [3:0] g;
        g=k<2 ? ST_LINKRESET : ST_DISABLED;
        start_case($sformatf("RDI-06_%s_from_L1_by_%s",sname(g),k%2!=0?"B":"A"));
        sleep_link(ST_L1); clear_seen(); n_sb_gated='{0,0};
        all_goal(ST_NOP); goal[k%2][P_IO]=g;
        `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g] && rdi_state_o[0]==g && rdi_state_o[1]==g, 1000, "entry")
        tick(20);
        assert(n_sb_gated[k%2]>0) else $fatal(1,"RDI-06 no sideband message in a gated state");
        all_goal(ST_ACTIVE); bring_up(1,4000); all_queue(16); finish_good();
    end
    // The requester wants to leave again at once while its peer is slow to wake:
    // the peer must still follow through LinkReset instead of seeing a loss.
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-06_immediate_exit_slow_peer_%s",e!=0?"A":"B"));
        sleep_link(ST_L1); clear_seen(); phy_wake_hold_i[1-e]=1;
        goal[e][P_IO]=ST_LINKRESET;
        `WAIT_UNTIL(seen_a[e][ST_LINKRESET], 400, "requester LinkReset")
        goal[e][P_IO]=ST_ACTIVE; tick(60); phy_wake_hold_i=0;
        all_goal(ST_ACTIVE); bring_up(1,4000);
        assert(seen_a[1-e][ST_LINKRESET] && !seen_a[0][ST_LINKERROR] && !seen_a[1][ST_LINKERROR])
            else $fatal(1,"RDI-06 peer did not follow");
        all_queue(16); finish_good();
    end
    // ---------------- RDI-07 power lost while asleep ---------------------------------------
    // The forwarded clock is off in L1, so nothing tells A that B's PHY died. B's
    // own Adapter sees its PHY in Reset. A finds out when it wakes up or when B's
    // PHY comes back.
    for (int k=0;k<2;k++) begin
        automatic int t0;
        start_case(k!=0 ? "RDI-07_peer_PHY_returns_while_A_in_L1" : "RDI-07_PHY_loss_in_L1_found_at_wake");
        sleep_link(ST_L1); phy_enable_i[1]=0;
        `WAIT_UNTIL(error_o[1]!=0, 40, "B sees its PHY in Reset")
        tick(400); assert(error_o[0]==0 && rdi_state_o[0]==ST_L1) else $fatal(1,"RDI-07 A left L1");
        if (k==0) begin
            for (int p=0;p<2;p++) goal[0][p]=ST_ACTIVE;
            `WAIT_UNTIL(rdi_state_o[0]==ST_RETRAIN, 200, "A wakes") t0=cycle;
            `WAIT_UNTIL(error_o[0]!=0, 3100, "loss detected")
            assert(error_o[0]==ERR_PHY && cycle-t0>=2900) else $fatal(1,"RDI-07 error %0d after %0d",error_o[0],cycle-t0);
            tick(20); assert(dut.rdi_inband==0) else $fatal(1,"RDI-07 presence after loss");
        end else begin
            phy_enable_i=3; `WAIT_UNTIL(error_o[0]!=0, 100, "restart noticed")
        end
        phy_enable_i=3; all_goal(ST_ACTIVE); reconcile(1);
        tick(T_LERR); error_clear_i=3; tick(); error_clear_i=0;
        `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
        bring_up(1,4000); all_queue(16); finish_good();
    end
    start_case("RDI-07_error_cleared_while_PHY_off");
    sleep_link(ST_L1); phy_enable_i[1]=0; tick(20);
    for (int p=0;p<2;p++) goal[0][p]=ST_ACTIVE;
    `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 3300, "loss detected")
    tick(T_LERR+20); all_goal(ST_ACTIVE); reconcile(1);
    error_clear_i=3; tick(); error_clear_i=0;
    `WAIT_UNTIL(error_o==0, T_LERR+400, "errors cleared")
    repeat(60) begin
        tick();
        assert(dut.rdi_inband==0 && dut.rdi_req[1]==ST_NOP) else $fatal(1,"RDI-07 activity without presence");
    end
    phy_enable_i=3; bring_up(1,4000); all_queue(16); finish_good();
    // ---------------- RDI-08 random wake delays, both formats --------------------------------
    for (int f=0;f<2;f++) begin
        start_case($sformatf("RDI-08_random_wake_delay_%0s",f!=0?"68B":"256B"),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        rdi_rand_hold=1; bring_up(1,4000);
        assert(is68(0)==(f!=0)) else $fatal(1,"RDI-08 format");
        seeded_transitions(26,256);
        rdi_rand_hold=0; tick(); phy_wake_hold_i=0; adapter_clk_hold_i=0;
    end
    // ---------------- RDI-09 every legal speed and width, exact rate ------------------------
    for (int s=0;s<2;s++) for (int w=1;w<=6;w++) begin
        int n0,first,last,beats;
        start_case($sformatf("RDI-09_speed_%0d_width_%0d",s,w),0);
        phy_speed_i='{default:3'(s)}; phy_width_i='{default:3'(w)};
        bring_up(1,6000); tick(80);
        queue_flits(0,P_CM,12); first=0; last=0; beats=0;
        for (int c=0;c<3000 && beats<48;c++) begin
            tick();
            if (wire_valid_o[0]) begin if (beats==0) first=c; last=c; beats++; end
        end
        n0=ref_clocks(s,w);
        assert(beats==48 && last-first==47*n0)
            else $fatal(1,"RDI-09 %0d beats in %0d clocks, expected %0d",beats,last-first,47*n0);
        all_queue(8); finish_good();
    end
    // ---------------- RDI-10 unequal PHYs: the lower result wins ------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-10_%s_is_x16_peer_is_4GT",e!=0?"B":"A"),0);
        phy_width_i[e]=2; phy_speed_i[1-e]=0;
        bring_up(1,6000);
        for (int x=0;x<2;x++)
            assert(fdi_pl_speedmode_o[x]==6'o00 && fdi_pl_lnk_cfg_o[x]==6'o22) else $fatal(1,"RDI-10 result");
        all_queue(16); finish_good();
    end
    // ---------------- RDI-11 degrade on Retrain, recover only through Reset ----------------------
    for (int f=0;f<2;f++) begin
        start_case($sformatf("RDI-11_degrade_and_restore_%0s",f!=0?"68B":"256B"),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        bring_up(); all_queue(40); tick(30);
        phy_width_i[1]=3; clear_seen(); phy_retrain_i[1]=1; tick(); phy_retrain_i=0;
        `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 400, "Retrain")
        bring_up(); finish_width(3);
        phy_width_i='{default:3'd4}; clear_seen(); retrain_req_i[0]=1; tick(); retrain_req_i=0;
        `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 400, "Retrain")
        bring_up(); finish_width(3);
        clear_seen(); goal[0][P_IO]=ST_LINKRESET;
        `WAIT_UNTIL(seen_a[0][ST_LINKRESET] && seen_a[1][ST_LINKRESET], 1000, "LinkReset")
        tick(10); goal[0][P_IO]=ST_ACTIVE;
        `WAIT_UNTIL(negotiated_o==0, 400, "renegotiation")
        bring_up(1,4000); finish_width(4); finish_good();
    end
    // ---------------- RDI-12 above 8 GT/s without Retry ---------------------------------------------
    for (int s=2;s<=5;s++) begin
        start_case($sformatf("RDI-12_speed_code_%0d_refused",s),0); phy_speed_i='{default:3'(s)};
        all_queue(2); refused(ERR_MODE);
        phy_speed_i='{default:3'd1}; clear_errors(); all_queue(8); finish_good();
    end
    start_case("RDI-12_fast_PHY_with_8GT_peer_is_accepted",0); phy_speed_i[0]=5;
    bring_up(); all_queue(8); finish_good();
    // ---------------- RDI-13 reserved encodings --------------------------------------------------------
    for (int k=0;k<4;k++) begin
        start_case($sformatf("RDI-13_reserved_%s_code_%0d",k<2?"speed":"width",k<2 ? 6+k : 7*(k-2)),0);
        if (k<2) phy_speed_i='{default:3'(6+k)}; else phy_width_i='{default:3'(7*(k-2))};
        refused(ERR_PHY);
        phy_speed_i='{default:3'd1}; phy_width_i='{default:3'd4}; clear_errors(); all_queue(8); finish_good();
    end
    // ---------------- RDI-14 random transitions on a slow link, both formats -----------------------------
    for (int f=0;f<2;f++) begin
        start_case($sformatf("RDI-14_x32_4GT_transitions_%0s",f!=0?"68B":"256B"),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        phy_speed_i='{default:3'd0}; phy_width_i='{default:3'd3};
        bring_up(1,4000); seeded_transitions(26,256);
    end
    // ---------------- RDI-15 LinkError is announced and answered by the PHYs -----------------------------
    for (int e=0;e<2;e++) for (int f=0;f<2;f++) begin
        int n[2];
        start_case($sformatf("RDI-15_linkerror_messages_from_%s_%0s",e!=0?"B":"A",f!=0?"68B":"256B"),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        bring_up(); all_queue(16); tick(60);
        n='{int'(sb_tx_count_o[0]),int'(sb_tx_count_o[1])};
        fdi_lp_linkerror_i[e][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
        expect_error(e,ERR_DIRECTED);
        assert(le(e,0)==1 && le(e,1)==0 && le(1-e,0)==0 && le(1-e,1)==1)
            else $fatal(1,"RDI-15 messages A %0d/%0d B %0d/%0d",le(0,0),le(0,1),le(1,0),le(1,1));
        assert(int'(sb_tx_count_o[0])==n[0] && int'(sb_tx_count_o[1])==n[1])
            else $fatal(1,"RDI-15 the Adapter sent a message");
        recover();
    end
    // ---------------- RDI-16 both sides fail together: one request and one response each ------------------
    for (int d=0;d<5;d++) begin
        start_case($sformatf("RDI-16_crossing_linkerror_%0d_apart",d));
        all_queue(8); tick(40);
        fdi_lp_linkerror_i[0][P_IO]=1; if (d==0) fdi_lp_linkerror_i[1][P_CM]=1;
        tick(); fdi_lp_linkerror_i='0;
        if (d>0) begin tick(d-1); fdi_lp_linkerror_i[1][P_CM]=1; tick(); fdi_lp_linkerror_i='0; end
        `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 60, "both LinkError")
        tick(30);
        for (int e=0;e<2;e++)
            assert(le(e,0)<=1 && le(e,1)==le(1-e,0)) else $fatal(1,"RDI-16 unanswered request from %0d",1-e);
        assert(d>2 || (le(0,0)==1 && le(1,0)==1)) else $fatal(1,"RDI-16 requests did not cross");
        recover();
    end
    // ---------------- RDI-17 remote LinkError request in every RDI state -----------------------------------
    for (int k=0;k<7;k++) begin
        logic [3:0] g;
        automatic int e=k%2;
        g=k==0 ? ST_RESET : k==1 ? ST_ACTIVE : k==2 ? ST_RETRAIN : k==3 ? ST_L1 : k==4 ? ST_L2 :
          k==5 ? ST_LINKRESET : ST_DISABLED;
        start_case($sformatf("RDI-17_remote_linkerror_in_%s",sname(g)),k!=0);
        case (g)
            ST_RESET: tick(2);
            ST_RETRAIN: begin retrain_req_i[0]=1; tick(); retrain_req_i=0; end
            ST_L1,ST_L2: sleep_link(g);
            ST_LINKRESET,ST_DISABLED: begin all_goal(ST_NOP); goal[0][P_IO]=g; end
            default: ;
        endcase
        `WAIT_UNTIL(rdi_state_o[e]==g, 1000, "state")
        if (gated_state(g)) begin
            tick(g==ST_RESET ? 0 : 20);
            adapter_clk_hold_i[e]=1;
            inject_sb(e,ref_sb_packet(0,1,8'h0a,0,0,1));
            repeat(30) begin
                tick();
                assert(rdi_state_o[e]==g && error_o[e]==0) else $fatal(1,"RDI-17 left %s without lp_clk_ack",sname(g));
            end
            assert(dut.rdi_clk_req[e]) else $fatal(1,"RDI-17 no pl_clk_req");
            adapter_clk_hold_i=0;
        end else inject_sb(e,ref_sb_packet(0,1,8'h0a,0,0,1));
        `WAIT_UNTIL(error_o[e]!=0, 60, "remote LinkError")
        tick(10);
        assert(rdi_state_o[e]==ST_LINKERROR && error_o[e]==ERR_REMOTE && le(e,1)==1 && le(e,0)==0)
            else $fatal(1,"RDI-17 cause %0d, response %0d",error_o[e],le(e,1));
        // The forged request claims that the other side failed. Asleep in L1, that
        // side has no way to notice, so let it really fail.
        if (g==ST_L1) begin
            fdi_lp_linkerror_i[1-e][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
            `WAIT_UNTIL(error_o[1-e]!=0, 100, "other side")
        end
        recover();
    end
    // ---------------- RDI-18 Adapter message for a sleeping Adapter -------------------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-18_message_waits_for_lp_clk_ack_%s",e!=0?"B":"A"));
        all_queue(8); sleep_link(ST_L1); clear_seen();
        adapter_clk_hold_i[e]=1; goal[1-e][P_IO]=ST_LINKRESET;
        `WAIT_UNTIL(sb_exp[e].size()>0, 400, "message in the receive queue")
        repeat(40) begin
            tick();
            assert(sb_exp[e].size()>0 && n_sb_rx_gated[e]==0 && dut.rdi_clk_req[e] && rdi_state_o[e]==ST_L1)
                else $fatal(1,"RDI-18 Adapter used while asleep");
        end
        adapter_clk_hold_i=0;
        `WAIT_UNTIL(seen_a[e][ST_LINKRESET], 200, "LinkReset after wake")
        assert(n_sb_rx_gated[e]>0) else $fatal(1,"RDI-18 no delivery in a gated state");
        tick(20); all_goal(ST_ACTIVE); bring_up(1,4000); all_queue(8); finish_good();
    end
    // A late PM response changes no state, so only the message itself can ask for the clock.
    for (int k=0;k<2;k++) begin
        automatic int c0;
        start_case($sformatf("RDI-18_message_alone_wakes_Adapter_in_%s",k!=0?"L2":"L1"));
        sleep_link(k!=0 ? ST_L2 : ST_L1); c0=n_clk[k];
        inject_sb(k,ref_sb_packet(0,4,8'h02,0,0));
        `WAIT_UNTIL(n_sb_rx_gated[k]==1, 10, "delivery")
        tick(10);
        assert(n_clk[k]==c0+1 && !dut.rdi_clk_req[k] && !dut.rdi_clk_ack[k] && error_o==0 &&
               rdi_state_o[0]==rdi_state_o[1] && gated_state(rdi_state_o[0]))
            else $fatal(1,"RDI-18 handshake for one message");
        all_goal(ST_ACTIVE); bring_up(1,4000); all_queue(8); finish_good();
    end
    // ---------------- RDI-19 PHY messages that must be refused -------------------------------------------------
    for (int k=0;k<6;k++) begin
        logic [127:0] m;
        error_t want;
        m=ref_sb_packet(0,1,8'h0a,0,0,1); want=ERR_PHY;
        case (k)
            0: m=ref_sb_packet(0,1,8'h77,0,0,1);            // unknown subcode
            1: m=ref_sb_packet(0,8'h03,8'h01,0,0,1);        // Adapter code sent to the PHY
            2: begin m[31:29]=1; m[62]=^m[61:0]; end     // PHY message from an Adapter
            3: begin m[33]=!m[33]; want=ERR_SB_PARITY; end
            4: begin m[58:56]=5; m[62]=^m[61:0]; want=ERR_SB_PROTOCOL; end // PHY message to the Adapter
            default: begin m[58:56]=7; m[62]=^m[61:0]; want=ERR_SB_PROTOCOL; end // reserved destination
        endcase
        start_case($sformatf("RDI-19_refused_message_%0d",k));
        all_queue(8); inject_sb(k%2,m);
        expect_error(k%2,want); recover();
    end
    // A late response is harmless.
    start_case("RDI-19_unsolicited_linkerror_response_ignored");
    all_queue(16); n_sb_to_phy[0]=0; inject_sb(0,ref_sb_packet(0,2,8'h0a,0,0,1)); tick(40);
    assert(error_o==0 && n_sb_to_phy[0]==1) else $fatal(1,"RDI-19 response");
    finish_good();
    // ---------------- RDI-20 PHY message while the Adapter's queue is full --------------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-20_linkerror_passes_full_queue_%s",e!=0?"B":"A"));
        sb_allow_i[e]=0; sb_phy_allow_i[e]=0;
        repeat(2) begin inject_sb(e,ref_sb_packet(0,3,8'h01,0,0)); tick(4); end
        assert(sb_credits_o[e]==0) else $fatal(1,"RDI-20 queue not full");
        fdi_lp_linkerror_i[e][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
        tick(6); sb_allow_i=3; sb_phy_allow_i=3;
        `WAIT_UNTIL(error_o[1-e]!=0, 8, "prompt remote LinkError")
        assert(error_o[1-e]==ERR_REMOTE) else $fatal(1,"RDI-20 cause %0d",error_o[1-e]);
        tick(10); recover();
    end
    // ---------------- RDI-21 sideband stopped: recovery must not replay old messages ------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("RDI-21_no_stale_linkerror_from_%s",e!=0?"B":"A"));
        all_queue(4); sb_allow_i[e]=0; sb_phy_allow_i[e]=0;
        fdi_lp_linkerror_i[e][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
        `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 200, "peer detects the loss")
        assert(error_o[1-e]==ERR_PHY && le(e,0)==0) else $fatal(1,"RDI-21 cause %0d",error_o[1-e]);
        tick(T_LERR+20); reconcile(1); error_clear_i=3; tick(); error_clear_i=0;
        `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
        sb_allow_i=3; sb_phy_allow_i=3; bring_up(1,4000);
        assert(le(e,0)==0 && le(e,1)==0) else $fatal(1,"RDI-21 stale message sent");
        all_queue(16); finish_good();
    end
    // ---------------- RDI-22 messages behind each state change, real Adapters ---------------------------------------
    for (int f=0;f<2;f++) begin
        start_case($sformatf("RDI-22_message_sequences_%0s",f!=0?"68B":"256B"),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        bring_up();
        for (int e=0;e<2;e++) assert(phy_seq(e)=="1.1 2.1" && trn_log[e].size()==10)
            else $fatal(1,"RDI-22 bring-up %s, %0d training messages",phy_seq(e),trn_log[e].size());
        all_queue(8); wait_drained(); drop_phy_log(); clear_seen();
        retrain_req_i[0]=1; tick(); retrain_req_i=0;
        `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 400, "Retrain")
        `WAIT_UNTIL(adapter_state_o[0]==ST_ACTIVE && adapter_state_o[1]==ST_ACTIVE, 400, "Retrain exit")
        bring_up();
        assert(count_phy(0,1,8'h0b)==1 && count_phy(1,2,8'h0b)==1 && count_phy(1,1,8'h0b)==0 &&
               count_phy(0,1,1)==1 && count_phy(0,2,1)==1 && count_phy(1,1,1)==1 && count_phy(1,2,1)==1)
            else $fatal(1,"RDI-22 Retrain A %s B %s",phy_seq(0),phy_seq(1));
        for (int k=0;k<2;k++) begin
            automatic logic [7:0] c=k!=0 ? 8'h08 : 8'h04;
            drop_phy_log(); sleep_link(k!=0 ? ST_L2 : ST_L1);
            for (int e=0;e<2;e++) assert(phy_log[e].size()==2 && count_phy(e,1,c)==1 && count_phy(e,2,c)==1)
                else $fatal(1,"RDI-22 PM entry %s",phy_seq(e));
            all_goal(ST_ACTIVE); bring_up(1,4000);
            // The request that ended L2 was only a wake-up; both ask again after training.
            for (int e=0;e<2;e++) assert(count_phy(e,2,1)==1 && count_phy(e,1,1)<=1+k && count_phy(e,1,1)>=1)
                else $fatal(1,"RDI-22 PM exit %s",phy_seq(e));
            assert(count_phy(0,1,1)+count_phy(1,1,1)>=2+k) else $fatal(1,"RDI-22 no wake-up request");
        end
        drop_phy_log(); clear_seen(); all_goal(ST_NOP); goal[1][P_IO]=ST_DISABLED;
        `WAIT_UNTIL(rdi_state_o[0]==ST_DISABLED && rdi_state_o[1]==ST_DISABLED, 1000, "Disabled")
        assert(count_phy(0,2,8'h0c)==count_phy(1,1,8'h0c) && count_phy(1,2,8'h0c)==count_phy(0,1,8'h0c) &&
               phy_log[0].size()+phy_log[1].size()>=2) else $fatal(1,"RDI-22 Disabled A %s B %s",phy_seq(0),phy_seq(1));
        all_goal(ST_ACTIVE); bring_up(1,4000); all_queue(16); finish_good();
    end
    // ---------------- RDI-23 the Adapter's PM request is refused ------------------------------------------------------
    // At A: A's request is lost and PMNAK comes back; B's request then finds A in
    // Active and gets a real PMNAK. At B: A asks first, so both requests are lost
    // and both sides are refused.
    for (int k=0;k<6;k++) begin
        automatic int e=k%2,t0;
        automatic bit l2=k inside {2,3},wake=k>=4;
        automatic logic [3:0] g=l2 ? ST_L2 : ST_L1;
        start_case($sformatf("RDI-23_PMNAK_%s_at_%s%0s",sname(g),e!=0?"B":"A",wake?"_then_wake":""));
        all_queue(8); wait_drained(); drop_phy_log(); sb_phy_drop_i=e!=0 ? 2'b11 : 2'b01; all_goal(g);
        `WAIT_UNTIL(dut.sb_phy_tx_valid[e] && dut.sb_phy_tx_ready[e], 3000, "PM request")
        tick(); sb_phy_drop_i=0; clear_seen(); inject_sb(e,ref_sb_packet(0,2,8'h02,0,0,1)); t0=cycle;
        if (e!=0) inject_sb(0,ref_sb_packet(0,2,8'h02,0,0,1));
        `WAIT_UNTIL(seen_r[e][ST_PMNAK] && rdi_state_o[e]==ST_ACTIVE, 40, "Active.PMNAK, then Active")
        if (wake) begin
            // Leaving PM from here needs no RDI PM state at all.
            for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
            all_goal(ST_ACTIVE);
        end else begin
            `WAIT_UNTIL(dut.rdi_req[e]==g, T_RETRY+40, "PM request repeated")
            assert(cycle-t0>=T_RETRY) else $fatal(1,"RDI-23 repeated after %0d clocks",cycle-t0);
            `WAIT_UNTIL(rdi_state_o[0]==g && rdi_state_o[1]==g, 2000, "PM after retry")
            assert((e!=0 || count_phy(0,2,8'h02)>=1) && seen_r[1-e][ST_PMNAK]) else $fatal(1,"RDI-23 peer was not refused");
            tick(20); all_goal(ST_ACTIVE);
        end
        bring_up(1,6000); all_queue(16); finish_good();
    end
    // ---------------- RDI-24 a new request while the PM request is still open ----------------------------------------------
    for (int k=0;k<10;k++) begin
        automatic int e=k%2;
        automatic logic [3:0] g=k<2 ? ST_LINKRESET : k<4 ? ST_DISABLED : k<6 ? ST_ACTIVE :
                                k%4<2 ? ST_DISABLED : ST_LINKRESET;
        start_case($sformatf("RDI-24_%0s%s_during_open_PM_request_%s",k>=6?"remote_":"",sname(g),e!=0?"B":"A"));
        all_queue(8); wait_drained(); drop_phy_log(); sb_phy_allow_i=0; all_goal(ST_L1);
        `WAIT_UNTIL(dut.rdi_req[0]==ST_L1 && dut.rdi_req[1]==ST_L1, 3000, "PM requests")
        tick(10); clear_seen();
        if (k>=6) begin
            // The other Adapter already resolved its side and asks to go down.
            // The real one did not, so this side's answer is dropped.
            sb_drop_i[e]=1; inject_sb(e,ref_sb_packet(0,3,k%4<2 ? 8'h0c : 8'h09,0,0));
        end else begin
            if (g!=ST_ACTIVE) all_goal(ST_NOP);
            goal[e][P_IO]=g;
        end
        repeat(40) begin
            tick();
            assert(rdi_state_o[0]==ST_ACTIVE && dut.rdi_req[0]==ST_L1 && dut.rdi_req[1]==ST_L1)
                else $fatal(1,"RDI-24 request changed before it was resolved");
        end
        sb_phy_allow_i=3;
        `WAIT_UNTIL(seen_r[0][ST_L1] && seen_r[1][ST_L1], 200, "PM reached first")
        if (g!=ST_ACTIVE) begin
            `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g] && seen_r[0][g] && seen_r[1][g], 1000, "state after PM") end
        tick(20); sb_drop_i=0; all_goal(ST_ACTIVE); bring_up(1,6000); all_queue(16); finish_good();
    end
    // The peer's LinkReset or Disabled can arrive before this side was ever Active.
    for (int k=0;k<4;k++) begin
        automatic int e=k%2;
        automatic logic [3:0] g=k<2 ? ST_LINKRESET : ST_DISABLED;
        start_case($sformatf("RDI-24_remote_%s_in_Reset_%s",sname(g),e!=0?"B":"A"),0); tick(2);
        inject_sb(e,ref_sb_packet(0,1,k<2 ? 8'h09 : 8'h0c,0,0,1));
        `WAIT_UNTIL(seen_a[e][g] && seen_r[e][g], 100, "state entered from Reset")
        bring_up(1,6000); all_queue(16); finish_good();
    end
    // ---------------- RDI-25 the PHY retrains while PM entry is being agreed ------------------------------------------------
    for (int d=0;d<12;d++) begin
        start_case($sformatf("RDI-25_retrain_%0d_clocks_after_PM_request",d));
        all_queue(8); wait_drained(); all_goal(ST_L1);
        `WAIT_UNTIL(dut.rdi_req[d%2]==ST_L1, 3000, "PM request")
        tick(d); phy_retrain_i[1-d%2]=1; tick(); phy_retrain_i=0; tick(100);
        assert(error_o==0) else $fatal(1,"RDI-25 error %0d/%0d",error_o[0],error_o[1]);
        all_goal(ST_ACTIVE); bring_up(1,6000); all_queue(16); finish_good();
    end
    // ---------------- RDI-26 lost and delayed PHY messages ---------------------------------------------------------------------
    start_case("RDI-26_lost_retrain_request");
    all_queue(4); wait_drained(); sb_phy_drop_i[0]=1; retrain_req_i[0]=1; tick(); retrain_req_i=0;
    `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 3400, "missing response detected")
    assert(error_o[0]==ERR_PHY && error_o[1]==ERR_PHY) else $fatal(1,"RDI-26 causes %0d/%0d",error_o[0],error_o[1]);
    tick(20); sb_phy_drop_i=0; recover();
    for (int f=0;f<2;f++) begin
        start_case($sformatf("RDI-26_random_PHY_message_delay_%0s",f!=0?"68B":"256B"),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        phy_sb_random=1; rdi_rand_hold=1; bring_up(1,4000);
        seeded_transitions(26,256);
        phy_sb_random=0; rdi_rand_hold=0; tick(); sb_phy_allow_i=3; phy_wake_hold_i=0; adapter_clk_hold_i=0;
    end
    // ---------------- RDI-27 training faults under real Adapters ------------------------------------------------------
    // B's PHY restarts within a few clocks, so A sees {SBINIT Out of Reset} or a
    // short gap of the forwarded clock, never the power itself.
    for (int d=0;d<4;d++) begin
        start_case($sformatf("RDI-27_PHY_restart_in_Active_%0d_clocks",1+5*d));
        all_queue(32); tick(60); phy_enable_i[1]=0; tick(1+5*d); phy_enable_i=3;
        `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 60, "restart noticed")
        assert(error_o[0] inside {ERR_PHY,ERR_REMOTE}) else $fatal(1,"RDI-27 cause %0d",error_o[0]);
        recover();
    end
    // The PHYs time out, train again, and the Adapters notice nothing.
    for (int k=0;k<10;k++) begin
        start_case($sformatf("RDI-27_lost_training_message_%0d",k),0);
        `WAIT_UNTIL(phy_txlog[k%2].size()>=k, 200, "training message")
        sb_phy_drop_i[k%2]=1;
        `WAIT_UNTIL(phy_txlog[k%2].size()>k, 200, "lost message") sb_phy_drop_i=0;
        bring_up(1,8000); all_queue(16); finish_good();
    end
    print_coverage("rdi");
    $display("RDI SUMMARY: %0d cases passed, seed=%0d",cases,seed);
    $finish;
end
initial begin #200000000; $fatal(1,"Global RDI test timeout"); end
endmodule
