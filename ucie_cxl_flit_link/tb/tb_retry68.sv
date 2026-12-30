`timescale 1ns/1ps
// 68B flit retry suite (UCIe 1.0 sections 3.2.2 and 3.7). Run with +SEED=<n>.
// Both complete endpoints run with Format 2 and Retry negotiated; beats are
// damaged on the wire between them. The harness checks that every flit still
// arrives once, in order and unchanged, and monitor68r checks the wire itself.
module tb_retry68;
`include "link_harness.svh"
localparam logic [63:0] CAP_RTY=64'ha2,CAP68=64'h82;
int unsigned seed=1;

task automatic start_rt(input string name,input bit up=1);
    start_case(name,0);
    adapter_caps_i='{default:CAP_RTY};
    if (up) begin
        bring_up();
        assert(is68(0) && is68(1) && retry_on_o==3) else $fatal(1,"%s: Retry not negotiated",name);
        settle();
    end
endtask
function automatic bit all_acked();
    return retry_unacked_o==0 && !wire_valid_o[0] && !wire_valid_o[1];
endfunction
// All work acknowledged and both byte streams closed.
task automatic settle(input int bound=4000);
    `WAIT_UNTIL(all_acked(), bound, "replay buffers empty")
    tick(16);
    `WAIT_UNTIL(all_acked(), bound, "replay buffers empty")
endtask
task automatic all_queue(input int n);
    for (int e=0;e<2;e++) for (int p=0;p<2;p++) queue_flits(e,p,n);
endtask
function automatic int naks(); return int'(nak_count_o[0]+nak_count_o[1]); endfunction
function automatic int replays(); return int'(replay_count_o[0]+replay_count_o[1]); endfunction
// Traffic delivered and acknowledged.
task automatic finish_rt(input bit clean=0);
    wait_drained(); settle();
    for (int e=0;e<2;e++) begin
        assert(r_next[e]==1+(r_new[e]%255)) else $fatal(1,"%s: flit count",case_name);
        if (clean) assert(replay_count_o[e]==0 && nak_count_o[e]==0 && rx_bad_count_o[e]==0 &&
                          rx_duplicate_count_o[e]==0 && r_replayed[e]==0)
            else $fatal(1,"%s: retry activity on a clean link",case_name);
    end
    finish_good();
endtask

