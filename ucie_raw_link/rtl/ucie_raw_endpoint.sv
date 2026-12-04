`timescale 1ns/1ps

// Transparent raw-data endpoint. No header parsing, added CRC, or retry.
// All ports use this model's ordinary ready/valid contract, not full FDI/RDI.
module ucie_raw_endpoint #(
    parameter int DATA_WIDTH = 512,
    parameter int FIFO_DEPTH = 4
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic                  active_i,

    input  logic [DATA_WIDTH-1:0] app_tx_data_i,
    input  logic                  app_tx_valid_i,
    output logic                  app_tx_ready_o,
    output logic [DATA_WIDTH-1:0] app_rx_data_o,
    output logic                  app_rx_valid_o,
    input  logic                  app_rx_ready_i,

    output logic [DATA_WIDTH-1:0] ch_tx_data_o,
    output logic                  ch_tx_valid_o,
    input  logic                  ch_tx_ready_i,
    input  logic [DATA_WIDTH-1:0] ch_rx_data_i,
    input  logic                  ch_rx_valid_i,
    output logic                  ch_rx_ready_o,

    output logic                  tx_full_o,
    output logic                  rx_full_o,
    output logic [$clog2(FIFO_DEPTH):0] tx_occupancy_o,
    output logic [$clog2(FIFO_DEPTH):0] rx_occupancy_o
);
    logic enabled, tx_push_ready, tx_pop_valid;
    logic rx_push_ready, rx_pop_valid;

    assign enabled = rst_n && active_i;
    assign app_tx_ready_o = enabled && tx_push_ready;
    assign ch_tx_valid_o = enabled && tx_pop_valid;
    assign ch_rx_ready_o = enabled && rx_push_ready;
    assign app_rx_valid_o = enabled && rx_pop_valid;

    // Gate both FIFO requests and public handshakes. In particular, the reused
    // FIFO itself does not gate push_r during reset.
    ucie_sync_fifo #(.DATA_WIDTH(DATA_WIDTH), .DEPTH(FIFO_DEPTH)) u_tx_fifo (
        .clk(clk), .rst_n(rst_n),
        .push_v(enabled && app_tx_valid_i), .push_data(app_tx_data_i),
        .push_r(tx_push_ready),
        .pop_r(enabled && ch_tx_ready_i), .pop_v(tx_pop_valid),
        .pop_data(ch_tx_data_o),
        .full(tx_full_o), .empty(), .occupancy(tx_occupancy_o)
    );

    ucie_sync_fifo #(.DATA_WIDTH(DATA_WIDTH), .DEPTH(FIFO_DEPTH)) u_rx_fifo (
        .clk(clk), .rst_n(rst_n),
        .push_v(enabled && ch_rx_valid_i), .push_data(ch_rx_data_i),
        .push_r(rx_push_ready),
        .pop_r(enabled && app_rx_ready_i), .pop_v(rx_pop_valid),
        .pop_data(app_rx_data_o),
        .full(rx_full_o), .empty(), .occupancy(rx_occupancy_o)
    );

`ifndef SYNTHESIS
    initial begin
        if (DATA_WIDTH < 1 || FIFO_DEPTH < 2 ||
            ((FIFO_DEPTH & (FIFO_DEPTH-1)) != 0))
            $fatal(1, "Endpoint requires positive width and power-of-two depth >= 2");
    end
    assert property (@(posedge clk) disable iff (!rst_n)
        app_tx_valid_i && !app_tx_ready_o |=>
        app_tx_valid_i && $stable(app_tx_data_i))
        else $fatal(1, "Application changed a stalled TX word");
    assert property (@(posedge clk) disable iff (!rst_n || !active_i)
        app_rx_valid_o && !app_rx_ready_i |=>
        app_rx_valid_o && $stable(app_rx_data_o))
        else $fatal(1, "Endpoint changed a stalled RX word");
    assert property (@(posedge clk) disable iff (!rst_n || !active_i)
        ch_tx_valid_o && !ch_tx_ready_i |=>
        ch_tx_valid_o && $stable(ch_tx_data_o))
        else $fatal(1, "Endpoint changed a stalled channel TX word");
`endif
endmodule
