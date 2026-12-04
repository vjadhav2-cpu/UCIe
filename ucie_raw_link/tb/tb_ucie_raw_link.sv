`timescale 1ns/1ps

module tb_ucie_raw_link #(
    parameter int DATA_WIDTH = 512,
    parameter int FIFO_DEPTH = 4,
    parameter int CHANNEL_STAGES = 2
);
    localparam int CAPACITY = 2*FIFO_DEPTH + CHANNEL_STAGES;
    localparam int ZERO = 0, ONES = 1, COUNTER = 2, RANDOM_DATA = 3;
    localparam int ALWAYS_READY = 0, RANDOM_STALLS = 1;
    localparam int STALL_B = 2, STALL_A = 3, STALL_BOTH = 4;

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, channel_ready = 0;
    logic [DATA_WIDTH-1:0] a_tx_data = '0, b_tx_data = '0;
    logic a_tx_valid = 0, b_tx_valid = 0;
    logic a_tx_ready, b_tx_ready;
    logic [DATA_WIDTH-1:0] a_rx_data, b_rx_data;
    logic a_rx_valid, b_rx_valid;
    logic a_rx_ready = 0, b_rx_ready = 0;
    logic a_active, b_active;
    logic a_tx_full, a_rx_full, b_tx_full, b_rx_full;
    logic [$clog2(FIFO_DEPTH):0] a_tx_occupancy, a_rx_occupancy;
    logic [$clog2(FIFO_DEPTH):0] b_tx_occupancy, b_rx_occupancy;

    ucie_raw_link_top #(
        .DATA_WIDTH(DATA_WIDTH), .FIFO_DEPTH(FIFO_DEPTH),
        .CHANNEL_STAGES(CHANNEL_STAGES)
    ) dut (
        .clk(clk), .rst_n(rst_n), .channel_ready_i(channel_ready),
        .a_tx_data_i(a_tx_data), .a_tx_valid_i(a_tx_valid), .a_tx_ready_o(a_tx_ready),
        .a_rx_data_o(a_rx_data), .a_rx_valid_o(a_rx_valid), .a_rx_ready_i(a_rx_ready),
        .b_tx_data_i(b_tx_data), .b_tx_valid_i(b_tx_valid), .b_tx_ready_o(b_tx_ready),
        .b_rx_data_o(b_rx_data), .b_rx_valid_o(b_rx_valid), .b_rx_ready_i(b_rx_ready),
        .a_active_o(a_active), .b_active_o(b_active),
        .a_tx_full_o(a_tx_full), .a_rx_full_o(a_rx_full),
        .b_tx_full_o(b_tx_full), .b_rx_full_o(b_rx_full),
        .a_tx_occupancy_o(a_tx_occupancy), .a_rx_occupancy_o(a_rx_occupancy),
        .b_tx_occupancy_o(b_tx_occupancy), .b_rx_occupancy_o(b_rx_occupancy)
    );

    logic [DATA_WIDTH-1:0] expected_ab[$], expected_ba[$];
    logic [DATA_WIDTH-1:0] expected_word;
    logic [31:0] rng_q;
    int unsigned seed = 1;
    int accepted_a = 0, accepted_b = 0;
    int received_a = 0, received_b = 0;
    int discarded_ab = 0, discarded_ba = 0;
    int streak_a = 0, streak_b = 0, max_streak_a = 0, max_streak_b = 0;
    int stalled_rx_a = 0, stalled_rx_b = 0;
    int cases_passed = 0;
    bit a_fired = 0, b_fired = 0;
    string case_name = "initial_reset";

    function automatic logic [31:0] next_rand();
        logic [31:0] x;
        x = rng_q;
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        rng_q = x;
        return x;
    endfunction

    function automatic logic [DATA_WIDTH-1:0] payload(
        input int pattern, input int sequence_id, input bit from_b
    );
        logic [DATA_WIDTH-1:0] result;
        result = '0;
        case (pattern)
            ZERO: result = '0;
            ONES: result = '1;
            RANDOM_DATA:
                for (int w = 0; w < DATA_WIDTH; w += 32)
                    result[w +: 32] = next_rand();
            default:
                for (int w = 0; w < DATA_WIDTH; w += 32)
                    result[w +: 32] = 32'(sequence_id) ^
                        (32'h9e37_79b9 * 32'(w/32+1)) ^
                        (from_b ? 32'hba00_0000 : 32'hab00_0000);
        endcase
        return result;
    endfunction

    // Drivers run on falling edges. Scoreboards sample accepted transfers on
    // rising edges, before sequential DUT state updates. Payloads are treated as
    // opaque words; no expected CRC, header, or RTL-internal state is duplicated.
    always @(posedge clk) begin
        a_fired = rst_n && a_tx_valid && a_tx_ready;
        b_fired = rst_n && b_tx_valid && b_tx_ready;
        if (!rst_n) begin
            discarded_ab += expected_ab.size();
            discarded_ba += expected_ba.size();
            expected_ab.delete();
            expected_ba.delete();
            streak_a = 0;
            streak_b = 0;
            assert (!a_active && !b_active && !a_tx_ready && !b_tx_ready &&
                    !a_rx_valid && !b_rx_valid)
                else $fatal(1, "%s: handshake visible during reset", case_name);
        end else begin
            if (a_fired) begin
                expected_ab.push_back(a_tx_data);
                accepted_a++;
            end
            if (b_fired) begin
                expected_ba.push_back(b_tx_data);
                accepted_b++;
            end
            if (b_rx_valid && b_rx_ready) begin
                assert (expected_ab.size() > 0)
                    else $fatal(1, "%s: unexpected/duplicate output at B", case_name);
                expected_word = expected_ab.pop_front();
                assert (b_rx_data === expected_word)
                    else $fatal(1, "%s: A->B mismatch at output %0d", case_name, received_b);
                received_b++;
                streak_b++;
                if (streak_b > max_streak_b) max_streak_b = streak_b;
            end else streak_b = 0;
            if (a_rx_valid && a_rx_ready) begin
                assert (expected_ba.size() > 0)
                    else $fatal(1, "%s: unexpected/duplicate output at A", case_name);
                expected_word = expected_ba.pop_front();
                assert (a_rx_data === expected_word)
                    else $fatal(1, "%s: B->A mismatch at output %0d", case_name, received_a);
                received_a++;
                streak_a++;
                if (streak_a > max_streak_a) max_streak_a = streak_a;
            end else streak_a = 0;
            if (a_rx_valid && !a_rx_ready) stalled_rx_a++;
            if (b_rx_valid && !b_rx_ready) stalled_rx_b++;
            assert (expected_ab.size() <= CAPACITY && expected_ba.size() <= CAPACITY)
                else $fatal(1, "%s: more accepted words than transport storage", case_name);
            assert (int'(a_tx_occupancy) <= FIFO_DEPTH && int'(a_rx_occupancy) <= FIFO_DEPTH &&
                    int'(b_tx_occupancy) <= FIFO_DEPTH && int'(b_rx_occupancy) <= FIFO_DEPTH)
                else $fatal(1, "%s: FIFO overflow", case_name);
        end
    end

    task automatic wait_active();
        for (int i = 0; i < 20; i++) begin
            @(negedge clk);
            if (a_active && b_active) return;
        end
        $fatal(1, "%s: startup timeout", case_name);
    endtask

    task automatic begin_case(input string name, input bit enable_channel = 1);
        @(negedge clk);
        case_name = name;
        rst_n = 0;
        channel_ready = 0;
        a_tx_valid = 0;
        b_tx_valid = 0;
        a_rx_ready = 0;
        b_rx_ready = 0;
        accepted_a = 0;
        accepted_b = 0;
        received_a = 0;
        received_b = 0;
        discarded_ab = 0;
        discarded_ba = 0;
        max_streak_a = 0;
        max_streak_b = 0;
        stalled_rx_a = 0;
        stalled_rx_b = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        channel_ready = enable_channel;
        if (enable_channel) wait_active();
    endtask

    task automatic finish_case();
        // Continue consuming after the final expected word to catch trailing
        // duplicates, rather than ending the test at the first matching count.
        a_tx_valid = 0;
        b_tx_valid = 0;
        a_rx_ready = 1;
        b_rx_ready = 1;
        repeat (2*FIFO_DEPTH + CHANNEL_STAGES + 4) @(negedge clk);
        assert (expected_ab.size() == 0 && expected_ba.size() == 0)
            else $fatal(1, "%s: undelivered traffic", case_name);
        assert (accepted_a == received_b + discarded_ab &&
                accepted_b == received_a + discarded_ba)
            else $fatal(1, "%s: accepted/delivered/discarded count mismatch", case_name);
        assert (a_tx_occupancy == 0 && a_rx_occupancy == 0 &&
                b_tx_occupancy == 0 && b_rx_occupancy == 0)
            else $fatal(1, "%s: FIFO not drained", case_name);
        cases_passed++;
        $display("PASS %-25s A->B accepted=%0d delivered=%0d reset_flushed=%0d; B->A accepted=%0d delivered=%0d reset_flushed=%0d",
                 case_name, accepted_a, received_b, discarded_ab,
                 accepted_b, received_a, discarded_ba);
    endtask

    task automatic run_traffic(
        input int count_a, input int count_b,
        input int pattern = COUNTER, input int stalls = ALWAYS_READY
    );
        int base_a, base_b;
        bit offered_a, offered_b;
        base_a = accepted_a;
        base_b = accepted_b;
        for (int cycle = 0; cycle < 20000; cycle++) begin
            @(negedge clk);
            // A pending word can only change after a recorded rising-edge
            // handshake. Looking at current ready here would be incorrect:
            // ready can change after the accepting edge as FIFO state updates.
            if (!a_tx_valid || a_fired) begin
                offered_a = ((accepted_a-base_a) < count_a);
                if (stalls == RANDOM_STALLS && offered_a)
                    offered_a = ((next_rand() & 3) != 0);
                a_tx_valid = offered_a;
                if (offered_a) a_tx_data = payload(pattern, accepted_a, 0);
            end
            if (!b_tx_valid || b_fired) begin
                offered_b = ((accepted_b-base_b) < count_b);
                if (stalls == RANDOM_STALLS && offered_b)
                    offered_b = ((next_rand() & 3) != 0);
                b_tx_valid = offered_b;
                if (offered_b) b_tx_data = payload(pattern, accepted_b, 1);
            end
            a_rx_ready = 1;
            b_rx_ready = 1;
            case (stalls)
                RANDOM_STALLS: begin
                    a_rx_ready = ((next_rand() & 3) != 0);
                    b_rx_ready = ((next_rand() & 3) != 0);
                end
                STALL_B: b_rx_ready = (cycle >= 80);
                STALL_A: a_rx_ready = (cycle >= 80);
                STALL_BOTH: begin
                    a_rx_ready = (cycle >= 80);
                    b_rx_ready = (cycle >= 80);
                end
                default: ;
            endcase

            if (cycle == 70 && (stalls == STALL_B || stalls == STALL_BOTH)) begin
                assert (a_tx_full && b_rx_full && !a_tx_ready &&
                        expected_ab.size() == CAPACITY)
                    else $fatal(1, "%s: A->B did not saturate/backpressure correctly", case_name);
                if (stalls == STALL_B)
                    assert (received_a >= 32)
                        else $fatal(1, "Stalling A->B also blocked B->A");
            end
            if (cycle == 70 && (stalls == STALL_A || stalls == STALL_BOTH)) begin
                assert (b_tx_full && a_rx_full && !b_tx_ready &&
                        expected_ba.size() == CAPACITY)
                    else $fatal(1, "%s: B->A did not saturate/backpressure correctly", case_name);
                if (stalls == STALL_A)
                    assert (received_b >= 32)
                        else $fatal(1, "Stalling B->A also blocked A->B");
            end
            if ((accepted_a-base_a) == count_a && (accepted_b-base_b) == count_b &&
                !a_tx_valid && !b_tx_valid &&
                expected_ab.size() == 0 && expected_ba.size() == 0)
                return;
        end
        $fatal(1, "%s: traffic timeout", case_name);
    endtask

    initial begin
        if ((DATA_WIDTH % 32) != 0) $fatal(1, "Test patterns require width divisible by 32");
        if (!$value$plusargs("SEED=%d", seed)) seed = 1;
        rng_q = (seed == 0) ? 32'h1 : seed;
        if ($test$plusargs("TRACE")) begin
            $dumpfile("build/raw_link.vcd");
            $dumpvars(0, tb_ucie_raw_link);
        end
        $display("RAW LINK width=%0d depth=%0d channel_stages=%0d seed=%0d",
                 DATA_WIDTH, FIFO_DEPTH, CHANNEL_STAGES, seed);

        begin_case("reset_and_startup", 0);
        @(negedge clk);
        a_tx_valid = 1;
        b_tx_valid = 1;
        a_tx_data = '0;
        b_tx_data = '1;
        repeat (10) begin
            @(negedge clk);
            assert (!a_active && !b_active && !a_tx_ready && !b_tx_ready &&
                    !a_rx_valid && !b_rx_valid && accepted_a == 0 && accepted_b == 0)
                else $fatal(1, "Traffic accepted before channel readiness");
        end
        channel_ready = 1;
        run_traffic(1, 1);
        finish_case();

        begin_case("active_idle");
        run_traffic(0, 0);
        finish_case();

        begin_case("single_A_to_B");
        run_traffic(1, 0);
        finish_case();

        begin_case("single_B_to_A");
        run_traffic(0, 1);
        finish_case();

        begin_case("back_to_back_A_to_B");
        run_traffic(128, 0);
        assert (max_streak_b >= 32) else $fatal(1, "A->B sustained throughput failed");
        finish_case();

        begin_case("back_to_back_B_to_A");
        run_traffic(0, 128);
        assert (max_streak_a >= 32) else $fatal(1, "B->A sustained throughput failed");
        finish_case();

        begin_case("full_duplex");
        run_traffic(256, 256);
        assert (max_streak_a >= 32 && max_streak_b >= 32)
            else $fatal(1, "Full-duplex sustained throughput failed");
        finish_case();

        begin_case("long_B_stall");
        run_traffic(128, 128, COUNTER, STALL_B);
        assert (stalled_rx_b >= 60) else $fatal(1, "Long B stall not exercised");
        finish_case();

        begin_case("long_A_stall");
        run_traffic(128, 128, COUNTER, STALL_A);
        assert (stalled_rx_a >= 60) else $fatal(1, "Long A stall not exercised");
        finish_case();

        begin_case("both_full_then_drain");
        run_traffic(128, 128, COUNTER, STALL_BOTH);
        finish_case();

        begin_case("all_zero_payloads");
        run_traffic(64, 64, ZERO);
        finish_case();

        begin_case("all_one_payloads");
        run_traffic(64, 64, ONES);
        finish_case();

        begin_case("random_payloads_and_stalls");
        run_traffic(512, 512, RANDOM_DATA, RANDOM_STALLS);
        assert (stalled_rx_a > 0 && stalled_rx_b > 0)
            else $fatal(1, "Random stalls not exercised");
        finish_case();

        begin_case("reset_in_flight");
        // Fill TX FIFOs, both channel pipelines, and RX FIFOs. Hold any
        // unaccepted source word stable until reset explicitly aborts it.
        repeat (40) begin
            @(negedge clk);
            if (!a_tx_valid || a_fired) begin
                a_tx_valid = 1;
                a_tx_data = payload(COUNTER, accepted_a, 0);
            end
            if (!b_tx_valid || b_fired) begin
                b_tx_valid = 1;
                b_tx_data = payload(COUNTER, accepted_b, 1);
            end
            a_rx_ready = 0;
            b_rx_ready = 0;
        end
        assert (expected_ab.size() == CAPACITY && expected_ba.size() == CAPACITY)
            else $fatal(1, "Reset test did not fill both complete paths");
        rst_n = 0;
        channel_ready = 0;
        a_tx_valid = 0;
        b_tx_valid = 0;
        #1;
        assert (!a_active && !b_active && !a_tx_ready && !b_tx_ready &&
                !a_rx_valid && !b_rx_valid && a_tx_occupancy == 0 &&
                a_rx_occupancy == 0 && b_tx_occupancy == 0 && b_rx_occupancy == 0)
            else $fatal(1, "Asynchronous reset did not clear handshakes/storage validity");
        repeat (3) @(negedge clk);
        assert (discarded_ab == CAPACITY && discarded_ba == CAPACITY)
            else $fatal(1, "Reset scoreboard did not record discarded traffic");
        rst_n = 1;
        channel_ready = 1;
        wait_active();
        run_traffic(64, 64, COUNTER);
        finish_case();

        $display("LINK SUMMARY: %0d cases passed, seed=%0d", cases_passed, seed);
        $finish;
    end

    initial begin
        #10000000;
        $fatal(1, "Global simulation timeout");
    end
endmodule
