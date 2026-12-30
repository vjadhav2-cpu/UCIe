`timescale 1ns/1ps
// UCIe 1.0 section 3.2.2, Format 2 (CXL 68B Flit Mode) transmit packer.
// Each 64B protocol flit becomes {2B Flit Header, 64B payload, 2B CRC} and is
// appended to a continuous byte stream, so every flit starts four bytes later
// in the 64B RDI beat than the one before it. Sixteen flits fill 17 beats.
//
// When no further flit is offered the stream is closed at once with a Pause of
// Data Stream (PDS) header, zero padding, and two all-zero beats. A new flit
// then starts at byte 0 again. The stream is never left open and idle, so a
// graceful RDI transition (which waits for idle_o) always sees it closed.
//
// With Retry the caller supplies both headers (Table 12). To start a replay at byte
// 0 it stops offering flits until idle_o: the stream is then closed as usual.
//
// carry_len counts DWORDs (0..16) of the current flit tail not yet on RDI.
// It belongs to exactly one flit, because 68B is longer than a beat.
module ucie_flit68_tx (
    input  logic clk,rst_n,
    input  logic clear_i,            // abrupt abort: drop the stream
    input  logic flit_valid_i,       // a flit is presented (only if can_start_o)
    input  logic [1:0] pid_i,
    input  logic [511:0] payload_i,
    input  logic retry_i,            // use the headers below
    input  logic [15:0] header_i,pds_header_i,
    output logic open_o,             // a new flit would follow another one
    input  logic accept_i,           // the presented beat is taken by RDI
    output logic can_start_o,        // a new flit may be merged into this beat
    output logic valid_o,
    output logic [511:0] data_o,
    output logic tail_pending_o,     // a flit is partly sent
    output logic tail_done_o,        // that flit completes with this beat
    output logic idle_o
);
    import ucie_flit_pkg::*;
    logic [511:0] carry;
    logic [4:0] carry_len;
    logic open,pds_lock;
    logic [1:0] zeros;
    logic [15:0] header,crc,pds_header,pds_q;
    logic [543:0] insert;
    logic [1023:0] window;
    wire flush=open && carry_len==16;             // a full beat of tail remains
    wire pds=open && !flush && !flit_valid_i;

    assign open_o=open;
    assign header=retry_i ? header_i : flit68_header(pid_i);
    assign pds_header=!retry_i ? PDS_HEADER : pds_lock ? pds_q : pds_header_i;
    ucie_crc_gen u_crc(.data_in({496'b0,payload_i,header}),.crc_out(crc));
    always_comb begin
        insert='0;
        if (flit_valid_i) insert={crc,payload_i,header};
        else if (pds) insert[15:0]=pds_header;
        window={512'b0,carry} | (1024'(insert) << (10'(carry_len)*10'd32));
    end
    assign can_start_o=!clear_i && zeros==0 && !flush && !pds_lock;
    assign valid_o=!clear_i && (flit_valid_i || open || zeros!=0);
    assign data_o=window[511:0];
    assign tail_pending_o=carry_len!=0;
    assign tail_done_o=accept_i && tail_pending_o;
    assign idle_o=!open && zeros==0 && !flit_valid_i;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            carry<='0; carry_len<=0; open<=0; zeros<=0; pds_lock<=0;
            pds_q<='0;
        end else if (clear_i) begin
            carry<='0; carry_len<=0; open<=0; zeros<=0; pds_lock<=0;
        end else begin
            pds_q<=pds_header;
            // A stalled PDS must not turn into a flit while RDI waits.
            pds_lock<=pds && !accept_i;
            if (accept_i) begin
                if (zeros!=0) zeros<=zeros-1'b1;
                else begin
                    carry<=window[1023:512];
                    carry_len<=flit_valid_i ? carry_len+1'b1 : 5'd0;
                    if (flit_valid_i) open<=1;
                    else if (pds) begin open<=0; zeros<=2; end
                end
            end
        end
    end
`ifndef SYNTHESIS
    assert property (@(posedge clk) disable iff(!rst_n) flit_valid_i |-> can_start_o || clear_i)
        else $fatal(1,"68B flit presented while the packer is closing the stream");
`endif
endmodule
