`timescale 1ns/1ps

module UCIe_link_state_regs
    import UCIe_csr_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,

    input  logic        wr_en,
    input  logic        rd_en,
    input  logic [CSR_ADDR_W-1:0] addr,   // {dvsec_sel, byte offset}
    input  logic [31:0] wdata,
    output logic [31:0] rdata,
    output logic        rdata_valid,

    // HW status from PHY / adapter FSM
    input  logic        hw_raw_mode_enabled,
    input  logic        hw_multi_stack_enabled,
    input  logic [3:0]  hw_link_width_enabled,
    input  logic [3:0]  hw_link_speed_enabled,
    input  logic        hw_link_is_up,
    input  logic        hw_link_training,

    // sticky status set pulses
    input  logic        hw_link_status_changed,
    input  logic        hw_auto_bw_changed,
    input  logic        hw_correctable_err,
    input  logic        hw_uncorr_nonfatal_err,
    input  logic        hw_uncorr_fatal_err,

    output logic        irq_link_event,
    output logic        irq_link_error
);

    // Link Status sticky bits (RW1C)
    logic link_status_changed_q;
    logic auto_bw_changed_q;
    logic corr_err_detected_q;
    logic uncorr_nf_err_q;
    logic uncorr_f_err_q;

    // Link Event Notification Control
    logic link_status_chg_irq_en;
    logic auto_bw_chg_irq_en;
    logic [4:0] link_evt_irq_num;

    // Error Notification Control
    logic corr_err_proto_en, corr_err_irq_en;
    logic uncorr_nf_proto_en, uncorr_nf_irq_en;
    logic uncorr_f_proto_en, uncorr_f_irq_en;
    logic [4:0] err_irq_num;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            link_status_changed_q <= 1'b0;
            auto_bw_changed_q     <= 1'b0;
            corr_err_detected_q   <= 1'b0;
            uncorr_nf_err_q       <= 1'b0;
            uncorr_f_err_q        <= 1'b0;
        end
        else begin
            // RW1C: a write of 1 clears the bit, but an event in the same
            // cycle sets it again, so no event is lost to a clear.
            logic clr_ok;
            clr_ok = wr_en && addr == REG_LINK_STATUS;
            link_status_changed_q <= (link_status_changed_q & ~(clr_ok & wdata[17])) | hw_link_status_changed;
            auto_bw_changed_q     <= (auto_bw_changed_q     & ~(clr_ok & wdata[18])) | hw_auto_bw_changed;
            corr_err_detected_q   <= (corr_err_detected_q   & ~(clr_ok & wdata[19])) | hw_correctable_err;
            uncorr_nf_err_q       <= (uncorr_nf_err_q       & ~(clr_ok & wdata[20])) | hw_uncorr_nonfatal_err;
            uncorr_f_err_q        <= (uncorr_f_err_q        & ~(clr_ok & wdata[21])) | hw_uncorr_fatal_err;
        end
    end

    // The interrupt-number fields ([15:11] of each half) are RO in the
    // specification: hardware assigns the vector. This block has a single
    // vector per register, so they read as 0.
    assign link_evt_irq_num = 5'b0;
    assign err_irq_num      = 5'b0;

    // Link Event Notification Control: bits [15:0] of the DWORD at 0x18
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            link_status_chg_irq_en <= 1'b0;
            auto_bw_chg_irq_en    <= 1'b0;
        end
        else if (wr_en && addr == REG_LINK_NOTIF) begin
            link_status_chg_irq_en <= wdata[0];
            auto_bw_chg_irq_en    <= wdata[1];
        end
    end

    // Error Notification Control (offset 0x1A): bits [31:16] of the DWORD at 0x18
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            corr_err_proto_en   <= 1'b0;
            corr_err_irq_en    <= 1'b0;
            uncorr_nf_proto_en <= 1'b0;
            uncorr_nf_irq_en   <= 1'b0;
            uncorr_f_proto_en  <= 1'b0;
            uncorr_f_irq_en    <= 1'b0;
        end
        else if (wr_en && addr == REG_LINK_NOTIF) begin
            corr_err_proto_en   <= wdata[16];
            corr_err_irq_en    <= wdata[17];
            uncorr_nf_proto_en <= wdata[18];
            uncorr_nf_irq_en   <= wdata[19];
            uncorr_f_proto_en  <= wdata[20];
            uncorr_f_irq_en    <= wdata[21];
        end
    end

    assign irq_link_event = (link_status_changed_q & link_status_chg_irq_en) |
                            (auto_bw_changed_q     & auto_bw_chg_irq_en);

    assign irq_link_error = (corr_err_detected_q & corr_err_irq_en) |
                            (uncorr_nf_err_q     & uncorr_nf_irq_en) |
                            (uncorr_f_err_q      & uncorr_f_irq_en);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rdata       <= 32'b0;
            rdata_valid <= 1'b0;
        end
        else begin
            rdata_valid <= rd_en;
            if (rd_en) begin
                case (addr)
                    REG_LINK_STATUS:
                        rdata <= {10'b0,
                                  uncorr_f_err_q,
                                  uncorr_nf_err_q,
                                  corr_err_detected_q,
                                  auto_bw_changed_q,
                                  link_status_changed_q,
                                  hw_link_training,
                                  hw_link_is_up,
                                  hw_link_speed_enabled,
                                  hw_link_width_enabled,
                                  5'b0,
                                  hw_multi_stack_enabled,
                                  hw_raw_mode_enabled};

                    REG_LINK_NOTIF:
                        rdata <= {err_irq_num,              // [31:27]
                                  5'b0,                     // [26:22]
                                  uncorr_f_irq_en,          // [21]
                                  uncorr_f_proto_en,        // [20]
                                  uncorr_nf_irq_en,         // [19]
                                  uncorr_nf_proto_en,       // [18]
                                  corr_err_irq_en,          // [17]
                                  corr_err_proto_en,        // [16]
                                  link_evt_irq_num,         // [15:11]
                                  9'b0,                     // [10:2]
                                  auto_bw_chg_irq_en,       // [1]
                                  link_status_chg_irq_en};  // [0]

                    default:
                        rdata <= 32'b0;
                endcase
            end
        end
    end

endmodule
