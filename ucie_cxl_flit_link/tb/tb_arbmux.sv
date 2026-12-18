`timescale 1ns/1ps
// CXL ARB/MUX arbitration and demultiplexing suite: ARB-01..ARB-11.
// Arbitration contract (see ucie_adapter_datapath): pending ALMP first; CXL.io
// and cachemem by weighted round robin when both are eligible (weight 0 acts
// as 1, the turn passes after weight[turn] consecutive grants); a single
// eligible stream is granted without changing the turn. Every grant is
// checked against an independent model of that contract, and the service
// bound (a continuously eligible stream waits at most weight[other] data
// flits) is measured.
module tb_arbmux;
`include "link_harness.svh"
typedef struct {int cyc; int sel; bit eio,ecm,almp;} g_t;
g_t gq[2][$];
always @(posedge clk) if (rst_n) begin
    if (dut.gen_endpoint[0].u_data.grant) begin
        g_t g; g.cyc=cycle; g.sel=int'(dut.gen_endpoint[0].u_data.sel);
        g.eio=dut.gen_endpoint[0].u_data.elig_io; g.ecm=dut.gen_endpoint[0].u_data.elig_cm;
        g.almp=dut.gen_endpoint[0].u_data.almp_tx_valid_i; gq[0].push_back(g);
    end
    if (dut.gen_endpoint[1].u_data.grant) begin
        g_t g; g.cyc=cycle; g.sel=int'(dut.gen_endpoint[1].u_data.sel);
        g.eio=dut.gen_endpoint[1].u_data.elig_io; g.ecm=dut.gen_endpoint[1].u_data.elig_cm;
        g.almp=dut.gen_endpoint[1].u_data.almp_tx_valid_i; gq[1].push_back(g);
    end
end
int n_both[2],max_wait[2][2];

// Independent replay of the arbitration contract over every recorded grant.
task automatic check_policy(input int e);
    int turn=0,run=0,w[2],streak_other[2];
    w[0]=arb_weight_i[e][0]==0 ? 1 : int'(arb_weight_i[e][0]);
    w[1]=arb_weight_i[e][1]==0 ? 1 : int'(arb_weight_i[e][1]);
    n_both[e]=0; max_wait[e]='{0,0}; streak_other='{0,0};
    foreach (gq[e][i]) begin
        g_t g=gq[e][i];
        int want;
        if (g.almp) want=2;
        else if (g.eio && g.ecm) begin
            want=turn; n_both[e]++;
            run++;
            if (run>=w[turn]) begin turn=1-turn; run=0; end
        end else want=g.eio ? 0 : 1;
        assert(g.sel==want) else $fatal(1,"%s: grant %0d at %0d chose %0d, contract %0d (io=%0b cm=%0b almp=%0b)",
            case_name,i,g.cyc,g.sel,want,g.eio,g.ecm,g.almp);
        // service bound: grants to the other stream while this one was eligible
        for (int p=0;p<2;p++) begin
            bit elig=p==0 ? g.eio : g.ecm;
            if (elig && g.sel==1-p) begin
                streak_other[p]++;
                if (streak_other[p]>max_wait[e][p]) max_wait[e][p]=streak_other[p];
            end else if (g.sel==p) streak_other[p]=0;
        end
    end
    for (int p=0;p<2;p++)
        assert(max_wait[e][p]<=w[1-p]) else $fatal(1,"%s: stream %0d waited %0d flits > bound %0d",
            case_name,p,max_wait[e][p],w[1-p]);
endtask
task automatic arb_case(input string name);
    start_case(name);
    gq[0].delete(); gq[1].delete();
endtask
task automatic finish_arb(input bit with_cm=1);
    wait_drained();
    check_policy(0); check_policy(1);
    finish_good(with_cm);
endtask
function automatic int grants(input int e,input int p);
    int n=0;
    foreach (gq[e][i]) if (gq[e][i].sel==p) n++;
    return n;
endfunction
task automatic inject_expect(input int rx,input int p,input fl_t f);
    // A flit injected at receiver rx is accounted as stream (1-rx, p).
    exp_rx[1-rx][p].push_back(reference_protocol_pid(f,pid_of(p))); acc[1-rx][p]++;
    inject_mb(rx,reference_format_pid(f,pid_of(p)));
