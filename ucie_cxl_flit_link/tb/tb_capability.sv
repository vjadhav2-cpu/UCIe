`timescale 1ns/1ps
// Capability negotiation suite: CAP-01..CAP-16 of ADAPTER_TEST_PLAN.md.
// Both formats are advertised (bits 2:1); 256B is preferred when common.
// The normal peer is the other RTL adapter. For field-level and malformed
// cases a sideband peer BFM replaces it: the real peer's sideband output is
// dropped and the BFM injects checked messages at the endpoint under test.
// Expected outcomes come from reference_pkg (independent resolver), never from
// the DUT's resolve functions.
module tb_capability;
`include "link_harness.svh"
localparam logic [63:0] UP_BASE=64'h400086, DP_BASE=64'h200086;
int sb_rd[2];
int n_accept=0,n_reject=0;

task automatic sb_restart();
    sb_rd[0]=0; sb_rd[1]=0;
endtask
task automatic next_sb(input int e,output logic [127:0] pkt,input int bound=400);
    `WAIT_UNTIL(sb_log[e].size()>sb_rd[e] || error_o!=0, bound, "sideband message")
    assert(sb_log[e].size()>sb_rd[e]) else $fatal(1,"%s: error %0d/%0d instead of a message",
        case_name,error_o[0],error_o[1]);
    pkt=sb_log[e][sb_rd[e]].pkt; sb_rd[e]++;
endtask
// Next message from e must be exactly the reference encoding of (code,sub).
task automatic expect_msg(input int e,input bit wd,input logic [7:0] code,sub,
                          output logic [63:0] data);
    logic [127:0] pkt;
    next_sb(e,pkt);
    assert(pkt[63:0]==ref_sb_packet(wd,code,sub,0,pkt[127:64])[63:0])
        else $fatal(1,"%s: message from %0d %h expected code %0h sub %0h",case_name,e,pkt[63:0],code,sub);
    data=pkt[127:64];
endtask
function automatic logic [127:0] adv_a(input logic [63:0] d); return ref_sb_packet(1,1,0,0,d); endfunction
function automatic logic [127:0] fin_a(input logic [63:0] d); return ref_sb_packet(1,2,0,0,d); endfunction
function automatic logic [127:0] adv_c(input logic [63:0] d); return ref_sb_packet(1,1,1,0,d); endfunction
function automatic logic [127:0] fin_c(input logic [63:0] d); return ref_sb_packet(1,2,1,0,d); endfunction
function automatic logic [127:0] lm(input logic [7:0] code,sub); return ref_sb_packet(0,code,sub,0,0); endfunction
function automatic logic [63:0] ref_fin_word(input logic [63:0] dp_adv,up_adv);
    return ref_pack(ref_fincap_adapter(ref_unpack(dp_adv),ref_unpack(up_adv)));
endfunction
task automatic no_progress(input int cycles);
    repeat(cycles) begin
        tick();
        assert(negotiated_o==0 && fdi_pl_trdy_o==0 && !saw_trdy && wire_valid_o==0)
            else $fatal(1,"%s: premature progress",case_name);
    end
endtask
task automatic expect_fail(input int e,input error_t cause);
    expect_error(e,cause,1);
    assert(!saw_trdy) else $fatal(1,"%s: ordinary traffic enabled before failure",case_name);
    n_reject++;
endtask

// ---- DP under test, peer UP BFM ----------------------------------------------
// Steps the DP through the exchange; returns after the DP's FinCap.Adapter
// (or its failure). full=1 continues through Active entry.
task automatic dp_with_up_bfm(input logic [63:0] up_adv,input logic [63:0] up_cxl,input bit full,
                              output bit accepted);
    logic [63:0] d,dp_adv,dp_cxl,want;
    adapter_caps_t rf;
    bit ok;
    sb_drop_i[1]=1;
    expect_msg(0,1,1,0,dp_adv);
    assert(dp_adv==ref_pack(ref_advertise(adapter_caps_i[0],1)))
        else $fatal(1,"%s: DP advertisement %h",case_name,dp_adv);
    inject_sb(0,adv_a(up_adv));
    rf=ref_fincap_adapter(ref_unpack(dp_adv),ref_unpack(up_adv));
    ok=ref_adv_acceptable(ref_unpack(up_adv),0) && ref_profile_ok(rf,64'h16);
    accepted=ok;
    if (!ok) begin expect_fail(0,ERR_MODE); return; end
    expect_msg(0,1,2,0,d);
    assert(d==ref_pack(rf) && !d[5] && !d[8] && (d[2] || d[1]) && d[7])
        else $fatal(1,"%s: FinCap.Adapter %h expected %h",case_name,d,ref_pack(rf));
    n_accept++;
    if (!full) return;
    expect_msg(0,1,1,1,dp_cxl);
    assert(dp_cxl==ref_advertise_cxl(cxl_caps_i[0])) else $fatal(1,"%s: AdvCap.CXL %h",case_name,dp_cxl);
    inject_sb(0,adv_c(up_cxl));
    want=ref_fincap_cxl(dp_cxl,up_cxl);
    if (ref_protocol(rf,want)!=PROT_CXL) begin accepted=0; expect_fail(0,ERR_MODE); return; end
    expect_msg(0,1,2,1,d);
    assert(d==want) else $fatal(1,"%s: FinCap.CXL %h expected %h",case_name,d,want);
    expect_msg(0,0,3,1,d);                       // Adapter Req.Active
    inject_sb(0,lm(3,1));
    expect_msg(0,0,4,1,d);                       // Rsp.Active
    inject_sb(0,lm(4,1));
endtask

// ---- UP under test, peer DP BFM ----------------------------------------------
task automatic up_adv_exchange(input logic [63:0] dp_adv,output logic [63:0] up_adv);
    sb_drop_i[0]=1;
    `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI Active")
    tick(2);
    no_progress(20);                              // UP waits for the DP's message
    assert(sb_log[1].size()==0) else $fatal(1,"%s: UP advertised first",case_name);
    inject_sb(1,adv_a(dp_adv));
    expect_msg(1,1,1,0,up_adv);
    assert(up_adv==ref_pack(ref_advertise(adapter_caps_i[1],0)))
        else $fatal(1,"%s: UP advertisement %h",case_name,up_adv);
