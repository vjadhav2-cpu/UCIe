`timescale 1ns/1ps

// D2D/PHY register block header and the capability logs (UCIe 1.0 sections
// 7.5.3.1 and 7.5.3.14 - 7.5.3.17).
module UCIe_status_regs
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

    // Adapter capability logs: {AdvCap.Adapter} sent, {FinCap.Adapter} sent (DP) or received (UP)
    input  logic [31:0] hw_adv_adp_cap_lo,
    input  logic [31:0] hw_adv_adp_cap_hi,
    input  logic [31:0] hw_fin_adp_cap_lo,
    input  logic [31:0] hw_fin_adp_cap_hi,
    input  logic        hw_cap_log_valid,

    // CXL capability logs: {AdvCap.CXL} sent, {FinCap.CXL} sent (DP) or received (UP)
    input  logic [31:0] hw_adv_cxl_cap_lo,
    input  logic [31:0] hw_adv_cxl_cap_hi,
    input  logic [31:0] hw_fin_cxl_cap_lo,
    input  logic [31:0] hw_fin_cxl_cap_hi,
    input  logic        hw_cxl_cap_log_valid
);

    // UCIe Register Block Header (Table 79), 128 bits at 0x000-0x00F:
    //   [15:0] Vendor ID, [31:16] Vendor ID Register Block = 0h (D2D/PHY),
    //   [35:32] Version = 0h, [63:36] reserved,
    //   [95:64] Vendor Register Block Length = 2000h, [127:96] reserved.
    localparam logic [31:0] BLK_HDR_0 = {16'h0000, UCIE_VENDOR_ID};
    localparam logic [31:0] BLK_HDR_1 = 32'h0000_0000;
    localparam logic [31:0] BLK_HDR_2 = D2D_BLOCK_LENGTH;
    localparam logic [31:0] BLK_HDR_3 = 32'h0000_0000;

    // Capability Logs (RW1C). A new capture from hardware replaces the log;
    // otherwise software clears the bits it writes as 1.
    logic [31:0] adv_adp_cap_lo_q, adv_adp_cap_hi_q;
    logic [31:0] fin_adp_cap_lo_q, fin_adp_cap_hi_q;
    logic [31:0] adv_cxl_cap_lo_q, adv_cxl_cap_hi_q;
    logic [31:0] fin_cxl_cap_lo_q, fin_cxl_cap_hi_q;

    function automatic logic [31:0] rw1c(input logic [31:0] q, input logic hit,
                                         input logic [31:0] wd);
        return hit ? (q & ~wd) : q;
    endfunction

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            adv_adp_cap_lo_q <= 32'b0;
            adv_adp_cap_hi_q <= 32'b0;
            fin_adp_cap_lo_q <= 32'b0;
            fin_adp_cap_hi_q <= 32'b0;
        end
        else if (hw_cap_log_valid) begin
            adv_adp_cap_lo_q <= hw_adv_adp_cap_lo;
            adv_adp_cap_hi_q <= hw_adv_adp_cap_hi;
            fin_adp_cap_lo_q <= hw_fin_adp_cap_lo;
            fin_adp_cap_hi_q <= hw_fin_adp_cap_hi;
        end
        else begin
            adv_adp_cap_lo_q <= rw1c(adv_adp_cap_lo_q, wr_en && addr == REG_ADV_ADP_CAP_LO, wdata);
            adv_adp_cap_hi_q <= rw1c(adv_adp_cap_hi_q, wr_en && addr == REG_ADV_ADP_CAP_HI, wdata);
            fin_adp_cap_lo_q <= rw1c(fin_adp_cap_lo_q, wr_en && addr == REG_FIN_ADP_CAP_LO, wdata);
            fin_adp_cap_hi_q <= rw1c(fin_adp_cap_hi_q, wr_en && addr == REG_FIN_ADP_CAP_HI, wdata);
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            adv_cxl_cap_lo_q <= 32'b0;
            adv_cxl_cap_hi_q <= 32'b0;
            fin_cxl_cap_lo_q <= 32'b0;
            fin_cxl_cap_hi_q <= 32'b0;
        end
        else if (hw_cxl_cap_log_valid) begin
            adv_cxl_cap_lo_q <= hw_adv_cxl_cap_lo;
            adv_cxl_cap_hi_q <= hw_adv_cxl_cap_hi;
            fin_cxl_cap_lo_q <= hw_fin_cxl_cap_lo;
            fin_cxl_cap_hi_q <= hw_fin_cxl_cap_hi;
        end
        else begin
            adv_cxl_cap_lo_q <= rw1c(adv_cxl_cap_lo_q, wr_en && addr == REG_ADV_CXL_CAP_LO, wdata);
            adv_cxl_cap_hi_q <= rw1c(adv_cxl_cap_hi_q, wr_en && addr == REG_ADV_CXL_CAP_HI, wdata);
            fin_cxl_cap_lo_q <= rw1c(fin_cxl_cap_lo_q, wr_en && addr == REG_FIN_CXL_CAP_LO, wdata);
            fin_cxl_cap_hi_q <= rw1c(fin_cxl_cap_hi_q, wr_en && addr == REG_FIN_CXL_CAP_HI, wdata);
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rdata       <= 32'b0;
            rdata_valid <= 1'b0;
        end
        else begin
            rdata_valid <= rd_en;
            if (rd_en) begin
                case (addr)
                    REG_BLK_HDR_0:      rdata <= BLK_HDR_0;
                    REG_BLK_HDR_1:      rdata <= BLK_HDR_1;
                    REG_BLK_HDR_2:      rdata <= BLK_HDR_2;
                    REG_BLK_HDR_3:      rdata <= BLK_HDR_3;
                    REG_ADV_ADP_CAP_LO: rdata <= adv_adp_cap_lo_q;
                    REG_ADV_ADP_CAP_HI: rdata <= adv_adp_cap_hi_q;
                    REG_FIN_ADP_CAP_LO: rdata <= fin_adp_cap_lo_q;
                    REG_FIN_ADP_CAP_HI: rdata <= fin_adp_cap_hi_q;
                    REG_ADV_CXL_CAP_LO: rdata <= adv_cxl_cap_lo_q;
                    REG_ADV_CXL_CAP_HI: rdata <= adv_cxl_cap_hi_q;
                    REG_FIN_CXL_CAP_LO: rdata <= fin_cxl_cap_lo_q;
                    REG_FIN_CXL_CAP_HI: rdata <= fin_cxl_cap_hi_q;
                    default:            rdata <= 32'b0;
                endcase
            end
        end
    end

endmodule
