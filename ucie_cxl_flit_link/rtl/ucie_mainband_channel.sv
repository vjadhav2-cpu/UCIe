`timescale 1ns/1ps
// No receive-ready signal: every valid input arrives LATENCY clocks later.
module ucie_mainband_channel #(
    parameter int LATENCY=2
) (
    input logic clk,rst_n,
    input logic [511:0] data_i,xor_mask_i,
    input logic valid_i,clk_on_i,          // clk_on: the forwarded clock runs
    output logic [511:0] data_o,
    output logic valid_o,clk_on_o
);
    logic [511:0] data_q[LATENCY];
    logic [LATENCY-1:0] valid_q,clk_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_q<='0; clk_q<='0;
            for (int i=0;i<LATENCY;i++) data_q[i]<='0;
        end else begin
            data_q[0]<=data_i ^ xor_mask_i;
            valid_q[0]<=valid_i; clk_q[0]<=clk_on_i;
            for (int i=1;i<LATENCY;i++) begin
                data_q[i]<=data_q[i-1]; valid_q[i]<=valid_q[i-1]; clk_q[i]<=clk_q[i-1];
            end
        end
    end
    assign data_o=data_q[LATENCY-1];
    assign valid_o=rst_n && valid_q[LATENCY-1];
    assign clk_on_o=rst_n && clk_q[LATENCY-1];
endmodule
