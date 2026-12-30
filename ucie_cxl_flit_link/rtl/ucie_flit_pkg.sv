`timescale 1ns/1ps
package ucie_flit_pkg;
    localparam int FLIT_BITS = 2048;
    localparam int BEAT_BITS = 512;
    localparam int BEATS = 4;
    typedef logic [FLIT_BITS-1:0] flit_t;
    typedef logic [127:0] sb_packet_t; // {64-bit data, 64-bit standard header}
    typedef enum logic [3:0] {
        ERR_NONE, ERR_CRC, ERR_HEADER, ERR_SB_PARITY, ERR_SB_PROTOCOL,
        ERR_TIMEOUT, ERR_MODE, ERR_OVERFLOW, ERR_REMOTE, ERR_FRAME, ERR_PHY,
        ERR_ALMP, ERR_DIRECTED
    } error_t;

    // State encodings shared by RDI lp_state_req/pl_state_sts, FDI, the
    // Adapter LSM and the vLSMs (UCIe 1.0 section 8.1, NOP shares Reset's code).
    localparam logic [3:0] ST_RESET=4'h0, ST_NOP=4'h0, ST_ACTIVE=4'h1,
        ST_PMNAK=4'h3, ST_L1=4'h4, ST_L2=4'h8, ST_LINKRESET=4'h9,
        ST_LINKERROR=4'ha, ST_RETRAIN=4'hb, ST_DISABLED=4'hc;

    // RDI states in which either side may be clock gated (UCIe 1.0 8.1.3).
    function automatic bit clock_gated_state(input logic [3:0] s);
        return s==ST_RESET || s==ST_L1 || s==ST_L2 || s==ST_LINKRESET || s==ST_DISABLED;
    endfunction

    // pl_speedmode / pl_lnk_cfg encodings (UCIe 1.0 Table 114). Retry is needed
    // above 8 GT/s in Flit Mode (section 3.7). It exists for 68B flits, but the
    // supported speed is still limited to 8 GT/s.
    localparam logic [2:0] SPEED_4GT=3'd0, SPEED_8GT=3'd1, SPEED_32GT=3'd5;
    localparam logic [2:0] WIDTH_X8=3'd1, WIDTH_X64=3'd4, WIDTH_X256=3'd6;
    localparam logic [2:0] MAX_SPEED_NO_RETRY=SPEED_8GT;
    function automatic logic [2:0] min3b(input logic [2:0] a,b);
        return a<b ? a : b;
    endfunction

    // Format 4 flit header protocol identifiers (UCIe 1.0 Table 13).
    localparam logic [1:0] PID_NOP=2'b00, PID_IO=2'b01, PID_CM=2'b10, PID_ALMP=2'b11;
    // Protocol-interface indices on the top level and inside the adapter.
    localparam int P_IO=0, P_CM=1;

    // log2 of the clocks one 64B beat takes: x64 and wider at 8 GT/s need one.
    function automatic logic [2:0] beat_shift(input logic [2:0] speed,width);
        int free;
        free=int'(width)+2+(speed==SPEED_4GT ? 2 : 3);
        return free>=9 ? 3'd0 : 3'(9-free);
    endfunction

    // Hardware-implemented capability masks. Inputs are ANDed with these
    // before advertisement, so unimplemented engines are never advertised.
    // Adapter: 68B Flit Mode [1], CXL 256B Flit Mode [2], Retry [5] and
    // Stack0_Enable [7]; DP/UP are role bits. Retry exists for 68B flits only,
    // so adapter_advertised() drops it unless 68B is the only format offered.
    // CXL: CXL.io [1], CXL.mem [2], CXL 2.0 capable [4] (required for CXL ports).
    localparam logic [63:0] ADAPTER_IMPL_MASK = 64'ha6;
    localparam logic [63:0] CXL_IMPL_MASK = 64'h16;
    localparam logic [63:0] ADAPTER_CAPS = 64'h86;
    localparam logic [63:0] CXL_CAPS = 64'h16;
    // AdvCap.Adapter bits that participate in resolution (Table 55 [11:0]).
    localparam logic [63:0] ADAPTER_FIELD_MASK = 64'hfff;
    // AdvCap.CXL bits defined for UCIe use; others are reserved or "must be 0b".
    localparam logic [63:0] CXL_FIELD_MASK = 64'h831f;

    // Transmit-side Format 4 header and adapter-owned bytes. The Protocol Layer
    // populates the protocol identifier; for CXL.io it also owns bit 4 (DLLP
    // payload type). Stack, reserved header bits and bytes 242..255 are the
    // adapter's and are rewritten here. CRC bytes are inserted by the codec.
    function automatic flit_t tx_base(input flit_t f, input logic [1:0] pid);
        flit_t result;
        result=f;
        result[7:6]=pid;
        result[5]=1'b0;
        if (pid!=PID_IO) result[4]=1'b0;
        result[3:0]='0;
        result[15:8]='0;
        result[2047:1936]='0;
        return result;
    endfunction
    function automatic flit_t protocol_view(input flit_t f);
        return tx_base(f,f[7:6]);
    endfunction

    // Format 2 (68B) Flit Header without Retry, Table 11; bits [15:8] = byte 1.
    // The PDS header sets byte 0 bit 4 and byte 1 bits 7 and 6 (section 3.2.2).
    localparam logic [15:0] PDS_HEADER=16'hc010;
    // Table 12 (with Retry): byte 0 [3:0] = S[7:4], byte 1 [5:4] = kind of
    // sequence number, byte 1 [3:0] = S[3:0]. A PDS carries the inverted number
    // of the next flit, which is a fourth PDS condition.
    localparam logic [1:0] RTY_EXPLICIT=2'b00, RTY_ACK=2'b01, RTY_NAK=2'b10;
    function automatic logic [15:0] flit68_retry_header(input logic [1:0] pid,kind,
                                                        input logic [7:0] seq);
        return {2'b00,kind,seq[3:0],pid,2'b00,seq[7:4]};
    endfunction
    function automatic logic [7:0] flit68_seq(input logic [15:0] h);
        return {h[3:0],h[11:8]};
    endfunction
    function automatic bit is_retry_pds(input logic [15:0] h,input bit known,
                                        input logic [7:0] next);
        bit seq_ok;
        seq_ok=known && h[13:12]==RTY_EXPLICIT && flit68_seq(h)==~next;
        return 3'(h[4])+3'(h[15])+3'(h[14])+3'(seq_ok)>=3'd2;
    endfunction
    localparam logic [3:0] FMT_CXL68=4'b0010, FMT_CXL256=4'b0100; // pl_protocol_flitfmt
    function automatic logic [15:0] flit68_header(input logic [1:0] pid);
        return {8'h00,pid,6'b0};
    endfunction
    function automatic bit is_pds(input logic [15:0] h);
        return (h[4] && h[15]) || (h[4] && h[14]) || (h[15] && h[14]);
    endfunction

    // CXL 3.0 Table 5-5/5-6 vLSM ALMP: ALMP bytes 0..3 are flit bytes 2..5.
    function automatic logic [31:0] almp_bytes(input bit request,
        input logic [3:0] state, input logic [3:0] vlsm_id);
        return {4'h0,vlsm_id, request,3'b000,state, 8'h08, 8'h00};
    endfunction
    function automatic flit_t almp_flit(input logic [31:0] bytes);
        flit_t f;
        f='0;
        f[7:6]=PID_ALMP;
        f[47:16]=bytes;
        return f;
    endfunction
    localparam logic [3:0] VLSM_IO=4'h1, VLSM_CM=4'h2;

    function automatic logic [63:0] role_caps(input logic [63:0] caps, input bit dp);
        logic [63:0] result;
        result=caps & ~(64'h3 << 21);
        result[21]=dp;
        result[22]=!dp;
        return result;
    endfunction
    // What this endpoint may advertise out of its local settings.
    function automatic logic [63:0] adapter_advertised(input logic [63:0] caps);
        logic [63:0] result;
        result=caps & ADAPTER_IMPL_MASK;
        if (!result[1] || result[2]) result[5]=0;
        return result;
    endfunction
    // Received AdvCap.Adapter field validity: role, Retimer, dependencies.
    function automatic bit adapter_adv_valid(input logic [63:0] adv, input bit from_dp);
        bit ok;
        ok=(adv[22:21]==(from_dp ? 2'b01 : 2'b10)) && !adv[11];
        if (adv[6] && !(adv[7] && adv[8])) ok=0;          // Multi_Protocol
        if ((adv[9] || adv[10]) && !adv[2]) ok=0;        // Fmt5/6 need CXL256
        return ok;
    endfunction
    // Finalized Configuration per UCIe 3.1.1.2 (computed by the DP).
    function automatic logic [63:0] resolve_adapter(input logic [63:0] dp_adv, up_adv);
        logic [63:0] both,fin;
        both=dp_adv & up_adv & ADAPTER_FIELD_MASK;
        fin='0;
        fin[0]=both[0]; fin[1]=both[1]; fin[2]=both[2]; fin[3]=both[3];
        fin[4]=both[4]; fin[5]=both[5]; fin[9]=both[9]; fin[10]=both[10];
        if (both[6]) begin fin[6]=1; fin[7]=1; fin[8]=1; end
        else if (both[7]) fin[7]=1;
        else if (both[8]) fin[8]=1;
        fin[21]=1;
        return fin;
    endfunction
    // Implemented operating profile: Format 4, or Format 2 when CXL 256B Flit
    // Mode is not common (Table 16), on Stack 0 only.
    // Table 16: 68B flits are used only if neither 256B mode was finalized.
    // (Format 7 needs CXL 68B-Enhanced Flit Mode, which is never advertised.)
    function automatic bit flit68_selected(input logic [63:0] fin);
        return !fin[0] && fin[1] && !fin[2] && !fin[3];
    endfunction
    function automatic bit retry_selected(input logic [63:0] fin);
        return fin[5] && flit68_selected(fin);
    endfunction
    function automatic bit adapter_fin_supported(input logic [63:0] fin);
        return !fin[0] && (fin[2] || flit68_selected(fin)) && !fin[9] && !fin[10] &&
               (!fin[5] || retry_selected(fin)) &&
               !fin[6] && fin[7] && !fin[8];
    endfunction
    function automatic logic [63:0] resolve_cxl(input logic [63:0] a,b);
        return a & b & CXL_FIELD_MASK;
    endfunction
    // Table 15 note 1: CXL.io must be enabled when CXL 256B Flit Mode is used.
    function automatic bit cxl_fin_supported(input logic [63:0] fin);
        return fin[1] && !fin[0];
    endfunction

    // Sideband identifiers (Table 49) and link-management subcodes.
    localparam logic [2:0] SB_SRC_ADAPTER=3'b001, SB_SRC_PHY=3'b010,
        SB_DST_REMOTE_ADAPTER=3'b101, SB_DST_REMOTE_PHY=3'b110;
    localparam logic [7:0] SB_RDI_REQ=8'h01, SB_RDI_RSP=8'h02, SB_SC_ACTIVE=8'h01,
        SB_SC_PMNAK=8'h02, SB_SC_L1=8'h04, SB_SC_L2=8'h08, SB_SC_LINKRESET=8'h09,
        SB_SC_LINKERROR=8'h0a, SB_SC_RETRAIN=8'h0b, SB_SC_DISABLE=8'h0c;
    // Link training: what the RDI state asks of the training state machine.
    typedef enum logic [2:0] {LT_OFF,LT_INIT,LT_ACTIVE,LT_RETRAIN,LT_PM} lt_mode_t;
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
        h[31:29]=phy_source ? SB_SRC_PHY : SB_SRC_ADAPTER;
        h[39:32]=subcode;
        h[55:40]=info;
        h[58:56]=phy_source ? SB_DST_REMOTE_PHY : SB_DST_REMOTE_ADAPTER;
        h[63]=^d;
        h[62]=^h[61:0];
        return {d,h};
    endfunction
    function automatic bit sb_parity_ok(input sb_packet_t p);
        return ((^p[62:0])==0) && ((^p[127:64])==p[63]);
    endfunction
endpackage
