`timescale 1ns/1ps
// Independent reference models. Nothing here calls a DUT function or reuses
// the DUT's masks: formatting is byte-oriented, ALMPs are built and parsed by
// named byte fields, and capability resolution follows the text of UCIe 1.0
// section 3.1.1.2 and the truth tables 15 and 16 row by row.
package reference_pkg;
    function automatic logic [15:0] reference_crc(input logic [1023:0] bits_i);
        logic [15:0] c;
        logic feedback;
        c=0;
        for (int i=0;i<1024;i++) begin
            feedback=c[15]^bits_i[i];
            c={c[14:0],1'b0};
            if (feedback) c^=16'h8005;
        end
        return c;
    endfunction
    function automatic logic [7:0] get_byte(input logic [2047:0] f, input int b);
        return f[b*8+:8];
    endfunction
    // Protocol-to-wire Format 4 formatting for protocol identifier pid.
    function automatic logic [2047:0] reference_format_pid(input logic [2047:0] data_i,
                                                           input logic [1:0] pid);
        logic [2047:0] v;
        logic [1023:0] second;
        logic [7:0] b0;
        v=data_i;
        b0=8'h00;
        b0[7:6]=pid;
        if (pid==2'b01) b0[4]=data_i[4];   // CXL.io DLLP payload type is protocol-owned
        v[0+:8]=b0;
        v[8+:8]=8'h00;
        for (int b=242;b<256;b++) v[b*8+:8]=0;
        second=0;
        for (int b=128;b<242;b++) second[(b-128)*8+:8]=v[b*8+:8];
        v[252*8+:16]=reference_crc(v[1023:0]);
        v[254*8+:16]=reference_crc(second);
        return v;
    endfunction
    function automatic logic [2047:0] reference_protocol_pid(input logic [2047:0] data_i,
                                                             input logic [1:0] pid);
        logic [2047:0] v;
        v=reference_format_pid(data_i,pid);
        for (int b=242;b<256;b++) v[b*8+:8]=0;
        return v;
    endfunction
    function automatic logic [2047:0] reference_format(input logic [2047:0] data_i);
        return reference_format_pid(data_i,2'b10);
    endfunction
    function automatic logic [2047:0] reference_protocol(input logic [2047:0] data_i);
        return reference_protocol_pid(data_i,2'b10);
    endfunction

    // ---------------- Format 2, 68B flit (UCIe 3.2.2, Table 11) ---------------
    // Byte-wise: header 0..1, payload 2..65, CRC 66..67 over bytes 0..65.
    function automatic logic [543:0] ref_format68(input logic [511:0] payload,
                                                  input logic [1:0] pid);
        logic [543:0] v;
        logic [1023:0] covered;
        v='0; covered='0;
        v[7:6]=pid;
        for (int b=0;b<64;b++) v[(b+2)*8+:8]=payload[b*8+:8];
        for (int b=0;b<66;b++) covered[b*8+:8]=v[b*8+:8];
        v[66*8+:16]=reference_crc(covered);
        return v;
    endfunction

    // The same with Retry (Table 12): kind 0 explicit, 1 Ack, 2 Nak.
    function automatic logic [543:0] ref_format68_retry(input logic [511:0] payload,
        input logic [1:0] pid, input int kind, input int seq);
        logic [543:0] v;
        logic [1023:0] covered;
        v=ref_format68(payload,pid); covered='0;
        v[0*8+:4]=4'(seq/16);
        v[1*8+:8]=8'(kind*16+seq%16);
        for (int b=0;b<66;b++) covered[b*8+:8]=v[b*8+:8];
        v[66*8+:16]=reference_crc(covered);
        return v;
    endfunction

    // ---------------- ALMP (CXL 3.0 Tables 5-5, 5-6) -------------------------
    typedef struct packed {
        logic request;       // 1 = Request ALMP, 0 = Status ALMP
        logic [3:0] state;   // vLSM state encoding
        logic [3:0] target;  // 1 = CXL.io, 2 = CXL.cache+mem
        logic [7:0] message; // byte 1
        logic [7:0] byte0;
        logic [2:0] rsvd2;
        logic [3:0] rsvd3;
    } almp_t;
    function automatic logic [2047:0] ref_almp_flit(input bit request,
        input logic [3:0] state, input logic [3:0] target);
        logic [2047:0] f;
        f='0;
        f[0*8+:8]=8'hc0;                       // ARB/MUX protocol id, Stack 0
        f[2*8+:8]=8'h00;                       // ALMP byte 0 reserved
        f[3*8+:8]=8'h08;                       // vLSM ALMP
        f[4*8+:8]={request,3'b000,state};
        f[5*8+:8]={4'b0000,target};
        return reference_format_pid(f,2'b11);
    endfunction
    function automatic almp_t ref_almp_decode(input logic [2047:0] f);
        almp_t a;
        a.byte0=get_byte(f,2);
        a.message=get_byte(f,3);
        a.request=f[4*8+7];
        a.rsvd2=f[4*8+4+:3];
        a.state=f[4*8+:4];
        a.rsvd3=f[5*8+4+:4];
        a.target=f[5*8+:4];
        return a;
    endfunction

    // ---------------- Capability resolution (UCIe 3.1.1.2, 3.3) -------------
    typedef struct packed {
        bit raw, b68, cxl256, pcie_flit, streaming, retry, multi, stack0, stack1,
            fmt5, fmt6, retimer, dp, up;
    } adapter_caps_t;
    typedef enum int {FMT_NONE=0, FMT1_RAW=1, FMT2_68B=2, FMT3_PCIE256=3,
                      FMT4_CXL256=4, FMT5_LATOPT=5, FMT6_LATOPT=6, FMT7_68B_ENH=7} format_e;
    typedef enum int {PROT_NONE=0, PROT_CXL=1, PROT_PCIE=2, PROT_STREAMING=3} protocol_e;
    function automatic adapter_caps_t ref_unpack(input logic [63:0] w);
        adapter_caps_t c;
        c.raw=w[0]; c.b68=w[1]; c.cxl256=w[2]; c.pcie_flit=w[3]; c.streaming=w[4];
        c.retry=w[5]; c.multi=w[6]; c.stack0=w[7]; c.stack1=w[8]; c.fmt5=w[9];
        c.fmt6=w[10]; c.retimer=w[11]; c.dp=w[21]; c.up=w[22];
        return c;
    endfunction
    function automatic logic [63:0] ref_pack(input adapter_caps_t c);
        logic [63:0] w;
        w='0;
        w[0]=c.raw; w[1]=c.b68; w[2]=c.cxl256; w[3]=c.pcie_flit; w[4]=c.streaming;
        w[5]=c.retry; w[6]=c.multi; w[7]=c.stack0; w[8]=c.stack1; w[9]=c.fmt5;
        w[10]=c.fmt6; w[11]=c.retimer; w[21]=c.dp; w[22]=c.up;
        return w;
    endfunction
    // FinCap.Adapter text rules: each protocol/format parameter if both
    // advertised; Multi_Protocol selects both stacks; otherwise the lowest
    // common stack, Stack 0 when both stacks are common.
    function automatic adapter_caps_t ref_fincap_adapter(input adapter_caps_t dp, up);
        adapter_caps_t f;
        f='0;
        f.b68=dp.b68 && up.b68;
        f.cxl256=dp.cxl256 && up.cxl256;
        f.pcie_flit=dp.pcie_flit && up.pcie_flit;
        f.streaming=dp.streaming && up.streaming;
        f.raw=dp.raw && up.raw;
        f.retry=dp.retry && up.retry;
        f.fmt5=dp.fmt5 && up.fmt5;
        f.fmt6=dp.fmt6 && up.fmt6;
        if (dp.multi && up.multi) begin f.multi=1; f.stack0=1; f.stack1=1; end
        else if (dp.stack0 && up.stack0) f.stack0=1;
        else if (dp.stack1 && up.stack1) f.stack1=1;
        f.dp=1;
        return f;
    endfunction
    // Table 16 rows.
    function automatic format_e ref_format(input adapter_caps_t f, input logic [63:0] cxl);
        if (f.raw) return FMT1_RAW;
        if (f.cxl256 && !f.fmt5 && !f.fmt6) return FMT4_CXL256;
        if (f.cxl256 && f.fmt6) return FMT6_LATOPT;
        if (f.cxl256 && f.fmt5) return FMT5_LATOPT;
        if (f.pcie_flit) return FMT3_PCIE256;
        if (f.b68 && !cxl[9]) return FMT2_68B;
        if (f.b68 && cxl[9]) return FMT7_68B_ENH;
        return FMT_NONE;
    endfunction
    // Table 15 rows plus note 1 (CXL.io required with CXL 256B Flit Mode).
    function automatic protocol_e ref_protocol(input adapter_caps_t f, input logic [63:0] cxl);
        bit pcie=cxl[0], io=cxl[1];
        if (f.cxl256) return (io && !pcie) ? PROT_CXL : PROT_NONE;
        if (f.b68 && f.pcie_flit) return pcie && !io ? PROT_PCIE : PROT_NONE;
        if (f.b68) begin
            if (!pcie && io) return PROT_CXL;
            if (pcie && !io) return PROT_PCIE;
            return PROT_NONE;
        end
        if (f.pcie_flit) return pcie ? PROT_PCIE : PROT_NONE;
        if (f.streaming) return PROT_STREAMING;
        return PROT_NONE;
    endfunction
    // Declared operating profile (ADAPTER_TEST_PLAN contract): CXL, Format 4
    // or Format 2, Stack 0 only, retry for Format 2 only. Everything else is not
    // implemented.
    function automatic bit ref_profile_ok(input adapter_caps_t f, input logic [63:0] cxl);
        return (ref_format(f,cxl)==FMT4_CXL256 || ref_format(f,cxl)==FMT2_68B) && ref_protocol(f,cxl)==PROT_CXL &&
               f.stack0 && !f.stack1 && !f.multi && (!f.retry || ref_format(f,cxl)==FMT2_68B);
    endfunction
    // Local advertisement contract: only implemented engines are advertised.
    function automatic adapter_caps_t ref_advertise(input logic [63:0] local_caps, input bit dp);
        adapter_caps_t c,l;
        l=ref_unpack(local_caps);
        c='0;
        c.b68=l.b68;
        c.cxl256=l.cxl256;
        c.stack0=l.stack0;
        c.retry=l.retry && l.b68 && !l.cxl256;   // only an endpoint limited to 68B
        c.dp=dp; c.up=!dp;
        return c;
    endfunction
    function automatic logic [63:0] ref_advertise_cxl(input logic [63:0] local_cxl);
        logic [63:0] c;
        c='0;
        c[1]=local_cxl[1];   // CXL.io
        c[2]=local_cxl[2];   // CXL.mem
        c[4]=local_cxl[4];   // CXL 2.0 capable
        return c;
    endfunction
    // FinCap.CXL: common capabilities among the defined usage bits.
    function automatic logic [63:0] ref_fincap_cxl(input logic [63:0] dp, up);
        logic [63:0] f;
        f='0;
        foreach (f[i]) if (i inside {0,1,2,3,4,8,9,15}) f[i]=dp[i] && up[i];
        return f;
    endfunction
    // Received AdvCap.Adapter acceptability (UCIe 3.1.1.2 field rules plus the
    // declared profile): the sender's role bit, Multi_Protocol only with both
    // stacks, Format 5/6 only with CXL 256B Flit Mode, and no Retimer peer
    // (retimer support is outside the declared profile).
    function automatic bit ref_adv_acceptable(input adapter_caps_t a, input bit from_dp);
        if (from_dp ? !(a.dp && !a.up) : !(a.up && !a.dp)) return 0;
        if (a.retimer) return 0;
        if (a.multi && !(a.stack0 && a.stack1)) return 0;
        if ((a.fmt5 || a.fmt6) && !a.cxl256) return 0;
        return 1;
    endfunction
    // Sideband message encoding from the UCIe 1.0 7.1.2 field list (no reuse
    // of the DUT's sb_message()). Opcode 10010b: message without data,
    // 11011b: message with 64-bit data. srcid 001b D2D Adapter / 010b PHY,
    // dstid 101b remote Adapter / 110b remote PHY; CP even parity over the
    // header bits other than CP and DP, DP even parity over the data.
    function automatic logic [127:0] ref_sb_packet(input bit with_data, input logic [7:0] code,
        input logic [7:0] sub, input logic [15:0] info, input logic [63:0] data, input bit phy=0);
        logic [63:0] h,d;
        int ones;
        h='0;
        d=with_data ? data : '0;
        h[4:0]=with_data ? 5'b11011 : 5'b10010;
        h[23:16]=code;
        h[31:29]=phy ? 3'b010 : 3'b001;
        h[39:32]=sub;
        h[55:40]=info;
        h[58:56]=phy ? 3'b110 : 3'b101;
        ones=0; foreach (d[i]) ones+=d[i];
        h[63]=ones[0];
        ones=0; for (int i=0;i<62;i++) ones+=h[i];   // CP excludes CP and DP
        h[62]=ones[0];
        return {d,h};
    endfunction
endpackage
