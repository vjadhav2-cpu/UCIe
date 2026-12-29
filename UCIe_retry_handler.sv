

//retry request generator for the standalone RX path


`timescale 1ns/1ps

module UCIe_retry_handler #(
    parameter integer SEQ_WIDTH = 16
)(
    input  logic                   clk,
    input  logic                   rst_n,

    input  logic                   valid_i,
    input  logic                   rx_error_i,
    input  logic [SEQ_WIDTH-1:0]   seq_num_i,

    output logic                   retry_req_o,
    output logic [SEQ_WIDTH-1:0]   retry_seq_o,
    output logic                   drop_o
);

    // One retry request per bad flit, one cycle after the error is seen.
    // The request is a registered pulse and the handler has no busy states,
    // so errors on consecutive cycles each get their own request, in order.
    // drop_o tells the receive path to discard the bad flit.
    logic                 retry_req_q;
    logic [SEQ_WIDTH-1:0] retry_seq_q;

    assign drop_o      = valid_i & rx_error_i;
    assign retry_req_o = retry_req_q;
    assign retry_seq_o = retry_seq_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            retry_req_q <= 1'b0;
            retry_seq_q <= '0;
        end
        else begin
            retry_req_q <= valid_i & rx_error_i;
            if (valid_i & rx_error_i)
                retry_seq_q <= seq_num_i;
        end
    end

endmodule
