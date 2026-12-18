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
// Invariant: when len!=0 the buffered bytes start with a non-PDS flit header.
module ucie_flit68_rx (
    input  logic clk,rst_n,
    input  logic clear_i,            // RDI left Active or abrupt abort
    input  logic valid_i,
    input  logic [511:0] data_i,
    output logic flit_o,             // one complete 68B flit this cycle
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
    wire complete=take && skip==0 && len!=0;       // held + 64B is always >= 68B
    assign window={512'b0,held} | (1024'(data_i) << (10'(len)*10'd32));
    assign rest=window[1023:544];
    ucie_crc_gen u_crc(.data_in({496'b0,window[527:0]}),.crc_out(crc));
    assign flit_o=complete;
    assign pid_o=window[7:6];
    assign payload_o=window[527:16];
    assign crc_ok_o=crc==window[543:528];
    assign header_ok_o=!window[5];                 // Stack 1 was never negotiated
    assign partial_o=len!=0;
    wire first_pds=take && skip==0 && len==0 && is_pds(data_i[15:0]);
    wire rest_pds=complete && len>1 && is_pds(rest[15:0]);
    assign frame_err_o=(take && skip!=0 && data_i!=0) ||
                       (first_pds && data_i[511:16]!=0) || (rest_pds && rest[479:16]!=0);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin held<='0; len<=0; skip<=0; end
        else if (clear_i) begin held<='0; len<=0; skip<=0; end
        else if (take) begin
            if (skip!=0) skip<=skip-1'b1;
            else if (first_pds || rest_pds) begin held<='0; len<=0; skip<=2; end
            else if (len==0) begin held<=data_i; len<=16; end
            else begin held<=512'(rest); len<=len-1'b1; end
        end
    end
endmodule
