`timescale 1ns/1ps
// UCIe 1.0 section 3.2.2, Format 2 (CXL 68B Flit Mode) receive unpacker.
// Removes the four-byte-per-flit shift, checks the 66B CRC, and consumes the
// PDS header, its padding and the two all-zero beats after it.
//
// Without Retry there is no sequence number, so a header is a PDS when two of
// the three remaining PDS conditions (byte 0 bit 4, byte 1 bits 7 and 6) hold.
// A flit header corrupted into a PDS would otherwise lose data silently, so
// any nonzero byte in the PDS padding or the zero beats raises frame_err_o.
//
// With Retry (Table 12) the PDS has a fourth condition, damage is not fatal, and
// a replay is an implicit PDS: the sender may cut its byte stream and start again
// at byte 0 of a beat (ucie_flit68_tx always closes it first, others may not).
// After any damage the unpacker therefore hunts: a beat that begins like the first
// flit of a stream is held, and accepted if the CRC over it and the next beat is
// good. Such a flit has an explicit sequence number, or is a NOP flit with an
// Ack/Nak whose payload must be all zero. The number is never 0 (reserved), so a
// damaged zero beat does not look like one. This is a superset of the expected
// sequence number the specification asks for, so that a duplicate (an Ack was
// lost) or a lone Ack/Nak also restores the alignment. Damage is reported (bad_o)
// only when the beat that showed it is not itself such a restart.
//
// Invariant: when len!=0 the buffered bytes start with a non-PDS flit header.
module ucie_flit68_rx (
    input  logic clk,rst_n,
    input  logic clear_i,            // RDI left Active or abrupt abort
    input  logic valid_i,
    input  logic [511:0] data_i,
    input  logic retry_i,
    input  logic [7:0] next_seq_i,   // sequence number after the current flit
    input  logic next_known_i,
    output logic flit_o,             // one complete 68B flit (with Retry: undamaged)
    output logic [15:0] header_o,
    output logic bad_o,              // Retry: damaged flit or framing, after flit_o
    output logic [1:0] pid_o,
    output logic [511:0] payload_o,
    output logic crc_ok_o,header_ok_o,frame_err_o,
    output logic partial_o           // a flit is partly received
);
    import ucie_flit_pkg::*;
    logic [511:0] held;
    logic [4:0] len;                 // DWORDs held, 0..16
    logic [1:0] skip;
    logic [1023:0] window;
    logic [479:0] rest;              // bytes after the completed flit
    logic [15:0] crc;
    wire take=valid_i && !clear_i;
    logic hunt;                      // alignment lost; len!=0: held is a candidate
    wire complete=take && skip==0 && len!=0;       // held + 64B is always >= 68B
    assign window={512'b0,held} | (1024'(data_i) << (10'(len)*10'd32));
    assign rest=window[1023:544];
    ucie_crc_gen u_crc(.data_in({496'b0,window[527:0]}),.crc_out(crc));
    assign crc_ok_o=crc==window[543:528];
    // First flit of a stream, as far as its header shows.
    function automatic bit starts_stream(input logic [15:0] h);
        return !h[4] && !h[5] && h[15:14]==0 && flit68_seq(h)!=0 &&
               (h[7:6]!=PID_NOP ? h[13:12]==RTY_EXPLICIT :
                                  h[13:12]==RTY_ACK || h[13:12]==RTY_NAK);
    endfunction
    wire good=crc_ok_o && !(hunt && window[7:6]==PID_NOP && window[527:16]!=0);
    assign flit_o=complete && (good || !retry_i);
    assign header_o=window[15:0];
    assign pid_o=window[7:6];
    assign payload_o=window[527:16];
    assign header_ok_o=!window[5];                 // Stack 1 was never negotiated
    assign partial_o=len!=0;
    // Position of the next header: this beat's first bytes, or after the flit.
    wire [15:0] next_header=len==0 ? data_i[15:0] : rest[15:0];
    wire next_is_pds=retry_i ? is_retry_pds(next_header,next_known_i,next_seq_i) :
                               is_pds(next_header);
    wire first_pds=take && skip==0 && len==0 && !hunt && next_is_pds;
    wire rest_pds=complete && len>1 && next_is_pds;
    wire frame_err=(take && skip!=0 && data_i!=0) ||
                   (first_pds && data_i[511:16]!=0) || (rest_pds && rest[479:16]!=0);
    assign frame_err_o=frame_err && !retry_i;
    wire damaged=retry_i && ((complete && !good) || frame_err);
    wire candidate=starts_stream(data_i[15:0]);
    assign bad_o=damaged && (!candidate || (hunt && !good));

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin held<='0; len<=0; skip<=0; hunt<=0; end
        else if (clear_i) begin held<='0; len<=0; skip<=0; hunt<=0; end
        else if (damaged || (take && hunt && len==0)) begin
            hunt<=1; skip<=0; held<=data_i; len<=candidate ? 5'd16 : 5'd0;
        end else if (take) begin
            hunt<=0;
            if (skip!=0) skip<=skip-1'b1;
            else if (first_pds || rest_pds) begin held<='0; len<=0; skip<=2; end
            else if (len==0) begin held<=data_i; len<=16; end
            else begin held<=512'(rest); len<=len-1'b1; end
        end
    end
endmodule
