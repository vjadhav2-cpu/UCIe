`timescale 1ns/1ps
package ucie_flit_pkg;
    localparam int FLIT_BITS = 2048;
    localparam int BEAT_BITS = 512;
    localparam int BEATS = 4;
    typedef logic [FLIT_BITS-1:0] flit_t;
    typedef logic [127:0] sb_packet_t; // {64-bit data, 64-bit standard header}
    typedef enum logic [3:0] {
        ERR_NONE, ERR_CRC, ERR_HEADER, ERR_SB_PARITY, ERR_SB_PROTOCOL,
        ERR_TIMEOUT, ERR_MODE, ERR_OVERFLOW, ERR_REMOTE, ERR_FRAME, ERR_PHY
    } error_t;
    localparam logic [3:0] ST_RESET=4'h0, ST_ACTIVE=4'h1, ST_LINKERROR=4'ha;
    // The protocol BFM supplies the broader capability profile. Only Format 4
    // CXL.mem traffic is operational in this adapter subset; fallback is not.
    localparam logic [63:0] ADAPTER_CAPS = 64'h8e;
    localparam logic [63:0] CXL_CAPS = 64'h16;

    function automatic flit_t tx_base(input flit_t f);
        flit_t result;
        result=f;
        result[15:0]=16'h0080; // cachemem, Stack 0, no retry
        result[2047:1936]='0; // bytes 242..255: reserved and CRC storage
        return result;
    endfunction
    function automatic flit_t protocol_view(input flit_t f);
        flit_t result;
        result=f;
        result[15:0]=16'h0080;
        result[2047:1936]='0;
        return result;
    endfunction
    function automatic logic [63:0] role_caps(input logic [63:0] caps, input bit dp);
        logic [63:0] result;
        result=caps & ~(64'h3 << 21);
        result[21]=dp;
        result[22]=!dp;
        return result;
    endfunction
    function automatic bit supported_adapter(input logic [63:0] caps);
        // Required: CXL256 and Stack0. Unsupported operational selections:
        // Raw, Retry, multi-stack, Stack1, latency-optimized formats, retimer.
        return ((caps & 64'h84)==64'h84) && ((caps & 64'hf61)==0);
    endfunction
    function automatic bit supported_cxl(input logic [63:0] caps);
        return (caps & 64'h16)==64'h16 && !caps[3];
    endfunction
    function automatic sb_packet_t sb_message(
        input bit with_data, input logic [7:0] code, subcode,
        input logic [15:0] info, input logic [63:0] data,
        input bit phy_source=0
    );
        logic [63:0] h,d;
        h='0;
        d=with_data ? data : 64'b0;
        h[4:0]=with_data ? 5'h1b : 5'h12;
        h[23:16]=code;
        h[31:29]=phy_source ? 3'b010 : 3'b001;
        h[39:32]=subcode;
        h[55:40]=info;
        h[58:56]=phy_source ? 3'b110 : 3'b101;
        h[63]=^d;
        h[62]=^h[61:0];
        return {d,h};
    endfunction
    function automatic bit sb_parity_ok(input sb_packet_t p);
        return ((^p[62:0])==0) && ((^p[127:64])==p[63]);
    endfunction
endpackage
