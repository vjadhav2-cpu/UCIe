`timescale 1ns/1ps

// Two independent ideal digital paths. No bit errors, lane serialization,
// analog behavior, clock crossing, or standard PHY training is modeled.
// Ready backpressure is a simulation abstraction, not a UCIe physical wire.
module ucie_ideal_channel #(
    parameter int DATA_WIDTH = 512,
    parameter int STAGES = 2
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic [DATA_WIDTH-1:0] a_tx_data_i,
    input  logic                  a_tx_valid_i,
    output logic                  a_tx_ready_o,
    output logic [DATA_WIDTH-1:0] b_rx_data_o,
    output logic                  b_rx_valid_o,
    input  logic                  b_rx_ready_i,
    input  logic [DATA_WIDTH-1:0] b_tx_data_i,
    input  logic                  b_tx_valid_i,
    output logic                  b_tx_ready_o,
    output logic [DATA_WIDTH-1:0] a_rx_data_o,
    output logic                  a_rx_valid_o,
    input  logic                  a_rx_ready_i
);
    ucie_elastic_pipe #(.DATA_WIDTH(DATA_WIDTH), .STAGES(STAGES)) u_ab (
        .clk(clk), .rst_n(rst_n),
        .s_data_i(a_tx_data_i), .s_valid_i(a_tx_valid_i), .s_ready_o(a_tx_ready_o),
        .m_data_o(b_rx_data_o), .m_valid_o(b_rx_valid_o), .m_ready_i(b_rx_ready_i)
    );
    ucie_elastic_pipe #(.DATA_WIDTH(DATA_WIDTH), .STAGES(STAGES)) u_ba (
        .clk(clk), .rst_n(rst_n),
        .s_data_i(b_tx_data_i), .s_valid_i(b_tx_valid_i), .s_ready_o(b_tx_ready_o),
        .m_data_o(a_rx_data_o), .m_valid_o(a_rx_valid_o), .m_ready_i(a_rx_ready_i)
    );
endmodule
