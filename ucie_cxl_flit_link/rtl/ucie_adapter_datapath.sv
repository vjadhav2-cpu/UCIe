`timescale 1ns/1ps
module ucie_adapter_datapath #(
    parameter int FIFO_DEPTH=4
) (
    input logic clk,rst_n,active_i,
    input logic [511:0] fdi_lp_data_i,
    input logic fdi_lp_valid_i,fdi_lp_irdy_i,
    output logic fdi_pl_trdy_o,
    output logic [511:0] fdi_pl_data_o,
    output logic fdi_pl_valid_o,
    output logic [511:0] rdi_lp_data_o,
    output logic rdi_lp_valid_o,rdi_lp_irdy_o,
    input logic rdi_pl_trdy_i,
    input logic [511:0] rdi_pl_data_i,
    input logic rdi_pl_valid_i,
    output ucie_flit_pkg::error_t fault_o,
    output logic tx_full_o,rx_full_o,
    output logic [31:0] tx_count_o,rx_count_o,nop_count_o,
    output logic [1:0] tx_collect_o,rx_collect_o
);
    import ucie_flit_pkg::*;
    flit_t tx_partial,rx_partial,tx_candidate,rx_candidate;
    flit_t formatted,canonical,tx_head,rx_head;
    logic [1:0] tx_collect,rx_collect,tx_emit,rx_emit;
    logic tx_space,rx_space,tx_valid,rx_valid;
    logic tx_fire,rx_finish,tx_finish,tx_pop,rx_pop;
    logic crc_ok,header_ok,nop,tx_push,rx_push;

    assign fdi_pl_trdy_o=rst_n && active_i && (tx_collect!=0 || tx_space);
    assign tx_fire=fdi_lp_valid_i && fdi_lp_irdy_i && fdi_pl_trdy_o;
    assign tx_finish=tx_fire && tx_collect==3;
    assign rx_finish=active_i && rdi_pl_valid_i && rx_collect==3;
    always_comb begin
        tx_candidate=tx_partial;
        tx_candidate[int'(tx_collect)*512 +: 512]=fdi_lp_data_i;
        rx_candidate=rx_partial;
        rx_candidate[int'(rx_collect)*512 +: 512]=rdi_pl_data_i;
    end
    ucie_flit_codec u_codec (
        .protocol_flit_i(tx_candidate),.wire_flit_o(formatted),
        .wire_flit_i(rx_candidate),.crc_ok_o(crc_ok),
        .header_ok_o(header_ok),.nop_o(nop),.protocol_flit_o(canonical)
    );
    always_comb begin
        fault_o=ERR_NONE;
        if (active_i) begin
            if (tx_collect!=0 && (!fdi_lp_valid_i || !fdi_lp_irdy_i))
                fault_o=ERR_FRAME;
            else if (tx_finish && tx_candidate[7:6]!=2'b10)
                fault_o=ERR_HEADER;
            else if (rx_finish && !crc_ok) fault_o=ERR_CRC;
            else if (rx_finish && !header_ok) fault_o=ERR_HEADER;
            else if ((tx_finish && !tx_space) ||
                     (rx_finish && !nop && !rx_space)) fault_o=ERR_OVERFLOW;
        end
    end
    assign tx_push=tx_finish && fault_o==ERR_NONE;
    assign rx_push=rx_finish && crc_ok && header_ok && !nop && fault_o==ERR_NONE;
    assign rdi_lp_valid_o=rst_n && active_i && tx_valid;
    assign rdi_lp_irdy_o=rdi_lp_valid_o;
    assign rdi_lp_data_o=tx_head[int'(tx_emit)*512 +: 512];
    assign tx_pop=rdi_lp_valid_o && rdi_lp_irdy_o && rdi_pl_trdy_i && tx_emit==3;
    assign fdi_pl_valid_o=rst_n && active_i && rx_valid;
    assign fdi_pl_data_o=rx_head[int'(rx_emit)*512 +: 512];
    assign rx_pop=fdi_pl_valid_o && rx_emit==3;
    assign tx_collect_o=tx_collect;
    assign rx_collect_o=rx_collect;

    ucie_sync_fifo #(.DATA_WIDTH(2048),.DEPTH(FIFO_DEPTH)) u_tx (
        .clk(clk),.rst_n(rst_n),.push_v(tx_push),.push_data(formatted),
        .push_r(tx_space),.pop_r(tx_pop),.pop_v(tx_valid),.pop_data(tx_head),
        .full(tx_full_o),.empty(),.occupancy()
    );
    ucie_sync_fifo #(.DATA_WIDTH(2048),.DEPTH(FIFO_DEPTH)) u_rx (
        .clk(clk),.rst_n(rst_n),.push_v(rx_push),.push_data(canonical),
        .push_r(rx_space),.pop_r(rx_pop),.pop_v(rx_valid),.pop_data(rx_head),
        .full(rx_full_o),.empty(),.occupancy()
    );
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_partial<='0; rx_partial<='0;
            tx_collect<=0; rx_collect<=0; tx_emit<=0; rx_emit<=0;
            tx_count_o<=0; rx_count_o<=0; nop_count_o<=0;
        end else if (active_i) begin
            if (tx_fire) begin
                tx_partial[int'(tx_collect)*512 +: 512]<=fdi_lp_data_i;
                tx_collect<=tx_collect+1'b1;
            end
            if (rdi_pl_valid_i) begin
                rx_partial[int'(rx_collect)*512 +: 512]<=rdi_pl_data_i;
                rx_collect<=rx_collect+1'b1;
            end
            if (rdi_lp_valid_o && rdi_pl_trdy_i) begin
                tx_emit<=tx_emit+1'b1;
                if (tx_emit==3) tx_count_o<=tx_count_o+1'b1;
            end
            if (fdi_pl_valid_o) begin
                rx_emit<=rx_emit+1'b1;
                if (rx_emit==3) rx_count_o<=rx_count_o+1'b1;
            end
            if (rx_finish && crc_ok && header_ok && nop)
                nop_count_o<=nop_count_o+1'b1;
        end
    end
`ifndef SYNTHESIS
    initial if (FIFO_DEPTH<2 || (FIFO_DEPTH & (FIFO_DEPTH-1))!=0)
        $fatal(1,"FIFO_DEPTH must be a power of two >=2");
    assert property (@(posedge clk) disable iff(!rst_n || !active_i)
        fdi_lp_valid_i && fdi_lp_irdy_i && !fdi_pl_trdy_o |=>
        fdi_lp_valid_i && fdi_lp_irdy_i && $stable(fdi_lp_data_i))
        else $fatal(1,"FDI source changed a stalled transfer");
    assert property (@(posedge clk) disable iff(!rst_n || !active_i)
        rdi_lp_valid_o && !rdi_pl_trdy_i |=>
        rdi_lp_valid_o && rdi_lp_irdy_o && $stable(rdi_lp_data_o))
        else $fatal(1,"RDI source changed a stalled transfer");
`endif
endmodule
