`timescale 1ns/1ps
// Self-checking testbench for UCIe_adapter_csr_block (adapter_csr_block/).
//
// Expected values come from UCIe 1.0 section 7.5.3 (D2D Adapter registers,
// csr_dvsec_sel = 0) and section 7.5.1 (UCIe Link DVSEC, csr_dvsec_sel = 1).
// Offsets are written out here as numbers, not taken from UCIe_csr_pkg, so a
// wrong package constant fails the test.
module tb_csr;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0;

    logic        wr_en = 0, rd_en = 0, dvsec_sel = 0;
    logic [11:0] addr = '0;
    logic [31:0] wdata = '0, rdata;
    logic        rdata_valid;

    // straps: raw mode capable, x64 max width (2h), 16 GT/s max (3h),
    // multi-stack capable, advanced package
    logic        strap_raw = 1, strap_ms = 1, strap_adv = 1;
    logic [2:0]  strap_width = 3'h2;
    logic [3:0]  strap_speed = 4'h3;

    logic        hw_raw_en = 0, hw_ms_en = 0, hw_up = 0, hw_training = 0, training_done = 0, crc_busy = 0;
    logic [3:0]  hw_width = 0, hw_speed = 0;
    logic        hw_lsc = 0, hw_bw = 0;
    logic        e_timeout = 0, e_overflow = 0, e_internal = 0, e_sb_fatal = 0, e_sb_nf = 0, e_param = 0;
    logic        c_crc = 0, c_retrain = 0, c_internal = 0, c_sb = 0;
    logic [3:0]  hl2_timeout = 0, hl2_flit = 0;
    logic [2:0]  hl2_overflow = 0, hl2_lsm_resp = 0;
    logic        hl2_lsm_id = 0, hl2_param_ok = 0;
    logic [31:0] hl1_lo = 0, hl1_hi = 0;
    logic [31:0] p0_lo = 0, p0_hi = 0, p1_lo = 0, p1_hi = 0;
    logic [31:0] adv_lo = 0, adv_hi = 0, fin_lo = 0, fin_hi = 0;
    logic        cap_valid = 0;
    logic [31:0] cxl_adv_lo = 0, cxl_adv_hi = 0, cxl_fin_lo = 0, cxl_fin_hi = 0;
    logic        cxl_valid = 0;

    logic        cfg_raw, cfg_ms, cfg_start, cfg_retrain, cfg_clkgate, cfg_lt_tx, cfg_lt_rx;
    logic [3:0]  cfg_width, cfg_speed, cfg_thresh;
    logic [1:0]  cfg_crc_en, cfg_crc_cnt;
    logic [5:0]  ue_masked, ue_sev;
    logic [3:0]  ce_masked;
    logic        irq_event, irq_error;

    UCIe_adapter_csr_block dut (
        .clk(clk), .rst_n(rst_n),
        .csr_wr_en(wr_en), .csr_rd_en(rd_en), .csr_dvsec_sel(dvsec_sel), .csr_addr(addr),
        .csr_wdata(wdata), .csr_rdata(rdata), .csr_rdata_valid(rdata_valid),
        .strap_raw_mode_cap(strap_raw), .strap_max_link_width(strap_width),
        .strap_max_link_speed(strap_speed), .strap_multi_stack_cap(strap_ms),
        .strap_adv_packaging(strap_adv),
        .hw_raw_mode_enabled(hw_raw_en), .hw_multi_stack_enabled(hw_ms_en),
        .hw_link_width_enabled(hw_width), .hw_link_speed_enabled(hw_speed),
        .hw_link_is_up(hw_up), .hw_link_training(hw_training),
        .link_training_done(training_done), .crc_injection_busy(crc_busy),
        .hw_link_status_changed(hw_lsc), .hw_auto_bw_changed(hw_bw),
        .hw_adapter_timeout(e_timeout), .hw_receiver_overflow(e_overflow),
        .hw_internal_error(e_internal), .hw_sb_fatal_err_msg(e_sb_fatal),
        .hw_sb_nonfatal_err_msg(e_sb_nf), .hw_invalid_param_exchange(e_param),
        .hw_crc_error(c_crc), .hw_adp_lsm_retrain(c_retrain),
        .hw_corr_internal_error(c_internal), .hw_sb_corr_err_msg(c_sb),
        .hw_timeout_encoding(hl2_timeout), .hw_overflow_encoding(hl2_overflow),
        .hw_lsm_response_type(hl2_lsm_resp), .hw_lsm_id(hl2_lsm_id),
        .hw_param_exchange_ok(hl2_param_ok), .hw_flit_format(hl2_flit),
        .hw_hdr_log1_lo(hl1_lo), .hw_hdr_log1_hi(hl1_hi),
        .hw_parity_log0_lo(p0_lo), .hw_parity_log0_hi(p0_hi),
        .hw_parity_log1_lo(p1_lo), .hw_parity_log1_hi(p1_hi),
        .hw_adv_adp_cap_lo(adv_lo), .hw_adv_adp_cap_hi(adv_hi),
        .hw_fin_adp_cap_lo(fin_lo), .hw_fin_adp_cap_hi(fin_hi), .hw_cap_log_valid(cap_valid),
        .hw_adv_cxl_cap_lo(cxl_adv_lo), .hw_adv_cxl_cap_hi(cxl_adv_hi),
        .hw_fin_cxl_cap_lo(cxl_fin_lo), .hw_fin_cxl_cap_hi(cxl_fin_hi),
        .hw_cxl_cap_log_valid(cxl_valid),
        .cfg_raw_mode_en(cfg_raw), .cfg_multi_stack_en(cfg_ms),
        .cfg_target_link_width(cfg_width), .cfg_target_link_speed(cfg_speed),
        .cfg_start_link_training(cfg_start), .cfg_retrain_link(cfg_retrain),
        .cfg_phy_clk_gate_en(cfg_clkgate), .cfg_remote_reg_threshold(cfg_thresh),
        .cfg_runtime_link_test_tx_en(cfg_lt_tx), .cfg_runtime_link_test_rx_en(cfg_lt_rx),
        .cfg_crc_injection_en(cfg_crc_en), .cfg_crc_injection_count(cfg_crc_cnt),
        .ucerr_masked(ue_masked), .ucerr_severity(ue_sev), .cerr_masked(ce_masked),
        .irq_link_event(irq_event), .irq_link_error(irq_error)
    );

    localparam bit D2D = 0, DV = 1;

    // ------------------------------------------------------------- access
    task automatic wr(input bit space, input logic [11:0] a, input logic [31:0] d);
        @(negedge clk); dvsec_sel = space; addr = a; wdata = d; wr_en = 1;
        @(negedge clk); wr_en = 0;
    endtask

    task automatic rd(input bit space, input logic [11:0] a, output logic [31:0] d);
        @(negedge clk); dvsec_sel = space; addr = a; rd_en = 1;
        @(negedge clk); rd_en = 0;
        assert (rdata_valid) else $fatal(1, "rdata_valid low after read of %s 0x%03h",
                                         space ? "DVSEC" : "D2D", a);
        d = rdata;
    endtask

    task automatic expect_rd(input bit space, input logic [11:0] a, input logic [31:0] want,
                             input string what);
        logic [31:0] got;
        rd(space, a, got);
        assert (got === want) else $fatal(1, "%s (%s 0x%03h): read %h, expected %h",
                                          what, space ? "DVSEC" : "D2D", a, got, want);
    endtask

    // one-cycle hardware pulse, applied at a negedge
    task automatic pulse(ref logic sig);
        @(negedge clk); sig = 1;
        @(negedge clk); sig = 0;
    endtask

    initial begin
        logic [31:0] r;
        if ($test$plusargs("TRACE")) begin
            $dumpfile("build/csr.vcd");
            $dumpvars(0, tb_csr);
        end
        repeat (3) @(negedge clk);
        rst_n = 1;

        // ---- D2D Adapter register reset values at the specification offsets
        expect_rd(D2D, 12'h000, 32'h0000_1E98, "Block header: Vendor ID / Register Block 0h");
        expect_rd(D2D, 12'h004, 32'h0000_0000, "Block header: version");
        expect_rd(D2D, 12'h008, 32'h0000_2000, "Block header: block length 2000h");
        expect_rd(D2D, 12'h00C, 32'h0000_0000, "Block header: reserved");
        expect_rd(D2D, 12'h010, 32'h0000_0000, "Uncorrectable Error Status");
        expect_rd(D2D, 12'h014, 32'h0000_003F, "Uncorrectable Error Mask");
        expect_rd(D2D, 12'h018, 32'h0000_002F, "Uncorrectable Error Severity (bit 4 = 0)");
        expect_rd(D2D, 12'h01C, 32'h0000_0000, "Correctable Error Status");
        expect_rd(D2D, 12'h020, 32'h0000_001F, "Correctable Error Mask");
        expect_rd(D2D, 12'h024, 32'h0000_0000, "Header Log 1 low");
        expect_rd(D2D, 12'h028, 32'h0000_0000, "Header Log 1 high");
        expect_rd(D2D, 12'h030, 32'h0000_0004, "Error and Link Testing Control");
        for (int a = 'h034; a <= 'h070; a += 4)
            expect_rd(D2D, 12'(a), 32'h0, "parity / capability logs");
        for (int a = 'h074; a < 'h1000; a += 'h0C4)
            expect_rd(D2D, 12'(a), 32'h0, "unimplemented D2D offset");
        $display("PASS d2d_reset_values_at_spec_offsets");

        // ---- Link DVSEC reset values
        // Link Capability: raw[0], max width[3:1]=2h, max speed[7:4]=3h, multi-stack[9], adv pkg[10]
        expect_rd(DV, 12'h00C, 32'h0000_0635, "Link Capability");
        // Link Control: multi-stack[1]=1, target width[5:2]=2h+2=4h (x64), speed[9:6]=3h, clk gate[12]=1
        expect_rd(DV, 12'h010, 32'h0000_10D2, "Link Control");
        assert (cfg_width == 4'h4) else $fatal(1, "target width output %h, expected 4h (x64)", cfg_width);
        expect_rd(DV, 12'h014, 32'h0000_0000, "Link Status");
        expect_rd(DV, 12'h018, 32'h0000_0000, "Link Event / Error Notification Control");
        $display("PASS dvsec_reset_values");

        // ---- The two spaces are separate: the same offset reaches different registers
        wr(DV, 12'h010, 32'h0000_0001);                 // Link Control: Raw_Mode_Enable
        expect_rd(D2D, 12'h010, 32'h0, "D2D 0x010 must not see the Link Control write");
        assert (cfg_raw) else $fatal(1, "Raw_Mode_Enable did not reach cfg_raw_mode_en");
        wr(D2D, 12'h014, 32'h0000_0000);                // UE Mask in D2D space
        expect_rd(DV, 12'h014, 32'h0000_0000, "DVSEC 0x014 (Link Status) must not see the D2D write");
        expect_rd(D2D, 12'h014, 32'h0000_0000, "UE Mask written");
        $display("PASS d2d_and_dvsec_spaces_are_separate");

        // ---- Mask / severity read-write; reserved bits read 0
        wr(D2D, 12'h014, 32'hFFFF_FFC5);
        expect_rd(D2D, 12'h014, 32'h0000_0005, "UE Mask, reserved bits");
        wr(D2D, 12'h018, 32'hFFFF_FFC0);
        expect_rd(D2D, 12'h018, 32'h0000_0000, "UE Severity, reserved bits");
        wr(D2D, 12'h020, 32'hFFFF_FFEA);
        expect_rd(D2D, 12'h020, 32'h0000_000A, "CE Mask, reserved bits");
        $display("PASS mask_and_severity_read_write");

        // ---- Uncorrectable status: set by hardware, RW1C, severity picks fatal / non-fatal
        wr(D2D, 12'h014, 32'h0);                         // unmask everything
        wr(D2D, 12'h018, 32'h0000_002F);                 // spec default severity
        pulse(e_timeout);
        expect_rd(D2D, 12'h010, 32'h0000_0001, "UE status after Adapter Timeout");
        expect_rd(DV,  12'h014, 32'h0020_0000, "Link Status: fatal (bit 21) for Adapter Timeout");
        pulse(e_sb_nf);
        expect_rd(D2D, 12'h010, 32'h0000_0011, "UE status after SB non-fatal message");
        expect_rd(DV,  12'h014, 32'h0030_0000, "Link Status: non-fatal (bit 20) for SB NF message");
        wr(D2D, 12'h010, 32'h0000_0001);
        expect_rd(D2D, 12'h010, 32'h0000_0010, "UE status RW1C clears only written bits");
        wr(D2D, 12'h018, 32'h0000_0000);                 // make Adapter Timeout non-fatal
        wr(DV,  12'h014, 32'h0030_0000);                 // clear Link Status error bits
        expect_rd(DV,  12'h014, 32'h0000_0000, "Link Status RW1C");
        pulse(e_timeout);
        expect_rd(DV,  12'h014, 32'h0010_0000, "severity 0 reports non-fatal");
        wr(D2D, 12'h014, 32'h0000_0002);                 // mask Receiver Overflow
        wr(DV,  12'h014, 32'h0030_0000);
        pulse(e_overflow);
        expect_rd(D2D, 12'h010, 32'h0000_0013, "masked UE still sets its status bit");
        expect_rd(DV,  12'h014, 32'h0000_0000, "masked UE is not escalated to Link Status");
        assert (ue_masked == 6'b010001) else $fatal(1, "ucerr_masked = %b", ue_masked);
        $display("PASS uncorrectable_status_mask_and_severity");

        // ---- A clear in the same cycle as a new error keeps the error
        wr(D2D, 12'h010, 32'h0000_003F);
        expect_rd(D2D, 12'h010, 32'h0, "UE status cleared");
        pulse(e_internal);                                // set bit 2
        @(negedge clk); dvsec_sel = D2D; addr = 12'h010; wdata = 32'h0000_0004; wr_en = 1;
        e_internal = 1;                                   // same edge: clear bit 2 and set it again
        @(negedge clk); wr_en = 0; e_internal = 0;
        expect_rd(D2D, 12'h010, 32'h0000_0004, "error in the clearing cycle is not lost");
        $display("PASS rw1c_clear_does_not_lose_same_cycle_error");

        // ---- Correctable: a masked error does not set status
        wr(D2D, 12'h020, 32'h0000_001F);                 // all masked (default)
        pulse(c_crc);
        expect_rd(D2D, 12'h01C, 32'h0, "masked CE does not set status");
        wr(D2D, 12'h020, 32'h0000_001E);                 // unmask CRC Error Detected
        wr(DV,  12'h014, 32'h003E_0000);
        pulse(c_crc);
        pulse(c_retrain);                                 // still masked
        expect_rd(D2D, 12'h01C, 32'h0000_0001, "unmasked CE sets status");
        expect_rd(DV,  12'h014, 32'h0008_0000, "Link Status correctable (bit 19)");
        wr(D2D, 12'h01C, 32'h0000_0001);
        expect_rd(D2D, 12'h01C, 32'h0, "CE status RW1C");
        $display("PASS correctable_mask_blocks_status");

        // ---- Header Log 2: captured encodings and First Fatal Error Indicator
        wr(D2D, 12'h010, 32'h0000_003F);
        hl2_timeout = 4'h2; hl2_overflow = 3'h3; hl2_lsm_resp = 3'h1; hl2_lsm_id = 1;
        hl2_param_ok = 1; hl2_flit = 4'h4;
        pulse(e_sb_fatal);                                // bit 3 first
        pulse(e_timeout);
        rd(D2D, 12'h02C, r);
        assert (r[3:0] == 4'h2 && r[6:4] == 3'h3 && r[9:7] == 3'h1 && r[10] == 1'b1 &&
                r[13] == 1'b1 && r[17:14] == 4'h4 && r[22:18] == 5'd3 && r[12:11] == 0 && r[31:23] == 0)
            else $fatal(1, "Header Log 2 = %h", r);
        $display("PASS header_log2_fields_and_first_fatal");

        // ---- Error and Link Testing Control
        wr(D2D, 12'h030, 32'hFFFF_FFFF);
        // writable: [3:0], [4], [5], [8:6], [14:13], [16:15]; [9] RW1C (clear), [17] RO busy
        expect_rd(D2D, 12'h030, 32'h0001_E1FF, "Error and Link Testing Control fields");
        assert (cfg_thresh == 4'hF && cfg_lt_tx && cfg_lt_rx && cfg_crc_en == 2'b11 && cfg_crc_cnt == 2'b11)
            else $fatal(1, "link testing outputs");
        crc_busy = 1;
        expect_rd(D2D, 12'h030, 32'h0003_E1FF, "CRC Injection Busy (bit 17)");
        crc_busy = 0;
        $display("PASS error_and_link_testing_control");

        // ---- Parity logs: hardware ORs bits in, RW1C, logs 2-3 reserved
        @(negedge clk); p0_lo = 32'h0000_00F0; p1_hi = 32'h8000_0001;
        @(negedge clk); p0_lo = 0; p1_hi = 0;
        expect_rd(D2D, 12'h034, 32'h0000_00F0, "Parity Log 0 low");
        expect_rd(D2D, 12'h040, 32'h8000_0001, "Parity Log 1 high");
        wr(D2D, 12'h034, 32'h0000_0030);
        expect_rd(D2D, 12'h034, 32'h0000_00C0, "Parity Log 0 RW1C");
        for (int a = 'h044; a <= 'h050; a += 4)
            expect_rd(D2D, 12'(a), 32'h0, "Parity Logs 2-3 reserved");
        $display("PASS parity_logs");

        // ---- Capability logs, adapter and CXL
        @(negedge clk);
        adv_lo = 32'h0060_008E; adv_hi = 32'h1; fin_lo = 32'h0020_0006; fin_hi = 32'h2; cap_valid = 1;
        cxl_adv_lo = 32'h16; cxl_adv_hi = 32'h3; cxl_fin_lo = 32'h12; cxl_fin_hi = 32'h4; cxl_valid = 1;
        @(negedge clk); cap_valid = 0; cxl_valid = 0;
        expect_rd(D2D, 12'h054, 32'h0060_008E, "Advertised Adapter Capability Log low");
        expect_rd(D2D, 12'h058, 32'h0000_0001, "Advertised Adapter Capability Log high");
        expect_rd(D2D, 12'h05C, 32'h0020_0006, "Finalized Adapter Capability Log low");
        expect_rd(D2D, 12'h060, 32'h0000_0002, "Finalized Adapter Capability Log high");
        expect_rd(D2D, 12'h064, 32'h0000_0016, "Advertised CXL Capability Log low");
        expect_rd(D2D, 12'h068, 32'h0000_0003, "Advertised CXL Capability Log high");
        expect_rd(D2D, 12'h06C, 32'h0000_0012, "Finalized CXL Capability Log low");
        expect_rd(D2D, 12'h070, 32'h0000_0004, "Finalized CXL Capability Log high");
        wr(D2D, 12'h064, 32'h0000_0006);
        expect_rd(D2D, 12'h064, 32'h0000_0010, "CXL Capability Log RW1C");
        $display("PASS capability_logs_adapter_and_cxl");

        // ---- Link Control: start training auto-clears when training completes
        wr(DV, 12'h010, 32'h0000_1C00 | 32'h0000_00D2);  // start[10] + retrain[11] + defaults
        assert (cfg_start && cfg_retrain) else $fatal(1, "start/retrain not set");
        pulse(training_done);
        expect_rd(DV, 12'h010, 32'h0000_10D2, "start / retrain auto-clear");
        $display("PASS link_control_training_autoclear");

        // ---- Link Status reflects hardware state
        hw_raw_en = 1; hw_ms_en = 1; hw_width = 4'h4; hw_speed = 4'h3; hw_up = 1; hw_training = 1;
        wr(DV, 12'h014, 32'h003E_0000);
        expect_rd(DV, 12'h014, 32'h0001_9A03, "Link Status hardware fields");
        hw_raw_en = 0; hw_ms_en = 0; hw_width = 0; hw_speed = 0; hw_up = 0; hw_training = 0;
        $display("PASS link_status_fields");

        // ---- Notification controls: one DWORD, event in [15:0], error in [31:16]
        wr(DV, 12'h018, 32'hFFFF_FFFF);
        expect_rd(DV, 12'h018, 32'h003F_0003, "notification enables; interrupt numbers read-only");
        pulse(hw_lsc);
        assert (irq_event) else $fatal(1, "irq_link_event not raised");
        wr(DV, 12'h014, 32'h0002_0000);
        @(negedge clk);
        assert (!irq_event) else $fatal(1, "irq_link_event not cleared");
        wr(D2D, 12'h014, 32'h0);                          // unmask UE
        wr(D2D, 12'h018, 32'h0000_002F);
        pulse(e_param);
        assert (irq_error) else $fatal(1, "irq_link_error not raised for a fatal error");
        $display("PASS notification_controls_and_interrupts");

        $finish;
    end

    initial begin
        #1ms;
        $fatal(1, "timeout");
    end
endmodule
