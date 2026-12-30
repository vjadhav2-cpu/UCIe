`timescale 1ns/1ps
// CXL 68B Flit Mode (UCIe Format 2) suite. Run with +SEED=<n>.
// Part 1 drives the packer/unpacker alone against Python golden beats; part 2
// runs both complete endpoints with Format 2 negotiated.
module tb_flit68;
`include "link_harness.svh"
localparam int N_STREAM=113;
localparam logic [63:0] CAP68=64'h82;
int unsigned seed=1;

// ---------------- part 1: unit-level packer and unpacker -----------------------
logic u_rst=0,u_fv=0,u_ready=0,u_start,u_valid,u_tail,u_done,u_idle,u_clear=0;
logic [1:0] u_pid=0,r_pid;
logic [511:0] u_pay='0,u_data,r_in='0,r_pay;
logic r_valid=0,r_flit,r_crc,r_hdr,r_frame,r_part;
ucie_flit68_tx u_tx(.clk(clk),.rst_n(u_rst),.clear_i(1'b0),.flit_valid_i(u_fv),.pid_i(u_pid),
    .retry_i(1'b0),.header_i('0),.pds_header_i('0),.open_o(),
    .payload_i(u_pay),.accept_i(u_valid && u_ready),.can_start_o(u_start),.valid_o(u_valid),
    .data_o(u_data),.tail_pending_o(u_tail),.tail_done_o(u_done),.idle_o(u_idle));
ucie_flit68_rx u_rx(.clk(clk),.rst_n(u_rst),.clear_i(u_clear),.valid_i(r_valid),.data_i(r_in),
    .retry_i(1'b0),.next_seq_i('0),.next_known_i(1'b0),.header_o(),.bad_o(),
    .flit_o(r_flit),.pid_o(r_pid),.payload_o(r_pay),.crc_ok_o(r_crc),.header_ok_o(r_hdr),
    .frame_err_o(r_frame),.partial_o(r_part));
logic [543:0] gold[1024];
logic [511:0] gold_beat[N_STREAM];
int bursts[6]='{1,2,15,16,17,40};
logic [31:0] u_rng=32'h68b0_0001;
function automatic logic [31:0] u_rand();
    u_rng^=u_rng<<13; u_rng^=u_rng>>17; u_rng^=u_rng<<5; return u_rng;
endfunction

task automatic unit_pack(input bit stalls);
    int f=0,b=0,left;
    foreach (bursts[k]) begin
        left=bursts[k];
        while (left>0 || !u_idle) begin
            u_fv=0; #1;
            if (left>0 && u_start) begin
                u_fv=1; u_pid=gold[f][7:6]; u_pay=gold[f][16+:512];
            end
            // Once a beat is stalled the arbiter keeps presenting the same flit.
            u_ready=!stalls || u_rand()%3!=0; #1;
            assert(gold[f]===ref_format68(gold[f][16+:512],gold[f][7:6]))
                else $fatal(1,"68B golden flit %0d disagrees with the reference",f);
            if (u_valid) assert(u_data===gold_beat[b]) else $fatal(1,"packed beat %0d",b);
            if (u_valid && u_ready) begin
                b++;
                if (u_fv) begin f++; left--; end
            end
            tick();
        end
    end
    u_fv=0; u_ready=0;
    assert(b==N_STREAM) else $fatal(1,"packed %0d beats",b);
endtask
task automatic unit_unpack(input bit gaps);
    int f=0,total=0;
    foreach (bursts[k]) total+=bursts[k];
    for (int b=0;b<N_STREAM;) begin
        r_valid=!gaps || u_rand()%3!=0; r_in=gold_beat[b]; #1;
        if (r_flit) begin
            assert(r_crc && r_hdr && r_pid==gold[f][7:6] && r_pay===gold[f][16+:512])
                else $fatal(1,"unpacked flit %0d",f);
            f++;
        end
        assert(!r_frame) else $fatal(1,"frame error at golden beat %0d",b);
        if (r_valid) b++;
        tick();
    end
    r_valid=0;
    assert(f==total && !r_part) else $fatal(1,"unpacked %0d of %0d",f,total);
endtask
// One golden flit closed by a PDS, with a mask applied to its 68 wire bytes.
task automatic unit_damage(input logic [543:0] mask,output bit detected);
    logic [1023:0] s;
    s=1024'({16'hc010,gold[700]^mask});
    detected=0;
    u_clear=1; tick(); u_clear=0;
    for (int b=0;b<4;b++) begin
        r_in=b<2 ? s[b*512+:512] : '0; r_valid=1; #1;
        if (r_frame || (r_flit && !r_crc)) detected=1;
        tick();
    end
    r_valid=0;
endtask
task automatic unit_tests();
    bit hit;
    logic [543:0] m;
    case_name="F68-01_unit";
    $readmemh("tb/fixtures/f68_wire.hex",gold);
    $readmemh("tb/fixtures/f68_stream.hex",gold_beat);
    rst_n=0; defaults(); reset_scoreboards(); tick(2); u_rst=1; tick();
    unit_pack(0); unit_pack(1);
    unit_unpack(0); unit_unpack(1);
    cases++; $display("PASS F68-01_golden_pack_unpack_1_2_15_16_17_40_flit_bursts");
    for (int i=0;i<544;i++) begin
        m=0; m[i]=1; unit_damage(m,hit);
        assert(hit) else $fatal(1,"single-bit error %0d not detected",i);
    end
    // Two header errors can turn a flit header into a PDS.
    foreach (gold[i]) if (i<3) begin
        m=0;
        if (i!=0) m[4]=1;
        if (i!=1) m[14]=1;
        if (i!=2) m[15]=1;
        unit_damage(m,hit);
        assert(hit) else $fatal(1,"false PDS %0d not detected",i);
    end
    unit_damage(0,hit); assert(!hit) else $fatal(1,"clean flit flagged");
    cases++; $display("PASS F68-01_every_single_bit_and_false_PDS_detected");
    u_rst=0;
endtask

// ---------------- part 2 helpers ------------------------------------------------
// who: 0 = A supports only 68B, 1 = B only, 2 = both.
task automatic start68(input string name,input int who=2,input bit with_cm=1);
    start_case(name,0);
    if (who!=1) adapter_caps_i[0]=CAP68;
    if (who!=0) adapter_caps_i[1]=CAP68;
    if (!with_cm) cxl_caps_i[1]=64'h12;
    bring_up(with_cm);
    assert(is68(0) && is68(1)) else $fatal(1,"%s: Format 2 not negotiated",name);
endtask
task automatic all_queue(input int n);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,n);
endtask
task automatic wait_closed();
    `WAIT_UNTIL(wq[0].size()==0 && wq[1].size()==0 && zero_left[0]==0 && zero_left[1]==0 &&
                !wire_valid_o[0] && !wire_valid_o[1], 100, "streams closed")
    tick(4);
endtask
// Hand-built stream at receiver B: one 68B flit, then a chosen PDS header.
task automatic inject_flit68(input logic [543:0] f,input logic [15:0] pds=16'hc010);
    logic [1023:0] s;
    s=1024'({pds,f});
    inject_beat(1,s[511:0]); inject_beat(1,s[1023:512]); inject_beat(1,0); inject_beat(1,0);
endtask
function automatic logic [543:0] recrc(input logic [543:0] f);
    logic [543:0] v;
    v=f; v[528+:16]=reference_crc(1024'(f[527:0]));
    return v;
endfunction
task automatic recover();
    tick(20); reconcile(1);
    error_clear_i=3; tick(); error_clear_i=0;
    `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
    bring_up(1,4000);
    all_queue(20); finish_good();
