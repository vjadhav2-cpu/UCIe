`timescale 1ns/1ps

// Self-contained, common-clock/common-reset full-duplex raw-data demonstrator.
module ucie_raw_link_top #(
    parameter int DATA_WIDTH = 512,
    parameter int FIFO_DEPTH = 4,
    parameter int CHANNEL_STAGES = 2
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic                  channel_ready_i,
    input  logic [DATA_WIDTH-1:0] a_tx_data_i,
    input  logic                  a_tx_valid_i,
    output logic                  a_tx_ready_o,
    output logic [DATA_WIDTH-1:0] a_rx_data_o,
    output logic                  a_rx_valid_o,
    input  logic                  a_rx_ready_i,
    input  logic [DATA_WIDTH-1:0] b_tx_data_i,
    input  logic                  b_tx_valid_i,
    output logic                  b_tx_ready_o,
    output logic [DATA_WIDTH-1:0] b_rx_data_o,
    output logic                  b_rx_valid_o,
    input  logic                  b_rx_ready_i,
    output logic                  a_active_o,
    output logic                  b_active_o,
    output logic                  a_tx_full_o, a_rx_full_o,
    output logic                  b_tx_full_o, b_rx_full_o,
    output logic [$clog2(FIFO_DEPTH):0] a_tx_occupancy_o, a_rx_occupancy_o,
    output logic [$clog2(FIFO_DEPTH):0] b_tx_occupancy_o, b_rx_occupancy_o
);
    logic a_init_done, b_init_done;
    logic [DATA_WIDTH-1:0] a_ch_tx_data, a_ch_rx_data;
    logic [DATA_WIDTH-1:0] b_ch_tx_data, b_ch_rx_data;
    logic a_ch_tx_valid, a_ch_tx_ready, a_ch_rx_valid, a_ch_rx_ready;
    logic b_ch_tx_valid, b_ch_tx_ready, b_ch_rx_valid, b_ch_rx_ready;

    ucie_raw_link_ctrl u_a_ctrl (
        .clk(clk), .rst_n(rst_n), .channel_ready_i(channel_ready_i),
        .peer_init_done_i(b_init_done), .init_done_o(a_init_done), .active_o(a_active_o)
    );
    ucie_raw_link_ctrl u_b_ctrl (
        .clk(clk), .rst_n(rst_n), .channel_ready_i(channel_ready_i),
        .peer_init_done_i(a_init_done), .init_done_o(b_init_done), .active_o(b_active_o)
    );

    ucie_raw_endpoint #(.DATA_WIDTH(DATA_WIDTH), .FIFO_DEPTH(FIFO_DEPTH)) u_a (
        .clk(clk), .rst_n(rst_n), .active_i(a_active_o),
        .app_tx_data_i(a_tx_data_i), .app_tx_valid_i(a_tx_valid_i),
        .app_tx_ready_o(a_tx_ready_o),
        .app_rx_data_o(a_rx_data_o), .app_rx_valid_o(a_rx_valid_o),
        .app_rx_ready_i(a_rx_ready_i),
        .ch_tx_data_o(a_ch_tx_data), .ch_tx_valid_o(a_ch_tx_valid),
        .ch_tx_ready_i(a_ch_tx_ready),
        .ch_rx_data_i(a_ch_rx_data), .ch_rx_valid_i(a_ch_rx_valid),
        .ch_rx_ready_o(a_ch_rx_ready),
        .tx_full_o(a_tx_full_o), .rx_full_o(a_rx_full_o),
        .tx_occupancy_o(a_tx_occupancy_o), .rx_occupancy_o(a_rx_occupancy_o)
    );
    ucie_raw_endpoint #(.DATA_WIDTH(DATA_WIDTH), .FIFO_DEPTH(FIFO_DEPTH)) u_b (
        .clk(clk), .rst_n(rst_n), .active_i(b_active_o),
        .app_tx_data_i(b_tx_data_i), .app_tx_valid_i(b_tx_valid_i),
        .app_tx_ready_o(b_tx_ready_o),
        .app_rx_data_o(b_rx_data_o), .app_rx_valid_o(b_rx_valid_o),
        .app_rx_ready_i(b_rx_ready_i),
        .ch_tx_data_o(b_ch_tx_data), .ch_tx_valid_o(b_ch_tx_valid),
        .ch_tx_ready_i(b_ch_tx_ready),
        .ch_rx_data_i(b_ch_rx_data), .ch_rx_valid_i(b_ch_rx_valid),
        .ch_rx_ready_o(b_ch_rx_ready),
        .tx_full_o(b_tx_full_o), .rx_full_o(b_rx_full_o),
        .tx_occupancy_o(b_tx_occupancy_o), .rx_occupancy_o(b_rx_occupancy_o)
    );

    ucie_ideal_channel #(.DATA_WIDTH(DATA_WIDTH), .STAGES(CHANNEL_STAGES)) u_channel (
        .clk(clk), .rst_n(rst_n),
        .a_tx_data_i(a_ch_tx_data), .a_tx_valid_i(a_ch_tx_valid),
        .a_tx_ready_o(a_ch_tx_ready),
        .b_rx_data_o(b_ch_rx_data), .b_rx_valid_o(b_ch_rx_valid),
        .b_rx_ready_i(b_ch_rx_ready),
        .b_tx_data_i(b_ch_tx_data), .b_tx_valid_i(b_ch_tx_valid),
        .b_tx_ready_o(b_ch_tx_ready),
        .a_rx_data_o(a_ch_rx_data), .a_rx_valid_o(a_ch_rx_valid),
        .a_rx_ready_i(a_ch_rx_ready)
    );
endmodule