endtask

initial begin
    rng=32'hab12;
    // ---------------- ARB-01 / ARB-02 single protocol --------------------------
    for (int p=0;p<2;p++) for (int d=0;d<2;d++) begin
        int bit4;
        static string pn[2]='{"io","cachemem"};
        arb_case($sformatf("ARB-0%0d_%s_only_dir%0d",p+1,pn[p],d));
        queue_flits(d,p,256);
        bit4=0;
        for (int i=0;i<256;i++) begin automatic fl_t f=fixture(d,p,i); bit4+=int'(f[4]); end
        wait_drained();
        assert(dlv[d][1-p]==0 && grants(d,1-p)==0 && delivered_count_o[1-d][1-p]==0)
            else $fatal(1,"ARB-01/02 cross delivery");
        finish_arb();
        if (p==0) $display("  CXL.io fixtures with DLLP payload bit set: %0d/256 (preserved)",bit4);
    end
    // ---------------- ARB-03 / ARB-04 weights ------------------------------------
    begin
        static int wl[8][2]='{'{1,1},'{2,1},'{1,3},'{4,4},'{0,0},'{15,1},'{0,5},'{7,2}};
        foreach (wl[k]) begin
            int ei,ec,gi,gc;
            arb_case($sformatf("ARB-0%0d_weights_%0d_%0d",k==0?3:4,wl[k][0],wl[k][1]));
            for (int e=0;e<2;e++) begin arb_weight_i[e][0]=4'(wl[k][0]); arb_weight_i[e][1]=4'(wl[k][1]); end
            for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,96);
            wait_drained();
            ei=wl[k][0]==0 ? 1 : wl[k][0]; ec=wl[k][1]==0 ? 1 : wl[k][1];
            // grant ratio while both were eligible
            gi=0; gc=0;
            foreach (gq[0][i]) if (gq[0][i].eio && gq[0][i].ecm && !gq[0][i].almp) begin
                if (gq[0][i].sel==0) gi++; else gc++;
            end
            assert(gi*ec-gc*ei<=ei*ec && gc*ei-gi*ec<=ei*ec)
                else $fatal(1,"ARB-04 ratio io %0d cm %0d for weights %0d:%0d",gi,gc,ei,ec);
            finish_arb();
            $display("  both-eligible grants io=%0d cm=%0d  max wait io=%0d cm=%0d flits",
                gi,gc,max_wait[0][0],max_wait[0][1]);
        end
    end
    // ---------------- ARB-05 sparse vs saturated ----------------------------------
    for (int sparse=0;sparse<2;sparse++) begin
        arb_case($sformatf("ARB-05_sparse_%s_saturated_%s",sparse!=0?"cm":"io",sparse!=0?"io":"cm"));
        arb_weight_i[0]='{4'd3,4'd3};
        queue_flits(0,1-sparse,200);
        repeat(20) begin queue_flits(0,sparse,1); tick(37); end
        finish_arb();
        assert(grants(0,sparse)==20 && max_wait[0][sparse]<=3) else $fatal(1,"ARB-05 sparse service");
    end
    // ---------------- ARB-06 RDI stall at each beat of each protocol --------------
    for (int p=0;p<2;p++) for (int b=0;b<4;b++) begin
        arb_case($sformatf("ARB-06_stall_%s_beat_%0d",p!=0?"cm":"io",b));
        for (int e=0;e<2;e++) for (int q=0;q<2;q++) queue_flits(e,q,24);
        `WAIT_UNTIL(dut.tx_valid[0] && w_idx[0]==b && dut.gen_endpoint[0].u_data.cur_owner==p[1:0], 600, "beat")
        stall_left[0]=9;
        tick(4);
        assert(dut.gen_endpoint[0].u_data.cur_owner==p[1:0] && dut.tx_valid[0]) else $fatal(1,"ARB-06 owner changed");
        finish_arb();
    end
    // ---------------- ARB-07 receive identifiers ----------------------------------
    begin
        fl_t f;
        int n0,a0;
        arb_case("ARB-07_rx_io_cm_nop_almp");
        tick(20);
        inject_expect(1,P_IO,fixture(0,P_IO,200)); tick(2);
        inject_expect(1,P_CM,fixture(0,P_CM,201)); tick(2);
        n0=nop_count_o[1]; inject_mb(1,reference_format_pid(0,PID_NOP)); tick(4);
        assert(nop_count_o[1]==n0+1) else $fatal(1,"ARB-07 NOP not filtered");
        a0=almp_log[1].size();
        inject_mb(1,ref_almp_flit(1,ST_ACTIVE,4'h1));    // repeated Request{Active}: answered
        `WAIT_UNTIL(almp_log[1].size()>a0, 60, "Status{Active} answer")
        assert(almp_log[1][a0].req==0 && almp_log[1][a0].st==ST_ACTIVE && almp_log[1][a0].tgt==1)
            else $fatal(1,"ARB-07 ALMP answer");
        queue_flits(0,P_IO,4); queue_flits(0,P_CM,4);
        finish_arb();
        begin
            typedef struct {string name; fl_t f; error_t cause; bit io_only;} bad_t;
            bad_t v[$];
            f=reference_format_pid(fixture(0,P_CM,3),PID_CM);
            v.push_back('{"cachemem_unnegotiated",f,ERR_HEADER,1});
            f=reference_format_pid(fixture(0,P_IO,3),PID_IO); f[5]=1;
            f[252*8+:16]=reference_crc(f[1023:0]);
            v.push_back('{"stack1_io",f,ERR_HEADER,0});
            v.push_back('{"almp_target_3",ref_almp_flit(1,ST_ACTIVE,4'h3),ERR_ALMP,0});
            v.push_back('{"almp_target_cm_unnegotiated",ref_almp_flit(1,ST_ACTIVE,4'h2),ERR_ALMP,1});
            f=ref_almp_flit(0,ST_ACTIVE,4'h1); f[3*8+:8]=8'h01;  // L0p ALMP: not negotiated
            f[252*8+:16]=reference_crc(f[1023:0]);
            v.push_back('{"almp_L0p_message",f,ERR_ALMP,0});
            v.push_back('{"almp_unsolicited_PM_status",ref_almp_flit(0,ST_L1,4'h1),ERR_ALMP,0});
            v.push_back('{"almp_invalid_request_state",ref_almp_flit(1,4'h6,4'h1),ERR_ALMP,0});
            foreach (v[i]) begin
                start_case($sformatf("ARB-07_rx_%s",v[i].name),0);
                if (v[i].io_only) cxl_caps_i[0]=64'h12;
                bring_up(!v[i].io_only);
                tick(10);
                inject_mb(1,v[i].f);
                expect_error(1,v[i].cause);
                assert(dlv[0][0]+dlv[0][1]==0) else $fatal(1,"ARB-07 invalid flit delivered");
                pass_case();
            end
        end
    end
    // ---------------- ARB-08 per-interface eligibility ----------------------------
    begin
        start_case("ARB-08_cachemem_held_below_Active",0);
        rx_hold[1][P_CM]=1;
        bring_up(0);
        gq[0].delete(); gq[1].delete();
        queue_flits(0,P_IO,32); queue_flits(0,P_CM,8); queue_flits(1,P_IO,32);
        `WAIT_UNTIL(dlv[0][P_IO]==32 && dlv[1][P_IO]==32, 4000, "io traffic")
        assert(acc[0][P_CM]==0 && fdi_pl_state_sts_o[0][P_CM]!=ST_ACTIVE) else $fatal(1,"ARB-08 cm accepted");
        rx_hold[1][P_CM]=0;
        finish_arb();
        for (int q=0;q<2;q++) begin
            arb_case($sformatf("ARB-08_%s_alone_in_L1_while_other_runs",q!=0?"cm":"io"));
            goal[0][q]=ST_L1; goal[1][q]=ST_L1;
            `WAIT_UNTIL(fdi_pl_state_sts_o[0][q]==ST_L1 && fdi_pl_state_sts_o[1][q]==ST_L1, 4000, "single vLSM L1")
            queue_flits(0,1-q,48); queue_flits(1,1-q,48);
            `WAIT_UNTIL(dlv[0][1-q]>=24, 4000, "other protocol traffic")
            assert(adapter_state_o==8'h11 && fdi_pl_state_sts_o[0][q]==ST_L1) else $fatal(1,"ARB-08 adapter left Active");
            goal[0][q]=ST_ACTIVE; goal[1][q]=ST_ACTIVE;
            queue_flits(0,q,8); queue_flits(1,q,8);
            finish_arb();
        end
    end
    // ---------------- ARB-09 saturated random stress ------------------------------
    begin
        arb_case("ARB-09_saturated_random_stalls");
        for (int e=0;e<2;e++) begin
            rdi_random[e]=1; arb_weight_i[e][0]=4'(1+random_word()%4); arb_weight_i[e][1]=4'(1+random_word()%4);
            for (int p=0;p<2;p++) gap_random[e][p]=1;
        end
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,512);
        wait_drained(200000);
        rdi_random='{0,0}; rdi_tx_allow_i=3;
        finish_arb();
    end
    // ---------------- ARB-10 ALMP while data queues are full ----------------------
    begin
        int first_after;
        arb_case("ARB-10_ALMP_bypasses_full_data_queue");
        goal[0][P_CM]=ST_L1; goal[1][P_CM]=ST_L1;
        `WAIT_UNTIL(fdi_pl_state_sts_o[0][P_CM]==ST_L1 && fdi_pl_state_sts_o[1][P_CM]==ST_L1, 4000, "cm L1")
        rdi_tx_allow_i[0]=0; stall_left[0]=200;
        queue_flits(0,P_IO,16);
        `WAIT_UNTIL(tx_full_o[0][P_IO], 400, "io queue full")
        gq[0].delete();
        goal[0][P_CM]=ST_ACTIVE; goal[1][P_CM]=ST_ACTIVE;   // needs Request{Active} ALMPs
        tick(60); stall_left[0]=0; rdi_tx_allow_i[0]=1;
        `WAIT_UNTIL(fdi_pl_state_sts_o[0][P_CM]==ST_ACTIVE && fdi_pl_state_sts_o[1][P_CM]==ST_ACTIVE, 2000,
                    "cm Active with full io queue")
        first_after=-1;
        foreach (gq[0][i]) if (gq[0][i].sel==2) begin first_after=i; break; end
        assert(first_after>=0 && first_after<=1) else $fatal(1,"ARB-10 ALMP waited behind data (%0d)",first_after);
        queue_flits(0,P_CM,4);
        wait_drained(); finish_good();
    end
    // ---------------- ARB-11 abrupt transition during a granted flit --------------
    for (int p=0;p<2;p++) for (int b=0;b<4;b++) begin
        int rp;
        arb_case($sformatf("ARB-11_linkerror_%s_beat_%0d",p!=0?"cm":"io",b));
        for (int e=0;e<2;e++) for (int q=0;q<2;q++) queue_flits(e,q,24);
        `WAIT_UNTIL(dut.tx_valid[0] && w_idx[0]==b && dut.gen_endpoint[0].u_data.cur_owner==p[1:0], 600, "beat")
        rp=rx_partial_count_o[1];
        stall_left[0]=10;                           // hold the flit at beat b
        fdi_lp_linkerror_i[0][P_IO]=1; tick(); fdi_lp_linkerror_i=0;
        expect_error(0,ERR_DIRECTED);
        assert(b==0 || rx_partial_count_o[1]==rp+1) else $fatal(1,"ARB-11 receiver partial not discarded");
        reconcile(1);
        error_clear_i=3; tick(); error_clear_i=0;
        `WAIT_UNTIL(error_o==0, T_LERR+600, "LinkError exit")
        bring_up(1,4000);
        gq[0].delete(); gq[1].delete();
        for (int e=0;e<2;e++) for (int q=0;q<2;q++) queue_flits(e,q,8);
        finish_arb();
    end
    print_coverage("arbmux");
    $display("ARBMUX SUMMARY: %0d cases passed",cases);
    $finish;
end
initial begin #400000000; $fatal(1,"Global arbmux test timeout"); end
endmodule
