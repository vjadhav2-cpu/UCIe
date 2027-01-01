`timescale 1ns/1ps
// Link-state management and recovery suite: LSM-01..LSM-15.
// Recovery contract under test:
//   * Graceful Retrain preserves all accepted work (vLSMs stay Active).
//   * Graceful LinkReset/Disabled flush queued work with explicit counters:
//     undelivered = sender tx_flush + receiver rx_flush (exactly).
//   * Abrupt faults (PHY loss, integrity error, LinkError) may leave work that
//     was completely sent but neither delivered nor counted ("uncertain"); it
//     is bounded by wire-complete minus received and is never replayed.
module tb_state;
`include "link_harness.svh"
int n_iter[string];

function automatic int first_trace(input string pat);
    foreach (trace[i]) begin
        string t=trace[i];
        for (int k=0;k+pat.len()<=t.len();k++) if (t.substr(k,k+pat.len()-1)==pat) begin
            int c; void'($sscanf(t,"%d",c)); return c;
        end
    end
    return -1;
endfunction
function automatic bit txlog_has(input int e,input logic [7:0] code,sub);
    foreach (sb_txlog[e][i]) if (sb_txlog[e][i].pkt[23:16]==code && sb_txlog[e][i].pkt[39:32]==sub) return 1;
    return 0;
endfunction
task automatic traffic_all(input int n);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,n);
endtask
task automatic set_goals(input logic [3:0] g);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=g;
endtask
task automatic close_boundary(input string what);
    wait_drained();
    tick(8);
    check_conservation();
    for (int e=0;e<2;e++) begin
        assert(tx_full_o[e]==0 && rx_full_o[e]==0 && sb_credits_o[e]==2 &&
               tx_collect_o[e]==0 && rx_collect_o[e]==0 &&
               (e==0 ? dut.gen_endpoint[0].mb_tx_idle : dut.gen_endpoint[1].mb_tx_idle))
            else $fatal(1,"%s: resource leak after %s",case_name,what);
    end
endtask
task automatic recover_from_error(input int bound=4000);
    error_clear_i=3; tick(); error_clear_i=0;
    `WAIT_UNTIL(error_o==0, T_LERR+600, "LinkError exit")
    bring_up(1,bound);
endtask
// Destructive request from endpoint e/protocol p, wait for both Adapters.
task automatic destructive(input int e,input int p,input logic [3:0] g,input bit reconcile_now=1);
    snapshot_counters(); clear_seen();
    goal[e][p]=g;
    `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g], 1500, "destructive state")
    tick(12);
    if (reconcile_now) reconcile(0);
    assert(partials[0][0]+partials[0][1]+partials[1][0]+partials[1][1]==0)
        else $fatal(1,"%s: graceful transition cut an FDI flit",case_name);
endtask
task automatic do_retrain(input int e,input int phy);
    clear_seen();
    if (phy!=0) begin phy_retrain_i[e]=1; tick(); phy_retrain_i[e]=0; end
    else begin retrain_req_i[e]=1; tick(); retrain_req_i[e]=0; end
    `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN] &&
                adapter_state_o[0]==ST_ACTIVE && adapter_state_o[1]==ST_ACTIVE, 1500, "Retrain cycle")
endtask
task automatic do_pm(input logic [3:0] kind,input int waker);
    set_goals(kind);
    `WAIT_UNTIL(rdi_state_o[0]==kind && rdi_state_o[1]==kind, 8000, "PM entry")
    if (waker<2) begin goal[waker][int'(random_word()%2)]=ST_ACTIVE; tick(int'(random_word()%20)); end
    set_goals(ST_ACTIVE);
    bring_up(1,6000);
