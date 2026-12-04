`timescale 1ns/1ps

module tb_ucie_sync_fifo;
    localparam int WIDTH = 32, DEPTH = 4;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0;
    logic push_v = 0, pop_r = 0;
    logic [WIDTH-1:0] push_data = 0, pop_data;
    logic push_r, pop_v, full, empty;
    logic [$clog2(DEPTH):0] occupancy;
    logic [WIDTH-1:0] expected[$];
    logic [WIDTH-1:0] wanted;
    logic [31:0] rng = 32'h2468_ace1;
    int pushes = 0, pops = 0, simultaneous = 0, rejected_pushes = 0;

    ucie_sync_fifo #(.DATA_WIDTH(WIDTH), .DEPTH(DEPTH)) dut (
        .clk(clk), .rst_n(rst_n),
        .push_v(push_v), .push_data(push_data), .push_r(push_r),
        .pop_r(pop_r), .pop_v(pop_v), .pop_data(pop_data),
        .full(full), .empty(empty), .occupancy(occupancy)
    );

    always @(posedge clk) begin
        if (!rst_n) expected.delete();
        else begin
            assert (int'(occupancy) == expected.size()) else $fatal(1, "FIFO occupancy mismatch");
            assert (full == (expected.size() == DEPTH)) else $fatal(1, "FIFO full mismatch");
            assert (empty == (expected.size() == 0)) else $fatal(1, "FIFO empty mismatch");
            assert (push_r == !full && pop_v == !empty) else $fatal(1, "FIFO handshake flags mismatch");
            if (pop_v) begin
                assert (pop_data === expected[0]) else $fatal(1, "FIFO head-peek mismatch");
            end
            if (pop_r && pop_v) begin
                wanted = expected.pop_front();
                assert (pop_data === wanted) else $fatal(1, "FIFO ordering/data mismatch");
                pops++;
            end
            if (push_v && push_r) begin
                expected.push_back(push_data);
                pushes++;
            end
            if (push_v && !push_r) rejected_pushes++;
            if (push_v && push_r && pop_r && pop_v) simultaneous++;
        end
    end

    task automatic drive(input bit wr, input logic [WIDTH-1:0] data, input bit rd);
        @(negedge clk);
        push_v = wr;
        push_data = data;
        pop_r = rd;
        @(posedge clk);
        #1;
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        drive(0, 0, 1); // Empty read must not advance the pointer.
        for (int i = 0; i < DEPTH; i++) drive(1, 32'(i), 0);
        assert (full && int'(occupancy) == DEPTH) else $fatal(1, "FIFO did not fill");
        drive(1, 32'hdead_beef, 0); // Full write is rejected.
        drive(1, 32'hdead_beef, 1); // Full: pop succeeds, push is not accepted.
        drive(1, 32'hdead_beef, 1); // Now there is space: both can succeed.
        for (int i = 0; i < DEPTH+1; i++) drive(0, 0, 1);
        assert (empty) else $fatal(1, "FIFO did not drain");
        $display("PASS fifo_empty_full_and_simultaneous");

        for (int wrap = 0; wrap < 20; wrap++) begin
            for (int i = 0; i < DEPTH; i++) drive(1, 32'(wrap*DEPTH+i), 0);
            for (int i = 0; i < DEPTH; i++) drive(0, 0, 1);
        end
        $display("PASS fifo_pointer_wrap_and_order");

        // Independent queue checks 1000 arbitrary read/write requests, including
        // rejected full writes and empty reads. Rejection is not acceptance.
        for (int i = 0; i < 1000; i++) begin
            rng ^= rng << 13;
            rng ^= rng >> 17;
            rng ^= rng << 5;
            drive(rng[0], rng, rng[1]);
        end
        for (int i = 0; i < DEPTH+1; i++) drive(0, 0, 1);
        $display("PASS fifo_random_push_pop");

        for (int i = 0; i < DEPTH; i++) drive(1, 32'(i+100), 0);
        @(negedge clk);
        push_v = 0;
        pop_r = 0;
        rst_n = 0;
        #1;
        assert (empty && !full && occupancy == 0) else $fatal(1, "FIFO asynchronous reset failed");
        repeat (3) @(negedge clk);
        rst_n = 1;
        drive(1, 32'h1234_5678, 0);
        drive(0, 0, 1);
        drive(0, 0, 0);
        assert (expected.size() == 0 && empty) else $fatal(1, "FIFO stale data after reset");
        assert (simultaneous > 0 && rejected_pushes > 0 && pushes > 100 && pops > 100)
            else $fatal(1, "FIFO coverage missing");
        $display("PASS fifo_reset_with_data_and_restart");
        $display("FIFO SUMMARY: 4 cases passed; pushes=%0d pops=%0d simultaneous=%0d full_rejections=%0d",
                 pushes, pops, simultaneous, rejected_pushes);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "FIFO simulation timeout");
    end
endmodule
