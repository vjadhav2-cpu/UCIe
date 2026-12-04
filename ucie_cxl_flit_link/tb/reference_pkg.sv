`timescale 1ns/1ps
package reference_pkg;
    // Independent serial calculation: does not call any DUT function/equation.
    function automatic logic [15:0] reference_crc(input logic [1023:0] bits_i);
        logic [15:0] c;
        logic feedback;
        c=0;
        for (int i=0;i<1024;i++) begin
            feedback=c[15]^bits_i[i];
            c={c[14:0],1'b0};
            if (feedback) c^=16'h8005;
        end
        return c;
    endfunction
    function automatic logic [2047:0] reference_format(input logic [2047:0] data_i);
        logic [2047:0] v;
        logic [1023:0] second;
        v=data_i;
        v[15:0]=16'h0080;
        for (int b=242;b<256;b++) v[b*8+:8]=0;
        second=0;
        for (int b=128;b<242;b++) second[(b-128)*8+:8]=v[b*8+:8];
        v[252*8+:16]=reference_crc(v[1023:0]);
        v[254*8+:16]=reference_crc(second);
        return v;
    endfunction
    function automatic logic [2047:0] reference_protocol(input logic [2047:0] data_i);
        logic [2047:0] v;
        v=data_i;
        v[15:0]=16'h0080;
        for (int b=242;b<256;b++) v[b*8+:8]=0;
        return v;
    endfunction
endpackage