endtask
// LinkReset or Disabled from endpoint e, d clocks after a Retrain request (mode 0)
// or an L1 wake (mode 1) at endpoint rt, each from a fresh start. Mode 2 asks d or
// 70+d clocks after reset instead. If crossed, the other endpoint asks for Disabled
// in the same clock, which must win. hold[x] stops the adapter messages of endpoint x
// for so many clocks from then on.
task automatic sweep_down(input bit f68,input int mode,input int e,input logic [3:0] g,
                          input bit crossed=0,input int hold[2]='{0,0},input int first=0);
    automatic logic [3:0] last=crossed ? ST_DISABLED : g;
    automatic string name={"LSM-08_",sname(g)};
    if (crossed) name={name,"_vs_Disabled"};
    case (mode)
        0: name={name,"_sweep_Retrain"};
        1: name={name,"_sweep_L1_exit"};
        default: name={name,"_sweep_startup"};
    endcase
    for (int x=0;x<2;x++) if (hold[x]!=0) name=$sformatf("%s_%s_held_%0d",name,x!=0?"B":"A",hold[x]);
    name=$sformatf("%s_%0dB_from_%s",name,f68 ? 68 : 256,e!=0?"B":"A");
    for (int rt=0;rt<2;rt++) for (int d=first;d<first+70;d++) begin
        start_case($sformatf("%s_rt%0d_d%0d",name,rt,d),0);
        if (f68) adapter_caps_i='{default:64'h82};
        if (mode==2) tick(70*rt); else bring_up();
        if (mode==1) begin
            set_goals(ST_L1);
            `WAIT_UNTIL(rdi_state_o[0]==ST_L1 && rdi_state_o[1]==ST_L1, 8000, "L1")
            for (int p=0;p<2;p++) goal[rt][p]=ST_ACTIVE;
        end else if (mode==0) begin retrain_req_i[rt]=1; tick(); retrain_req_i=0; end
        tick(d);
        clear_seen(); goal[e][P_IO]=g;
        if (crossed) goal[1-e][P_IO]=ST_DISABLED;
        for (int i=0;i<hold[0] || i<hold[1];i++) begin sb_allow_i={i>=hold[1],i>=hold[0]}; tick(); end
        sb_allow_i=3;
        `WAIT_UNTIL((seen_a[0][last] && seen_a[1][last] && seen_r[0][last] && seen_r[1][last]) || error_o!=0, 1500, "destructive state")
        tick(12);
        assert(error_o==0) else $fatal(1,"%s: error A=%0d B=%0d",case_name,error_o[0],error_o[1]);
        reconcile(0);
        set_goals(ST_ACTIVE); bring_up(1,4000);
        traffic_all(2); close_boundary("sweep");
        assert(error_o==0 && all_active()) else $fatal(1,"%s: no recovery",case_name);
    end
    case_name=name; pass_case("140 timings");
endtask
// Endpoint e wakes both vLSMs d clocks after both ends asked for PM (k[0] CXL.io, k[1]
// cachemem; Active = stays up), each from a fresh start. With a slow receiver (slow
// clocks), the other end asks for Active only 250 clocks later.
task automatic sweep_wake(input bit f68,input int e,input logic [3:0] k[2],input int slow=0);
    automatic string name=$sformatf("LSM-11_wake_sweep_io_%s_cm_%s_%0dB_from_%s",sname(k[0]),sname(k[1]),
                                    f68 ? 68 : 256,e!=0?"B":"A");
    if (slow!=0) name={name,"_slow_receiver"};
    for (int d=0;d<140;d++) begin
        start_case($sformatf("%s_d%0d",name,d),0);
        if (f68) adapter_caps_i='{default:64'h82};
        for (int x=0;x<2;x++) for (int p=0;p<2;p++) rx_sts_delay[x][p]=slow;
        bring_up();
        for (int x=0;x<2;x++) for (int p=0;p<2;p++) goal[x][p]=k[p];
        tick(d);
        for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
        if (slow!=0) tick(250);
        set_goals(ST_ACTIVE); tick(150);          // a wake right at the start may still meet PM entry
        bring_up(1,4000);
        traffic_all(2); wait_drained(); tick(8); check_conservation();
    end
    case_name=name; pass_case("140 timings");
endtask

