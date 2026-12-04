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
    ucie_sideband_transport dut(.*);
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
            if (valid_o) begin
                assert (expected.size()>0) else $fatal(1,"Unexpected sideband packet");
                value=expected.pop_front();
                assert (packet_o===value) else $fatal(1,"Sideband ordering/data mismatch");
                received++;
            end
        end
    end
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
        $display("SIDEBAND SUMMARY: 3 cases passed");
        $finish;
    end
    initial begin #100000; $fatal(1,"Sideband test timeout"); end
endmodule
