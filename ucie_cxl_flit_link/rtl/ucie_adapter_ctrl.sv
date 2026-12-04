`timescale 1ns/1ps
// Restricted DP/UP capability exchange and Stack0 Active-entry handshake.
// Clock gating is tied off (common, always-running clock). PHY training is modeled.
module ucie_adapter_ctrl #(
    parameter bit IS_DP=1,
    parameter int TIMEOUT_CYCLES=800000
) (
    input logic clk,rst_n,
    input logic [63:0] adapter_caps_i,cxl_caps_i,
    input logic [3:0] rdi_state_sts_i,
    output logic [3:0] rdi_state_req_o,
    input logic [3:0] fdi_state_req_i,
    input logic fdi_rx_active_sts_i,
    output logic [3:0] fdi_state_sts_o,
    output logic fdi_inband_pres_o,fdi_protocol_vld_o,fdi_rx_active_req_o,
    input ucie_flit_pkg::error_t datapath_fault_i,
    output logic active_o,
    output ucie_flit_pkg::error_t error_o,
    output ucie_flit_pkg::sb_packet_t sb_packet_o,
    output logic sb_valid_o,
    input logic sb_ready_i,sb_credit_return_i,
    input ucie_flit_pkg::sb_packet_t sb_packet_i,
    input logic sb_valid_i,
    output logic [1:0] sb_credits_o,
    output logic [31:0] sb_tx_count_o,sb_rx_count_o
);
    import ucie_flit_pkg::*;
    typedef enum logic [3:0] {
        WAIT_PHY,D_ADV_A,D_WAIT_A,D_FIN_A,D_ADV_C,D_WAIT_C,D_FIN_C,
        U_WAIT_A,U_ADV_A,U_WAIT_FA,U_WAIT_C,U_ADV_C,U_WAIT_FC,
        ACTIVE_ENTRY,RUN,FAILED
    } phase_t;
    phase_t phase,previous_phase;
    sb_packet_t tx_packet;
    logic tx_pending;
    logic [1:0] credits;
    logic [63:0] peer_adapter,peer_cxl;
    logic negotiated,fin_c_issued,peer_req,peer_rsp,req_issued,rsp_issued,req_done,rsp_done;
    logic peer_error_req,error_req_issued,error_rsp_issued;
    int unsigned timer;
    wire tx_fire=sb_valid_o && sb_ready_i;
    wire [4:0] opcode=sb_packet_i[4:0];
    wire [7:0] code=sb_packet_i[23:16];
    wire [7:0] subcode=sb_packet_i[39:32];
    wire [15:0] info=sb_packet_i[55:40];
    wire [63:0] rx_data=sb_packet_i[127:64];
    wire phy_error_req=opcode==5'h12 && code==8'h01 && subcode==8'h0a;
    wire phy_error_rsp=opcode==5'h12 && code==8'h02 && subcode==8'h0a;
    wire header_valid=(opcode==5'h1b || opcode==5'h12) &&
        (sb_packet_i[31:29]==(phy_error_req || phy_error_rsp ? 3'd2 : 3'd1)) &&
        (sb_packet_i[58:56]==(phy_error_req || phy_error_rsp ? 3'd6 : 3'd5));
    wire adapter_role_ok=IS_DP ? (rx_data[22:21]==2'b10) : (rx_data[22:21]==2'b01);
    logic stall_expected,receive_expected;
    always_comb begin
        stall_expected=0;
        case (phase)
            D_WAIT_A,U_WAIT_A: stall_expected=opcode==5'h1b && code==1 && subcode==0;
            D_WAIT_C,U_WAIT_C: stall_expected=opcode==5'h1b && code==1 && subcode==1;
            U_WAIT_FA: stall_expected=opcode==5'h1b && code==2 && subcode==0;
            U_WAIT_FC: stall_expected=opcode==5'h1b && code==2 && subcode==1;
            default: ;
        endcase
        stall_expected=stall_expected && info==16'hffff;
        receive_expected=0;
        case(phase)
            D_WAIT_A,U_WAIT_A: receive_expected=opcode==5'h1b && code==1 && subcode==0;
            D_WAIT_C,U_WAIT_C: receive_expected=opcode==5'h1b && code==1 && subcode==1;
            U_WAIT_FA: receive_expected=opcode==5'h1b && code==2 && subcode==0;
            U_WAIT_FC: receive_expected=opcode==5'h1b && code==2 && subcode==1;
            ACTIVE_ENTRY: receive_expected=opcode==5'h12 && subcode==1 && (code==3 || code==4);
            default: ;
        endcase
    end

    assign sb_packet_o=tx_packet;
    assign sb_valid_o=rst_n && tx_pending && credits!=0;
    assign sb_credits_o=credits;
    assign rdi_state_req_o=!rst_n ? ST_RESET :
                          error_o==ERR_NONE ? ST_ACTIVE : ST_LINKERROR;
    assign active_o=rst_n && phase==RUN && error_o==ERR_NONE && rdi_state_sts_i==ST_ACTIVE;
    assign fdi_state_sts_o=error_o!=ERR_NONE ? ST_LINKERROR : active_o ? ST_ACTIVE : ST_RESET;
    assign fdi_inband_pres_o=rst_n && negotiated && error_o==ERR_NONE;
    assign fdi_protocol_vld_o=fdi_inband_pres_o;
    assign fdi_rx_active_req_o=fdi_inband_pres_o && fdi_state_req_i==ST_ACTIVE;

    task automatic send_packet(input bit data_valid,input logic [7:0] c,s,
        input logic [63:0] d,input bit phy=0);
        tx_packet<=sb_message(data_valid,c,s,16'b0,d,phy);
        tx_pending<=1;
    endtask
    task automatic fail(input error_t cause);
        error_o<=cause;
        phase<=FAILED;
        tx_pending<=0;
    endtask

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase<=WAIT_PHY; previous_phase<=WAIT_PHY;
            tx_packet<='0; tx_pending<=0; credits<=2;
            peer_adapter<=0; peer_cxl<=0; negotiated<=0; fin_c_issued<=0;
            peer_req<=0; peer_rsp<=0; req_issued<=0; rsp_issued<=0;
            req_done<=0; rsp_done<=0;
            peer_error_req<=0; error_req_issued<=0; error_rsp_issued<=0;
            error_o<=ERR_NONE; timer<=0;
            sb_tx_count_o<=0; sb_rx_count_o<=0;
        end else begin
            previous_phase<=phase;
            case ({sb_credit_return_i,tx_fire})
                2'b10: credits<=credits+1'b1;
                2'b01: credits<=credits-1'b1;
                default: ;
            endcase
            if (tx_fire) begin
                tx_pending<=0;
                sb_tx_count_o<=sb_tx_count_o+1'b1;
                if (tx_packet[4:0]==5'h12 && tx_packet[39:32]==1) begin
                    if (tx_packet[23:16]==3) req_done<=1;
                    if (tx_packet[23:16]==4) rsp_done<=1;
                end
            end
            if (sb_valid_i) sb_rx_count_o<=sb_rx_count_o+1'b1;
            // One deadline for the complete capability exchange, not a fresh
            // deadline per message. Active entry gets a separate deadline.
            if (rdi_state_sts_i!=ST_ACTIVE || phase==RUN || error_o!=ERR_NONE ||
                (phase==ACTIVE_ENTRY && previous_phase!=ACTIVE_ENTRY) ||
                (sb_valid_i && stall_expected)) timer<=0;
            else timer<=timer+1;

            if (error_o!=ERR_NONE) begin
                if (sb_valid_i && sb_parity_ok(sb_packet_i) && header_valid && phy_error_req)
                    peer_error_req<=1;
                if (!tx_pending) begin
                    if (peer_error_req && !error_rsp_issued) begin
                        send_packet(0,2,8'h0a,0,1);
                        error_rsp_issued<=1;
                    end else if (!error_req_issued) begin
                        send_packet(0,1,8'h0a,0,1);
                        error_req_issued<=1;
                    end
                end
            end else if (datapath_fault_i!=ERR_NONE) fail(datapath_fault_i);
            else if (phase!=WAIT_PHY && rdi_state_sts_i!=ST_ACTIVE) fail(ERR_PHY);
            else if (sb_valid_i && !sb_parity_ok(sb_packet_i)) fail(ERR_SB_PARITY);
            else if (sb_valid_i && !header_valid) fail(ERR_SB_PROTOCOL);
            else if (sb_valid_i && phy_error_req) begin
                peer_error_req<=1;
                fail(ERR_REMOTE);
            end else if(sb_valid_i && !receive_expected) fail(ERR_SB_PROTOCOL);
            else if (rdi_state_sts_i==ST_ACTIVE && phase!=RUN &&
                         timer>=TIMEOUT_CYCLES-1 && !(sb_valid_i && stall_expected))
                fail(ERR_TIMEOUT);
            else if (sb_valid_i && stall_expected) begin end
            else begin
                case (phase)
                    WAIT_PHY: if (rdi_state_sts_i==ST_ACTIVE)
                        phase<=IS_DP ? D_ADV_A : U_WAIT_A;
                    D_ADV_A: if (!tx_pending) begin
                        send_packet(1,1,0,role_caps(adapter_caps_i,1)); phase<=D_WAIT_A;
                    end
                    U_WAIT_A,D_WAIT_A: if (sb_valid_i) begin
                        if (opcode!=5'h1b || code!=1 || subcode!=0 || info!=0)
                            fail(ERR_SB_PROTOCOL);
                        else if (!supported_adapter(rx_data) || !adapter_role_ok)
                            fail(ERR_MODE);
                        else begin peer_adapter<=rx_data; phase<=IS_DP ? D_FIN_A : U_ADV_A; end
                    end
                    U_ADV_A: if (!tx_pending) begin
                        send_packet(1,1,0,role_caps(adapter_caps_i,0)); phase<=U_WAIT_FA;
                    end
                    D_FIN_A: if (!tx_pending) begin
                        send_packet(1,2,0,role_caps(adapter_caps_i & peer_adapter,1)); phase<=D_ADV_C;
                    end
                    U_WAIT_FA: if (sb_valid_i) begin
                        if (opcode!=5'h1b || code!=2 || subcode!=0 || info!=0)
                            fail(ERR_SB_PROTOCOL);
                        else if (!supported_adapter(rx_data) || !adapter_role_ok ||
                            ((rx_data & ~(64'h3<<21))!=
                             ((adapter_caps_i & peer_adapter) & ~(64'h3<<21)))) fail(ERR_MODE);
                        else phase<=U_WAIT_C;
                    end
                    D_ADV_C: if (!tx_pending) begin
                        send_packet(1,1,1,cxl_caps_i); phase<=D_WAIT_C;
                    end
                    U_WAIT_C,D_WAIT_C: if (sb_valid_i) begin
                        if (opcode!=5'h1b || code!=1 || subcode!=1 || info!=0)
                            fail(ERR_SB_PROTOCOL);
                        else if (!supported_cxl(rx_data)) fail(ERR_MODE);
                        else begin peer_cxl<=rx_data; phase<=IS_DP ? D_FIN_C : U_ADV_C; end
                    end
                    U_ADV_C: if (!tx_pending) begin
                        send_packet(1,1,1,cxl_caps_i); phase<=U_WAIT_FC;
                    end
                    D_FIN_C: begin
                        if (!tx_pending && !fin_c_issued) begin
                            send_packet(1,2,1,cxl_caps_i & peer_cxl);
                            fin_c_issued<=1;
                        end
                        if(tx_fire && tx_packet[4:0]==5'h1b &&
                           tx_packet[23:16]==2 && tx_packet[39:32]==1) begin
                            negotiated<=1; phase<=ACTIVE_ENTRY;
                        end
                    end
                    U_WAIT_FC: if (sb_valid_i) begin
                        if (opcode!=5'h1b || code!=2 || subcode!=1 || info!=0)
                            fail(ERR_SB_PROTOCOL);
                        else if (!supported_cxl(rx_data) || rx_data!=(cxl_caps_i & peer_cxl))
                            fail(ERR_MODE);
                        else begin negotiated<=1; phase<=ACTIVE_ENTRY; end
                    end
                    ACTIVE_ENTRY: begin
                        if (sb_valid_i) begin
                            if (opcode==5'h12 && subcode==1 && info==0 && code==3) peer_req<=1;
                            else if (opcode==5'h12 && subcode==1 && info==0 && code==4 && req_issued)
                                peer_rsp<=1;
                            else fail(ERR_SB_PROTOCOL);
                        end
                        if (!tx_pending) begin
                            if (peer_req && fdi_rx_active_sts_i && !rsp_issued) begin
                                send_packet(0,4,1,0); rsp_issued<=1;
                            end else if (fdi_state_req_i==ST_ACTIVE && !req_issued) begin
                                send_packet(0,3,1,0); req_issued<=1;
                            end
                        end
                        if (req_done && rsp_done && peer_rsp && fdi_rx_active_sts_i &&
                            fdi_state_req_i==ST_ACTIVE) phase<=RUN;
                    end
                    RUN: if (sb_valid_i) fail(ERR_SB_PROTOCOL);
                    default: fail(ERR_SB_PROTOCOL);
                endcase
            end
        end
    end
`ifndef SYNTHESIS
    assert property (@(posedge clk) disable iff(!rst_n) credits<=2)
        else $fatal(1,"Sideband credit overflow");
`endif
endmodule
