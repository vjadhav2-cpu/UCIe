`timescale 1ns/1ps
module tb_sideband;
    import ucie_flit_pkg::*;
    logic clk=0;
    always #5 clk=~clk;
    logic rst_n=0,allow_i=0,drop_i=0,valid_i=0;
    sb_packet_t packet_i=0,xor_mask_i=0,packet_o;
    logic ready_o,credit_return_o,valid_o;
    sb_packet_t expected[$],value;
    int accepted=0,received=0,credit=2,discarded=0,cycles=0,first_accept=-1;
    bit fired=0;
    sb_packet_t phy_packet_i='0;
    logic phy_valid_i=0,phy_ready_o,phy_drop_i=0;
    wire phy_allow_i=allow_i;
    ucie_sideband_transport dut(.*);
    // Receive router, driven on its own.
    sb_packet_t r_in='0,r_adapter,r_phy;
    logic r_valid=0,r_awake=0,r_pending,r_overflow,r_adapter_valid,r_phy_valid;
    ucie_sideband_router #(.DEPTH(8)) router(.clk(clk),.rst_n(rst_n),.packet_i(r_in),.valid_i(r_valid),
        .adapter_awake_i(r_awake),.pending_o(r_pending),.overflow_o(r_overflow),
        .adapter_packet_o(r_adapter),.adapter_valid_o(r_adapter_valid),
        .phy_packet_o(r_phy),.phy_valid_o(r_phy_valid));
    sb_packet_t r_exp[$];
    int r_phy_count=0;
    always @(posedge clk) if (!rst_n) r_exp.delete();
    else begin
        if (r_adapter_valid) begin
            assert(r_awake && r_exp.size()>0 && r_adapter===r_exp[0]) else $fatal(1,"Router delivery");
            void'(r_exp.pop_front());
        end
        if (r_phy_valid) begin
            assert(r_valid && r_phy===r_in) else $fatal(1,"Router PHY packet");
            r_phy_count++;
        end
    end
    // Two-source phase: per-source order and alternation.
    bit shared=0;
    sb_packet_t from_phy[$];
    int phy_sent=0,phy_got=0,waited_a=0,waited_p=0;
    always @(posedge clk) if (shared && rst_n) begin
        if (phy_valid_i && phy_ready_o) begin from_phy.push_back(phy_packet_i); phy_sent++; end
        if (allow_i) begin
            waited_a=(credit<2 && !credit_return_o) ? waited_a+1 : 0;
            waited_p=(phy_valid_i && !phy_ready_o) ? waited_p+1 : 0;
            assert(waited_a<=1 && waited_p<=1) else $fatal(1,"Sideband source starved");
        end
        assert(!(phy_ready_o && credit_return_o)) else $fatal(1,"Two sources in one clock");
    end
    always @(posedge clk) begin
        cycles++;
        fired=rst_n && valid_i && ready_o;
        if (!rst_n) begin
            discarded+=expected.size(); expected.delete(); credit=2;
        end else begin
            assert (ready_o==(credit!=0)) else $fatal(1,"Credit/space mismatch");
            if (fired) begin
                expected.push_back(packet_i); accepted++; credit--;
                if (first_accept<0) first_accept=cycles;
            end
            if (credit_return_o) credit++;
            assert (credit>=0 && credit<=2) else $fatal(1,"Credit conservation");
            if (valid_o && shared && packet_o[127]) begin
                assert(from_phy.size()>0 && packet_o===from_phy[0]) else $fatal(1,"PHY message order/data");
                void'(from_phy.pop_front()); phy_got++;
            end else if (valid_o) begin
                assert (expected.size()>0) else $fatal(1,"Unexpected sideband packet");
                value=expected.pop_front();
                assert (packet_o===value) else $fatal(1,"Sideband ordering/data mismatch");
                received++;
            end
        end
    end
    bit phy_fired=0;
    always @(posedge clk) phy_fired=rst_n && phy_valid_i && phy_ready_o;
    // Expected Adapter packets enter the reference at the clock edge.
    task automatic hold_push(input sb_packet_t q);
        fork begin @(posedge clk); #1 r_exp.push_back(q); end join_none
    endtask
    task automatic reset_model();
        @(negedge clk); rst_n=0; valid_i=0; allow_i=0;
        repeat(3) @(negedge clk);
        rst_n=1;
    endtask
    initial begin
        reset_model();
        packet_i=sb_message(1,1,0,0,64'h20008e); valid_i=1;
        while(accepted<2) begin
            @(negedge clk);
            if(fired) packet_i[127:64]++;
        end
        repeat(8) begin
            @(negedge clk);
            assert(!ready_o && credit==0 && received==0) else $fatal(1,"Two-slot credit exhaustion");
        end
        allow_i=1;
        while(accepted<16) begin
            @(negedge clk);
            if(fired) packet_i[127:64]++;
        end
        valid_i=0;
        repeat(10) @(negedge clk);
        assert(received==16 && credit==2 && expected.size()==0) else $fatal(1,"Credit recovery");
        $display("PASS sideband_credit_exhaustion_and_recovery");
        for(int i=0;i<100;i++) begin
            @(negedge clk);
            allow_i=(i%5)!=0;
            if(!valid_i || fired) begin
                valid_i=1;
                packet_i={64'(i),64'h1234_5678};
            end
        end
        // Retain any blocked final word until it is accepted.
        allow_i=1;
        while(valid_i && !fired) @(negedge clk);
        valid_i=0;
        repeat(10) @(negedge clk);
        assert(accepted==received && expected.size()==0) else $fatal(1,"Random pause drain");
        $display("PASS sideband_pause_and_order");
        @(negedge clk); allow_i=0; valid_i=1; packet_i='1;
        repeat(5) @(negedge clk);
        reset_model();
        allow_i=1;
        repeat(10) @(negedge clk);
        assert(accepted==received+discarded && discarded==2 && credit==2)
            else $fatal(1,"Sideband reset flush");
        $display("PASS sideband_reset_flush");
        // Both sources busy, link paused at random. Bit 127 marks PHY packets.
        shared=1;
        for (int i=0;i<600;i++) begin
            @(negedge clk);
            allow_i=$urandom_range(3)!=0;
            if (!valid_i || fired) begin valid_i=i<200 || $urandom_range(1)!=0; packet_i={32'h0,32'(i),64'h5a}; end
            if (!phy_valid_i || phy_fired) begin
                phy_valid_i=i<200 || $urandom_range(1)!=0; phy_packet_i={32'h8000_0000,32'(i),64'ha5};
            end
        end
        allow_i=1;
        repeat(20) begin
            @(negedge clk);
            if (fired) valid_i=0;
            if (phy_fired) phy_valid_i=0;
        end
        assert(!valid_i && !phy_valid_i && phy_sent>150 && phy_got==phy_sent && expected.size()==0 && credit==2)
            else $fatal(1,"Shared link: PHY %0d/%0d",phy_got,phy_sent);
        $display("PASS sideband_two_sources_share_fairly");
        // Adapter queue full and link stopped: a PHY message is next or next but one.
        allow_i=0; valid_i=1; repeat(4) @(negedge clk);
        assert(!ready_o && !phy_ready_o) else $fatal(1,"Accepted while stopped");
        valid_i=0; phy_valid_i=1; phy_packet_i={32'h8000_0000,32'hffff,64'ha5};
        repeat(4) begin @(negedge clk); assert(!phy_fired) else $fatal(1,"PHY sent while stopped"); end
        allow_i=1; repeat(2) begin @(negedge clk); if (phy_fired) phy_valid_i=0; end
        assert(!phy_valid_i) else $fatal(1,"PHY message stuck behind the Adapter queue");
        repeat(6) @(negedge clk);
        $display("PASS sideband_PHY_message_passes_full_adapter_queue");
        // Router: every destination and source code, good and bad parity, random wake.
        for (int i=0;i<2000;i++) begin
            automatic sb_packet_t p={$urandom,$urandom,$urandom,$urandom};
            automatic bit bad=$urandom_range(3)==0,phy;
            p[63]=^p[127:64]; p[62]=^p[61:0];
            if (bad) p[$urandom_range(127)]^=1'b1;
            phy=!bad && p[58:56]==6;
            r_in=p; r_valid=r_exp.size()<8 && $urandom_range(2)!=0; r_awake=$urandom_range(2)==0;
            #1;
            assert(r_phy_valid==(r_valid && phy) && !r_overflow && (!r_adapter_valid || r_awake))
                else $fatal(1,"Router decision for %h",p);
            if (r_valid && !phy) begin sb_packet_t q; q=p; hold_push(q); end
            @(negedge clk);
        end
        r_valid=0; r_awake=1; repeat(12) @(negedge clk);
        assert(r_exp.size()==0 && !r_pending && r_phy_count>50) else $fatal(1,"Router drain");
        $display("PASS router_destination_parity_and_wake");
        // Sleeping Adapter, full queue: PHY traffic still passes; a ninth message is flagged.
        r_awake=0; r_valid=1; r_in=sb_message(0,3,1,0,0);
        repeat(8) begin #1 assert(!r_overflow) else $fatal(1,"Early overflow"); hold_push(r_in); @(negedge clk); end
        #1 assert(r_overflow && !r_adapter_valid) else $fatal(1,"Overflow not flagged");
        r_in=sb_message(0,1,8'h0a,0,0,1);
        #1 assert(r_phy_valid && !r_overflow) else $fatal(1,"PHY message blocked by the Adapter queue");
        @(negedge clk); r_valid=0; r_awake=1; repeat(12) @(negedge clk);
        assert(r_exp.size()==0) else $fatal(1,"Router recovery");
        $display("PASS router_overflow_flag_and_PHY_bypass");
        $display("SIDEBAND SUMMARY: 7 cases passed");
        $finish;
    end
    initial begin #1000000; $fatal(1,"Sideband test timeout"); end
endmodule
