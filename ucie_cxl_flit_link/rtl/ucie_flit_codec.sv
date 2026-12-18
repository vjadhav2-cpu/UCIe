`timescale 1ns/1ps
// UCIe 1.0 section 3.2.3, Format 4 for CXL.cachemem, CXL.io, ARB/MUX (ALMP)
// and adapter NOP flits. All four share the same CRC coverage: CRC0 over
// bytes 0..127, CRC1 over bytes 128..241 (CXL.io DLP bytes 238..241 included)
// zero extended to 128 bytes. Bytes 242..251 are reserved.
module ucie_flit_codec (
    input  ucie_flit_pkg::flit_t protocol_flit_i,
    input  logic [1:0] tx_pid_i,
    output ucie_flit_pkg::flit_t wire_flit_o,
    input  ucie_flit_pkg::flit_t wire_flit_i,
    output logic crc_ok_o,
    output logic header_ok_o,
    output logic [1:0] rx_pid_o,
    output ucie_flit_pkg::flit_t protocol_flit_o
);
    import ucie_flit_pkg::*;
    flit_t base;
    logic [15:0] tx_crc0,tx_crc1,rx_crc0,rx_crc1;
    assign base=tx_base(protocol_flit_i,tx_pid_i);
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
    // Reserved fields are ignored on receive; Stack 1 was never negotiated.
    assign rx_pid_o=wire_flit_i[7:6];
    assign header_ok_o=!wire_flit_i[5];
    assign protocol_flit_o=protocol_view(wire_flit_i);
endmodule
