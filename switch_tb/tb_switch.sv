`timescale 1ns/1ps
// Self-checking testbench for ucie_switch_top (UCIe_switch_top.sv).
//
// Flit layout used by the switch parser, plus fields this testbench adds:
//   [255:248] flit type (0x01 data, 0x02 ctrl, 0x10 credit; others dropped)
//   [247:240] destination ID (routing-table index)
//   [239:232] source port   [231:200] per-source sequence number (testbench tags)
//
// Scoreboard: every flit accepted on an ingress port with a known type is
// expected, in order per (ingress, egress) pair, at the egress port that the
// routing table names for its destination. Any loss, duplicate, corruption,
// misroute or reorder fails. An unknown type must never come out.
module tb_switch;
    localparam int N     = 4;
    localparam int W     = 256;
    localparam int ID    = 8;
    localparam int DEPTH = 4;      // small FIFOs to exercise backpressure

    typedef logic [W-1:0] flit_t;

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0;

    logic [N*W-1:0] flit_in_data = '0;
    logic [N-1:0]   flit_in_valid = '0;
    logic [N-1:0]   flit_in_ready;
    logic [N*W-1:0] flit_out_data;
    logic [N-1:0]   flit_out_valid;
    logic [N-1:0]   flit_out_ready = '0;
    logic [N-1:0]   link_up = '1;

    logic        psel = 0, penable = 0, pwrite = 0;
    logic [11:0] paddr = '0;
    logic [31:0] pwdata = '0;
    logic [31:0] prdata;
    logic        pready, pslverr;

    ucie_switch_top #(.N_PORTS(N), .FLIT_WIDTH(W), .ID_WIDTH(ID), .FIFO_DEPTH(DEPTH)) dut (
        .clk(clk), .rst_n(rst_n),
        .flit_in_data(flit_in_data), .flit_in_valid(flit_in_valid), .flit_in_ready(flit_in_ready),
        .flit_out_data(flit_out_data), .flit_out_valid(flit_out_valid), .flit_out_ready(flit_out_ready),
        .link_up(link_up),
        .cfg_clk(clk), .cfg_rst_n(rst_n),
        .cfg_psel(psel), .cfg_penable(penable), .cfg_pwrite(pwrite), .cfg_paddr(paddr),
        .cfg_pwdata(pwdata), .cfg_prdata(prdata), .cfg_pready(pready), .cfg_pslverr(pslverr)
    );

    // CSR word offsets
    localparam logic [11:0] A_PORT_ENABLE = 12'h000, A_PORT_STATUS = 12'h004,
                            A_ING_FULL    = 12'h008, A_EGR_FULL    = 12'h00C,
                            A_RT_ADDR     = 12'h010, A_RT_WDATA    = 12'h014,
                            A_RT_RDATA    = 12'h018, A_RT_WE       = 12'h01C;

    // ------------------------------------------------------------ test state
    int  route_of [256];            // model of the routing table: dest -> egress
    flit_t expq [N][N][$];          // [ingress][egress] expected flits, in order
    int  sent [N], delivered [N], dropped_bad = 0;
    int  egress_count [N];
    int  left [N];                  // flits each source still has to send
    int  valid_pct = 100, ready_pct = 100, bad_pct = 0;
    bit  fixed_dest_mode = 0;
    int  fixed_dest [N];
    logic [N-1:0] sink_block = '0;  // force ready low on these egress ports
    logic [31:0] seq [N];
    logic [N-1:0] accepted = '0;    // set by the monitor at the edge a flit is taken

    // fairness window at egress 0
    bit  fair_on = 0;
    int  fair_seen = 0, fair_cnt [N];

    logic [31:0] rng = 32'h2545_f491;
    function automatic int urand(input int n);
        rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
        return int'(rng % 32'(n));
    endfunction

    function automatic bit good_type(input logic [7:0] t);
        return t == 8'h01 || t == 8'h02 || t == 8'h10;
    endfunction

    function automatic int onehot_index(input logic [N-1:0] v);
        for (int k = 0; k < N; k++) if (v[k]) return k;
        return -1;
    endfunction

    // ---------------------------------------------------------------- APB
    task automatic apb_write(input logic [11:0] a, input logic [31:0] d);
        @(negedge clk); psel = 1; pwrite = 1; paddr = a; pwdata = d; penable = 0;
        @(negedge clk); penable = 1;
        @(negedge clk); psel = 0; penable = 0; pwrite = 0;
    endtask

    task automatic apb_read(input logic [11:0] a, output logic [31:0] d);
        @(negedge clk); psel = 1; pwrite = 0; paddr = a; penable = 0;
        @(negedge clk); penable = 1;
        @(negedge clk); psel = 0; penable = 0;
        d = prdata;
    endtask

    task automatic program_route(input int dest, input int egress);
        logic [31:0] r;
        apb_write(A_RT_ADDR, 32'(dest));
        apb_write(A_RT_WDATA, 32'(1) << egress);
        apb_write(A_RT_WE, 32'h1);
        apb_read(A_RT_RDATA, r);
        assert (r == (32'(1) << egress)) else $fatal(1, "RT readback dest %0d = %h", dest, r);
        route_of[dest] = egress;
    endtask

    // ------------------------------------------------------------- monitor
    flit_t prev_out [N];
    logic [N-1:0] prev_stalled = '0;

    always @(posedge clk) begin
        if (rst_n) begin
            for (int p = 0; p < N; p++) begin
                accepted[p] <= 1'b0;
                if (flit_in_valid[p] && flit_in_ready[p]) begin
                    flit_t f;
                    f = flit_in_data[p*W +: W];
                    accepted[p] <= 1'b1;
                    sent[p]++;
                    if (good_type(f[255:248]))
                        expq[p][route_of[f[247:240]]].push_back(f);
                    else
                        dropped_bad++;
                end
            end
            for (int e = 0; e < N; e++) begin
                flit_t f;
                f = flit_out_data[e*W +: W];
                // A stalled output must hold its flit until it is taken.
                if (prev_stalled[e]) begin
                    assert (flit_out_valid[e] && f === prev_out[e])
                        else $fatal(1, "egress %0d changed a stalled flit", e);
                end
                prev_stalled[e] <= flit_out_valid[e] && !flit_out_ready[e];
                prev_out[e]     <= f;
                if (flit_out_valid[e] && flit_out_ready[e]) begin
                    int src;
                    src = int'(f[239:232]);
                    assert (good_type(f[255:248]))
                        else $fatal(1, "egress %0d delivered unknown type %h", e, f[255:248]);
                    assert (src < N) else $fatal(1, "egress %0d: corrupt source field", e);
                    assert (expq[src][e].size() > 0)
                        else $fatal(1, "egress %0d: unexpected flit src=%0d seq=%0d (duplicate or misroute)",
                                    e, src, f[231:200]);
                    assert (f === expq[src][e][0])
                        else $fatal(1, "egress %0d: from src %0d got seq %0d, expected seq %0d",
                                    e, src, f[231:200], expq[src][e][0][231:200]);
                    void'(expq[src][e].pop_front());
                    delivered[src]++;
                    egress_count[e]++;
                    if (fair_on && e == 0 && fair_seen < 400) begin
                        fair_cnt[src]++;
                        fair_seen++;
                    end
                end
            end
        end
    end

    // -------------------------------------------------------------- drivers
    always @(negedge clk) begin
        if (rst_n) begin
            for (int p = 0; p < N; p++) begin
                if (!flit_in_valid[p] || accepted[p]) begin
                    flit_in_valid[p] = 1'b0;
                    if (left[p] > 0 && urand(100) < valid_pct) begin
                        flit_t f;
                        int dest;
                        dest = fixed_dest_mode ? fixed_dest[p] : urand(8);
                        f = '0;
                        f[255:248] = (urand(100) < bad_pct) ? 8'h55
                                   : (urand(3) == 0 ? 8'h01 : (urand(2) == 0 ? 8'h02 : 8'h10));
                        f[247:240] = 8'(dest);
                        f[239:232] = 8'(p);
                        f[231:200] = seq[p];
                        for (int w = 0; w < 6; w++) f[w*32 +: 32] = 32'(urand(32'h7fff_ffff));
                        f[199:192] = 8'(urand(256));
                        seq[p]++;
                        left[p]--;
                        flit_in_data[p*W +: W] = f;
                        flit_in_valid[p] = 1'b1;
                    end
                end
            end
            for (int e = 0; e < N; e++)
                flit_out_ready[e] = !sink_block[e] && (urand(100) < ready_pct);
        end
    end

    // -------------------------------------------------------------- helpers
    function automatic int queued();
        int s = 0;
        for (int a = 0; a < N; a++) for (int b = 0; b < N; b++) s += expq[a][b].size();
        return s;
    endfunction

    task automatic run_traffic(input string name, input int flits_per_port, input int timeout_cycles);
        int t = 0;
        if (flits_per_port >= 0) for (int p = 0; p < N; p++) left[p] = flits_per_port;
        // wait for every source to finish and every expected flit to arrive
        do begin
            @(posedge clk);
            t++;
            if (t > timeout_cycles)
                $fatal(1, "%s: timeout, %0d flits still queued, left=%0d/%0d/%0d/%0d",
                       name, queued(), left[0], left[1], left[2], left[3]);
        end while (queued() != 0 || left[0] + left[1] + left[2] + left[3] != 0 || |flit_in_valid);
        repeat (4) @(posedge clk);
        assert (queued() == 0) else $fatal(1, "%s: late flits", name);
        $display("PASS %s (%0d cycles)", name, t);
    endtask

    // ---------------------------------------------------------------- tests
    initial begin
        int seed;
        logic [31:0] r;
        if ($value$plusargs("SEED=%d", seed)) rng ^= 32'(seed) * 32'h9e37_79b9;
        if ($test$plusargs("TRACE")) begin
            $dumpfile("build/switch.vcd");
            $dumpvars(0, tb_switch);
        end
        for (int d = 0; d < 256; d++) route_of[d] = 0;   // reset default: port 0
        for (int p = 0; p < N; p++) begin
            seq[p] = 0; left[p] = 0; sent[p] = 0; delivered[p] = 0;
            egress_count[p] = 0; fair_cnt[p] = 0;
        end

        repeat (3) @(negedge clk);
        rst_n = 1;

        // ---- CSR reset values and readback
        apb_read(A_PORT_ENABLE, r);
        assert (r == 32'hF) else $fatal(1, "PORT_ENABLE reset = %h", r);
        apb_read(A_RT_ADDR, r);
        assert (r == 32'h0) else $fatal(1, "RT_ADDR reset = %h", r);
        apb_read(A_RT_WE, r);   // write-only strobe: no readback
        assert (r == 32'hDEAD_BEEF) else $fatal(1, "RT_WE read = %h", r);
        apb_read(A_RT_RDATA, r);
        assert (r == 32'h1) else $fatal(1, "routing reset default = %h", r);
        for (int d = 0; d < 8; d++) program_route(d, d % N);
        $display("PASS csr_reset_values_and_routing_readback");

        // ---- link debounce: enabled on the 4th clock edge with link_up high
        apb_read(A_PORT_STATUS, r);
        assert (r == 32'h0) else $fatal(1, "ports not all enabled after reset: %h", r);
        @(negedge clk); link_up[2] = 0;
        @(posedge clk); #1;
        assert (dut.port_disabled[2]) else $fatal(1, "link down did not disable port 2 on the next edge");
        repeat (3) @(posedge clk);
        @(negedge clk); link_up[2] = 1;
        for (int k = 1; k <= 3; k++) begin
            @(posedge clk); #1;
            assert (dut.port_disabled[2]) else $fatal(1, "port 2 enabled after only %0d edges", k);
        end
        @(posedge clk); #1;
        assert (!dut.port_disabled[2]) else $fatal(1, "port 2 still disabled after 4 edges");
        $display("PASS link_debounce_is_4_cycles");

        // ---- one-to-one routing, no backpressure
        fixed_dest_mode = 1;
        for (int p = 0; p < N; p++) fixed_dest[p] = (p + 1) % N;   // dest == egress
        run_traffic("one_to_one_routing", 64, 5000);

        // ---- random destinations, random valid and ready
        fixed_dest_mode = 0; valid_pct = 70; ready_pct = 60;
        run_traffic("random_traffic_random_backpressure", 1000, 200000);

        // ---- all sources to egress 0: round-robin fairness under saturation
        fixed_dest_mode = 1; valid_pct = 100; ready_pct = 100;
        for (int p = 0; p < N; p++) fixed_dest[p] = 4;   // dest 4 -> egress 0
        fair_on = 1;
        run_traffic("all_to_one_contention", 200, 20000);
        fair_on = 0;
        for (int p = 0; p < N; p++)
            assert (fair_cnt[p] >= 95 && fair_cnt[p] <= 105)
                else $fatal(1, "unfair arbitration: source %0d got %0d of 400", p, fair_cnt[p]);
        $display("PASS round_robin_fairness (%0d/%0d/%0d/%0d of 400)",
                 fair_cnt[0], fair_cnt[1], fair_cnt[2], fair_cnt[3]);

        // ---- long egress stall: FIFOs fill, inputs must stop, nothing lost
        fixed_dest_mode = 0;
        sink_block = '1;
        for (int p = 0; p < N; p++) left[p] = 40;
        repeat (300) @(posedge clk);
        assert (flit_in_ready == '0) else $fatal(1, "ingress still ready with all egress blocked");
        apb_read(A_EGR_FULL, r);
        assert (r[N-1:0] != '0) else $fatal(1, "no egress FIFO reports full");
        sink_block = '0;
        run_traffic("long_egress_stall_no_loss", -1, 20000);

        // ---- unknown flit types are dropped, the rest still flow
        bad_pct = 30;
        run_traffic("unknown_types_dropped", 300, 50000);
        assert (dropped_bad > 0) else $fatal(1, "no unknown-type flits were sent");
        bad_pct = 0;

        // ---- software port disable through PORT_ENABLE
        apb_write(A_PORT_ENABLE, 32'hB);                     // disable port 2
        repeat (4) @(posedge clk); #1;
        assert (dut.port_disabled[2]) else $fatal(1, "PORT_ENABLE did not disable port 2");
        assert (!flit_in_ready[2]) else $fatal(1, "disabled port 2 still accepts flits");
        apb_read(A_PORT_STATUS, r);
        assert (r[N-1:0] == 4'b0100) else $fatal(1, "PORT_STATUS = %h", r);
        begin
            int egr2_start, sent2_start;
            egr2_start  = egress_count[2];
            sent2_start = sent[2];
            fixed_dest_mode = 0; ready_pct = 100;
            for (int p = 0; p < N; p++) left[p] = 100;
            repeat (600) @(posedge clk);
            assert (egress_count[2] == egr2_start)
                else $fatal(1, "disabled egress 2 delivered %0d flits", egress_count[2] - egr2_start);
            assert (sent[2] == sent2_start)
                else $fatal(1, "disabled ingress 2 accepted %0d flits", sent[2] - sent2_start);
        end
        apb_write(A_PORT_ENABLE, 32'hF);                     // re-enable: held flits drain
        run_traffic("software_port_disable_and_reenable", -1, 50000);

        $display("switch: sent %0d/%0d/%0d/%0d, delivered %0d/%0d/%0d/%0d, dropped unknown types %0d",
                 sent[0], sent[1], sent[2], sent[3],
                 delivered[0], delivered[1], delivered[2], delivered[3], dropped_bad);
        $finish;
    end

    initial begin
        #50ms;
        $fatal(1, "global timeout");
    end
endmodule
