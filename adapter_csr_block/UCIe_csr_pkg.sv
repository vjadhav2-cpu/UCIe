`timescale 1ns/1ps

// Register map for the UCIe 1.0 adapter CSR block.
//
// Two register spaces share one 32-bit DWORD access port:
//   - D2D Adapter registers: the first 4KB of the D2D/PHY Register Block
//     (UCIe 1.0 section 7.5.3), selected with csr_dvsec_sel = 0.
//   - UCIe Link DVSEC registers (section 7.5.1), selected with
//     csr_dvsec_sel = 1. In a real system these live in PCIe configuration
//     space, so they must not share addresses with the D2D block.
// Internally the address is {csr_dvsec_sel, csr_addr[11:0]}.
package UCIe_csr_pkg;

    localparam ADDR_WIDTH = 12;          // DWORD-aligned byte offset within a space
    localparam CSR_ADDR_W = ADDR_WIDTH + 1;
    localparam DATA_WIDTH = 32;

    localparam logic [CSR_ADDR_W-1:0] D2D   = 13'h0000;
    localparam logic [CSR_ADDR_W-1:0] DVSEC = 13'h1000;

    // ---- D2D Adapter register block (section 7.5.3), byte offsets
    localparam logic [CSR_ADDR_W-1:0] REG_BLK_HDR_0      = D2D | 13'h000;  // Vendor ID, Vendor ID Register Block
    localparam logic [CSR_ADDR_W-1:0] REG_BLK_HDR_1      = D2D | 13'h004;  // Vendor Register Block Version
    localparam logic [CSR_ADDR_W-1:0] REG_BLK_HDR_2      = D2D | 13'h008;  // Vendor Register Block Length
    localparam logic [CSR_ADDR_W-1:0] REG_BLK_HDR_3      = D2D | 13'h00C;  // reserved
    localparam logic [CSR_ADDR_W-1:0] REG_UCERR_STS      = D2D | 13'h010;
    localparam logic [CSR_ADDR_W-1:0] REG_UCERR_MASK     = D2D | 13'h014;
    localparam logic [CSR_ADDR_W-1:0] REG_UCERR_SEV      = D2D | 13'h018;
    localparam logic [CSR_ADDR_W-1:0] REG_CERR_STS       = D2D | 13'h01C;
    localparam logic [CSR_ADDR_W-1:0] REG_CERR_MASK      = D2D | 13'h020;
    localparam logic [CSR_ADDR_W-1:0] REG_HDR_LOG1_LO    = D2D | 13'h024;
    localparam logic [CSR_ADDR_W-1:0] REG_HDR_LOG1_HI    = D2D | 13'h028;
    localparam logic [CSR_ADDR_W-1:0] REG_HDR_LOG2       = D2D | 13'h02C;
    localparam logic [CSR_ADDR_W-1:0] REG_ERR_LINK_TEST  = D2D | 13'h030;
    localparam logic [CSR_ADDR_W-1:0] REG_PARITY_LOG0_LO = D2D | 13'h034;
    localparam logic [CSR_ADDR_W-1:0] REG_PARITY_LOG0_HI = D2D | 13'h038;
    localparam logic [CSR_ADDR_W-1:0] REG_PARITY_LOG1_LO = D2D | 13'h03C;
    localparam logic [CSR_ADDR_W-1:0] REG_PARITY_LOG1_HI = D2D | 13'h040;
    // Parity Logs 2 and 3 (0x044-0x053) apply only to adapters with four
    // Physical Layer modules; this block supports two, so they read as 0.
    localparam logic [CSR_ADDR_W-1:0] REG_ADV_ADP_CAP_LO = D2D | 13'h054;
    localparam logic [CSR_ADDR_W-1:0] REG_ADV_ADP_CAP_HI = D2D | 13'h058;
    localparam logic [CSR_ADDR_W-1:0] REG_FIN_ADP_CAP_LO = D2D | 13'h05C;
    localparam logic [CSR_ADDR_W-1:0] REG_FIN_ADP_CAP_HI = D2D | 13'h060;
    localparam logic [CSR_ADDR_W-1:0] REG_ADV_CXL_CAP_LO = D2D | 13'h064;
    localparam logic [CSR_ADDR_W-1:0] REG_ADV_CXL_CAP_HI = D2D | 13'h068;
    localparam logic [CSR_ADDR_W-1:0] REG_FIN_CXL_CAP_LO = D2D | 13'h06C;
    localparam logic [CSR_ADDR_W-1:0] REG_FIN_CXL_CAP_HI = D2D | 13'h070;

    // ---- UCIe Link DVSEC (section 7.5.1), byte offsets
    localparam logic [CSR_ADDR_W-1:0] REG_LINK_CAP       = DVSEC | 13'h00C;
    localparam logic [CSR_ADDR_W-1:0] REG_LINK_CTRL      = DVSEC | 13'h010;
    localparam logic [CSR_ADDR_W-1:0] REG_LINK_STATUS    = DVSEC | 13'h014;
    // One DWORD at 0x18: Link Event Notification Control (offset 0x18) in
    // bits [15:0] and Error Notification Control (offset 0x1A) in [31:16].
    localparam logic [CSR_ADDR_W-1:0] REG_LINK_NOTIF     = DVSEC | 13'h018;

    // D2D/PHY register block header values (Table 79)
    localparam logic [15:0] UCIE_VENDOR_ID   = 16'h1E98;      // spec: "TBD"; project placeholder
    localparam logic [31:0] D2D_BLOCK_LENGTH = 32'h0000_2000; // 8KB: D2D 4KB + PHY 4KB

    // Link Capability Max Link Width encoding (Table 64)
    typedef enum logic [2:0] {
        LINK_WIDTH_X16  = 3'h0,
        LINK_WIDTH_X32  = 3'h1,
        LINK_WIDTH_X64  = 3'h2,
        LINK_WIDTH_X128 = 3'h3,
        LINK_WIDTH_X256 = 3'h4
    } link_width_t;

    // Link Control Target Link Width uses a different encoding (Table 65):
    // 2h = x16 ... 6h = x256, i.e. the capability encoding plus 2.
    localparam logic [3:0] CTRL_WIDTH_FROM_CAP_OFFSET = 4'h2;

    typedef enum logic [3:0] {
        LINK_SPEED_4GT  = 4'h0,
        LINK_SPEED_8GT  = 4'h1,
        LINK_SPEED_12GT = 4'h2,
        LINK_SPEED_16GT = 4'h3,
        LINK_SPEED_24GT = 4'h4,
        LINK_SPEED_32GT = 4'h5
    } link_speed_t;

    typedef enum logic [3:0] {
        TIMEOUT_NONE            = 4'h0,
        TIMEOUT_PARAM_EXCHANGE  = 4'h1,
        TIMEOUT_LSM_NO_RESP     = 4'h2,
        TIMEOUT_LSM_ACTIVE      = 4'h3,
        TIMEOUT_RETRY           = 4'h4,
        TIMEOUT_LOCAL_SB        = 4'h5,
        TIMEOUT_RETIMER_CREDIT  = 4'h6,
        TIMEOUT_REMOTE_REG      = 4'h7
    } adapter_timeout_t;

endpackage
