`timescale 1ns/1ps
module tb_codec;
    import ucie_flit_pkg::*;
    import reference_pkg::*;
    flit_t input_flit,wire_flit,received_flit,protocol_flit;
    logic crc_ok,header_ok,nop;
    logic [1023:0] crc_input;
    logic [15:0] crc_output;
    logic [31:0] rng=32'h16ab_347d;
    flit_t fixtures[256],golden[256];
    sb_packet_t packet,damaged;
    int count=0;
    ucie_crc_gen u_crc(.data_in(crc_input),.crc_out(crc_output));
    ucie_flit_codec dut(.protocol_flit_i(input_flit),.wire_flit_o(wire_flit),
        .wire_flit_i(received_flit),.crc_ok_o(crc_ok),.header_ok_o(header_ok),
        .nop_o(nop),.protocol_flit_o(protocol_flit));
    function automatic logic [31:0] random_word();
        rng^=rng<<13; rng^=rng>>17; rng^=rng<<5;
        return rng;
    endfunction
    initial begin
        input_flit=0; received_flit=0; crc_input=0;
        for (int v=0;v<1090;v++) begin
            crc_input=0;
            if (v==1) crc_input='1;
            else if (v>=2 && v<1026) crc_input[v-2]=1;
            else if (v>=1026)
                for (int w=0;w<32;w++) crc_input[w*32+:32]=random_word();
            #1;
            assert (crc_output===reference_crc(crc_input)) else $fatal(1,"CRC vector %0d",v);
        end
        $display("PASS crc_reference_1090_vectors"); count++;
        for (int v=0;v<128;v++) begin
            for (int w=0;w<64;w++) input_flit[w*32+:32]=random_word();
            if (v==0) input_flit=0;
            if (v==1) input_flit='1;
            #1;
            assert (wire_flit===reference_format(input_flit)) else $fatal(1,"Format/padding/ownership");
            received_flit=wire_flit; #1;
            assert (crc_ok && header_ok && !nop && protocol_flit===reference_protocol(input_flit))
                else $fatal(1,"Format roundtrip");
        end
        $display("PASS format_ownership_padding_and_roundtrip"); count++;
        for (int d=0;d<2;d++) begin
            if (d==0) begin
                $readmemh("tb/fixtures/a_fdi.hex",fixtures);
                $readmemh("tb/fixtures/a_wire.hex",golden);
            end else begin
                $readmemh("tb/fixtures/b_fdi.hex",fixtures);
                $readmemh("tb/fixtures/b_wire.hex",golden);
            end
            for (int i=0;i<256;i++) begin
                input_flit=fixtures[i]; #1;
                assert (wire_flit===golden[i]) else $fatal(1,"Python golden flit mismatch");
            end
        end
        $display("PASS 512_CXL_fixture_golden_vectors"); count++;
        received_flit=wire_flit;
        for (int bit_id=0;bit_id<2048;bit_id++) begin
            received_flit=wire_flit;
            received_flit[bit_id]=!received_flit[bit_id]; #1;
            if (bit_id<1936 || bit_id>=2016)
                assert (!crc_ok) else $fatal(1,"Undetected protected bit %0d",bit_id);
            else assert (crc_ok) else $fatal(1,"Reserved bytes incorrectly covered");
        end
        $display("PASS every_protected_and_reserved_bit"); count++;
        packet=sb_message(1,1,0,0,role_caps(ADAPTER_CAPS,1));
        assert (packet[4:0]==5'h1b && packet[23:16]==1 && packet[31:29]==1 &&
                packet[58:56]==5 && packet[127:64]==64'h20008e && sb_parity_ok(packet))
            else $fatal(1,"Sideband field layout");
        for (int i=0;i<128;i++) begin
            damaged=packet; damaged[i]=!damaged[i];
            assert (!sb_parity_ok(damaged)) else $fatal(1,"Sideband parity bit %0d",i);
        end
        $display("PASS sideband_layout_and_all_bit_parity"); count++;
        $display("CODEC SUMMARY: %0d cases passed",count);
        $finish;
    end
endmodule
