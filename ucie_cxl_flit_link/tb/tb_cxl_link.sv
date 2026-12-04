`timescale 1ns/1ps
module tb_cxl_link;
    import ucie_flit_pkg::*;
    import reference_pkg::*;
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0;
    logic [1:0][511:0] fdi_lp_data_i='0,fdi_pl_data_o;
    logic [1:0] fdi_lp_valid_i=0,fdi_lp_irdy_i,fdi_pl_trdy_o,fdi_pl_valid_o;
    logic [1:0][3:0] fdi_lp_state_req_i,fdi_pl_state_sts_o;
    logic [1:0] fdi_lp_rx_active_sts_i,fdi_pl_inband_pres_o;
    logic [1:0] fdi_pl_protocol_vld_o,fdi_pl_rx_active_req_o;
    logic [1:0][63:0] adapter_caps_i,cxl_caps_i;
    logic [1:0] phy_enable_i=3,rdi_tx_allow_i=3,sb_allow_i=3,sb_drop_i=0;
    logic [1:0][511:0] mainband_xor_i='0;
    logic [1:0][127:0] sideband_xor_i='0,sb_inject_packet_i='0;
    logic [1:0] sb_inject_valid_i=0,active_o,tx_full_o,rx_full_o;
    logic [1:0][3:0] error_o;
    logic [1:0][31:0] tx_count_o,rx_count_o,nop_count_o,sb_tx_count_o,sb_rx_count_o;
    logic [1:0][1:0] tx_collect_o,rx_collect_o,sb_credits_o;
    logic [1:0][511:0] wire_data_o;
    logic [1:0] wire_valid_o,sb_wire_valid_o;
    logic [1:0][127:0] sb_wire_packet_o;
    logic [1:0] protocol_enable=3,protocol_rx_ready=3;
    assign fdi_lp_irdy_i=fdi_lp_valid_i;
    always_comb begin
        for (int e=0;e<2;e++) begin
            fdi_lp_state_req_i[e]=(protocol_enable[e] && fdi_pl_inband_pres_o[e]) ? ST_ACTIVE : ST_RESET;
            fdi_lp_rx_active_sts_i[e]=protocol_rx_ready[e] && fdi_pl_rx_active_req_o[e];
        end
    end
    ucie_cxl_flit_link_top #(.TIMEOUT_CYCLES(64)) dut(.*);

    flit_t fixture_a[256],fixture_b[256];
    flit_t expected_a[$],expected_b[$],wire_a[$],wire_b[$];
    flit_t input_partial[2],output_partial[2],wire_partial[2],alteration[2];
    flit_t candidate,wanted,modified;
    int in_index[2],out_index[2],wire_index[2];
    int accepted_beats[2],accepted[2],delivered[2],discarded[2],filtered[2];
    int emitted[2],phy_received_beats[2],last_nop[2],cap_phase[2];
    int output_streak[2],max_output_streak[2];
    bit last_fire[2];
    bit expect_nop[2];
    int cases=0;
    int unsigned seed=1;
    logic [31:0] rng=1;
    string case_name="reset";

    function automatic logic [31:0] random_word();
        rng^=rng<<13; rng^=rng>>17; rng^=rng<<5;
        return rng;
    endfunction
    task automatic tick();
        @(negedge clk);
        for(int e=0;e<2;e++)
            mainband_xor_i[e]=alteration[e][wire_index[e]*512+:512];
    endtask

    // Separate application and wire scoreboards. Reset aborts pending complete
    // flits and partial beats explicitly. No DUT format functions are used.
    always @(posedge clk) begin
        for(int e=0;e<2;e++) last_fire[e]=rst_n && fdi_lp_valid_i[e] &&
            fdi_lp_irdy_i[e] && fdi_pl_trdy_o[e];
        if(!rst_n) begin
            discarded[0]+=expected_a.size(); discarded[1]+=expected_b.size();
            expected_a.delete(); expected_b.delete(); wire_a.delete(); wire_b.delete();
            for(int e=0;e<2;e++) begin
                in_index[e]=0; out_index[e]=0; wire_index[e]=0;
                input_partial[e]=0; output_partial[e]=0; wire_partial[e]=0;
                last_nop[e]=0; cap_phase[e]=0; output_streak[e]=0;
            end
            assert(active_o==0 && fdi_pl_trdy_o==0 && fdi_pl_valid_o==0 &&
                   dut.rdi_req==0 && fdi_pl_state_sts_o==0)
                else $fatal(1,"%s: reset gating",case_name);
        end else begin
            for(int e=0;e<2;e++) begin
                if(dut.rx_valid[e]) phy_received_beats[e]++;
                if(last_fire[e]) begin
                    accepted_beats[e]++;
                    input_partial[e][in_index[e]*512+:512]=fdi_lp_data_i[e];
                    if(in_index[e]==3) begin
                        accepted[e]++;
                        if(e==0) begin
                            expected_a.push_back(reference_protocol(input_partial[e]));
                            wire_a.push_back(reference_format(input_partial[e]));
                        end else begin
                            expected_b.push_back(reference_protocol(input_partial[e]));
                            wire_b.push_back(reference_format(input_partial[e]));
                        end
                    end
                    in_index[e]=(in_index[e]+1)%4;
                end
                if(wire_valid_o[e]) begin
                    assert(active_o==3) else $fatal(1,"Mainband before both endpoints active");
                    wire_partial[e][wire_index[e]*512+:512]=wire_data_o[e];
                    if(wire_index[e]==3) begin
                        if(e==0) begin
                            assert(wire_a.size()>0) else $fatal(1,"Unexpected A wire flit");
                            wanted=wire_a.pop_front();
                        end else begin
                            assert(wire_b.size()>0) else $fatal(1,"Unexpected B wire flit");
                            wanted=wire_b.pop_front();
                        end
                        assert(wire_partial[e]===(wanted^alteration[e]))
                            else $fatal(1,"%s: independent wire-format comparison, port %0d",case_name,e);
                        emitted[e]++;
                    end
                    wire_index[e]=(wire_index[e]+1)%4;
                end
                if(fdi_pl_valid_o[e]) begin
                    assert(active_o[e] && error_o[e]==ERR_NONE)
                        else $fatal(1,"Protocol delivery outside Active");
                    output_partial[e][out_index[e]*512+:512]=fdi_pl_data_o[e];
                    if(out_index[e]==3) begin
                        if(e==1) begin
                            assert(expected_a.size()>0) else $fatal(1,"Unexpected/duplicate output B");
                            wanted=expected_a.pop_front();
                        end else begin
                            assert(expected_b.size()>0) else $fatal(1,"Unexpected/duplicate output A");
                            wanted=expected_b.pop_front();
                        end
                        assert(output_partial[e]===wanted)
                            else $fatal(1,"%s: protocol mismatch at %0d",case_name,e);
                        delivered[1-e]++;
                    end
                    out_index[e]=(out_index[e]+1)%4;
                    output_streak[e]++;
                    if(output_streak[e]>max_output_streak[e]) max_output_streak[e]=output_streak[e];
                end else output_streak[e]=0;
                if(nop_count_o[e]!=32'(last_nop[e])) begin
                    assert(expect_nop[1-e]) else $fatal(1,"Unexpected NOP filtering");
                    if(e==1) wanted=expected_a.pop_front();
                    else wanted=expected_b.pop_front();
                    filtered[1-e]++;
                    last_nop[e]=int'(nop_count_o[e]);
                end
                if(sb_wire_valid_o[e]) begin
                    // Check standard header positions/parity independently.
                    assert((^sb_wire_packet_o[e][62:0])==0 &&
                        ((^sb_wire_packet_o[e][127:64])==sb_wire_packet_o[e][63]))
                        else if(sideband_xor_i[e]==0) $fatal(1,"Unexpected SB wire parity");
                    if(sb_wire_packet_o[e][4:0]==5'h1b && sideband_xor_i[e]==0) begin
                        if(e==0) begin
                            case(cap_phase[e])
                                0: assert(sb_wire_packet_o[e][23:16]==1 && sb_wire_packet_o[e][39:32]==0);
                                1: assert(sb_wire_packet_o[e][23:16]==2 && sb_wire_packet_o[e][39:32]==0);
                                2: assert(sb_wire_packet_o[e][23:16]==1 && sb_wire_packet_o[e][39:32]==1);
                                3: assert(sb_wire_packet_o[e][23:16]==2 && sb_wire_packet_o[e][39:32]==1);
                                default: $fatal(1,"Unexpected DP capability packet");
                            endcase
                        end else begin
                            case(cap_phase[e])
                                0: assert(sb_wire_packet_o[e][23:16]==1 && sb_wire_packet_o[e][39:32]==0);
                                1: assert(sb_wire_packet_o[e][23:16]==1 && sb_wire_packet_o[e][39:32]==1);
                                default: $fatal(1,"Unexpected UP capability packet");
                            endcase
                        end
                        cap_phase[e]++;
                    end
                end
            end
        end
    end

    task automatic wait_active();
        for(int i=0;i<500;i++) begin
            tick();
            assert(error_o==0) else $fatal(1,"%s: startup errors %h",case_name,error_o);
            if(active_o==3) return;
        end
        $fatal(1,"%s: startup timeout",case_name);
    endtask
    task automatic start_case(input string name,input bit start=1);
        tick(); case_name=name; rst_n=0;
        fdi_lp_valid_i=0; fdi_lp_data_i=0;
        phy_enable_i=3; rdi_tx_allow_i=3; sb_allow_i=3; sb_drop_i=0;
        mainband_xor_i=0; sideband_xor_i=0; sb_inject_valid_i=0; sb_inject_packet_i=0;
        protocol_enable=3; protocol_rx_ready=3;
        expected_a.delete(); expected_b.delete(); wire_a.delete(); wire_b.delete();
        for(int e=0;e<2;e++) begin
            alteration[e]=0; expect_nop[e]=0; accepted_beats[e]=0; accepted[e]=0;
            delivered[e]=0; discarded[e]=0; filtered[e]=0; emitted[e]=0;
            phy_received_beats[e]=0; max_output_streak[e]=0;
            adapter_caps_i[e]=ADAPTER_CAPS; cxl_caps_i[e]=CXL_CAPS;
        end
        repeat(4) tick(); rst_n=1;
        if(start) wait_active();
    endtask
    task automatic pass_case();
        cases++;
        $display("PASS %-30s sent=%0d/%0d delivered=%0d/%0d flushed=%0d/%0d",
            case_name,accepted[0],accepted[1],delivered[0],delivered[1],discarded[0],discarded[1]);
    endtask
    task automatic finish_good();
        fdi_lp_valid_i=0; rdi_tx_allow_i=3;
        repeat(24) tick();
        assert(error_o==0 && active_o==3) else $fatal(1,"%s: final state",case_name);
        assert(expected_a.size()==0 && expected_b.size()==0 && wire_a.size()==0 && wire_b.size()==0)
            else $fatal(1,"%s: undelivered data",case_name);
        for(int e=0;e<2;e++) begin
            assert(accepted[e]==delivered[e]+discarded[e]+filtered[e])
                else $fatal(1,"%s: conservation",case_name);
            assert(sb_credits_o[e]==2) else $fatal(1,"Sideband credits not returned");
        end
        assert(cap_phase[0]==4 && cap_phase[1]==2 && sb_tx_count_o[0]==6 && sb_tx_count_o[1]==4)
            else $fatal(1,"%s: capability/activation sequence incomplete",case_name);
        pass_case();
    endtask
    task automatic run_streams(input int n0,n1,input bit random_stalls=0,
        input bit drain=1,input int stall_target=-1,input bit saturate=0);
        int base[2],goal[2],sent,remaining;
        bit stalled_once,offer;
        base[0]=accepted_beats[0]; base[1]=accepted_beats[1];
        goal[0]=n0*4; goal[1]=n1*4;
        stalled_once=0; remaining=0;
        for(int cycle=0;cycle<30000;cycle++) begin
            tick();
            for(int e=0;e<2;e++) begin
                sent=accepted_beats[e]-base[e];
                if(!fdi_lp_valid_i[e] || last_fire[e]) begin
                    offer=sent<goal[e];
                    if(random_stalls && offer && sent%4==0) offer=(random_word()&3)!=0;
                    fdi_lp_valid_i[e]=offer;
                    if(offer) begin
                        candidate=(e==0) ? fixture_a[(sent/4)%256] : fixture_b[(sent/4)%256];
                        fdi_lp_data_i[e]=candidate[(sent%4)*512+:512];
                    end
                end
                rdi_tx_allow_i[e]=random_stalls ? ((random_word()&3)!=0) : 1'b1;
            end
            if(saturate && cycle<100) rdi_tx_allow_i=0;
            if(saturate && cycle==80)
                assert(tx_full_o==3 && fdi_pl_trdy_o==0 && accepted[0]==4 && accepted[1]==4)
                    else $fatal(1,"TX saturation/reservation failed");
            if(stall_target>=0 && !stalled_once && dut.tx_valid[0] && wire_index[0]==stall_target) begin
                remaining=8; stalled_once=1;
            end
            if(remaining>0) begin rdi_tx_allow_i[0]=0; remaining--; end
            if(accepted_beats[0]-base[0]==goal[0] && accepted_beats[1]-base[1]==goal[1] &&
                fdi_lp_valid_i==0 && (!drain ||
                (expected_a.size()==0 && expected_b.size()==0 && wire_a.size()==0 && wire_b.size()==0))) begin
                if(stall_target>=0) assert(stalled_once) else $fatal(1,"Target stall not exercised");
                return;
            end
        end
        $fatal(1,"%s: traffic timeout",case_name);
    endtask
    task automatic wait_error(input int endpoint,input error_t cause,input bit peer_error=1);
        for(int i=0;i<200;i++) begin
            tick();
            if(error_o[endpoint]!=0) begin
                assert(error_o[endpoint]==cause) else $fatal(1,"%s: error %0d expected %0d",case_name,error_o[endpoint],cause);
                repeat(30) tick();
                assert(error_o[endpoint]==cause && !active_o[endpoint] && !fdi_pl_valid_o[endpoint])
                    else $fatal(1,"Sticky error/delivery gating");
                if(peer_error) assert(error_o[1-endpoint]==ERR_REMOTE)
                    else $fatal(1,"%s: peer LinkError not coordinated: %h",case_name,error_o);
                pass_case(); return;
            end
        end
        $fatal(1,"%s: missing expected error",case_name);
    endtask
    task automatic reset_and_restart();
        rst_n=0; fdi_lp_valid_i=0; mainband_xor_i=0;
        for(int e=0;e<2;e++) alteration[e]=0;
        repeat(4) tick(); rst_n=1;
        wait_active();
        run_streams(16,16);
        finish_good();
    endtask

    initial begin
        $readmemh("tb/fixtures/a_fdi.hex",fixture_a);
        $readmemh("tb/fixtures/b_fdi.hex",fixture_b);
        if(!$value$plusargs("SEED=%d",seed)) seed=1;
        rng=seed==0 ? 1 : seed;
        if($test$plusargs("TRACE")) begin
            $dumpfile("build/cxl_flit_link.vcd"); $dumpvars(0,tb_cxl_link);
        end
        $display("CXL FLIT LINK seed=%0d",seed);
        start_case("startup_and_idle"); finish_good();
        start_case("single_A_to_B"); run_streams(1,0); finish_good();
        start_case("single_B_to_A"); run_streams(0,1); finish_good();
        start_case("full_duplex_256_flits"); run_streams(256,256);
        assert(max_output_streak[0]>=32 && max_output_streak[1]>=32)
            else $fatal(1,"RX could not sustain back-to-back flits");
        finish_good();
        start_case("random_gaps_and_TX_stalls"); run_streams(256,256,1); finish_good();
        start_case("TX_FIFO_saturation"); run_streams(32,32,0,1,-1,1); finish_good();
        for(int beat=0;beat<4;beat++) begin
            start_case($sformatf("RDI_stall_at_beat_%0d",beat));
            run_streams(16,16,0,1,beat); finish_good();
        end
        for(int n=1;n<=4;n++) begin
            start_case($sformatf("reset_after_TX_beat_%0d",n-1));
            rdi_tx_allow_i=0;
            while(accepted_beats[0]<n) begin
                tick();
                if(!fdi_lp_valid_i[0] || last_fire[0]) begin
                    fdi_lp_valid_i[0]=1;
                    fdi_lp_data_i[0]=fixture_a[0][accepted_beats[0]*512+:512];
                end
            end
            reset_and_restart();
        end
        for(int n=1;n<=4;n++) begin
            start_case($sformatf("reset_after_RX_beat_%0d",n-1));
            run_streams(1,0,0,0);
            while(phy_received_beats[1]<n) tick();
            assert(delivered[0]==0) else $fatal(1,"RX reset occurred too late");
            reset_and_restart();
        end
        start_case("PHY_not_ready",0); phy_enable_i=0;
        repeat(30) begin tick(); assert(active_o==0 && fdi_pl_trdy_o==0 && error_o==0); end
        phy_enable_i=3; wait_active(); finish_good();
        start_case("receiver_activation_wait",0); protocol_rx_ready[1]=0;
        while(!fdi_pl_rx_active_req_o[1]) tick();
        repeat(20) begin tick(); assert(active_o==0); end
        protocol_rx_ready=3; wait_active(); finish_good();

        start_case("CRC0_error"); alteration[0][8*10]=1;
        run_streams(1,0,0,0); wait_error(1,ERR_CRC);
        start_case("CRC1_error"); alteration[0][8*180+3]=1;
        run_streams(1,0,0,0); wait_error(1,ERR_CRC);
        start_case("CRC_field_error"); alteration[0][8*254]=1;
        run_streams(1,0,0,0); wait_error(1,ERR_CRC);
        start_case("reverse_CRC_error"); alteration[1][8*180]=1;
        run_streams(0,1,0,0); wait_error(0,ERR_CRC);
        start_case("unsupported_header"); modified=reference_format(fixture_a[0]);
        modified[7:0]=8'hc0; modified[252*8+:16]=reference_crc(modified[1023:0]);
        alteration[0]=modified ^ reference_format(fixture_a[0]);
        run_streams(1,0,0,0); wait_error(1,ERR_HEADER);
        start_case("unnegotiated_Stack1"); modified=reference_format(fixture_a[0]);
        modified[5]=1; modified[252*8+:16]=reference_crc(modified[1023:0]);
        alteration[0]=modified ^ reference_format(fixture_a[0]);
        run_streams(1,0,0,0); wait_error(1,ERR_HEADER);
        start_case("reserved_header_ignored"); modified=reference_format(fixture_a[0]);
        modified[3:0]=4'hf; modified[15:8]=8'haa;
        modified[252*8+:16]=reference_crc(modified[1023:0]);
        alteration[0]=modified ^ reference_format(fixture_a[0]);
        run_streams(1,0); finish_good();
        start_case("reserved_bytes_ignored"); alteration[0][242*8+:80]='1;
        run_streams(1,0); finish_good();
        start_case("adapter_NOP_filter"); alteration[0]=reference_format(fixture_a[0]);
        expect_nop[0]=1; run_streams(1,0);
        assert(filtered[0]==1 && delivered[0]==0) else $fatal(1,"NOP delivered to protocol");
        finish_good();

        start_case("SB_control_parity",0); sideband_xor_i[0][62]=1;
        wait_error(1,ERR_SB_PARITY);
        start_case("SB_data_parity",0); sideband_xor_i[0][64]=1;
        wait_error(1,ERR_SB_PARITY);
        start_case("unsupported_adapter_mode",0); adapter_caps_i[1][2]=0;
        wait_error(0,ERR_MODE);
        start_case("unsupported_CXL_mode",0); cxl_caps_i[1][2]=0;
        wait_error(0,ERR_MODE);
        start_case("negotiation_timeout",0); sb_drop_i=1;
        repeat(150) tick();
        assert((error_o[0]==ERR_TIMEOUT || error_o[1]==ERR_TIMEOUT) && active_o==0)
            else $fatal(1,"Missing negotiation timeout");
        pass_case();
        start_case("negotiation_total_deadline",0); sb_allow_i=0;
        for(int cycle=0;cycle<160 && error_o==0;cycle++) begin
            tick(); sb_allow_i=(cycle%16)==0 ? 2'b11 : 2'b00;
        end
        assert((error_o[0]==ERR_TIMEOUT || error_o[1]==ERR_TIMEOUT) && active_o==0)
            else $fatal(1,"Progress incorrectly restarted the total negotiation deadline");
        pass_case();
        start_case("unexpected_SB_message");
        sb_inject_packet_i[1]=sb_message(0,8'hff,0,0,0);
        sb_inject_valid_i[1]=1; tick(); sb_inject_valid_i=0;
        wait_error(1,ERR_SB_PROTOCOL);
        start_case("unexpected_startup_message",0); sb_allow_i=0;
        repeat(16) tick();
        sb_inject_packet_i[1]=sb_message(0,8'hff,0,0,0);
        sb_inject_valid_i[1]=1; sb_allow_i=3; tick(); sb_inject_valid_i=0;
        wait_error(1,ERR_SB_PROTOCOL);
        start_case("Stall_refreshes_timeout",0); sb_allow_i=0;
        repeat(16) tick();
        repeat(10) begin
            sb_inject_packet_i[0]=sb_message(1,1,0,16'hffff,0);
            sb_inject_packet_i[1]=sb_inject_packet_i[0]; sb_inject_valid_i=3;
            tick(); sb_inject_valid_i=0;
            repeat(9) tick();
            assert(error_o==0 && active_o==0) else $fatal(1,"Stall did not refresh timeout");
        end
        sb_allow_i=3; wait_active(); finish_good();
        start_case("reset_during_negotiation",0);
        repeat(20) tick(); reset_and_restart();
        start_case("PHY_loss_is_sticky"); phy_enable_i[1]=0;
        wait_error(1,ERR_PHY);
        start_case("FDI_source_midflit_bubble");
        fdi_lp_data_i[0]=fixture_a[0][511:0]; fdi_lp_valid_i[0]=1;
        while(accepted_beats[0]<1) tick();
        fdi_lp_valid_i=0; wait_error(0,ERR_FRAME);
        $display("LINK SUMMARY: %0d cases passed, seed=%0d",cases,seed);
        $finish;
    end
    initial begin #10000000; $fatal(1,"Global CXL test timeout"); end
endmodule