endtask

initial begin
    rng=32'h5eed;
    // ---------------- CAP-01 symmetric target profile -------------------------
    begin
        logic [63:0] dp_adv,up_adv,dp_fin,dp_cxl,up_cxl,cxl_fin;
        start_case("CAP-01_target_profile"); sb_restart();
        expect_msg(0,1,1,0,dp_adv); expect_msg(1,1,1,0,up_adv);
        expect_msg(0,1,2,0,dp_fin); expect_msg(0,1,1,1,dp_cxl);
        expect_msg(1,1,1,1,up_cxl); expect_msg(0,1,2,1,cxl_fin);
        assert(sb_log[1][0].cyc>sb_log[0][0].cyc) else $fatal(1,"UP advertised before DP");
        assert(dp_adv==ref_pack(ref_advertise(ADAPTER_CAPS,1)) &&
               up_adv==ref_pack(ref_advertise(ADAPTER_CAPS,0)) &&
               dp_fin==ref_fin_word(dp_adv,up_adv) &&
               cxl_fin==ref_fincap_cxl(dp_cxl,up_cxl) &&
               ref_format(ref_unpack(dp_fin),cxl_fin)==FMT4_CXL256 &&
               ref_profile_ok(ref_unpack(dp_fin),cxl_fin) && !dp_fin[5] &&
               fin_adapter_o[0]==dp_fin && fin_adapter_o[1]==dp_fin &&
               fin_cxl_o[0]==cxl_fin && fin_cxl_o[1]==cxl_fin)
            else $fatal(1,"CAP-01 resolution");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,16);
        finish_good();
    end
    // ---------------- CAP-02 UP early, DP late ---------------------------------
    start_case("CAP-02_DP_sideband_late",0); sb_allow_i[0]=0;
    `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI")
    no_progress(120);
    assert(sb_log[1].size()==0) else $fatal(1,"CAP-02 UP did not wait for the DP");
    sb_allow_i[0]=1; bring_up();
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,4);
    finish_good();
    start_case("CAP-02_DP_PHY_late",0); phy_enable_i[0]=0;
    repeat(60) begin
        tick();
        assert(rdi_state_o==0 && sb_log[1].size()==0 && negotiated_o==0) else $fatal(1,"CAP-02 early UP");
    end
    phy_enable_i[0]=1; bring_up(); finish_good();
    // ---------------- CAP-03 / CAP-07 peer extras, DP under test ----------------
    begin
        typedef struct {string name; logic [63:0] adv;} v_t;
        v_t v[$];
        bit acc_ok;
        v.push_back('{"retry",UP_BASE|64'h20});
        v.push_back('{"raw",UP_BASE|64'h1});
        v.push_back('{"256B_only",UP_BASE&~64'h2});
        v.push_back('{"pcie_flit",UP_BASE|64'h8});
        v.push_back('{"streaming",UP_BASE|64'h10});
        v.push_back('{"fmt5",UP_BASE|64'h200});
        v.push_back('{"fmt6",UP_BASE|64'h400});
        v.push_back('{"fmt5_without_cxl256",(UP_BASE&~64'h4)|64'h200});
        v.push_back('{"retimer",UP_BASE|64'h800});
        v.push_back('{"stack1_only",(UP_BASE&~64'h80)|64'h100});
        v.push_back('{"stack0_stack1",UP_BASE|64'h100});
        v.push_back('{"multi_both_stacks",UP_BASE|64'h140});
        v.push_back('{"multi_one_stack",UP_BASE|64'h40});
        v.push_back('{"all_extras",UP_BASE|64'h77b});
        v.push_back('{"wrong_role_dp",(UP_BASE&~(64'h1<<22))|(64'h1<<21)});
        v.push_back('{"no_role",UP_BASE&~(64'h1<<22)});
        v.push_back('{"streaming_only",64'h400090});
        v.push_back('{"68B_only",UP_BASE&~64'h4});
        v.push_back('{"no_cxl_flit_mode",UP_BASE&~64'h6});
        v.push_back('{"pcie256_without_cxl256",(UP_BASE&~64'h4)|64'h8});
        v.push_back('{"credits_field",UP_BASE|(64'h1ff<<12)});
        foreach (v[i]) begin
            start_case($sformatf("CAP-07_DP_rx_%s",v[i].name),0); sb_restart();
            dp_with_up_bfm(v[i].adv,64'h16,i==0,acc_ok);
            if (i==0) begin                           // CAP-03: retry offered, stays disabled
                bring_up();
                assert(!fin_adapter_o[0][5] && !fin_adapter_o[1][5]) else $fatal(1,"CAP-03 retry enabled");
                for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,8);
                finish_good(); $display("  CAP-03 retry advertised by peer: resolved retry=0");
            end else pass_case(acc_ok ? "accepted" : "rejected ERR_MODE");
        end
    end
    // UP under test receiving DP extras: validity only, then FinCap checked.
    begin
        typedef struct {string name; logic [63:0] adv;} v_t;
        v_t v[$];
        logic [63:0] up_adv,d;
        v.push_back('{"retry",DP_BASE|64'h20});
        v.push_back('{"all_extras",DP_BASE|64'h77b});
        v.push_back('{"retimer",DP_BASE|64'h800});
        v.push_back('{"wrong_role_up",(DP_BASE&~(64'h1<<21))|(64'h1<<22)});
        v.push_back('{"multi_one_stack",DP_BASE|64'h40});
        foreach (v[i]) begin
            start_case($sformatf("CAP-07_UP_rx_%s",v[i].name),0); sb_restart();
            if (!ref_adv_acceptable(ref_unpack(v[i].adv),1)) begin
                sb_drop_i[0]=1;
                `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI Active")
                tick(2); inject_sb(1,adv_a(v[i].adv));
                expect_fail(1,ERR_MODE);
                pass_case("rejected ERR_MODE");
            end else begin
                up_adv_exchange(v[i].adv,up_adv);
                inject_sb(1,fin_a(ref_fin_word(v[i].adv,up_adv)));
                inject_sb(1,adv_c(64'h16));
                expect_msg(1,1,1,1,d);
                assert(fin_adapter_o[1]==ref_fin_word(v[i].adv,up_adv)) else $fatal(1,"UP fin capture");
                n_accept++; pass_case("accepted");
            end
        end
    end
    // ---------------- CAP-04 CXL 256B removed -----------------------------------
    for (int e=0;e<2;e++) begin
        start_case($sformatf("CAP-04_no_CXL256_at_%s_falls_back_to_68B",e!=0 ? "UP":"DP"),0);
        adapter_caps_i[e][2]=0;
        bring_up();
        assert(is68(0) && is68(1) && fin_adapter_o[0]==64'h200082 && fin_adapter_o[1]==64'h200082)
            else $fatal(1,"CAP-04 Format 2 not selected");
        for (int x=0;x<2;x++) for (int p=0;p<2;p++) queue_flits(x,p,32);
        finish_good();
    end
    for (int e=0;e<2;e++) begin
        start_case($sformatf("CAP-04_no_flit_format_at_%s",e!=0 ? "UP":"DP"),0);
        adapter_caps_i[e][2:1]=0;
        for (int x=0;x<2;x++) for (int p=0;p<2;p++) queue_flits(x,p,2);
        assert(ref_format(ref_fincap_adapter(ref_advertise(adapter_caps_i[0],1),
               ref_advertise(adapter_caps_i[1],0)),64'h16)==FMT_NONE) else $fatal(1,"reference fallback");
        expect_fail(0,ERR_MODE);
        assert(acc[0][0]+acc[0][1]+acc[1][0]+acc[1][1]==0) else $fatal(1,"CAP-04 accepted traffic");
        for (int x=0;x<2;x++) for (int p=0;p<2;p++) src_q[x][p].delete();
        pass_case("no common flit format: incompatible");
    end
    // ---------------- CAP-05 invalid CXL profiles --------------------------------
    for (int k=0;k<2;k++) begin
        start_case($sformatf("CAP-05_no_CXL_io_at_%s",k!=0 ? "UP":"DP"),0);
        cxl_caps_i[k]=64'h14;                       // CXL.mem alone
        expect_fail(0,ERR_MODE); pass_case();
    end
    begin
        bit a;
        start_case("CAP-05_peer_mem_only_on_wire",0); sb_restart();
        dp_with_up_bfm(UP_BASE,64'h14,1,a);
        assert(!a) else $fatal(1,"CAP-05 mem-only accepted");
        pass_case();
        start_case("CAP-05_peer_pcie_plus_cxl_on_wire",0); sb_restart();
        dp_with_up_bfm(UP_BASE,64'h17,1,a);         // PCIe bit is not common: CXL resolved
        assert(a && fin_cxl_o[0]==64'h16) else $fatal(1,"CAP-05 pcie combination");
        bring_up(); finish_good();
    end
    // ---------------- CAP-06 differing cache/mem --------------------------------
    begin
        logic [63:0] d;
        start_case("CAP-06_cache_not_implemented",0); sb_restart();
        cxl_caps_i[1]=64'h1e;                       // cache requested locally
        bring_up();
        foreach (sb_log[1][i]) if (sb_log[1][i].pkt[23:16]==1 && sb_log[1][i].pkt[39:32]==1)
            d=sb_log[1][i].pkt[127:64];
        assert(d==64'h16 && d==ref_advertise_cxl(64'h1e) && fin_cxl_o[0]==64'h16)
            else $fatal(1,"CAP-06 unimplemented cache advertised %h",d);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,4);
        finish_good();
        start_case("CAP-06_mem_only_one_side",0);
        cxl_caps_i[0]=64'h12;
        bring_up(0); tick(60);
        queue_flits(0,P_CM,2); queue_flits(1,P_CM,2);
        tick(100);
        assert(fin_cxl_o[0]==64'h12 && fdi_pl_protocol_vld_o[0][P_CM]==0 && fdi_pl_protocol_vld_o[1][P_CM]==0 &&
               fdi_pl_trdy_o[0][P_CM]==0 && acc[0][P_CM]==0 && acc[1][P_CM]==0)
            else $fatal(1,"CAP-06 cachemem activated");
        src_q[0][P_CM].delete(); src_q[1][P_CM].delete();
        queue_flits(0,P_IO,4); queue_flits(1,P_IO,4);
        finish_good(0);
    end
    // ---------------- CAP-08 invalid finalization at the UP ---------------------
    begin
        typedef struct {string name; bit adapter; logic [63:0] fin;} f_t;
        f_t v[$];
        logic [63:0] up_adv,good;
        good=ref_fin_word(DP_BASE,ref_pack(ref_advertise(ADAPTER_CAPS,0)));
        v.push_back('{"retry_not_advertised",1,good|64'h20});
        v.push_back('{"fmt6_not_advertised",1,good|64'h400});
        v.push_back('{"cxl256_missing",1,good&~64'h4});
        v.push_back('{"stack1_selected",1,(good&~64'h80)|64'h100});
        v.push_back('{"role_bit_wrong",1,(good&~(64'h1<<21))|(64'h1<<22)});
        v.push_back('{"cxl_cache_not_advertised",0,64'h1e});
        v.push_back('{"cxl_io_missing",0,64'h14});
        v.push_back('{"cxl_mem_dropped",0,64'h12});
        foreach (v[i]) begin
            start_case($sformatf("CAP-08_UP_fin_%s",v[i].name),0); sb_restart();
            up_adv_exchange(DP_BASE,up_adv);
            if (v[i].adapter) inject_sb(1,fin_a(v[i].fin));
            else begin
                logic [63:0] d;
                inject_sb(1,fin_a(good)); inject_sb(1,adv_c(64'h16));
                expect_msg(1,1,1,1,d);
                inject_sb(1,fin_c(v[i].fin));
            end
            expect_fail(1,ERR_MODE);
            assert(fdi_pl_state_sts_o[1][0]!=ST_ACTIVE && almp_log[1].size()==0)
                else $fatal(1,"CAP-08 progressed");
            pass_case();
        end
        // DP-side check of a finalization it computes: never one outside the advertisements.
        start_case("CAP-08_DP_fin_subset",0); sb_restart();
        begin bit a; dp_with_up_bfm(UP_BASE|64'h77b,64'h1f,1,a);
            assert(a && (fin_adapter_o[0] & ~(64'h86|(64'h1<<21)))==0 && fin_cxl_o[0]==64'h16)
                else $fatal(1,"CAP-08 DP finalization %h %h",fin_adapter_o[0],fin_cxl_o[0]);
        end
        bring_up(); finish_good();
    end
    // ---------------- CAP-09 malformed / out-of-phase / duplicate ---------------
    begin
        logic [127:0] pkt;
        logic [63:0] up_adv,d;
        typedef struct {string name; logic [127:0] pkt;} m_t;
        m_t v[$];
        pkt=adv_a(DP_BASE); pkt[31:29]=3'b010; pkt[62]=^pkt[61:0];
        v.push_back('{"srcid_phy",pkt});
        pkt=adv_a(DP_BASE); pkt[58:56]=3'b100; pkt[62]=^pkt[61:0];
        v.push_back('{"dstid_local",pkt});
        v.push_back('{"opcode_no_data",ref_sb_packet(0,1,0,0,0)});
        v.push_back('{"subcode_7",ref_sb_packet(1,1,7,0,DP_BASE)});
        v.push_back('{"fincap_first",fin_a(DP_BASE)});
        v.push_back('{"cxl_before_adapter",adv_c(64'h16)});
        v.push_back('{"msginfo_nonzero",ref_sb_packet(1,1,0,16'h0001,DP_BASE)});
        v.push_back('{"unknown_code",lm(8'hff,0)});
        foreach (v[i]) begin
            start_case($sformatf("CAP-09_UP_%s",v[i].name),0); sb_restart();
            sb_drop_i[0]=1;
            `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI Active")
            tick(2); inject_sb(1,v[i].pkt);
            expect_fail(1,ERR_SB_PROTOCOL); pass_case();
        end
        start_case("CAP-09_UP_duplicate_advertisement",0); sb_restart();
        up_adv_exchange(DP_BASE,up_adv);
        inject_sb(1,adv_a(DP_BASE));
        expect_fail(1,ERR_SB_PROTOCOL); pass_case("exchange messages are one-shot");
        start_case("CAP-09_repeated_Req_Active_in_Active"); sb_restart();
        begin
            int n;
            n=sb_txlog[0].size();
            sb_drop_i[0]=1;                       // the real UP never asked; keep it out
            inject_sb(0,lm(3,1));
            `WAIT_UNTIL(sb_txlog[0].size()>n, 40, "response to repeated request")
            assert(sb_txlog[0][n].pkt[63:0]==ref_sb_packet(0,4,1,0,0)[63:0])
                else $fatal(1,"repeated request answered with %h",sb_txlog[0][n].pkt[63:0]);
            tick(20); sb_drop_i[0]=0;
            assert(error_o==0 && all_active()) else $fatal(1,"repeated request caused a fault");
        end
        finish_good();
        start_case("CAP-09_LinkReset_req_during_negotiation_ignored",0); sb_restart();
        `WAIT_UNTIL(sb_log[0].size()>=1, 200, "negotiation start")
        inject_sb(1,lm(3,9));
        bring_up(); finish_good();
        start_case("CAP-09_unsolicited_PM_response_in_Active");
        inject_sb(0,lm(4,8'h04));
        expect_error(0,ERR_SB_PROTOCOL,1); pass_case("unsolicited PM response");
    end
    // ---------------- CAP-10 parity and reserved fields -------------------------
    for (int k=1;k<=5;k++) begin
        start_case($sformatf("CAP-10_parity_after_%0d_messages",k),0);
        `WAIT_UNTIL(sb_log[0].size()+sb_log[1].size()>=k, 300, "messages")
        sideband_xor_i[0][(k%2)!=0 ? 62 : 64+k]=1;
        expect_error(1,ERR_SB_PARITY,1);
        assert(!saw_trdy) else $fatal(1,"CAP-10 traffic after parity fault");
        pass_case();
    end
    begin
        logic [127:0] pkt;
        logic [63:0] up_adv,d,dp;
        start_case("CAP-10_reserved_fields_ignored",0); sb_restart();
        dp=DP_BASE | 64'hffff_ff80_0000_0000;        // reserved data bits [63:23]
        sb_drop_i[0]=1;
        `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI Active")
        tick(2);
        pkt=ref_sb_packet(1,1,0,0,dp);
        pkt[15:5]='1; pkt[28:24]='1;                  // reserved header bits
        pkt[62]=^pkt[61:0];
        inject_sb(1,pkt);
        expect_msg(1,1,1,0,up_adv);
        inject_sb(1,fin_a(ref_fin_word(dp,up_adv)));
        inject_sb(1,adv_c(64'h16 | 64'hffff_0000_0000_0000));
        expect_msg(1,1,1,1,d);
        tick(4);
        assert(error_o==0 && fin_adapter_o[1]==ref_fin_word(dp,up_adv) &&
               (fin_adapter_o[1] & ~(64'hfff|(64'h3<<21)))==0)
            else $fatal(1,"CAP-10 reserved field handling %h",fin_adapter_o[1]);
        pass_case();
    end
    // ---------------- CAP-11 deadlines ------------------------------------------
    begin
        int t0,t1;
        start_case("CAP-11_suppressed_messages_deadline",0); sb_drop_i=3;
        `WAIT_UNTIL(rdi_state_o[0]==ST_ACTIVE, 200, "RDI")
        t0=cycle;
        `WAIT_UNTIL(error_o!=0, T_TIMEOUT+50, "timeout")
        t1=cycle;
        assert((error_o[0]==ERR_TIMEOUT || error_o[1]==ERR_TIMEOUT) && t1-t0>=T_TIMEOUT-2 && t1-t0<=T_TIMEOUT+6)
            else $fatal(1,"CAP-11 deadline boundary %0d",t1-t0);
        pass_case($sformatf("expired after %0d cycles",t1-t0));
        start_case("CAP-11_delay_within_deadline",0); sb_allow_i[1]=0;
        `WAIT_UNTIL(rdi_state_o[0]==ST_ACTIVE, 200, "RDI")
        tick(T_TIMEOUT-90); sb_allow_i[1]=1;
        bring_up(); finish_good();
        start_case("CAP-11_delay_beyond_deadline",0); sb_allow_i[1]=0;
        `WAIT_UNTIL(rdi_state_o[0]==ST_ACTIVE, 200, "RDI")
        `WAIT_UNTIL(error_o!=0, T_TIMEOUT+40, "timeout")
        assert(error_o[0]==ERR_TIMEOUT || error_o[1]==ERR_TIMEOUT) else $fatal(1,"CAP-11 cause");
        pass_case();
        start_case("CAP-11_matching_Stall_refresh",0); sb_restart();
        sb_drop_i[0]=1;
        `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI")
        repeat(6) begin
            tick(T_TIMEOUT/2);
            sb_inject_packet_i[0]=ref_sb_packet(1,1,0,16'hffff,0);   // keeps the real DP waiting too
            sb_inject_packet_i[1]=sb_inject_packet_i[0]; sb_inject_valid_i=3; tick(); sb_inject_valid_i=0;
            assert(error_o==0) else $fatal(1,"CAP-11 matching Stall did not refresh");
        end
        begin logic [63:0] u; inject_sb(1,adv_a(DP_BASE)); expect_msg(1,1,1,0,u); end
        pass_case();
        start_case("CAP-11_unrelated_Stall_no_refresh",0); sb_restart();
        sb_drop_i[0]=1;
        `WAIT_UNTIL(rdi_state_o[1]==ST_ACTIVE, 200, "RDI")
        t0=cycle;
        for (int i=0;i<8 && error_o[1]==0;i++) begin
            tick(T_TIMEOUT/4);
            if (error_o[1]==0) begin
                sb_inject_packet_i[1]=ref_sb_packet(1,2,1,16'hffff,0);    // unrelated at the UP
                sb_inject_packet_i[0]=ref_sb_packet(1,1,0,16'hffff,0);    // matching at the DP
                sb_inject_valid_i=3; tick(); sb_inject_valid_i=0;
            end
        end
        `WAIT_UNTIL(error_o[1]!=0, T_TIMEOUT, "timeout")
        assert(error_o[1]==ERR_TIMEOUT && cycle-t0<=T_TIMEOUT+8) else $fatal(1,"CAP-11 unrelated Stall refreshed");
        pass_case();
        start_case("CAP-11_Active_entry_deadline",0); sb_restart();
        sb_drop_i[1]=1;
        begin
            logic [63:0] d; bit a;
            expect_msg(0,1,1,0,d); inject_sb(0,adv_a(UP_BASE));
            expect_msg(0,1,2,0,d); expect_msg(0,1,1,1,d); inject_sb(0,adv_c(64'h16));
            expect_msg(0,1,2,1,d); expect_msg(0,0,3,1,d);
            t0=cycle;
            inject_sb(0,lm(3,1));                    // request only, response withheld
            `WAIT_UNTIL(error_o[0]!=0, T_TIMEOUT+20, "Active entry timeout")
            assert(error_o[0]==ERR_TIMEOUT && cycle-t0<=T_TIMEOUT+4) else $fatal(1,"CAP-11 Active entry");
        end
        pass_case();
    end
    // ---------------- CAP-12 sideband credit exhaustion -------------------------
    begin
        logic [63:0] d;
        start_case("CAP-12_credit_pause_negotiation",0); sb_allow_i[0]=0;
        tick(100);
        assert(sb_credits_o[0]==1 && error_o==0) else $fatal(1,"CAP-12 credit use");
        sb_allow_i[0]=1; bring_up(); finish_good();
        start_case("CAP-12_credit_exhaustion_responses"); sb_restart();
        begin
            int n;
            n=sb_txlog[0].size();
            sb_allow_i[0]=0; sb_drop_i[0]=1;       // responses to BFM requests stay off the real UP
            repeat(3) begin inject_sb(0,lm(3,1)); tick(6); end
            tick(20);
            assert(sb_credits_o[0]==0 && sb_txlog[0].size()==n+2 && error_o==0)
                else $fatal(1,"CAP-12 credits %0d sent %0d",sb_credits_o[0],sb_txlog[0].size()-n);
            sb_allow_i[0]=1;
            `WAIT_UNTIL(sb_txlog[0].size()==n+3 && sb_credits_o[0]==2, 40, "credit recovery")
            for (int i=n;i<n+3;i++)
                assert(sb_txlog[0][i].pkt[63:0]==ref_sb_packet(0,4,1,0,0)[63:0]) else $fatal(1,"CAP-12 order");
            tick(10); sb_drop_i[0]=0;
        end
        finish_good();
    end
    // ---------------- CAP-13 reset in each negotiation phase --------------------
    for (int k=0;k<=7;k++) begin
        start_case($sformatf("CAP-13_reset_after_%0d_messages",k),0); sb_restart();
        if (k==7) sb_allow_i[0]=0;                    // pending TX packet at reset
        `WAIT_UNTIL(sb_log[0].size()+sb_log[1].size()>=(k==7 ? 0 : k), 400, "phase")
        if (k==7) tick(30);
        tick(int'(random_word()%3));
        rst_n=0; sb_allow_i=3; tick(3); rst_n=1;
        sb_log[0].delete(); sb_log[1].delete(); sb_restart();
        bring_up();
        assert(sb_tx_count_o[0]==6 && sb_tx_count_o[1]==4 && sb_log[0].size()==6 && sb_log[1].size()==4)
            else $fatal(1,"CAP-13 stale exchange %0d/%0d",sb_tx_count_o[0],sb_tx_count_o[1]);
        finish_good();
    end
    for (int k=1;k<=6;k++) begin
        start_case($sformatf("CAP-13_PHY_reset_after_%0d_messages",k),0);
        `WAIT_UNTIL(sb_log[0].size()+sb_log[1].size()>=k, 400, "phase")
        phy_enable_i=0; tick(3); phy_enable_i=3;
        bring_up(); finish_good();
    end
    // ---------------- CAP-14 local change after commit --------------------------
    begin
        logic [63:0] fc;
        int n_caps;
        start_case("CAP-14_change_after_commit_then_L2_reset");
        fc=fin_cxl_o[0];
        cxl_caps_i[1]=64'h12; adapter_caps_i[0]='1;
        tick(50);
        assert(fin_cxl_o[0]==fc && fin_cxl_o[1]==fc) else $fatal(1,"CAP-14 mode changed without Reset");
        retrain_req_i[0]=1; tick(); retrain_req_i[0]=0;
        `WAIT_UNTIL(adapter_state_o[0]==ST_RETRAIN, 200, "Retrain")
        bring_up();
        tick(20);
        assert(fin_cxl_o[0]==fc && fin_cxl_o[1]==fc) else $fatal(1,"CAP-14 mode changed by Retrain");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_L2;
        `WAIT_UNTIL(rdi_state_o[0]==ST_L2 && rdi_state_o[1]==ST_L2, 4000, "L2")
        n_caps=sb_log[0].size();
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
        `WAIT_UNTIL(negotiated_o==2'b11 && fdi_pl_state_sts_o[0][P_IO]==ST_ACTIVE &&
                    fdi_pl_state_sts_o[1][P_IO]==ST_ACTIVE, 4000, "fresh exchange")
        assert(fin_cxl_o[0]==64'h12 && fin_cxl_o[1]==64'h12 && sb_log[0].size()>n_caps+3)
            else $fatal(1,"CAP-14 new capabilities not applied %h",fin_cxl_o[0]);
        queue_flits(0,P_IO,8); queue_flits(1,P_IO,8);
        finish_good(0);
    end
    // ---------------- CAP-15 on-wire capture ------------------------------------
    begin
        bit a;
        start_case("CAP-15_on_wire_advertisement_used",0); sb_restart();
        cxl_caps_i[1]=64'h16;                         // B's local inputs: io+mem
        dp_with_up_bfm(UP_BASE,64'h12,0,a);           // on wire: io only
        begin logic [63:0] d;
            expect_msg(0,1,1,1,d); inject_sb(0,adv_c(64'h12)); expect_msg(0,1,2,1,d);
            assert(d==64'h12 && fin_cxl_o[0]==64'h12 && dut.gen_endpoint[0].u_ctrl.peer_cxl==64'h12)
                else $fatal(1,"CAP-15 DP used local peer inputs %h",d);
        end
        // The real UP sees a finalization that differs from its own resolution.
        `WAIT_UNTIL(error_o[1]!=0, 200, "UP mismatch")
        assert(error_o[1]==ERR_MODE) else $fatal(1,"CAP-15 UP cause %0d",error_o[1]);
        pass_case("DP captured on-wire value; UP rejected mismatching FinCap");
    end
    // ---------------- CAP-16 compatibility / fallback obligations ---------------
    begin
        bit a;
        start_case("CAP-16_Format5_6_peer_resolves_Format4",0); sb_restart();
        dp_with_up_bfm(UP_BASE|64'h600,64'h16,1,a);
        assert(a && ref_format(ref_unpack(fin_adapter_o[0]),fin_cxl_o[0])==FMT4_CXL256)
            else $fatal(1,"CAP-16 Format 4 not selected");
        bring_up();
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,8);
        finish_good();
        start_case("CAP-16_68B_only_peer_resolves_Format2",0); sb_restart();
        adapter_caps_i[1]=64'h82;
        dp_with_up_bfm(64'h400082,64'h16,1,a);
        assert(a && ref_format(ref_unpack(fin_adapter_o[0]),fin_cxl_o[0])==FMT2_68B)
            else $fatal(1,"CAP-16 Format 2 not selected");
        bring_up();
        assert(is68(0) && is68(1)) else $fatal(1,"CAP-16 Format 2 not active");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,64);
        finish_good();
    end
    print_coverage("capability");
    $display("CAPABILITY SUMMARY: %0d cases passed (%0d accepted / %0d rejected profiles)",cases,n_accept,n_reject);
    $finish;
end
initial begin #100000000; $fatal(1,"Global capability test timeout"); end
endmodule