endtask

initial begin
    if (!$value$plusargs("SEED=%d",seed)) seed=1;
    rng=seed==0 ? 1 : seed;
    $display("CXL 68B FLIT seed=%0d",seed);
    unit_tests();
    // ---------------- F68-02 negotiation, idle link -------------------------------
    for (int who=0;who<3;who++) begin
        start68($sformatf("F68-02_bringup_68B_only_%s",who==0 ? "A" : who==1 ? "B" : "both"),who);
        for (int e=0;e<2;e++) begin
            assert(fin_adapter_o[e]==64'h200082 && fdi_pl_protocol_flitfmt_o[e]==8'h22)
                else $fatal(1,"F68-02 FinCap %h",fin_adapter_o[e]);
            assert(count_almp(e,1,ST_ACTIVE,4'h1)==1 && count_almp(e,0,ST_ACTIVE,4'h2)==1)
                else $fatal(1,"F68-02 ALMP handshake");
        end
        all_queue(8); finish_good();
    end
    start68("F68-02_CXL_io_only",2,0);
    queue_flits(0,P_IO,40); queue_flits(1,P_IO,40); finish_good(0);
    // ---------------- F68-03 one flit: exactly the four beats of Figure 28 -------
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin
        int b0,p0;
        start68($sformatf("F68-03_single_flit_%s_%s",e!=0?"B":"A",p!=0?"cm":"io"));
        wait_closed(); b0=beats68[e]; p0=pds_wire[e];
        queue_flits(e,p,1); wait_drained(); wait_closed();
        assert(beats68[e]-b0==4 && pds_wire[e]-p0==1)
            else $fatal(1,"F68-03 used %0d beats, %0d PDS",beats68[e]-b0,pds_wire[e]-p0);
        finish_good();
    end
    // ---------------- F68-04 sustained traffic -----------------------------------
    begin
        int b0,p0;
        start68("F68-04_full_duplex_256_flits"); wait_closed();
        b0=beats68[0]; p0=pds_wire[0];
        queue_flits(0,P_CM,256); queue_flits(1,P_CM,256); wait_drained(); wait_closed();
        // 256 flits * 68B = 272 beats, then PDS and two zero beats: no bubbles.
        assert(beats68[0]-b0==275 && pds_wire[0]-p0==1)
            else $fatal(1,"F68-04 %0d beats %0d PDS",beats68[0]-b0,pds_wire[0]-p0);
        finish_good();
        start68("F68-04_both_protocols_full_duplex"); all_queue(200); finish_good();
        start68("F68-04_random_gaps_and_stalls");
        for (int e=0;e<2;e++) begin rdi_random[e]=1; for (int p=0;p<2;p++) gap_random[e][p]=1; end
        all_queue(300); wait_drained(); rdi_random='{0,0}; rdi_tx_allow_i=3; finish_good();
        start68("F68-04_TX_FIFO_saturation"); wait_closed();
        rdi_tx_allow_i=0; stall_left='{100,100}; all_queue(32); tick(80);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++)
            assert(tx_full_o[e][p] && !fdi_pl_trdy_o[e][p] && acc[e][p]==4)
                else $fatal(1,"F68-04 saturation %0d/%0d acc %0d",e,p,acc[e][p]);
        tick(30); rdi_tx_allow_i=3; finish_good();
    end
    // ---------------- F68-05 weighted arbitration ----------------------------------
    begin
        int io,cm,first;
        start68("F68-05_weighted_round_robin_3_to_1"); wait_closed();
        for (int e=0;e<2;e++) begin arb_weight_i[e][P_IO]=3; arb_weight_i[e][P_CM]=1; end
        rdi_tx_allow_i=0; stall_left='{20,20}; first=grant_log[0].size();
        queue_flits(0,P_IO,60); queue_flits(0,P_CM,60); wait_drained();
        io=0; cm=0;
        for (int i=first;i<first+40;i++) if (grant_log[0][i]==0) io++; else if (grant_log[0][i]==1) cm++;
        assert(io==30 && cm==10) else $fatal(1,"F68-05 grants io %0d cm %0d",io,cm);
        finish_good();
    end
    // ---------------- F68-06 RDI stall at every beat of a 16-flit burst ----------
    // Beats 0..15 flits, 16 the flush beat, 17 PDS, 18..19 zeros. New work
    // arrives during the stall, so a stalled PDS must hold its value.
    for (int n=0;n<20;n++) begin
        int b0;
        start68($sformatf("F68-06_stall_at_beat_%0d",n)); wait_closed();
        b0=beats68[0]; queue_flits(0,P_CM,16);
        `WAIT_UNTIL(beats68[0]-b0==n && dut.tx_valid[0], 100, "target beat")
        stall_left[0]=8; rdi_tx_allow_i[0]=0; tick(2);
        queue_flits(0,P_IO,3); queue_flits(0,P_CM,3);
        finish_good();
    end
    // ---------------- F68-07 integrity errors, all shifts --------------------------
    for (int n=0;n<18;n++) begin
        logic [511:0] m;
        int d;
        d=n%2;
        start68($sformatf("F68-07_bit_error_beat_%0d_dir%0d",n,d)); wait_closed();
        m=0; m[random_word()%512]=1; corrupt68(d,n,m);
        queue_flits(d,P_CM,32);
        `WAIT_UNTIL(error_o[1-d]!=0, 400, "error detection")
        // A flipped payload/header/CRC bit fails CRC at the receiver.
        assert(error_o[1-d]==ERR_CRC) else $fatal(1,"F68-07 cause %0d",error_o[1-d]);
        `WAIT_UNTIL(error_o[d]==ERR_REMOTE, 200, "peer LinkError")
        recover();
    end
    start68("F68-07_error_in_zero_beat"); wait_closed();
    corrupt68(0,2,512'h1<<300); queue_flits(0,P_CM,1);
    expect_error(1,ERR_FRAME); recover();
    start68("F68-07_error_in_PDS_padding"); wait_closed();
    corrupt68(0,1,512'h1<<300); queue_flits(0,P_CM,1);
    expect_error(1,ERR_FRAME); recover();
    // ---------------- F68-08 receiver header rules ---------------------------------
    begin
        logic [543:0] f;
        logic [15:0] pds[3];
        int n0;
        pds='{16'h8010,16'h4010,16'hc000};
        foreach (pds[i]) begin
            start68($sformatf("F68-08_PDS_two_of_three_bits_%h",pds[i])); wait_closed();
            f=ref_format68(fix_cm_a[i][16+:512],PID_CM);
            exp_rx[0][P_CM].push_back(2048'(fix_cm_a[i][16+:512])); acc[0][P_CM]++;
            inject_flit68(f,pds[i]); tick(6);
            assert(dlv[0][P_CM]==1 && error_o==0) else $fatal(1,"F68-08 PDS variant");
            all_queue(4); finish_good();
        end
        start68("F68-08_NOP_dropped"); wait_closed(); n0=nop_count_o[1];
        inject_flit68(ref_format68(0,PID_NOP)); tick(6);
        assert(nop_count_o[1]==n0+1 && error_o==0) else $fatal(1,"F68-08 NOP");
        all_queue(4); finish_good();
        start68("F68-08_reserved_bits_ignored"); wait_closed();
        f=ref_format68(fix_cm_a[5][16+:512],PID_CM); f[3:0]=4'hf; f[13:8]=6'h3f; f=recrc(f);
        exp_rx[0][P_CM].push_back(2048'(fix_cm_a[5][16+:512])); acc[0][P_CM]++;
        inject_flit68(f); tick(6); finish_good();
        start68("F68-08_Stack1_rejected"); wait_closed();
        f=ref_format68(fix_cm_a[5][16+:512],PID_CM); f[5]=1;
        inject_flit68(recrc(f)); expect_error(1,ERR_HEADER); pass_case();
        start68("F68-08_malformed_ALMP"); wait_closed();
        inject_flit68(ref_format68(512'h0101_0900,PID_ALMP)); expect_error(1,ERR_ALMP); pass_case();
        start68("F68-08_flit_for_inactive_protocol",2,0); wait_closed();
        inject_flit68(ref_format68(fix_cm_a[5][16+:512],PID_CM)); expect_error(1,ERR_HEADER); pass_case();
    end
    // ---------------- F68-09 abort at each stream phase, then recovery -------------
    for (int n=0;n<20;n++) begin
        int b0;
        start68($sformatf("F68-09_linkerror_at_beat_%0d",n)); wait_closed();
        b0=beats68[0]; queue_flits(0,P_CM,16);
        `WAIT_UNTIL(beats68[0]-b0>=n, 100, "target beat")
        fdi_lp_linkerror_i[0][P_IO]=1; tick(); fdi_lp_linkerror_i='0;
        `WAIT_UNTIL(error_o[0]==ERR_DIRECTED && error_o[1]!=0, 200, "LinkError")
        recover();
    end
    // ---------------- F68-10 graceful transitions under traffic ---------------------
    // monitor68 checks that every graceful RDI exit sees a closed stream.
    for (int k=0;k<4;k++) begin
        start68($sformatf("F68-10_retrain_under_traffic_%0d",k));
        all_queue(40); tick(10+7*k); clear_seen();
        retrain_req_i[k%2]=1; tick(); retrain_req_i=0;
        `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 400, "Retrain")
        bring_up(); finish_good();
    end
    for (int k=0;k<2;k++) begin
        logic [3:0] g;
        g=k==0 ? ST_L1 : ST_L2;
        start68($sformatf("F68-10_%s_entry_exit",sname(g)));
        all_queue(24);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=g;
        `WAIT_UNTIL(rdi_state_o[0]==g && rdi_state_o[1]==g, 6000, "PM entry")
        assert(drained()) else $fatal(1,"F68-10 PM with pending work");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
        bring_up(1,4000); all_queue(24); finish_good();
    end
    for (int k=0;k<4;k++) begin
        logic [3:0] g;
        g=k<2 ? ST_LINKRESET : ST_DISABLED;
        start68($sformatf("F68-10_%s_under_traffic_from_%s",sname(g),k%2!=0?"B":"A"));
        all_queue(40); tick(20); clear_seen(); goal[k%2][P_CM]=g;
        `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g], 1000, "destructive state")
        tick(10); reconcile(0); goal[k%2][P_CM]=ST_ACTIVE;
        bring_up(1,4000); all_queue(24); finish_good();
    end
    // ---------------- F68-11 format changes only through a fresh negotiation -------
    begin
        start68("F68-11_68B_to_256B_to_68B");
        for (int k=0;k<4;k++) begin
            all_queue(20); wait_drained();
            adapter_caps_i='{default:(k%2==0 ? ADAPTER_CAPS : CAP68)};
            retrain_req_i[0]=1; clear_seen(); tick(); retrain_req_i=0;
            `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 400, "Retrain")
            bring_up();
            assert(is68(0)==(k%2==0)) else $fatal(1,"F68-11 Retrain changed the format");
            clear_seen(); goal[0][P_IO]=ST_LINKRESET;
            `WAIT_UNTIL(seen_a[0][ST_LINKRESET] && seen_a[1][ST_LINKRESET], 400, "LinkReset")
            tick(10); goal[0][P_IO]=ST_ACTIVE;
            `WAIT_UNTIL(negotiated_o==0, 400, "renegotiation")
            bring_up(1,4000);
            assert(is68(0)==(k%2!=0) && is68(1)==(k%2!=0)) else $fatal(1,"F68-11 format %0d",k);
        end
        all_queue(40); finish_good();
    end
    // ---------------- F68-12 randomized acceptance ----------------------------------
    start68("F68-12_seeded_mixed_traffic_and_transitions",int'(seed%3));
    seeded_transitions(20,256);
    print_coverage("flit68");
    $display("FLIT68 SUMMARY: %0d cases passed, seed=%0d",cases,seed);
    $finish;
end
initial begin #200000000; $fatal(1,"Global 68B test timeout"); end
endmodule
