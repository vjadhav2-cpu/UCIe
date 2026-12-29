`timescale 1ns/1ps
// Self-checking testbench for UCIe_rx_path (the standalone RX skeleton in the
// repository root).
//
// Project flit layout used by UCIe_rx_flitparser (bring-up mapping):
//   [255:248] type  [247:232] sequence number  [231:200] header  [15:0] CRC
// The CRC covers bits [255:16], zero-extended to 1024 bits, and is computed
// here by an independent bit-serial model (polynomial 0x8005, seed 0).
//
// Expected behaviour checked by the scoreboard:
//   - every good flit comes out on rx_flit_o, unchanged and in order;
//   - a flit with a CRC, format (type 0) or boundary (type 2 with a zero
//     header) error is dropped and produces one retry request with its
//     sequence number, even when errors arrive on consecutive cycles;
//   - when the output is stalled (rx_ready_i low) the path lowers
//     flit_ready_o instead of losing flits, and a stalled output flit stays
//     stable until it is taken.
module tb_rx_path;
    localparam int FLIT_WIDTH = 256;
    localparam int SEQ_WIDTH  = 16;

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0;

    logic                  flit_valid_i = 0;
    logic [FLIT_WIDTH-1:0] flit_i = '0;
    logic                  flit_ready_o;
    logic                  rx_valid_o;
    logic                  rx_ready_i = 1;
    logic [FLIT_WIDTH-1:0] rx_flit_o;
    logic                  rx_error_o;
    logic                  retry_req_o;
    logic [SEQ_WIDTH-1:0]  retry_seq_o;

    UCIe_rx_path dut (
        .clk(clk), .rst_n(rst_n),
        .flit_valid_i(flit_valid_i), .flit_i(flit_i), .flit_ready_o(flit_ready_o),
        .rx_valid_o(rx_valid_o), .rx_flit_o(rx_flit_o), .rx_ready_i(rx_ready_i),
        .rx_error_o(rx_error_o),
        .retry_req_o(retry_req_o), .retry_seq_o(retry_seq_o)
    );

    // ---------------------------------------------------------------- model
    function automatic logic [15:0] ref_crc(input logic [1023:0] bits_i);
        logic [15:0] c;
        logic fb;
        c = '0;
        for (int i = 0; i < 1024; i++) begin
            fb = c[15] ^ bits_i[i];
            c  = {c[14:0], 1'b0};
            if (fb) c ^= 16'h8005;
        end
        return c;
    endfunction

    function automatic logic [FLIT_WIDTH-1:0] make_flit(input logic [7:0] ftype,
                                                        input logic [15:0] seq,
                                                        input logic [31:0] hdr,
                                                        input logic [31:0] salt);
        logic [FLIT_WIDTH-1:0] f;
        f = '0;
        f[255:248] = ftype;
        f[247:232] = seq;
        f[231:200] = hdr;
        // Payload bits [199:16]: five 32-bit words and 24 more bits.
        for (int w = 0; w < 5; w++) f[16+w*32 +: 32] = salt ^ (32'h9e37_79b9 * 32'(w + 1));
        f[199:176] = salt[23:0];
        f[15:0] = ref_crc({784'b0, f[255:16]});
        return f;
    endfunction

    // ----------------------------------------------------------- scoreboard
    logic [FLIT_WIDTH-1:0] exp_flits[$];
    logic [SEQ_WIDTH-1:0]  exp_retries[$];
    int delivered = 0, retries = 0, stall_cycles = 0, not_ready_cycles = 0;
    logic                  held_valid = 0;
    logic [FLIT_WIDTH-1:0] held_flit;

    always @(posedge clk) begin
        if (rst_n) begin
            // The FIFO must never be offered a flit it cannot take.
            assert (!(dut.u_reorder_fifo.push_valid_i && !dut.u_reorder_fifo.push_ready_o))
                else $fatal(1, "reorder FIFO overflow: a flit was pushed while full");
            // A stalled output flit must stay put until it is taken.
            if (held_valid)
                assert (rx_valid_o && rx_flit_o === held_flit)
                    else $fatal(1, "stalled output flit changed or vanished");
            held_valid = rx_valid_o && !rx_ready_i;
            held_flit  = rx_flit_o;
            if (rx_valid_o && !rx_ready_i) stall_cycles++;
            if (!flit_ready_o) not_ready_cycles++;
            if (rx_valid_o && rx_ready_i) begin
                assert (exp_flits.size() > 0)
                    else $fatal(1, "unexpected output flit seq=%0h", rx_flit_o[247:232]);
                assert (rx_flit_o === exp_flits[0])
                    else $fatal(1, "output flit mismatch: got seq=%0h want seq=%0h",
                                rx_flit_o[247:232], exp_flits[0][247:232]);
                void'(exp_flits.pop_front());
                delivered++;
            end
            if (retry_req_o) begin
                assert (exp_retries.size() > 0)
                    else $fatal(1, "unexpected retry request seq=%0h", retry_seq_o);
                assert (retry_seq_o === exp_retries[0])
                    else $fatal(1, "retry seq mismatch: got %0h want %0h",
                                retry_seq_o, exp_retries[0]);
                void'(exp_retries.pop_front());
                retries++;
            end
        end
    end

    // -------------------------------------------------------------- driving
    task automatic idle(input int n);
        repeat (n) begin
            @(negedge clk);
            flit_valid_i = 0;
        end
    endtask

    // kind: 0 good, 1 CRC error, 2 format error, 3 boundary error
    task automatic send(input int kind, input logic [15:0] seq, input logic [31:0] salt);
        logic [FLIT_WIDTH-1:0] f;
        case (kind)
            // Any nonzero type; the header is nonzero, so type 2 is legal too.
            0: f = make_flit((salt[7:0] == 8'h00) ? 8'h01 : salt[7:0], seq, salt | 32'h1, salt);
            1: begin
                f = make_flit(8'h01, seq, salt | 32'h1, salt);
                f[64 + int'(salt % 128)] ^= 1'b1;          // corrupt one covered bit
            end
            2: f = make_flit(8'h00, seq, salt | 32'h1, salt);  // type 0: format error
            default: f = make_flit(8'h02, seq, 32'h0, salt);   // type 2, header 0: boundary error
        endcase
        if (kind == 0) exp_flits.push_back(f);
        else           exp_retries.push_back(seq);
        @(negedge clk);
        flit_valid_i = 1;
        flit_i       = f;
        // Hold the flit until the path is ready; it is taken at the next edge.
        while (!flit_ready_o) @(negedge clk);
    endtask

    // Random output backpressure: when enabled, rx_ready_i is low about a
    // quarter of the time.
    bit random_bp = 0;
    always @(negedge clk) begin
        if (random_bp) rx_ready_i = ($urandom % 4) != 0;
    end

    task automatic drain_and_check(input string name);
        idle(12);
        wait (exp_flits.size() == 0 && exp_retries.size() == 0 || $time > 9ms);
        assert (exp_flits.size() == 0)
            else $fatal(1, "%s: %0d flits never delivered", name, exp_flits.size());
        assert (exp_retries.size() == 0)
            else $fatal(1, "%s: %0d retry requests missing", name, exp_retries.size());
        $display("PASS %s", name);
    endtask

    logic [31:0] rng = 32'h1357_9bdf;
    function automatic logic [31:0] next_rand();
        rng ^= rng << 13;
        rng ^= rng >> 17;
        rng ^= rng << 5;
        return rng;
    endfunction

    initial begin
        int seed;
        int since_err;
        if ($value$plusargs("SEED=%d", seed)) begin
            rng = 32'(seed) ^ 32'h1357_9bdf;
            process::self().srandom(seed);
        end
        if ($test$plusargs("TRACE")) begin
            $dumpfile("build/rx_path.vcd");
            $dumpvars(0, tb_rx_path);
        end

        repeat (3) @(negedge clk);
        rst_n = 1;
        idle(2);

        // Reference model sanity: the DUT's CRC generator must agree.
        send(0, 16'h0001, 32'h0bad_cafe);
        drain_and_check("single_good_flit");

        send(1, 16'h0002, 32'h1111_0000);
        drain_and_check("single_crc_error_requests_retry");

        send(2, 16'h0003, 32'h2222_0000);
        drain_and_check("format_error_requests_retry");

        send(3, 16'h0004, 32'h3333_0000);
        drain_and_check("boundary_error_requests_retry");

        // Back-to-back good flits: each output must be its own flit, in order.
        for (int i = 0; i < 32; i++) send(0, 16'h0100 + 16'(i), 32'h4000_0000 + 32'(i));
        drain_and_check("back_to_back_good_flits");

        // An error flit between good ones: neighbours are delivered, the bad one
        // is dropped and retried with its own sequence number.
        send(0, 16'h0200, 32'h5000_0001);
        send(1, 16'h0201, 32'h5000_0002);
        send(0, 16'h0202, 32'h5000_0003);
        send(0, 16'h0203, 32'h5000_0004);
        drain_and_check("error_between_back_to_back_flits");

        // Errors on consecutive cycles: each one gets its own retry request.
        send(1, 16'h0300, 32'h6000_0001);
        send(2, 16'h0301, 32'h6000_0002);
        send(3, 16'h0302, 32'h6000_0003);
        send(0, 16'h0303, 32'h6000_0004);
        send(1, 16'h0304, 32'h6000_0005);
        send(0, 16'h0305, 32'h6000_0006);
        send(1, 16'h0306, 32'h6000_0007);
        drain_and_check("back_to_back_errors_each_retried");

        // Long output stall: the path must fill, lower flit_ready_o, keep every
        // flit, and deliver them all in order once the output is released.
        rx_ready_i = 0;
        fork
            for (int i = 0; i < 40; i++) send(0, 16'h0400 + 16'(i), 32'h7000_0000 + 32'(i));
        join_none
        repeat (60) @(negedge clk);
        assert (!flit_ready_o) else $fatal(1, "flit_ready_o still high with the output stalled");
        // 8 flits (FIFO_DEPTH) are inside the path; the 9th waits at the input.
        assert (exp_flits.size() == 8 + 1)
            else $fatal(1, "expected 8 flits held and 1 waiting while stalled, have %0d",
                        exp_flits.size());
        rx_ready_i = 1;
        wait fork;
        drain_and_check("long_output_stall_no_loss");

        // Random stream: random gaps, random errors (including back to back)
        // and random output backpressure.
        random_bp = 1;
        since_err = 10;
        for (int i = 0; i < 2000; i++) begin
            int kind;
            logic [31:0] r;
            r = next_rand();
            kind = (r[3:0] == 0 || (since_err == 0 && r[6])) ? 1 + (int'(r[5:4]) % 3) : 0;
            send(kind, 16'(16'h1000 + i), next_rand());
            since_err = (kind != 0) ? 0 : since_err + 1;
            if (r[9:8] == 0) idle(1 + int'(r[11:10]));
        end
        random_bp = 0;
        rx_ready_i = 1;
        drain_and_check("random_stream_errors_and_backpressure");

        $display("rx_path: %0d flits delivered, %0d retry requests, %0d output stall cycles, %0d input not-ready cycles",
                 delivered, retries, stall_cycles, not_ready_cycles);
        $finish;
    end

    initial begin
        #10ms;
        $fatal(1, "timeout");
    end
endmodule