initial begin
    rng=32'h2026;
    // ---------------- LSM-01 hierarchy with delayed PHY/receiver --------------
    begin
        int r,a,v0,v1,t;
        start_case("LSM-01_delayed_readiness_hierarchy",0);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin
            rx_sts_delay[e][p]=10+5*p+3*e; clk_ack_delay[e][p]=4+e;
        end
        phy_enable_i[1]=0; tick(40); phy_enable_i[1]=1;
        bring_up();
        r=first_trace("A RDI Reset->Active"); a=first_trace("A adapter Reset->Active");
        v0=first_trace("A io vLSM Reset->Active"); v1=first_trace("A cm vLSM Reset->Active");
        assert(r>0 && a>r && v0>a && v1>=v0) else $fatal(1,"LSM-01 order %0d %0d %0d %0d",r,a,v0,v1);
        traffic_all(8); finish_good();
        start_case("LSM-01_cachemem_waits_for_io",0);
        rx_hold[1][P_IO]=1;
        tick(400);
        assert(fdi_pl_state_sts_o[0][P_CM]!=ST_ACTIVE && fdi_pl_state_sts_o[1][P_CM]!=ST_ACTIVE &&
               fdi_pl_state_sts_o[0][P_IO]!=ST_ACTIVE && !saw_trdy)
            else $fatal(1,"LSM-01 cachemem or io active without CXL.io");
        rx_hold[1][P_IO]=0; bring_up(); traffic_all(4); finish_good();
    end
    // ---------------- LSM-02 / LSM-03 Retrain ---------------------------------
    for (int e=0;e<2;e++) for (int phy=0;phy<2;phy++) begin
        logic [63:0] fa;
        start_case($sformatf("LSM-02_retrain_drained_%s_%s",e!=0?"B":"A",phy!=0?"PHY":"Adapter"));
        traffic_all(8); wait_drained(); fa=fin_adapter_o[0];
        do_retrain(e,phy);
        assert(fin_adapter_o[0]==fa && all_active() && negotiated_o==3) else $fatal(1,"LSM-02 mode/vLSM");
        traffic_all(16); finish_good();
        start_case($sformatf("LSM-03_retrain_under_traffic_%s_%s",e!=0?"B":"A",phy!=0?"PHY":"Adapter"));
        for (int x=0;x<2;x++) begin rdi_random[x]=1; for (int p=0;p<2;p++) gap_random[x][p]=1; end
        traffic_all(48);
        `WAIT_UNTIL(dlv[0][0]+dlv[1][1]>=12, 4000, "traffic")
        do_retrain(e,phy);
        wait_drained();
        rdi_random='{0,0}; rdi_tx_allow_i=3;
        assert(tx_flush_count_o==0 && rx_flush_count_o==0) else $fatal(1,"LSM-03 Retrain flushed work");
        finish_good();
    end
    // ---------------- LSM-04 abrupt PHY loss at each beat ----------------------
    for (int dir=0;dir<2;dir++) for (int b=0;b<4;b++) begin
        start_case($sformatf("LSM-04_PHY_loss_%s_beat_%0d",dir!=0?"RX":"TX",b));
        traffic_all(32);
        `WAIT_UNTIL(dlv[0][1]>=2, 2000, "traffic")
        if (dir==0) begin `WAIT_UNTIL(dut.tx_valid[0] && w_idx[0]==b, 200, "TX beat") phy_enable_i[0]=0; end
        else begin `WAIT_UNTIL(dut.rx_valid[1] && int'(rx_collect_o[1])==b, 200, "RX beat") phy_enable_i[1]=0; end
        `WAIT_UNTIL(error_o[0]!=0 && error_o[1]!=0, 400, "fault")
        assert(error_o[dir]==ERR_PHY) else $fatal(1,"LSM-04 cause %0d",error_o[dir]);
        tick(20);
        reconcile(1);
        phy_enable_i=3;
        recover_from_error();
        traffic_all(16); finish_good();
    end
    // ---------------- LSM-05 LinkReset ----------------------------------------
    for (int e=0;e<2;e++) for (int k=0;k<3;k++) begin
        automatic string what=k==0 ? "idle" : k==1 ? "traffic" : "partial_FDI";
        int nadv;
        start_case($sformatf("LSM-05_linkreset_%s_from_%s",what,e!=0?"B":"A"));
        if (k>0) traffic_all(32);
        if (k==1) `WAIT_UNTIL(dlv[0][0]>=3, 2000, "traffic")
        if (k==2) `WAIT_UNTIL(tx_collect_o[e][P_CM]==2, 2000, "partial FDI assembly")
        nadv=sb_log[0].size();
        destructive(e,k==2 ? P_CM : P_IO,ST_LINKRESET);
        goal[e][k==2 ? P_CM : P_IO]=ST_ACTIVE;
        bring_up(1,4000);
        assert(sb_log[0].size()>=nadv+6) else $fatal(1,"LSM-05 no fresh negotiation");
        traffic_all(16); finish_good();
    end
    // ---------------- LSM-06 Disabled -----------------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("LSM-06_disabled_hold_and_exit_from_%s",e!=0?"B":"A"));
        traffic_all(16);
        for (int p=0;p<2;p++) goal[1-e][p]=ST_NOP;   // no protocol layer asks for Active
        goal[e][P_CM]=ST_NOP;
        destructive(e,P_IO,ST_DISABLED);
        goal[e][P_IO]=ST_DISABLED;
        repeat(200) begin
            tick();
            if (!(adapter_state_o==8'hcc && rdi_state_o==8'hcc && fdi_pl_trdy_o==0 && fdi_pl_valid_o==0)) begin
                dump_trace(); debug_state();
                $fatal(1,"LSM-06 spontaneous resume %h %h",adapter_state_o,rdi_state_o);
            end
        end
        set_goals(ST_ACTIVE);
        bring_up(1,4000);
        traffic_all(8); finish_good();
    end
    // ---------------- LSM-07 faults / remote LinkError in phases ---------------
    begin
        start_case("LSM-07_lp_linkerror_in_Active");
        traffic_all(16);
        `WAIT_UNTIL(dlv[1][0]>=2, 2000, "traffic")
        fdi_lp_linkerror_i[0][P_IO]=1; tick(); fdi_lp_linkerror_i=0;
        expect_error(0,ERR_DIRECTED); reconcile(1); recover_from_error(); traffic_all(4); finish_good();
        start_case("LSM-07_lp_linkerror_in_negotiation",0);
        `WAIT_UNTIL(sb_log[0].size()>=2, 300, "negotiation")
        fdi_lp_linkerror_i[1][P_CM]=1; tick(); fdi_lp_linkerror_i=0;
        expect_error(1,ERR_DIRECTED); recover_from_error(); finish_good();
        start_case("LSM-07_remote_LinkError_request_in_Active");
        traffic_all(8);
        inject_sb(1,ref_sb_packet(0,1,8'h0a,0,0,1));
        expect_error(1,ERR_REMOTE,0);
        `WAIT_UNTIL(count_phy(1,8'h02,8'h0a)>0, 100, "LinkError response")
        reconcile(1); recover_from_error(); traffic_all(4); finish_good();
        start_case("LSM-07_linkerror_in_L1");
        set_goals(ST_L1);
        `WAIT_UNTIL(rdi_state_o[0]==ST_L1 && rdi_state_o[1]==ST_L1, 8000, "L1")
        fdi_lp_linkerror_i[1][P_IO]=1; tick(); fdi_lp_linkerror_i=0;
        expect_error(1,ERR_DIRECTED,0); assert(error_o[0] inside {ERR_REMOTE,ERR_PHY}) else $fatal(1,"peer");
        set_goals(ST_ACTIVE); recover_from_error(); finish_good();
        start_case("LSM-07_linkerror_in_Retrain");
        clear_seen(); retrain_req_i[0]=1; tick(); retrain_req_i[0]=0;
        `WAIT_UNTIL(adapter_state_o[0]==ST_RETRAIN, 300, "Retrain")
        fdi_lp_linkerror_i[0][P_CM]=1; tick(); fdi_lp_linkerror_i=0;
        expect_error(0,ERR_DIRECTED,0); assert(error_o[1] inside {ERR_REMOTE,ERR_PHY}) else $fatal(1,"peer");
        recover_from_error(); finish_good();
    end
    // ---------------- LSM-08 competing transitions ----------------------------
    begin
        start_case("LSM-08_LinkReset_vs_Disabled_same_cycle");
        traffic_all(8);
        snapshot_counters(); clear_seen();
        goal[0][P_IO]=ST_LINKRESET; goal[1][P_CM]=ST_DISABLED;
        `WAIT_UNTIL(adapter_state_o[0]==ST_DISABLED && adapter_state_o[1]==ST_DISABLED, 1500, "Disabled wins")
        tick(12); reconcile(0);
        set_goals(ST_ACTIVE); bring_up(1,4000); finish_good();
        start_case("LSM-08_LinkReset_both_sides");
        traffic_all(8); snapshot_counters(); clear_seen();
        goal[0][P_IO]=ST_LINKRESET; goal[1][P_IO]=ST_LINKRESET;
        `WAIT_UNTIL(adapter_state_o[0]==ST_LINKRESET && adapter_state_o[1]==ST_LINKRESET, 1500, "LinkReset")
        assert(error_o==0) else $fatal(1,"LSM-08 crossing requests faulted");
        tick(12); reconcile(0);
        set_goals(ST_ACTIVE); bring_up(1,4000); finish_good();
        start_case("LSM-08_LinkError_vs_LinkReset");
        traffic_all(8);
        goal[1][P_IO]=ST_LINKRESET; fdi_lp_linkerror_i[0][P_IO]=1; tick(); fdi_lp_linkerror_i=0;
        `WAIT_UNTIL(adapter_state_o[0]==ST_LINKERROR && adapter_state_o[1]==ST_LINKERROR, 400, "LinkError wins")
        assert(error_o[0]==ERR_DIRECTED && error_o[1]==ERR_REMOTE) else $fatal(1,"LSM-08 causes");
        tick(20); reconcile(1); set_goals(ST_ACTIVE); recover_from_error(); finish_good();
        start_case("LSM-08_Retrain_vs_LinkReset");
        traffic_all(8); snapshot_counters(); clear_seen();
        retrain_req_i[0]=1; goal[1][P_CM]=ST_LINKRESET; tick(); retrain_req_i[0]=0;
        `WAIT_UNTIL(seen_a[0][ST_LINKRESET] && seen_a[1][ST_LINKRESET], 1500, "LinkReset wins")
        tick(12); reconcile(0); set_goals(ST_ACTIVE); bring_up(1,4000); finish_good();
        start_case("LSM-08_PM_vs_LinkReset");
        set_goals(ST_L1); tick(8); goal[0][P_IO]=ST_LINKRESET;
        snapshot_counters(); clear_seen();
        `WAIT_UNTIL(seen_a[0][ST_LINKRESET] && seen_a[1][ST_LINKRESET], 3000, "LinkReset over PM")
        tick(12); reconcile(0); set_goals(ST_ACTIVE); bring_up(1,4000); traffic_all(4); finish_good();
    end
    for (int f=0;f<2;f++) for (int m=0;m<2;m++) for (int e=0;e<2;e++) begin
        sweep_down(f!=0,m,e,ST_LINKRESET);
        sweep_down(f!=0,m,e,ST_DISABLED);
        sweep_down(f!=0,m,e,ST_LINKRESET,1);
    end
    // The UP can already ask for L1 again while its DP waits for a held message.
    for (int f=0;f<2;f++) for (int e=0;e<2;e++) for (int k=0;k<2;k++) begin
        sweep_down(f!=0,1,e,k!=0 ? ST_DISABLED : ST_LINKRESET,0,'{12,0},40);
        sweep_down(f!=0,1,e,k!=0 ? ST_DISABLED : ST_LINKRESET,0,'{0,30},40);
        sweep_down(f!=0,2,e,k!=0 ? ST_DISABLED : ST_LINKRESET);
    end
    // ---------------- LSM-09 delayed/dropped/contradicting responses ------------
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin
        start_case($sformatf("LSM-09_rx_active_held_%0d_%s",e,p!=0?"cm":"io"),0);
        rx_hold[e][p]=1;
        tick(300);
        assert(fdi_pl_state_sts_o[e][p]!=ST_ACTIVE && fdi_pl_state_sts_o[1-e][p]!=ST_ACTIVE && error_o==0)
            else $fatal(1,"LSM-09 premature Active");
        rx_hold[e][p]=0; bring_up(); traffic_all(4); finish_good();
    end
    begin
        int t0;
        start_case("LSM-09_LinkReset_request_dropped");
        snapshot_counters();
        sb_drop_i[0]=1; goal[0][P_IO]=ST_LINKRESET; t0=cycle;
        `WAIT_UNTIL(adapter_state_o[0]==ST_LINKRESET, T_TIMEOUT+200, "LinkReset after response timeout")
        assert(cycle-t0>=T_TIMEOUT-4 && error_o==0) else $fatal(1,"LSM-09 premature LinkReset %0d",cycle-t0);
        sb_drop_i=0; tick(12); reconcile(0);
        goal[0][P_IO]=ST_ACTIVE; bring_up(1,4000); finish_good();
        start_case("LSM-09_LinkReset_request_delayed");
        sb_allow_i[0]=0; goal[0][P_IO]=ST_LINKRESET;
        repeat(100) begin
            tick();
            assert(adapter_state_o==8'h11 && rdi_state_o==8'h11 && fdi_pl_trdy_o[0]==0)
                else $fatal(1,"LSM-09 transition before the handshake");
        end
        sb_allow_i[0]=1;
        `WAIT_UNTIL(adapter_state_o[0]==ST_LINKRESET, 200, "LinkReset")
        goal[0][P_IO]=ST_ACTIVE; bring_up(1,4000); finish_good();
        start_case("LSM-09_contradicting_response");
        sb_drop_i[1]=1; goal[0][P_IO]=ST_LINKRESET;
        `WAIT_UNTIL(sb_txlog[0].size()>0 && sb_txlog[0][$].pkt[39:32]==8'h09, 200, "Req.LinkReset")
        inject_sb(0,ref_sb_packet(0,4,8'h0c,0,0));    // Rsp.Disable to a LinkReset request
        expect_error(0,ERR_SB_PROTOCOL,0);
        pass_case();
    end
    // ---------------- LSM-10 stale messages across a reset boundary ------------
    for (int k=0;k<2;k++) begin
        static string nm[2]='{"capability","ActiveEntry"};
        start_case($sformatf("LSM-10_stale_%s_across_PHY_reset",nm[k]),0);
        if (k==0) begin
            `WAIT_UNTIL(sb_log[0].size()>=1, 300, "A advertised")
            sb_allow_i[1]=0;
            `WAIT_UNTIL(sb_txlog[1].size()>=1, 300, "B advertisement queued")
        end else begin
            `WAIT_UNTIL(sb_log[0].size()>=4, 300, "FinCap.CXL delivered")
            sb_allow_i[1]=0;
            `WAIT_UNTIL(sb_txlog[1].size()>=3, 300, "UP Active request queued")
            tick(5);
        end
        phy_enable_i=0; tick(2); sb_allow_i[1]=1; tick(2); phy_enable_i=3;
        bring_up();
        traffic_all(8); finish_good();
    end
    // ---------------- LSM-11 L1 / L2 --------------------------------------------
    for (int w=0;w<3;w++) begin
        int v,a,r,rx,ax,vx;
        static string wn[3]='{"A","B","both"};
        start_case($sformatf("LSM-11_L1_wake_%s",wn[w]));
        traffic_all(8); wait_drained();
        set_goals(ST_L1);
        `WAIT_UNTIL(rdi_state_o[0]==ST_L1 && rdi_state_o[1]==ST_L1, 8000, "L1 entry")
        tick(2);
        v=first_trace("B io vLSM Active->L1"); a=first_trace("B adapter Active->L1"); r=first_trace("B RDI Active->L1");
        assert(v>0 && a>=v && r>=a) else $fatal(1,"LSM-11 entry order %0d %0d %0d",v,a,r);
        tick(50);
        assert(fdi_pl_clk_req_o==0 && fdi_pl_rx_active_req_o==0) else $fatal(1,"LSM-11 L1 handshakes");
        if (w<2) goal[w][P_CM]=ST_ACTIVE; else set_goals(ST_ACTIVE);
        tick(10); set_goals(ST_ACTIVE);
        bring_up(1,6000);
        rx=first_trace("A RDI L1->Retrain"); ax=first_trace("A adapter L1->Retrain"); vx=first_trace("A io vLSM Retrain->Active");
        assert(rx>0 && ax>=rx-1 && vx>ax) else $fatal(1,"LSM-11 exit order %0d %0d %0d",rx,ax,vx);
        traffic_all(8); finish_good();
    end
    begin
        int nadv;
        start_case("LSM-11_L2_and_reset_exit");
        traffic_all(8); wait_drained(); nadv=sb_log[0].size();
        set_goals(ST_L2);
        `WAIT_UNTIL(rdi_state_o[0]==ST_L2 && rdi_state_o[1]==ST_L2 && adapter_state_o==8'h88, 8000, "L2 entry")
        tick(30);
        set_goals(ST_ACTIVE);
        bring_up(1,6000);
        assert(sb_log[0].size()>=nadv+6) else $fatal(1,"LSM-11 L2 exit without fresh negotiation");
        traffic_all(8); finish_good();
    end
    // Only CXL.io goes to L2 and back: cachemem keeps running, also while CXL.io waits
    // in Reset, and neither the Adapter nor RDI leaves Active.
    for (int f=0;f<2;f++) begin
        int n[2];
        start_case($sformatf("LSM-11_io_L2_wake_with_cachemem_running_%0dB",f!=0 ? 68 : 256),0);
        if (f!=0) adapter_caps_i='{default:64'h82};
        bring_up();
        goal[0][P_IO]=ST_L2; goal[1][P_IO]=ST_L2;
        `WAIT_UNTIL(fdi_pl_state_sts_o[0][P_IO]==ST_L2 && fdi_pl_state_sts_o[1][P_IO]==ST_L2, 3000, "io L2")
        clear_seen(); rx_hold[1][P_IO]=1; goal[0][P_IO]=ST_ACTIVE;
        `WAIT_UNTIL(fdi_pl_state_sts_o[0][P_IO]==ST_RESET && fdi_pl_state_sts_o[1][P_IO]==ST_RESET, 500, "io Reset")
        for (int e=0;e<2;e++) begin n[e]=dlv[e][P_CM]; queue_flits(e,P_CM,16); end
        tick(600);
        assert(fdi_pl_state_sts_o[0][P_IO]==ST_RESET && dlv[0][P_CM]==n[0]+16 && dlv[1][P_CM]==n[1]+16)
            else $fatal(1,"LSM-11 cachemem waits for io: %0d %0d of 16",dlv[0][P_CM]-n[0],dlv[1][P_CM]-n[1]);
        rx_hold[1][P_IO]=0; set_goals(ST_ACTIVE); bring_up();
        assert(!seen_a[0][ST_L2] && !seen_a[1][ST_L2] && !seen_r[0][ST_L2] && !seen_r[1][ST_L2] &&
               !seen_a[0][ST_RESET] && !seen_a[1][ST_RESET])
            else $fatal(1,"LSM-11 Adapter moved with one vLSM");
        traffic_all(8); finish_good();
    end
    for (int f=0;f<2;f++) for (int e=0;e<2;e++) begin
        sweep_wake(f!=0,e,'{ST_L2,ST_L2});
        sweep_wake(f!=0,e,'{ST_L2,ST_ACTIVE});
        sweep_wake(f!=0,e,'{ST_ACTIVE,ST_L2});
        sweep_wake(f!=0,e,'{ST_L2,ST_L1});
        sweep_wake(f!=0,e,'{ST_L1,ST_L1});
    end
    for (int f=0;f<2;f++) begin
        sweep_wake(f!=0,0,'{ST_L2,ST_L2},30);
        sweep_wake(f!=0,0,'{ST_L1,ST_L1},30);
    end
    // ---------------- LSM-12 PM rejection/abort ---------------------------------
    begin
        int n;
        start_case("LSM-12_vLSM_PMNAK_with_DP_traffic");
        goal[1][P_IO]=ST_L1; goal[1][P_CM]=ST_L1;        // UP wants PM, DP keeps sending
        for (int i=0;i<6;i++) begin queue_flits(0,P_IO,16); queue_flits(0,P_CM,16); tick(150); end
        assert(pmnak_seen[1][P_IO]+pmnak_seen[1][P_CM]>0 && count_almp(0,0,4'h2,1)+count_almp(0,0,4'h2,2)>0)
            else $fatal(1,"LSM-12 no PMNAK");
        set_goals(ST_ACTIVE); traffic_all(8); finish_good();
        $display("  PMNAK seen io=%0d cm=%0d",pmnak_seen[1][P_IO],pmnak_seen[1][P_CM]);
        start_case("LSM-12_PM_aborted_by_new_work");
        set_goals(ST_L1);
        `WAIT_UNTIL(fdi_pl_stallreq_o[1]!=0 || fdi_pl_state_sts_o[1][P_IO]==ST_L1, 2000, "PM started")
        queue_flits(1,P_IO,8); queue_flits(0,P_CM,8);
        `WAIT_UNTIL(drained(), 10000, "work after PM abort")
        set_goals(ST_ACTIVE); bring_up(1,6000); finish_good();
        start_case("LSM-12_Adapter_PMNAK");
        n=sb_txlog[0].size(); sb_drop_i[0]=1;
        inject_sb(0,ref_sb_packet(0,3,8'h04,0,0));      // Req.L1 while A's vLSMs are Active
        `WAIT_UNTIL(sb_txlog[0].size()>n, T_AD_NAK+40, "Adapter PM response")
        assert(sb_txlog[0][n].pkt[39:32]==8'h02 && sb_txlog[0][n].pkt[23:16]==4) else $fatal(1,"LSM-12 not PMNAK");
        tick(10); sb_drop_i=0; tick(10);
        traffic_all(4); finish_good();
    end
    // ---------------- LSM-13 repeated cycles under traffic ----------------------
    begin
        static string kinds[4]='{"retrain","linkreset","disabled","pm"};
        start_case("LSM-13_repeated_transitions");
        for (int x=0;x<2;x++) for (int p=0;p<2;p++) gap_random[x][p]=1;
        foreach (kinds[k]) for (int init=0;init<2;init++) for (int it=0;it<10;it++) begin
            traffic_all(4+int'(random_word()%6));
            tick(int'(random_word()%30));
            case (k)
                0: do_retrain(init,it%2);
                1,2: begin
                    `WAIT_UNTIL(all_active(), 4000, "Active")
                    destructive(init,int'(random_word()%2),k==1 ? ST_LINKRESET : ST_DISABLED);
                    set_goals(ST_ACTIVE);
                end
                3: begin wait_drained(); do_pm(it%3==0 ? ST_L2 : ST_L1,init); end
            endcase
            bring_up(1,6000);
            close_boundary(kinds[k]);
            n_iter[$sformatf("%s/%s",kinds[k],init!=0?"B":"A")]++;
        end
        finish_good();
        foreach (n_iter[s]) $display("  %-14s %0d",s,n_iter[s]);
    end
    // ---------------- LSM-14 integrity error then fresh traffic -----------------
    for (int d=0;d<2;d++) for (int p=0;p<2;p++) begin
        fl_t m;
        start_case($sformatf("LSM-14_crc_error_dir%0d_%s",d,p!=0?"cm":"io"));
        queue_flits(d,p,24);
        `WAIT_UNTIL(dlv[d][p]>=3, 2000, "traffic")
        m=0; m[8*(40+100*p)+d]=1; set_alteration(d,m);
        `WAIT_UNTIL(error_o[1-d]!=0, 400, "CRC")
        set_alteration(d,0);
        expect_error(1-d,ERR_CRC);
        reconcile(1);
        recover_from_error();
        queue_flits(d,p,16); queue_flits(1-d,1-p,16);
        finish_good();
    end
    // ---------------- LSM-15 clock/wake handshakes delayed ----------------------
    begin
        start_case("LSM-15_slow_clk_ack_startup",0);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin clk_ack_delay[e][p]=25; wake_delay[e][p]=15; end
        `WAIT_UNTIL(fdi_pl_clk_req_o!=0, 400, "clk_req")
        repeat(20) begin
            tick();
            for (int e=0;e<2;e++) for (int p=0;p<2;p++)
                if (fdi_pl_clk_req_o[e][p] && !fdi_lp_clk_ack_i[e][p])
                    assert(fdi_pl_state_sts_o[e][p]==ST_RESET && !fdi_pl_rx_active_req_o[e][p])
                        else $fatal(1,"LSM-15 progress without clock");
        end
        bring_up(1,6000); traffic_all(4); finish_good();
        start_case("LSM-15_wake_withheld_in_L1");
        set_goals(ST_L1);
        `WAIT_UNTIL(rdi_state_o[0]==ST_L1 && rdi_state_o[1]==ST_L1, 8000, "L1")
        wake_hold[0]='{1,1}; goal[0][P_IO]=ST_ACTIVE; goal[0][P_CM]=ST_ACTIVE;
        repeat(100) begin
            tick();
            assert(fdi_pl_state_sts_o[0][P_IO]==ST_L1 && rdi_state_o[0]==ST_L1)
                else $fatal(1,"LSM-15 state request sampled without wake");
        end
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin clk_ack_delay[e][p]=20; wake_delay[e][p]=12; end
        wake_hold[0]='{0,0}; set_goals(ST_ACTIVE);
        bring_up(1,6000); traffic_all(4); finish_good();
    end
    print_coverage("state");
    $display("STATE SUMMARY: %0d cases passed",cases);
    $finish;
end
initial begin #400000000; $fatal(1,"Global state test timeout"); end
endmodule