initial begin
    if (!$value$plusargs("SEED=%d",seed)) seed=1;
    rng=seed==0 ? 1 : seed;
    $display("CXL 68B RETRY seed=%0d",seed);
    // ---------------- RT-01 negotiation -------------------------------------------
    start_rt("RT-01_both_sides_68B_with_Retry");
    for (int e=0;e<2;e++) assert(fin_adapter_o[e]==64'h2000a2) else $fatal(1,"RT-01 %h",fin_adapter_o[e]);
    all_queue(20); finish_rt(1);
    for (int who=0;who<2;who++) begin
        start_case($sformatf("RT-01_only_%s_offers_Retry",who!=0?"B":"A"),0);
        adapter_caps_i='{default:CAP68}; adapter_caps_i[who]=CAP_RTY; bring_up();
        assert(is68(0) && is68(1) && retry_on_o==0) else $fatal(1,"RT-01 one side");
        all_queue(20); finish_good();
    end
    // Retry exists for 68B only: an endpoint that offers 256B does not offer it.
    start_case("RT-01_256B_endpoints_run_without_Retry",0);
    adapter_caps_i='{default:64'ha6}; bring_up();
    assert(!is68(0) && retry_on_o==0) else $fatal(1,"RT-01 256B");
    all_queue(8); finish_good();
    start_case("RT-01_256B_capable_peer_falls_back_to_68B_without_Retry",0);
    adapter_caps_i[0]=64'ha6; adapter_caps_i[1]=CAP_RTY; bring_up();
    assert(is68(0) && retry_on_o==0) else $fatal(1,"RT-01 mixed");
    all_queue(8); finish_good();
    // ---------------- RT-02 clean link --------------------------------------------
    begin
        int b0;
        start_rt("RT-02_full_duplex_keeps_the_full_rate"); b0=beats68[0];
        queue_flits(0,P_CM,256); queue_flits(1,P_CM,256); wait_drained(); settle();
        // 272 beats of flits; Acks ride on payload flits except near the ends.
        assert(beats68[0]-b0<=272+16) else $fatal(1,"RT-02 used %0d beats",beats68[0]-b0);
        $display("  256 flits used %0d beats, %0d NOP flits",beats68[0]-b0,r_nop[0]);
        finish_rt(1);
        start_rt("RT-02_one_direction_acknowledged_by_NOP_flits"); b0=beats68[0];
        queue_flits(0,P_CM,256); wait_drained(); settle();
        assert(beats68[0]-b0==275 && r_nop[1]>0) else $fatal(1,"RT-02 one way %0d beats",beats68[0]-b0);
        finish_rt(1);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) begin
            start_rt($sformatf("RT-02_single_flit_%s_%s",e!=0?"B":"A",p!=0?"cm":"io"));
            queue_flits(e,p,1); finish_rt(1);
        end
        start_rt("RT-02_random_gaps_and_stalls");
        for (int e=0;e<2;e++) begin rdi_random[e]=1; for (int p=0;p<2;p++) gap_random[e][p]=1; end
        all_queue(300); wait_drained(); rdi_random='{0,0}; rdi_tx_allow_i=3; finish_rt(1);
    end
    // ---------------- RT-03 one damaged beat, every stream position ---------------
    // Beats 0..15 flits, 16 the flush beat, 17 PDS, 18..19 zeros: header, payload,
    // CRC, PDS, padding and zero beats at every 4-byte shift.
    for (int n=0;n<20;n++) for (int d=0;d<2;d++) begin
        logic [511:0] m;
        bit tolerated;
        start_rt($sformatf("RT-03_one_bit_beat_%0d_dir%0d",n,d));
        m='0; m[int'(random_word()>>1)%512]=1; corrupt68(d,n,m);
        // A PDS is recognized by any two of its four marks.
        tolerated=n==17 && m[15:0]!=0;
        queue_flits(d,P_CM,16);
        wait_drained(); tick(20);
        assert(n_damaged[d]==1 && (rx_bad_count_o[1-d]!=0)==!tolerated)
            else $fatal(1,"RT-03 damaged %0d, seen %0d",n_damaged[d],rx_bad_count_o[1-d]);
        // Damage behind the last flit: nothing to replay, the Nak is repeated 3 times.
        tick(100);
        assert(tolerated ? nak_count_o[1-d]==0 : n<17 ? nak_count_o[1-d]==1 :
               nak_count_o[1-d]==4 && r_replayed[d]==0) else $fatal(1,"RT-03 %0d Naks",nak_count_o[1-d]);
        finish_rt();
    end
    // Every PDS header bit alone: 17 beats in, at byte 0.
    for (int b=0;b<16;b++) begin
        start_rt($sformatf("RT-03_PDS_header_bit_%0d_tolerated",b));
        corrupt68(0,17,512'h1<<b); queue_flits(0,P_CM,16); wait_drained(); settle();
        assert(n_damaged[0]==1 && rx_bad_count_o[1]==0) else $fatal(1,"RT-03 PDS bit");
        finish_rt(1);
    end
    // The two zero beats: one bit where a header would be is reported at once.
    for (int n=18;n<20;n++) for (int b=0;b<16;b++) begin
        start_rt($sformatf("RT-03_zero_beat_%0d_header_bit_%0d",n,b));
        corrupt68(0,n,512'h1<<b); queue_flits(0,P_CM,16); wait_drained(); tick(20);
        assert(n_damaged[0]==1 && rx_bad_count_o[1]==1) else $fatal(1,"RT-03 zero beat bit");
        finish_rt();
    end
    // Every header bit of the first flit.
    for (int b=0;b<16;b++) begin
        start_rt($sformatf("RT-03_first_flit_header_bit_%0d",b));
        corrupt68(0,0,512'h1<<b); queue_flits(0,P_CM,20); all_queue(4);
        wait_drained(); assert(nak_count_o[1]>=1) else $fatal(1,"RT-03 header bit");
        finish_rt();
    end
    // ---------------- RT-04 a header damaged into a PDS -----------------------------
    begin
        logic [15:0] twobits[3];
        twobits='{16'h8010,16'h4010,16'hc000};
        for (int k=0;k<3;k++) for (int n=0;n<4;n++) begin
            // Flit n of the burst starts 4*n bytes into beat n.
            start_rt($sformatf("RT-04_false_PDS_%h_flit_%0d",twobits[k],n));
            corrupt68(0,n,512'(twobits[k])<<(32*n)); queue_flits(0,P_CM,30);
            wait_drained(); assert(rx_bad_count_o[1]>=1) else $fatal(1,"RT-04 not seen");
            finish_rt();
        end
        // The real PDS loses its marks and looks like a flit.
        start_rt("RT-04_PDS_not_recognized");
        corrupt68(0,2-1,512'hc010<<32); queue_flits(0,P_CM,1); tick(60);
        queue_flits(0,P_CM,10); finish_rt();
    end
    // ---------------- RT-05 lost Acks and Naks -----------------------------------------
    begin
        start_rt("RT-05_lost_Ack_replayed_after_timeout");
        // B answers with NOP flits only; damage all of them for a while.
        err_den[1]=1; queue_flits(0,P_CM,3);
        `WAIT_UNTIL(dlv[0][P_CM]==3, 200, "delivery")
        tick(40); err_den[1]=0;
        `WAIT_UNTIL(rx_duplicate_count_o[1]>=1, 400, "duplicates")
        assert(nak_count_o[1]==0) else $fatal(1,"RT-05 a replay of good flits caused a Nak");
        finish_rt();
        start_rt("RT-05_lost_Nak_replayed_after_timeout");
        corrupt68(0,1,512'h1<<200); err_den[1]=1; queue_flits(0,P_CM,6);
        `WAIT_UNTIL(nak_count_o[1]==1, 200, "Nak")
        tick(10); err_den[1]=0;
        finish_rt();
        assert(nak_count_o[1]>=2) else $fatal(1,"RT-05 Nak not repeated");
        assert(replays()>=1) else $fatal(1,"RT-05 no replay");
        // Replay restarts in the middle of a healthy stream (Acks delayed, not lost).
        start_rt("RT-05_replay_into_a_healthy_receiver");
        rdi_tx_allow_i[1]=0; stall_left[1]=T_REPLAY+30; queue_flits(0,P_CM,20);
        finish_rt();
        assert(replay_count_o[0]>=1 && nak_count_o==0) else $fatal(1,"RT-05 delayed Acks");
        // Another vendor's sender may cut its stream for a replay (implicit PDS).
        // B sees n flits, then the start of one that is cut off, then a new stream.
        for (int n=0;n<6;n++) begin
            logic [1023:0] cut,again;
            int s;
            start_rt($sformatf("RT-05_receiver_accepts_a_cut_stream_%0d",n));
            queue_flits(0,P_CM,n); wait_drained(); settle(); s=r_next[0];
            cut=1024'(ref_format68_retry(fix_cm_a[100][16+:512],PID_CM,0,s));
            again=1024'(cut[543:0])|(1024'({4'hc,4'(15-ref_seq_next(s)%16),4'h1,4'(15-ref_seq_next(s)/16)})<<544);
            // PDS header: byte 0 = 1,~S[7:4]; byte 1 = c,~S[3:0].
            exp_rx[0][P_CM].push_back(2048'(fix_cm_a[100][16+:512])); acc[0][P_CM]++;
            r_next[0]=ref_seq_next(s);                   // B will acknowledge it
            inject_beat(1,cut[511:0]); if (n%2==1) tick(3);
            inject_beat(1,again[511:0]); inject_beat(1,again[1023:512]);
            inject_beat(1,0); inject_beat(1,0); tick(20);
            assert(dlv[0][P_CM]==n+1 && error_o==0 && rx_bad_count_o[1]==0 && nak_count_o[1]==0)
                else $fatal(1,"RT-05 cut stream: delivered %0d, damage %0d",dlv[0][P_CM],rx_bad_count_o[1]);
            pass_case();
        end
    end
    // ---------------- RT-06 both directions damaged together --------------------------
    for (int n=0;n<16;n++) begin
        start_rt($sformatf("RT-06_both_directions_%0d",n));
        corrupt68(0,n,512'h1<<(int'(random_word()>>1)%512));
        corrupt68(1,(n*5)%16,512'h1<<(int'(random_word()>>1)%512));
        all_queue(12); finish_rt();
        assert(n_damaged[0]==1 && n_damaged[1]==1) else $fatal(1,"RT-06 damage");
    end
    // ---------------- RT-07 the replay is damaged as well -----------------------------
    for (int n=1;n<8;n++) begin
        start_rt($sformatf("RT-07_%0d_damaged_beats_in_a_row",n*2));
        queue_flits(0,P_CM,40); tick(4); err_den[0]=1; tick(n*2); err_den[0]=0;
        finish_rt();
    end
    // ---------------- RT-08 replay buffer full ------------------------------------------
    begin
        start_rt("RT-08_full_replay_buffer_stops_new_flits");
        stall_left[1]=T_REPLAY-10; rdi_tx_allow_i[1]=0; queue_flits(0,P_CM,60); tick(T_REPLAY-16);
        assert(retry_unacked_o[0]==32 && !wire_valid_o[0]) else $fatal(1,"RT-08 %0d unacked",retry_unacked_o[0]);
        finish_rt();
    end
    // ---------------- RT-09 sequence numbers wrap ----------------------------------------
    start_rt("RT-09_sequence_wrap_clean"); all_queue(400); finish_rt(1);
    assert(r_wraps[0]>=3 && r_wraps[1]>=3) else $fatal(1,"RT-09 wraps");
    start_rt("RT-09_sequence_wrap_with_damage"); err_den='{25,25}; all_queue(400);
    wait_drained(); err_den='{0,0}; finish_rt();
    assert(r_wraps[0]>=3 && r_wraps[1]>=3 && replays()>10) else $fatal(1,"RT-09 wraps");
    // ---------------- RT-10 replays do not help: Retrain, then link failure --------------
    begin
        start_rt("RT-10_Retrain_after_repeated_replays"); clear_seen();
        err_den[0]=1; queue_flits(0,P_CM,10);
        `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 1500, "Retrain")
        err_den[0]=0; bring_up(); finish_rt();
        // The timeout needs silence: a Nak that gets through also restarts it.
        start_rt("RT-10_no_Ack_or_Nak_until_the_retry_timeout");
        err_den='{1,1}; queue_flits(0,P_CM,10);
        `WAIT_UNTIL(error_o[0]!=0, 3*T_RETRY_TO, "retry timeout")
        assert(error_o[0]==ERR_TIMEOUT) else $fatal(1,"RT-10 cause %0d",error_o[0]);
        `WAIT_UNTIL(error_o[1]==ERR_REMOTE, 200, "peer LinkError")
        err_den='{0,0}; lossy=1; tick(20); reconcile(1); lossy=0;
        error_clear_i=3; tick(); error_clear_i=0;
        `WAIT_UNTIL(error_o==0, T_LERR+400, "LinkError exit")
        bring_up(1,4000); all_queue(20); wait_drained(); settle(); finish_good();
    end
    // ---------------- RT-11 link states with unacknowledged or damaged flits --------------
    lossy=1;
    for (int k=0;k<8;k++) begin
        start_rt($sformatf("RT-11_Retrain_under_damaged_traffic_%0d",k));
        err_den='{12,12}; all_queue(40); tick(6+5*k); clear_seen();
        retrain_req_i[k%2]=1; tick(); retrain_req_i=0;
        `WAIT_UNTIL(seen_a[0][ST_RETRAIN] && seen_a[1][ST_RETRAIN], 600, "Retrain")
        bring_up(); wait_drained(); err_den='{0,0}; finish_rt();
    end
    for (int k=0;k<6;k++) begin
        logic [3:0] g;
        g=k%2==0 ? ST_L1 : ST_L2;
        start_rt($sformatf("RT-11_%s_waits_for_every_Ack_%0d",sname(g),k));
        err_den='{k<2 ? 0 : 15,k<2 ? 0 : 15}; all_queue(24);
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=g;
        `WAIT_UNTIL(rdi_state_o[0]==g && rdi_state_o[1]==g, 12000, "PM entry")
        assert(drained() && retry_unacked_o==0) else $fatal(1,"RT-11 PM with pending work");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
        bring_up(1,6000); all_queue(24); wait_drained(); err_den='{0,0};
        settle(); finish_good();
    end
    // The Ack of the last ALMP is lost: A must not power down before it is replayed.
    for (int k=0;k<2;k++) begin
        logic [3:0] g;
        g=k==0 ? ST_L1 : ST_L2;
        start_rt($sformatf("RT-11_%s_waits_for_a_lost_Ack",sname(g)));
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=g;
        `WAIT_UNTIL(count_almp(0,0,g,4'h1)==1 && count_almp(0,0,g,4'h2)==1, 1000, "PM status ALMPs")
        err_den[1]=1; tick(30);
        assert(n_damaged[1]>0 && retry_unacked_o[0]!=0) else $fatal(1,"RT-11 Ack not lost");
        err_den[1]=0;
        `WAIT_UNTIL(rdi_state_o[0]==g && rdi_state_o[1]==g, 6000, "PM entry")
        assert(retry_unacked_o==0 && replay_count_o[0]>=1) else $fatal(1,"RT-11 PM with unacknowledged ALMP");
        for (int e=0;e<2;e++) for (int p=0;p<2;p++) goal[e][p]=ST_ACTIVE;
        bring_up(1,6000); all_queue(24); wait_drained(); settle(); finish_good();
    end
    for (int k=0;k<8;k++) begin
        logic [3:0] g;
        g=k%4<2 ? ST_LINKRESET : ST_DISABLED;
        start_rt($sformatf("RT-11_%s_under_damaged_traffic_%0d",sname(g),k));
        if (k<4) lossy=0; else err_den='{8,8};
        all_queue(40); tick(20+k); clear_seen(); goal[k%2][P_CM]=g;
        `WAIT_UNTIL(seen_a[0][g] && seen_a[1][g], 1000, "destructive state")
        tick(10); reconcile(0); goal[k%2][P_CM]=ST_ACTIVE;
        bring_up(1,4000); all_queue(24); wait_drained(); err_den='{0,0};
        settle(); finish_good(); lossy=1;
    end
    // ---------------- RT-12 slow and narrow links, stalls -----------------------------------
    for (int s=0;s<2;s++) for (int w=1;w<4;w++) begin
        start_rt($sformatf("RT-12_x%0d_at_%0d_GT",4<<w,s!=0?8:4),0);
        phy_speed_i='{default:3'(s)}; phy_width_i='{default:3'(w)};
        bring_up(1,6000); settle(); assert(replays()==0) else $fatal(1,"RT-12 needless replay");
        queue_flits(0,P_CM,40); wait_drained(); settle();
        assert(replays()==0) else $fatal(1,"RT-12 needless replay");
        err_den='{20,20}; all_queue(40); wait_drained(); err_den='{0,0}; finish_rt();
    end
    start_rt("RT-12_random_stalls_and_damage");
    for (int e=0;e<2;e++) begin rdi_random[e]=1; for (int p=0;p<2;p++) gap_random[e][p]=1; end
    err_den='{30,30}; all_queue(300); wait_drained(); err_den='{0,0};
    rdi_random='{0,0}; rdi_tx_allow_i=3; finish_rt();
    // ---------------- RT-13 random damage at several rates, long runs ------------------------
    for (int k=0;k<5;k++) begin
        int den[5];
        den='{200,60,20,10,6};
        start_rt($sformatf("RT-13_one_beat_in_%0d_damaged",den[k]));
        err_den='{den[k],den[k]}; all_queue(500); wait_drained(200000); err_den='{0,0};
        $display("  damaged %0d+%0d beats, Naks %0d, replays %0d, flits sent again %0d",
            n_damaged[0],n_damaged[1],naks(),replays(),r_replayed[0]+r_replayed[1]);
        finish_rt();
    end
    // ---------------- RT-14 randomized transitions, clean and damaged ------------------------
    lossy=0; start_rt("RT-14_seeded_transitions_clean"); seeded_transitions(20,200);
    lossy=1; start_rt("RT-14_seeded_transitions_damaged"); err_den='{40,40};
    seeded_transitions(20,200);
    print_coverage("retry68");
    $display("RETRY68 SUMMARY: %0d cases passed, seed=%0d",cases,seed);
    $finish;
end
initial begin #400000000; $fatal(1,"Global 68B retry test timeout"); end
endmodule
