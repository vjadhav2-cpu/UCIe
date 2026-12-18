`timescale 1ns/1ps
// Combined link regression: the 41 original integrated cases ported to the
// two-protocol interface, followed by the end-to-end acceptance scenarios
// E2E-01..08 of ADAPTER_TEST_PLAN.md. Run with +SEED=<n>.
module tb_cxl_link;
`define H_TIMEOUT 64
`include "link_harness.svh"
int unsigned seed=1;
flit_t modified;

// Legacy startup sideband sequence: DP AdvCap.Adapter, FinCap.Adapter,
// AdvCap.CXL, FinCap.CXL; UP AdvCap.Adapter, AdvCap.CXL; one Active
// request/response each (6 and 4 messages).
task automatic check_startup_sideband();
    int dp[$],up[$];
    foreach (sb_log[0][i]) if (sb_log[0][i].pkt[4:0]==5'h1b)
        dp.push_back(32'({sb_log[0][i].pkt[23:16],sb_log[0][i].pkt[39:32]}));
    foreach (sb_log[1][i]) if (sb_log[1][i].pkt[4:0]==5'h1b)
        up.push_back(32'({sb_log[1][i].pkt[23:16],sb_log[1][i].pkt[39:32]}));
    assert(dp.size()==4 && dp[0]=='h0100 && dp[1]=='h0200 && dp[2]=='h0101 && dp[3]=='h0201)
        else $fatal(1,"%s: DP capability sequence",case_name);
    assert(up.size()==2 && up[0]=='h0100 && up[1]=='h0101)
        else $fatal(1,"%s: UP capability sequence",case_name);
    assert(sb_tx_count_o[0]==6 && sb_tx_count_o[1]==4)
        else $fatal(1,"%s: sideband counts %0d/%0d",case_name,sb_tx_count_o[0],sb_tx_count_o[1]);
endtask
task automatic legacy_finish();
    wait_drained(); tick(24);
    check_startup_sideband();
    finish_good();
endtask
task automatic legacy_error(input int e,input error_t cause,input bit peer=1);
    expect_error(e,cause,peer);
    pass_case();
endtask
task automatic reset_and_restart();
    rst_n=0;
    for (int e=0;e<2;e++) alteration[e]=0;
    tick(4); rst_n=1;
    snapshot_counters();
    bring_up();
    for (int e=0;e<2;e++) queue_flits(e,P_CM,16);
    wait_drained();
    finish_good();
endtask
function automatic flit_t cm_wire(input int i);
    return reference_format_pid(fix_cm_a[i],PID_CM);
endfunction

// Randomized legal transitions under mixed traffic (E2E-08 / LSM-13 style).
task automatic mixed_round(input int n);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,n+int'(random_word()%8));
endtask

initial begin
    if (!$value$plusargs("SEED=%d",seed)) seed=1;
    rng=seed==0 ? 1 : seed;
    if ($test$plusargs("TRACE")) begin
        $dumpfile("build/cxl_flit_link.vcd"); $dumpvars(0,tb_cxl_link);
    end
    $display("CXL FLIT LINK seed=%0d",seed);
    // ================= original 41 cases (cachemem stream) ======================
    start_case("startup_and_idle"); legacy_finish();
    start_case("single_A_to_B"); queue_flits(0,P_CM,1); legacy_finish();
    start_case("single_B_to_A"); queue_flits(1,P_CM,1); legacy_finish();
    start_case("full_duplex_256_flits");
    queue_flits(0,P_CM,256); queue_flits(1,P_CM,256); wait_drained();
    assert(max_streak[0][P_CM]>=32 && max_streak[1][P_CM]>=32)
        else $fatal(1,"RX could not sustain back-to-back flits");
    legacy_finish();
    start_case("random_gaps_and_TX_stalls");
    for (int e=0;e<2;e++) begin gap_random[e][P_CM]=1; rdi_random[e]=1; end
    queue_flits(0,P_CM,256); queue_flits(1,P_CM,256); wait_drained();
    rdi_random='{0,0}; rdi_tx_allow_i=3; legacy_finish();
    start_case("TX_FIFO_saturation");
    rdi_tx_allow_i=0; stall_left='{100,100};
    queue_flits(0,P_CM,32); queue_flits(1,P_CM,32);
    tick(80);
    assert(tx_full_o[0][P_CM] && tx_full_o[1][P_CM] && fdi_pl_trdy_o[0][P_CM]==0 &&
           fdi_pl_trdy_o[1][P_CM]==0 && acc[0][P_CM]==4 && acc[1][P_CM]==4)
        else $fatal(1,"TX saturation/reservation failed acc=%0d/%0d",acc[0][P_CM],acc[1][P_CM]);
    tick(30); rdi_tx_allow_i=3; legacy_finish();
    for (int b=0;b<4;b++) begin
        start_case($sformatf("RDI_stall_at_beat_%0d",b));
        stall_beat[0]=b; stall_len[0]=8;
        queue_flits(0,P_CM,16); queue_flits(1,P_CM,16); wait_drained();
        assert(stall_done[0]) else $fatal(1,"Target stall not exercised");
        stall_beat[0]=-1; legacy_finish();
    end
    for (int n=1;n<=4;n++) begin
        start_case($sformatf("reset_after_TX_beat_%0d",n-1));
        rdi_tx_allow_i=0; stall_left='{1000,1000};
        queue_flits(0,P_CM,1);
        `WAIT_UNTIL(beats_in[0][P_CM]>=n, 100, "TX beats")
        stall_left='{0,0}; rdi_tx_allow_i=3;
        reset_and_restart();
    end
    for (int n=1;n<=4;n++) begin
        start_case($sformatf("reset_after_RX_beat_%0d",n-1));
        queue_flits(0,P_CM,1);
        `WAIT_UNTIL(rx_beats[1]>=n, 100, "RX beats")
        assert(dlv[0][P_CM]==0) else $fatal(1,"RX reset occurred too late");
        reset_and_restart();
    end
    start_case("PHY_not_ready",0); phy_enable_i=0;
    repeat(30) begin
        tick();
        assert(!all_active(0) && fdi_pl_trdy_o==0 && error_o==0 && rdi_state_o==0)
            else $fatal(1,"PHY_not_ready gating");
    end
    phy_enable_i=3; bring_up(); legacy_finish();
    start_case("receiver_activation_wait",0); rx_hold[1]='{1,1};
    `WAIT_UNTIL(fdi_pl_rx_active_req_o[1]!=0, 400, "rx_active_req")
    repeat(20) begin
        tick();
        assert(fdi_pl_state_sts_o[1][P_IO]!=ST_ACTIVE && fdi_pl_state_sts_o[0][P_IO]!=ST_ACTIVE)
            else $fatal(1,"vLSM Active without receiver activation");
    end
    rx_hold[1]='{0,0}; bring_up(); legacy_finish();

    start_case("CRC0_error"); alteration[0][8*10]=1;
    queue_flits(0,P_CM,1); legacy_error(1,ERR_CRC);
    start_case("CRC1_error"); alteration[0][8*180+3]=1;
    queue_flits(0,P_CM,1); legacy_error(1,ERR_CRC);
    start_case("CRC_field_error"); alteration[0][8*254]=1;
    queue_flits(0,P_CM,1); legacy_error(1,ERR_CRC);
    start_case("reverse_CRC_error"); alteration[1][8*180]=1;
    queue_flits(1,P_CM,1); legacy_error(0,ERR_CRC);
    // Changed expectation: PID 11b is now the ARB/MUX identifier, so a
    // cachemem payload relabelled as an ALMP is a malformed ALMP.
    start_case("unsupported_header"); modified=cm_wire(0);
    modified[7:0]=8'hc0; modified[252*8+:16]=reference_crc(modified[1023:0]);
    alteration[0]=modified ^ cm_wire(0);
    queue_flits(0,P_CM,1); legacy_error(1,ERR_ALMP);
    start_case("unnegotiated_Stack1"); modified=cm_wire(0);
    modified[5]=1; modified[252*8+:16]=reference_crc(modified[1023:0]);
    alteration[0]=modified ^ cm_wire(0);
    queue_flits(0,P_CM,1); legacy_error(1,ERR_HEADER);
    start_case("reserved_header_ignored"); modified=cm_wire(0);
    modified[3:0]=4'hf; modified[15:8]=8'haa;
    modified[252*8+:16]=reference_crc(modified[1023:0]);
    alteration[0]=modified ^ cm_wire(0);
    queue_flits(0,P_CM,1); legacy_finish();
    start_case("reserved_bytes_ignored"); alteration[0][242*8+:80]='1;
    queue_flits(0,P_CM,1); legacy_finish();
    start_case("adapter_NOP_filter"); alteration[0]=cm_wire(0);
    queue_flits(0,P_CM,1);
    `WAIT_UNTIL(nop_count_o[1]==1, 200, "NOP filtered")
    tick(10);
    assert(dlv[0][P_CM]==0 && exp_rx[0][P_CM].size()==1) else $fatal(1,"NOP delivered to protocol");
    void'(exp_rx[0][P_CM].pop_front()); aborted[0][P_CM]++;
    legacy_finish();

    start_case("SB_control_parity",0); sideband_xor_i[0][62]=1;
    legacy_error(1,ERR_SB_PARITY);
    start_case("SB_data_parity",0); sideband_xor_i[0][64]=1;
    legacy_error(1,ERR_SB_PARITY);
    start_case("unsupported_adapter_mode",0); adapter_caps_i[1][2]=0;
    legacy_error(0,ERR_MODE);
    // Changed expectation: CXL.mem removal is a valid CXL.io-only link; the
    // incompatible CXL profile is now the removal of required CXL.io.
    start_case("unsupported_CXL_mode",0); cxl_caps_i[1][1]=0;
    legacy_error(0,ERR_MODE);
    start_case("negotiation_timeout",0); sb_drop_i=1;
    tick(150);
    assert((error_o[0]==ERR_TIMEOUT || error_o[1]==ERR_TIMEOUT) && !all_active(0))
        else $fatal(1,"Missing negotiation timeout");
    pass_case();
    start_case("negotiation_total_deadline",0); sb_allow_i=0;
    for (int c=0;c<160 && error_o==0;c++) begin
        tick(); sb_allow_i=(c%16)==0 ? 2'b11 : 2'b00;
    end
    assert((error_o[0]==ERR_TIMEOUT || error_o[1]==ERR_TIMEOUT) && !all_active(0))
        else $fatal(1,"Progress incorrectly restarted the total negotiation deadline");
    pass_case();
    start_case("unexpected_SB_message");
    inject_sb(1,sb_message(0,8'hff,0,0,0));
    legacy_error(1,ERR_SB_PROTOCOL);
    start_case("unexpected_startup_message",0); sb_allow_i=0;
    tick(16);
    sb_allow_i=3; inject_sb(1,sb_message(0,8'hff,0,0,0));
    legacy_error(1,ERR_SB_PROTOCOL);
    start_case("Stall_refreshes_timeout",0); sb_allow_i=0;
    tick(16);
    repeat(10) begin
        sb_inject_packet_i[0]=sb_message(1,1,0,16'hffff,0);
        sb_inject_packet_i[1]=sb_inject_packet_i[0]; sb_inject_valid_i=3;
        tick(); sb_inject_valid_i=0;
        tick(9);
        assert(error_o==0 && !all_active(0)) else $fatal(1,"Stall did not refresh timeout");
    end
    sb_allow_i=3; bring_up();
    wait_drained(); tick(24); finish_good();   // Stall packets are injected, not counted
    start_case("reset_during_negotiation",0);
    tick(20); reset_and_restart();
    start_case("PHY_loss_is_sticky"); phy_enable_i[1]=0;
    legacy_error(1,ERR_PHY);
    start_case("FDI_source_midflit_bubble");
    bubble[0][P_CM]=1; queue_flits(0,P_CM,1);
    legacy_error(0,ERR_FRAME);

    // ================= end-to-end acceptance (E2E) ================================
    begin : e2e01
        adapter_caps_t ra,rb,rf;
        start_case("E2E-01_full_bringup_both_protocols");
        ra=ref_advertise(adapter_caps_i[0],1); rb=ref_advertise(adapter_caps_i[1],0);
        rf=ref_fincap_adapter(ra,rb);
        assert(fin_adapter_o[0]==ref_pack(rf) && fin_adapter_o[1]==ref_pack(rf) &&
               ref_profile_ok(rf,fin_cxl_o[0]) &&
               fin_cxl_o[0]==ref_fincap_cxl(ref_advertise_cxl(cxl_caps_i[0]),ref_advertise_cxl(cxl_caps_i[1])) &&
               fin_cxl_o[1]==fin_cxl_o[0])
            else $fatal(1,"E2E-01 configuration %h %h %h",fin_adapter_o[0],fin_adapter_o[1],fin_cxl_o[0]);
        for (int d=0;d<2;d++) for (int t=1;t<=2;t++)
            assert(count_almp(d,1,ST_ACTIVE,t[3:0])==1 && count_almp(d,0,ST_ACTIVE,t[3:0])==1)
                else $fatal(1,"E2E-01 ALMP handshake dir %0d vLSM %0d",d,t);
        assert(almp_log[0][0].cyc<almp_log[1][0].cyc) else $fatal(1,"E2E-01 UP sent the first ALMP");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,64);
        finish_good();
    end
    begin : e2e02
        logic [63:0] adv[2];
        start_case("E2E-02_asymmetric_capabilities",0);
        adapter_caps_i[0]='1; adapter_caps_i[0][11]=0;           // peer extras
        cxl_caps_i[0]=64'h1e; cxl_caps_i[1]=64'h12;               // A io+mem+cache, B io only
        bring_up(0);
        tick(40);
        foreach (sb_log[0][i]) if (sb_log[0][i].pkt[4:0]==5'h1b && sb_log[0][i].pkt[23:16]==1 &&
                                   sb_log[0][i].pkt[39:32]==0) adv[0]=sb_log[0][i].pkt[127:64];
        assert(adv[0]==ref_pack(ref_advertise(adapter_caps_i[0],1)))
            else $fatal(1,"E2E-02 advertised unimplemented capabilities %h",adv[0]);
        assert(fin_cxl_o[0]==64'h12 && fin_cxl_o[1]==64'h12 &&
               fin_cxl_o[0]==ref_fincap_cxl(ref_advertise_cxl(cxl_caps_i[0]),ref_advertise_cxl(cxl_caps_i[1])))
            else $fatal(1,"E2E-02 CXL resolution %h",fin_cxl_o[0]);
        assert(fdi_pl_protocol_vld_o[0][P_CM]==0 && fdi_pl_protocol_vld_o[1][P_CM]==0 &&
               fdi_pl_state_sts_o[0][P_CM]==ST_RESET && fdi_pl_state_sts_o[1][P_CM]==ST_RESET)
            else $fatal(1,"E2E-02 cachemem activated without negotiation");
        queue_flits(0,P_IO,32); queue_flits(1,P_IO,32);
        finish_good(0);
    end
    begin : e2e03
        logic [63:0] fa,fc;
        int sb_caps;
        start_case("E2E-03_retrain_resume");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,16);
        wait_drained();
        fa=fin_adapter_o[0]; fc=fin_cxl_o[0]; sb_caps=sb_log[0].size();
        adapter_caps_i[1][2]=0;                                   // no effect without Reset
        retrain_req_i[1]=1; tick(); retrain_req_i[1]=0;
        `WAIT_UNTIL(adapter_state_o[0]==ST_RETRAIN, 200, "Retrain entry")
        `WAIT_UNTIL(adapter_state_o[0]==ST_ACTIVE && adapter_state_o[1]==ST_ACTIVE, 400, "Retrain exit")
        assert(fin_adapter_o[0]==fa && fin_cxl_o[0]==fc && negotiated_o==2'b11 && all_active())
            else $fatal(1,"E2E-03 mode changed across Retrain");
        for (int i=sb_caps;i<sb_log[0].size();i++)
            assert(sb_log[0][i].pkt[4:0]!=5'h1b) else $fatal(1,"E2E-03 renegotiated without Reset");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,64);
        finish_good();
    end
    begin : e2e04
        start_case("E2E-04_linkreset_new_profile");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,8);
        wait_drained();
        clear_seen(); goal[0][P_IO]=ST_LINKRESET;
        `WAIT_UNTIL(adapter_state_o[0]==ST_LINKRESET && seen_a[1][ST_LINKRESET], 400, "LinkReset")
        tick(10);
        cxl_caps_i[1]=64'h12;                                    // B now CXL.io only
        goal[0][P_IO]=ST_ACTIVE;
        `WAIT_UNTIL(negotiated_o==2'b11 && fdi_pl_state_sts_o[0][P_IO]==ST_ACTIVE &&
                    fdi_pl_state_sts_o[1][P_IO]==ST_ACTIVE, 2000, "fresh negotiation")
        tick(40);
        assert(fin_cxl_o[0]==64'h12 && fin_cxl_o[1]==64'h12 && fdi_pl_state_sts_o[0][P_CM]==ST_RESET)
            else $fatal(1,"E2E-04 new profile not applied %h",fin_cxl_o[0]);
        queue_flits(0,P_IO,32); queue_flits(1,P_IO,32);
        finish_good(0);
    end
    begin : e2e05
        start_case("E2E-05_integrity_error_recovery");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,32);
        `WAIT_UNTIL(dlv[0][P_CM]>=4, 2000, "traffic before error")
        modified=0; modified[8*300]=1;
        set_alteration(0,modified);                               // corrupt A->B flits
        `WAIT_UNTIL(error_o[1]!=0, 400, "CRC error")
        set_alteration(0,0);
        assert(error_o[1]==ERR_CRC) else $fatal(1,"E2E-05 cause %0d",error_o[1]);
        `WAIT_UNTIL(error_o[0]==ERR_REMOTE, 200, "peer LinkError")
        tick(20);
        reconcile(1);
        error_clear_i=3; tick(); error_clear_i=0;
        `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
        bring_up(1,4000);
        assert(error_o==0 && first_error_o[1]==ERR_CRC && first_error_o[0]==ERR_REMOTE)
            else $fatal(1,"E2E-05 error log after clear");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,32);
        finish_good();
    end
    begin : e2e06
        start_case("E2E-06_power_states_mixed_traffic");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin queue_flits(e,p,24); goal[e][p]=ST_L1; end
        `WAIT_UNTIL(adapter_state_o[0]==ST_L1 && adapter_state_o[1]==ST_L1 &&
                    rdi_state_o[0]==ST_L1 && rdi_state_o[1]==ST_L1, 6000, "L1 entry")
        assert(drained()) else $fatal(1,"E2E-06 entered L1 with pending work");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;  // simultaneous wake
        bring_up(1,4000);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,24);
        finish_good();
    end
    begin : e2e07
        start_case("E2E-07_incompatible_with_early_sources",0);
        adapter_caps_i[1][2]=0;
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,4);
        expect_error(0,ERR_MODE);
        assert(!saw_trdy && acc[0][0]+acc[0][1]+acc[1][0]+acc[1][1]==0 && wire_valid_o==0)
            else $fatal(1,"E2E-07 traffic accepted before eligibility");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) src_q[e][p].delete();
        pass_case();
    end
    begin : e2e08
        automatic int n_rt=0,n_pm=0,n_lr=0,n_dis=0;
        start_case("E2E-08_seeded_mixed_traffic_and_transitions");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) gap_random[e][p]=1;
        for (int it=0;it<20;it++) begin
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
                    `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g], 1000, "destructive state")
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
            assert(acc[e][p]>=256) else $fatal(1,"E2E-08 volume %0d/%0d only %0d",e,p,acc[e][p]);
        finish_good();
        $display("  transitions: retrain=%0d pm=%0d linkreset=%0d disabled=%0d",n_rt,n_pm,n_lr,n_dis);
    end
    print_coverage("link");
    $display("LINK SUMMARY: %0d cases passed, seed=%0d",cases,seed);
    $finish;
end
initial begin #200000000; $fatal(1,"Global CXL test timeout"); end
endmodule
