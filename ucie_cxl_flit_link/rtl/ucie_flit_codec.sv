`timescale 1ns/1ps
// UCIe 1.0 section 3.2.3, Format 4 for CXL.cachemem. Two independent
// 128-byte CRC inputs; CRC1's 114 protected bytes are zero extended.
module ucie_flit_codec (
    input  ucie_flit_pkg::flit_t protocol_flit_i,
    output ucie_flit_pkg::flit_t wire_flit_o,
    input  ucie_flit_pkg::flit_t wire_flit_i,
    output logic crc_ok_o,
    output logic header_ok_o,
    output logic nop_o,
    output ucie_flit_pkg::flit_t protocol_flit_o
);
    import ucie_flit_pkg::*;
    flit_t base;
    logic [15:0] tx_crc0,tx_crc1,rx_crc0,rx_crc1;
    assign base=tx_base(protocol_flit_i);
    ucie_crc_gen u_tx0(.data_in(base[1023:0]),.crc_out(tx_crc0));
    ucie_crc_gen u_tx1(.data_in({112'b0,base[1935:1024]}),.crc_out(tx_crc1));
    ucie_crc_gen u_rx0(.data_in(wire_flit_i[1023:0]),.crc_out(rx_crc0));
    ucie_crc_gen u_rx1(.data_in({112'b0,wire_flit_i[1935:1024]}),.crc_out(rx_crc1));
    always_comb begin
        wire_flit_o=base;
        wire_flit_o[2031:2016]=tx_crc0;
        wire_flit_o[2047:2032]=tx_crc1;
    end
    assign crc_ok_o=(rx_crc0==wire_flit_i[2031:2016]) &&
                    (rx_crc1==wire_flit_i[2047:2032]);
    // Reserved fields are ignored on receive; Stack1 and unnegotiated IDs are not.
    assign nop_o=wire_flit_i[7:6]==2'b00;
    assign header_ok_o=!wire_flit_i[5] &&
                       (nop_o || wire_flit_i[7:6]==2'b10);
    assign protocol_flit_o=protocol_view(wire_flit_i);
endmodule
