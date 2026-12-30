`timescale 1ns/1ps
// Two FDI protocol interfaces (index 0 = CXL.io, 1 = CXL.cachemem), the
// ARB/MUX transmit arbiter, Format 4 formatting, one RDI serializer, and the
// receive demultiplexer. Arbitration happens only at complete-flit
// boundaries; once a flit is presented on RDI its owner is locked until all
// four beats are accepted.
//
// flit68_i selects Format 2 (68B) instead of Format 4 (256B). The queues, the
// arbiter and the demultiplexer are shared; a 68B flit is one FDI beat held in
// the low 64B of a queue entry. It changes only while the link is down.
//
// retry_i (Format 2 only) puts ucie_flit68_retry between the arbiter and the
// packer. Its replays go before new flits and its NOP flits after them; both have
// the owner OWN_RETRY, and new flits also need room in the replay buffer.
//
// Arbitration contract: a pending ALMP has strict priority (at most one ALMP
// per vLSM obligation is ever pending, so this cannot starve data). CXL.io and
// cachemem share the rest by weighted round robin using the CXL ARB/MUX
// Arbitration Control weights; a weight of 0 is treated as 1. When both are
// eligible the current turn holder is granted and the turn passes after
// weight[turn] consecutive grants. A single eligible stream is granted without
// changing the turn state. A continuously eligible stream therefore waits at
// most weight[other] data flits plus pending ALMPs.
module ucie_adapter_datapath #(
    parameter int FIFO_DEPTH=4,
    parameter int RETRY_DEPTH=32,
    parameter int REPLAY_TIMEOUT_BEATS=255,
    parameter int MAX_REPLAYS=4,
    parameter int RETRY_TIMEOUT_CYCLES=800000
) (
    input logic clk,rst_n,
    input logic flit68_i,retry_i,
    input logic [2:0] beat_shift_i,
    input logic [1:0] tx_open_i,tx_eligible_i,rx_open_i,discard_i,
    input logic mb_tx_open_i,abort_i,
    input logic [1:0] almp_rx_mode_i, // 0: unexpected, 1: deliver, 2: discard
    input logic [1:0][3:0] weight_i,
    input logic almp_tx_valid_i,
    input logic [31:0] almp_tx_bytes_i,
    output logic almp_tx_taken_o,
    output logic almp_rx_valid_o,
    output logic [31:0] almp_rx_bytes_o,
    input logic [1:0][511:0] fdi_lp_data_i,
    input logic [1:0] fdi_lp_valid_i,fdi_lp_irdy_i,
    output logic [1:0] fdi_pl_trdy_o,
    output logic [1:0][511:0] fdi_pl_data_o,
    output logic [1:0] fdi_pl_valid_o,
    output logic [511:0] rdi_lp_data_o,
    output logic rdi_lp_valid_o,rdi_lp_irdy_o,
    input logic rdi_pl_trdy_i,
    input logic [511:0] rdi_pl_data_i,
    input logic rdi_pl_valid_i,rdi_active_i,rdi_pl_stallreq_i,
    output logic rdi_lp_stallack_o,
    output ucie_flit_pkg::error_t fault_o,
    output logic [1:0] tx_boundary_o,tx_empty_o,rx_empty_o,
    output logic mb_tx_idle_o,
    output logic [1:0] tx_full_o,rx_full_o,
    output logic [1:0][1:0] tx_collect_o,
    output logic [1:0] rx_collect_o,
    output logic [1:0][31:0] tx_accept_count_o,tx_sent_count_o,rx_good_count_o,
    output logic [1:0][31:0] delivered_count_o,tx_flush_count_o,rx_flush_count_o,
    output logic [1:0][31:0] tx_partial_count_o,
    output logic [31:0] almp_tx_count_o,almp_rx_count_o,almp_discard_count_o,
    output logic [31:0] nop_count_o,rx_partial_count_o,
    output logic retrain_req_o,              // replays do not help: ask for Retrain
    output logic [7:0] unacked_o,
    output logic [31:0] replay_count_o,nak_count_o,bad_count_o,duplicate_count_o
);
    import ucie_flit_pkg::*;
    localparam logic [1:0] OWN_IO=2'd0, OWN_CM=2'd1, OWN_ALMP=2'd2, OWN_RETRY=2'd3;

    // ---------------- FDI transmit assembly and per-protocol queues ----------
    flit_t tx_partial[2],tx_candidate[2],tx_head[2];
    logic [1:0] tx_collect[2];
    logic [1:0] tx_space,tx_qvalid,tx_fire,tx_finish,tx_push,tx_pop,tx_pid_ok;
    logic [1:0] tx_serial_pop,tx_discard_pop,tx_qempty;
    for (genvar p=0;p<2;p++) begin : gen_tx
        assign fdi_pl_trdy_o[p]=rst_n && !abort_i && !discard_i[p] &&
            (tx_collect[p]!=0 || (tx_open_i[p] && tx_space[p]));
        assign tx_fire[p]=fdi_lp_valid_i[p] && fdi_lp_irdy_i[p] && fdi_pl_trdy_o[p];
        assign tx_finish[p]=tx_fire[p] && (flit68_i || tx_collect[p]==3);
        always_comb begin
            tx_candidate[p]=tx_partial[p];
            tx_candidate[p][int'(tx_collect[p])*512 +: 512]=fdi_lp_data_i[p];
        end
        // In Format 2 the adapter supplies the whole header.
        assign tx_pid_ok[p]=flit68_i || tx_candidate[p][7:6]==(p==P_IO ? PID_IO : PID_CM);
        assign tx_push[p]=tx_finish[p] && tx_pid_ok[p];
        assign tx_pop[p]=tx_serial_pop[p] || tx_discard_pop[p];
        assign tx_collect_o[p]=tx_collect[p];
        assign tx_boundary_o[p]=tx_collect[p]==0;
        ucie_sync_fifo #(.DATA_WIDTH(2048),.DEPTH(FIFO_DEPTH)) u_txq (
            .clk(clk),.rst_n(rst_n),.push_v(tx_push[p]),.push_data(tx_candidate[p]),
            .push_r(tx_space[p]),.pop_r(tx_pop[p]),.pop_v(tx_qvalid[p]),.pop_data(tx_head[p]),
            .full(tx_full_o[p]),.empty(tx_qempty[p]),.occupancy()
        );
    end

    // ---------------- Arbiter and RDI serializer ----------------------------
    logic busy,turn,stallack;
    logic [1:0] owner,sel,emit;
    logic [3:0] run_count;
    logic [31:0] almp_cur;
    logic can_grant,grant,elig_io,elig_cm,accept;
    logic [3:0] w_io,w_cm,w_turn;
    flit_t cur_flit,formatted;
    logic [1:0] cur_pid;
    logic can_start68,valid68,tail_pending68,tail_done68,idle68;
    logic [1:0] tail_owner;
    logic [511:0] data68;
    logic rt_replay,rt_nop,rt_new_ok,rt_restart,rt_idle,rt_timeout,rt_deliver,open68;
    logic [15:0] rt_header,rt_pds_header;
    logic [511:0] rt_payload,new_payload;
    logic [1:0] rt_pending;
    assign w_io=weight_i[P_IO]==0 ? 4'd1 : weight_i[P_IO];
    assign w_cm=weight_i[P_CM]==0 ? 4'd1 : weight_i[P_CM];
    assign w_turn=turn ? w_cm : w_io;
    assign elig_io=tx_qvalid[P_IO] && tx_eligible_i[P_IO] && !discard_i[P_IO];
    assign elig_cm=tx_qvalid[P_CM] && tx_eligible_i[P_CM] && !discard_i[P_CM];
    assign can_grant=rst_n && !busy && !abort_i && mb_tx_open_i && rdi_active_i &&
                     !rdi_pl_stallreq_i && !stallack && (!flit68_i || can_start68) && !(retry_i && rt_restart);
    wire new_ok=!retry_i || rt_new_ok;
    wire want_new=new_ok && (almp_tx_valid_i || elig_io || elig_cm);
    always_comb begin
        sel=OWN_IO;
        if (retry_i && (rt_replay || !want_new)) sel=OWN_RETRY;
        else if (almp_tx_valid_i) sel=OWN_ALMP;
        else if (elig_io && elig_cm) sel=turn ? OWN_CM : OWN_IO;
        else if (elig_cm) sel=OWN_CM;
    end
    assign grant=can_grant && (want_new || (retry_i && (rt_replay || rt_nop)));
    assign almp_tx_taken_o=grant && sel==OWN_ALMP;
    wire [1:0] cur_owner=busy ? owner : sel;
    always_comb begin
        case (cur_owner)
            OWN_IO: begin cur_flit=tx_head[P_IO]; cur_pid=PID_IO; end
            OWN_CM: begin cur_flit=tx_head[P_CM]; cur_pid=PID_CM; end
            default: begin
                cur_flit=almp_flit(busy ? almp_cur : almp_tx_bytes_i); cur_pid=PID_ALMP;
            end
        endcase
    end
    assign new_payload=cur_pid==PID_ALMP ? {480'b0,cur_flit[47:16]} : cur_flit[511:0];
    ucie_flit68_tx u_tx68 (
        .clk(clk),.rst_n(rst_n),.clear_i(abort_i || !flit68_i),
        .flit_valid_i(flit68_i && (busy || grant)),.pid_i(cur_pid),
        .payload_i(retry_i && cur_owner==OWN_RETRY ? rt_payload : new_payload),
        .retry_i(retry_i),.header_i(rt_header),.pds_header_i(rt_pds_header),
        .open_o(open68),
        .accept_i(accept),.can_start_o(can_start68),.valid_o(valid68),.data_o(data68),
        .tail_pending_o(tail_pending68),.tail_done_o(tail_done68),.idle_o(idle68)
    );
    wire last_emit=flit68_i || emit==3;
    assign rdi_lp_valid_o=flit68_i ? valid68 : (busy || grant) && !abort_i;
    assign rdi_lp_irdy_o=rdi_lp_valid_o;
    assign rdi_lp_data_o=flit68_i ? data68 : formatted[int'(emit)*512 +: 512];
    assign accept=rdi_lp_valid_o && rdi_pl_trdy_i;
    // Going down (both vLSMs discard) empties the replay buffer, so that a fresh
    // activation can start; the receive side keeps its place until the link resets.
    wire rt_clear=abort_i || !retry_i;
    ucie_flit68_retry #(.DEPTH(RETRY_DEPTH),.REPLAY_TIMEOUT_BEATS(REPLAY_TIMEOUT_BEATS),
        .MAX_REPLAYS(MAX_REPLAYS),.TIMEOUT_CYCLES(RETRY_TIMEOUT_CYCLES)) u_retry (
        .clk(clk),.rst_n(rst_n),.tx_clear_i(rt_clear || (discard_i==2'b11 && !busy)),
        .rx_clear_i(rt_clear),.link_active_i(rdi_active_i),.beat_shift_i(beat_shift_i),
        .replay_req_o(rt_replay),.nop_req_o(rt_nop),.new_ok_o(rt_new_ok),
        .grant_i(grant && retry_i),.grant_own_i(sel==OWN_RETRY),
        .accept_i(accept && (busy || grant) && retry_i),.stream_open_i(open68),
        .new_pid_i(cur_pid),.new_payload_i(new_payload),
        .header_o(rt_header),.payload_o(rt_payload),.pds_header_o(rt_pds_header),
        .restart_o(rt_restart),.restart_done_i(idle68),
        .flit_i(rx_flit68 && retry_i),.header_i(rx_header68),.bad_i(rx_bad68),
        .deliver_o(rt_deliver),.rx_next_o(rx_next68),.rx_next_known_o(rx_next_known68),
        .tx_idle_o(rt_idle),.pending_o(rt_pending),
        .retrain_req_o(retrain_req_o),.timeout_o(rt_timeout),.unacked_o(unacked_o),
        .replay_count_o(replay_count_o),.nak_count_o(nak_count_o),.bad_count_o(bad_count_o),
        .duplicate_count_o(duplicate_count_o)
    );
    assign rdi_lp_stallack_o=stallack;
    for (genvar p=0;p<2;p++) begin : gen_serial_pop
        assign tx_serial_pop[p]=accept && (busy || grant) && last_emit && cur_owner==p[1:0];
        assign tx_discard_pop[p]=(discard_i[p] || abort_i) && tx_qvalid[p] &&
            !(busy && owner==p[1:0] && !abort_i) && !tx_serial_pop[p];
        assign tx_empty_o[p]=tx_qempty[p] && tx_collect[p]==0 && !(busy && owner==p[1:0]) &&
            (retry_i ? !rt_pending[p] : !(tail_pending68 && tail_owner==p[1:0]));
    end
    assign mb_tx_idle_o=!busy && tx_qempty==2'b11 && idle68 && (!retry_i || rt_idle);

    // ---------------- Receive assembly, check and demultiplex ---------------
    flit_t rx_partial,rx_candidate,canonical,rx_head[2];
    logic [1:0] rx_collect;
    logic crc_ok,header_ok,rx_finish,crc_ok256,header_ok256,rx_finish256;
    logic crc_ok68,header_ok68,rx_finish68,frame_err68,partial68;
    logic rx_flit68,rx_bad68,rx_next_known68;
    logic [15:0] rx_header68;
    logic [7:0] rx_next68;
    logic [1:0] rx_pid,rx_pid256,rx_pid68;
    logic [511:0] payload68;
    flit_t rx_canonical;
    logic [1:0] rx_space,rx_qvalid,rx_push,rx_pop,rx_discard_pop,rx_qempty;
    logic [1:0] rx_emit[2];
    always_comb begin
        rx_candidate=rx_partial;
        rx_candidate[int'(rx_collect)*512 +: 512]=rdi_pl_data_i;
    end
    assign rx_finish256=rst_n && !abort_i && rdi_active_i && rdi_pl_valid_i && rx_collect==3 && !flit68_i;
    assign rx_collect_o=rx_collect;
    ucie_flit_codec u_codec (
        .protocol_flit_i(cur_flit),.tx_pid_i(cur_pid),.wire_flit_o(formatted),
        .wire_flit_i(rx_candidate),.crc_ok_o(crc_ok256),.header_ok_o(header_ok256),
        .rx_pid_o(rx_pid256),.protocol_flit_o(canonical)
    );
    ucie_flit68_rx u_rx68 (
        .clk(clk),.rst_n(rst_n),.clear_i(abort_i || !rdi_active_i || !flit68_i),
        .valid_i(rdi_pl_valid_i),.data_i(rdi_pl_data_i),
        .retry_i(retry_i),.next_seq_i(rx_next68),.next_known_i(rx_next_known68),
        .header_o(rx_header68),.bad_o(rx_bad68),
        .flit_o(rx_flit68),.pid_o(rx_pid68),.payload_o(payload68),
        .crc_ok_o(crc_ok68),.header_ok_o(header_ok68),.frame_err_o(frame_err68),
        .partial_o(partial68)
    );
    // With Retry, only the next flit in order (or a NOP flit) goes further.
    assign rx_finish68=rx_flit68 && (!retry_i || rt_deliver || rx_pid68==PID_NOP);
    assign rx_finish=flit68_i ? rx_finish68 : rx_finish256;
    assign crc_ok=flit68_i ? crc_ok68 : crc_ok256;
    assign header_ok=flit68_i ? header_ok68 : header_ok256;
    assign rx_pid=flit68_i ? rx_pid68 : rx_pid256;
    assign rx_canonical=flit68_i ? 2048'(payload68) : canonical;
    wire rx_good=rx_finish && crc_ok && header_ok;
    wire [1:0] rx_user={rx_good && rx_pid==PID_CM, rx_good && rx_pid==PID_IO};
    assign almp_rx_valid_o=rx_good && rx_pid==PID_ALMP && almp_rx_mode_i==2'd1;
    // ALMP bytes follow the two header bytes in both formats.
    assign almp_rx_bytes_o=flit68_i ? payload68[31:0] : rx_candidate[47:16];
    for (genvar p=0;p<2;p++) begin : gen_rx
        assign rx_push[p]=rx_user[p] && !discard_i[p] && rx_open_i[p] && rx_space[p];
        assign fdi_pl_valid_o[p]=rst_n && rx_qvalid[p] && (rx_emit[p]!=0 || !discard_i[p]);
        assign fdi_pl_data_o[p]=rx_head[p][int'(rx_emit[p])*512 +: 512];
        assign rx_discard_pop[p]=discard_i[p] && rx_qvalid[p] && rx_emit[p]==0;
        assign rx_pop[p]=(fdi_pl_valid_o[p] && (flit68_i || rx_emit[p]==3)) || rx_discard_pop[p];
        assign rx_empty_o[p]=rx_qempty[p];
        ucie_sync_fifo #(.DATA_WIDTH(2048),.DEPTH(FIFO_DEPTH)) u_rxq (
            .clk(clk),.rst_n(rst_n),.push_v(rx_push[p]),.push_data(rx_canonical),
            .push_r(rx_space[p]),.pop_r(rx_pop[p]),.pop_v(rx_qvalid[p]),.pop_data(rx_head[p]),
            .full(rx_full_o[p]),.empty(rx_qempty[p]),.occupancy()
        );
    end

    // ---------------- Faults (first matching cause) -------------------------
    always_comb begin
        fault_o=ERR_NONE;
        if (retry_i && rt_timeout) fault_o=ERR_TIMEOUT;
        for (int p=1;p>=0;p--) begin
            if (!abort_i && !discard_i[p] && tx_collect[p]!=0 && (!fdi_lp_valid_i[p] || !fdi_lp_irdy_i[p]))
                fault_o=ERR_FRAME;
            else if (tx_finish[p] && !tx_pid_ok[p]) fault_o=ERR_HEADER;
        end
        if (fault_o==ERR_NONE && frame_err68 && !(rx_finish && !crc_ok)) fault_o=ERR_FRAME;
        if (fault_o==ERR_NONE && rx_finish) begin
            if (!crc_ok) fault_o=ERR_CRC;
            else if (!header_ok) fault_o=ERR_HEADER;
            else if (rx_pid==PID_ALMP && almp_rx_mode_i==2'd0) fault_o=ERR_HEADER;
            else for (int p=0;p<2;p++)
                if (rx_user[p] && !discard_i[p]) begin
                    if (!rx_open_i[p]) fault_o=ERR_HEADER;
                    else if (!rx_space[p]) fault_o=ERR_OVERFLOW;
                end
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int p=0;p<2;p++) begin
                tx_partial[p]<='0; tx_collect[p]<=0; rx_emit[p]<=0;
                tx_accept_count_o[p]<=0; tx_sent_count_o[p]<=0; rx_good_count_o[p]<=0;
                delivered_count_o[p]<=0; tx_flush_count_o[p]<=0; rx_flush_count_o[p]<=0;
                tx_partial_count_o[p]<=0;
            end
            rx_partial<='0; rx_collect<=0;
            busy<=0; owner<=OWN_IO; tail_owner<=OWN_IO; emit<=0; turn<=0; run_count<=0; almp_cur<='0;
            stallack<=0;
            almp_tx_count_o<=0; almp_rx_count_o<=0; almp_discard_count_o<=0;
            nop_count_o<=0; rx_partial_count_o<=0;
        end else begin
            stallack<=rdi_pl_stallreq_i && !busy && !grant && idle68;
            for (int p=0;p<2;p++) begin
                // An abrupt abort, or a vLSM leaving for LinkReset/Disabled/LinkError
                // (which the RDI may impose before an FDI flit boundary), drops
                // a partial FDI assembly; it is counted, never transmitted.
                if (abort_i || discard_i[p]) begin
                    if (tx_collect[p]!=0) tx_partial_count_o[p]<=tx_partial_count_o[p]+1;
                    tx_collect[p]<=0;
                end else if (tx_fire[p]) begin
                    tx_partial[p][int'(tx_collect[p])*512 +: 512]<=fdi_lp_data_i[p];
                    if (!flit68_i) tx_collect[p]<=tx_collect[p]+1'b1;
                end
                if (tx_push[p]) tx_accept_count_o[p]<=tx_accept_count_o[p]+1;
                // A 68B flit is sent when its tail leaves, one beat after its pop.
                // With Retry it is counted with its first beat, and never as a replay.
                if (flit68_i && !retry_i ? tail_done68 && tail_owner==p[1:0] : tx_serial_pop[p])
                    tx_sent_count_o[p]<=tx_sent_count_o[p]+1;
                tx_flush_count_o[p]<=tx_flush_count_o[p]+32'(tx_discard_pop[p])+
                    32'(abort_i && tail_pending68 && tail_owner==p[1:0]);
                if (rx_push[p]) rx_good_count_o[p]<=rx_good_count_o[p]+1;
                rx_flush_count_o[p]<=rx_flush_count_o[p]+32'(rx_user[p] && discard_i[p])+
                                     32'(rx_discard_pop[p]);
                if (fdi_pl_valid_o[p]) begin
                    if (!flit68_i) rx_emit[p]<=rx_emit[p]+1'b1;
                    if (flit68_i || rx_emit[p]==3) delivered_count_o[p]<=delivered_count_o[p]+1;
                end
            end
            // Serializer: lock the owner as soon as a beat is presented.
            if (abort_i) begin
                busy<=0; emit<=0; turn<=0; run_count<=0;   // arbiter restarts with the link
            end else begin
                if (grant) begin
                    busy<=1; owner<=sel;
                    if (sel==OWN_ALMP) almp_cur<=almp_tx_bytes_i;
                    else if (sel!=OWN_RETRY && elig_io && elig_cm) begin
                        if (run_count+1>=w_turn) begin turn<=!turn; run_count<=0; end
                        else run_count<=run_count+1;
                    end
                end
                if (accept && flit68_i) begin
                    busy<=0;
                    if (busy || grant) tail_owner<=cur_owner;
                    if (retry_i ? (busy || grant) && cur_owner==OWN_ALMP :
                                  tail_done68 && tail_owner==OWN_ALMP) almp_tx_count_o<=almp_tx_count_o+1;
                end else if (accept) begin
                    emit<=emit+1'b1;
                    if (emit==3) begin
                        busy<=0;
                        if (cur_owner==OWN_ALMP) almp_tx_count_o<=almp_tx_count_o+1;
                    end
                end
            end
            // Receive assembly. Leaving RDI Active or an abrupt abort discards
            // a partial flit; it is counted, never delivered.
            if (abort_i || !rdi_active_i) begin
                if (rx_collect!=0 || partial68) rx_partial_count_o<=rx_partial_count_o+1;
                rx_collect<=0;
            end else if (rdi_pl_valid_i && !flit68_i) begin
                rx_partial[int'(rx_collect)*512 +: 512]<=rdi_pl_data_i;
                rx_collect<=rx_collect+1'b1;
            end
            if (rx_good && rx_pid==PID_NOP) nop_count_o<=nop_count_o+1;
            if (almp_rx_valid_o) almp_rx_count_o<=almp_rx_count_o+1;
            if (rx_good && rx_pid==PID_ALMP && almp_rx_mode_i==2'd2)
                almp_discard_count_o<=almp_discard_count_o+1;
        end
    end
`ifndef SYNTHESIS
    initial if (FIFO_DEPTH<2 || (FIFO_DEPTH & (FIFO_DEPTH-1))!=0)
        $fatal(1,"FIFO_DEPTH must be a power of two >=2");
    for (genvar p=0;p<2;p++) begin : gen_assert
        assert property (@(posedge clk) disable iff(!rst_n || abort_i || discard_i[p])
            fdi_lp_valid_i[p] && fdi_lp_irdy_i[p] && !fdi_pl_trdy_o[p] && tx_collect[p]!=0 |=>
            fdi_lp_valid_i[p] && fdi_lp_irdy_i[p] && $stable(fdi_lp_data_i[p]))
            else $fatal(1,"FDI source changed a stalled mid-flit transfer");
    end
    assert property (@(posedge clk) disable iff(!rst_n || abort_i)
        rdi_lp_valid_o && !rdi_pl_trdy_i |=>
        rdi_lp_valid_o && $stable(rdi_lp_data_o))
        else $fatal(1,"RDI source changed a stalled transfer");
    // Format 2 filler beats (tail flush, PDS, zeros) have no arbitration owner,
    // and no flit may be merged into them while they are stalled.
    assert property (@(posedge clk) disable iff(!rst_n || abort_i)
        rdi_lp_valid_o && !rdi_pl_trdy_i && (busy || grant) |=> busy && $stable(cur_owner))
        else $fatal(1,"RDI owner changed during a stalled transfer");
    assert property (@(posedge clk) disable iff(!rst_n || abort_i)
        rdi_lp_valid_o && !rdi_pl_trdy_i && !(busy || grant) |=> !(busy || grant))
        else $fatal(1,"Flit merged into a stalled filler beat");
    assert property (@(posedge clk) disable iff(!rst_n)
        stallack |-> !rdi_lp_valid_o)
        else $fatal(1,"RDI valid asserted while lp_stallack");
`endif
endmodule
