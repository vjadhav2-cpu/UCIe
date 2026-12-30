`timescale 1ns/1ps
// Retry engine for 68B flits (UCIe 1.0 section 3.7, Flit Header Table 12).
//
// Transmit. Every payload flit gets the next sequence number (1..255, 0 is
// reserved) and stays in the replay buffer until the link partner Acks it. A
// Nak, or no Ack progress for REPLAY_TIMEOUT_BEATS beat times, sends every
// unacknowledged flit again, oldest first. send_seq points at the next flit to
// send: when it equals next_seq there is nothing to replay.
//
// A replay must start at byte 0 of a beat (3.2.2). restart_o stops new flits until
// the packer has closed the open byte stream with a PDS. The specification also
// allows an implicit PDS, a stream cut off at any beat. That is not done here: the
// cut flit and the beat after it pass the 16-bit CRC once in 65536 times. The first
// flit of a stream carries its own ("explicit") sequence number, so that the
// receiver can find its place.
//
// Headers alternate: a flit after an Ack/Nak header is always explicit. A flit
// with an Ack/Nak header has the previous flit's sequence number plus one, so it is
// not used where the numbers jump (an Ack made the rest of a replay needless). When
// no payload can carry a waiting Ack/Nak, an adapter NOP flit (PID 00, zero
// payload) does. NOP flits use no sequence number and are not replayed.
//
// Receive. In-order flits are delivered once. A damaged or missing flit
// schedules one Nak; duplicates are dropped and acknowledged again. A Nak can get
// lost, most easily when both directions are damaged and neither side is aligned.
// It is therefore repeated while no flit arrives in order, well before the sender's
// own replay timeout. Only NAK_REPEATS times: if the damage hit no flit at all, the
// next one in order may not come for a long time.
module ucie_flit68_retry #(
    parameter int DEPTH=32,                  // replay buffer flits, power of two, 2..64
    parameter int REPLAY_TIMEOUT_BEATS=255,  // beat times without Ack progress
    parameter int MAX_REPLAYS=4,             // replays without progress before Retrain
    parameter int ACK_DELAY=8,               // clocks an Ack waits before it opens a stream
    parameter int TIMEOUT_CYCLES=800000      // 8 ms without any Ack or Nak: link failure
) (
    input  logic clk,rst_n,
    input  logic tx_clear_i,rx_clear_i,      // forget everything (new link, or going down)
    input  logic link_active_i,              // RDI is Active
    input  logic [2:0] beat_shift_i,         // log2 of clocks per 64B beat

    // Transmit arbitration
    output logic replay_req_o,               // a flit must be replayed (before new flits)
    output logic nop_req_o,                  // an Ack/Nak needs a NOP flit (after new flits)
    output logic new_ok_o,                   // the replay buffer has room
    input  logic grant_i,                    // a flit starts now ...
    input  logic grant_own_i,                // ... and it is a replay or NOP from here
    input  logic accept_i,                   // RDI took the first beat of the current flit
    input  logic stream_open_i,              // it follows another flit in the byte stream
    input  logic [1:0] new_pid_i,
    input  logic [511:0] new_payload_i,
    output logic [15:0] header_o,            // for the current flit, stable while it waits
    output logic [511:0] payload_o,          // for a replay or NOP
    output logic [15:0] pds_header_o,
    output logic restart_o,
    input  logic restart_done_i,

    // Receive, from the unpacker (flits with a good CRC only)
    input  logic flit_i,
    input  logic [15:0] header_i,
    input  logic bad_i,                      // something was damaged, after flit_i if both
    output logic deliver_o,                  // flit_i is the next one in order
    output logic [7:0] rx_next_o,            // sequence number after flit_i / the last flit
    output logic rx_next_known_o,

    output logic tx_idle_o,                  // everything acknowledged, nothing to report
    output logic [1:0] pending_o,            // unacknowledged CXL.io [0] / cachemem [1] flits
    output logic retrain_req_o,timeout_o,
    output logic [7:0] unacked_o,
    output logic [31:0] replay_count_o,nak_count_o,bad_count_o,duplicate_count_o
);
    import ucie_flit_pkg::*;
    localparam int IDX_W=$clog2(DEPTH);
    localparam int NAK_REPEAT_BEATS=REPLAY_TIMEOUT_BEATS/4, NAK_REPEATS=3;
    localparam int TMR_W=$clog2(REPLAY_TIMEOUT_BEATS+1)+4;

    // Sequence numbers count 1..255 and wrap from 255 to 1.
    function automatic logic [7:0] seq_add(input logic [7:0] s,k);
        logic [8:0] sum;
        sum={1'b0,s}+{1'b0,k};
        return sum>9'd255 ? 8'(sum-9'd255) : sum[7:0];
    endfunction
    function automatic logic [7:0] seq_dist(input logic [7:0] from,to); // 0..254 steps
        return to>=from ? to-from : 8'(9'd255+{1'b0,to}-{1'b0,from});
    endfunction

    // ---------------- transmit state ----------------------------------------
    logic [513:0] buffer[DEPTH];             // {pid, payload}
    logic [IDX_W-1:0] wptr;
    logic [7:0] next_seq,send_seq,ackd_seq;
    logic [7:0] unacked;
    logic last_acknak;                       // the previous flit had an Ack/Nak header
    logic [7:0] last_own;                    // sequence number of the last payload flit
    logic [7:0] last_of[2];                  // newest flit of each protocol
    logic [TMR_W-1:0] replay_timer;
    int unsigned link_timer;
    logic [2:0] replays;
    logic [7:0] ack_wait;
    // ---------------- receive state -----------------------------------------
    logic [7:0] expect_seq,rx_last;
    logic rx_last_known,nak_scheduled,nak_pending,ack_pending;
    logic [TMR_W-1:0] nak_timer;
    logic [1:0] nak_left;                    // repeats still allowed

    // ---------------- current transmit flit ---------------------------------
    typedef enum logic [1:0] {F_NEW,F_REPLAY,F_NOP} flit_kind_t;
    flit_kind_t kind,kind_c,kind_q;
    logic [1:0] ctl,ctl_c,ctl_q,pid;
    logic [7:0] own,own_c,own_q,field,field_c,field_q; // own number / header number
    logic carry;
    logic [513:0] stored;
    assign unacked=seq_dist(ackd_seq,next_seq)-8'd1;
    assign unacked_o=unacked;
    assign replay_req_o=send_seq!=next_seq;
    assign new_ok_o=send_seq==next_seq && unacked<8'(DEPTH);
    assign nop_req_o=nak_pending || (ack_pending && (stream_open_i || ack_wait>=8'(ACK_DELAY)));
    always_comb begin
        kind_c=!grant_own_i ? F_NEW : replay_req_o ? F_REPLAY : F_NOP;
        own_c=send_seq;
        carry=kind_c==F_NOP ||
              ((nak_pending || ack_pending) && stream_open_i && !last_acknak &&
               own_c==seq_add(last_own,8'd1));
        ctl_c=!carry ? RTY_EXPLICIT : nak_pending ? RTY_NAK : RTY_ACK;
        // Ack: last flit received in order. Nak of N carries N-1: the same value.
        field_c=carry ? seq_add(expect_seq,8'd254) : own_c;
    end
    assign kind=grant_i ? kind_c : kind_q;
    assign ctl=grant_i ? ctl_c : ctl_q;
    assign own=grant_i ? own_c : own_q;
    assign field=grant_i ? field_c : field_q;
    assign stored=buffer[wptr-IDX_W'(seq_dist(own,next_seq))];
    assign payload_o=kind==F_NOP ? '0 : stored[511:0];
    assign pid=kind==F_NOP ? PID_NOP : kind==F_REPLAY ? stored[513:512] : new_pid_i;
    assign header_o=flit68_retry_header(pid,ctl,field);
    assign pds_header_o=PDS_HEADER | flit68_retry_header(2'b00,RTY_EXPLICIT,~send_seq);

    // ---------------- received flit -----------------------------------------
    wire [1:0] rx_ctl=header_i[13:12];
    wire [7:0] rx_field=flit68_seq(header_i);
    wire rx_nop=header_i[7:6]==PID_NOP;
    wire rx_explicit=rx_ctl==RTY_EXPLICIT;
    wire rx_known=rx_explicit ? rx_field!=0 : rx_last_known;
    wire [7:0] rx_seq=rx_explicit ? rx_field : seq_add(rx_last,8'd1);
    wire [7:0] rx_ahead=seq_dist(expect_seq,rx_seq);     // 0: next, 1..127: gap, else old
    wire rx_payload=flit_i && !rx_nop;
    assign deliver_o=rx_payload && rx_known && rx_ahead==0;
    // Position in the byte stream, for the PDS check.
    assign rx_next_known_o=rx_payload ? rx_known : rx_last_known;
    assign rx_next_o=seq_add(rx_payload ? rx_seq : rx_last,8'd1);

    // Acknowledged flits; a number outside the unacknowledged window is ignored.
    wire [7:0] ack_steps=seq_dist(ackd_seq,rx_field);
    wire ack_seen=flit_i && (rx_ctl==RTY_ACK || rx_ctl==RTY_NAK) && rx_field!=0 &&
                  ack_steps<=unacked;
    wire progress=ack_seen && ack_steps!=0;
    wire nak_seen=ack_seen && rx_ctl==RTY_NAK;
    wire waiting=unacked!=0 && !replay_req_o && !restart_o;
    wire timer_expired=link_active_i && waiting && !progress &&
                       replay_timer>=(TMR_W'(REPLAY_TIMEOUT_BEATS)<<beat_shift_i);
    wire start_replay=nak_seen || timer_expired;
    wire accept_payload=accept_i && kind!=F_NOP;

    assign tx_idle_o=unacked==0 && !ack_pending && !nak_pending && !restart_o;

    always_ff @(posedge clk) if (accept_i && kind==F_NEW) buffer[wptr]<={new_pid_i,new_payload_i};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr<='0; next_seq<=8'd1; send_seq<=8'd1; ackd_seq<=8'd255;
            last_acknak<=0; last_own<=8'd255; last_of[0]<='0; last_of[1]<='0; pending_o<='0;
            replay_timer<='0; link_timer<=0; replays<='0; restart_o<=0;
            retrain_req_o<=0; timeout_o<=0; replay_count_o<=0;
            kind_q<=F_NEW; ctl_q<='0; own_q<='0; field_q<='0;
        end else if (tx_clear_i) begin
            wptr<='0; next_seq<=8'd1; send_seq<=8'd1; ackd_seq<=8'd255;
            last_acknak<=0; pending_o<='0; replay_timer<='0; link_timer<=0; replays<='0;
            restart_o<=0; retrain_req_o<=0; timeout_o<=0;
        end else begin
            logic [7:0] ackd;
            retrain_req_o<=0;
            ackd=ack_seen ? rx_field : ackd_seq;
            ackd_seq<=ackd;
            if (grant_i) begin
                kind_q<=kind_c; ctl_q<=ctl_c; own_q<=own_c; field_q<=field_c;
                last_acknak<=carry;
                if (kind_c!=F_NOP) last_own<=own_c;
            end
            for (int p=0;p<2;p++)
                if (ack_seen && seq_dist(ackd_seq,last_of[p])<=ack_steps) pending_o[p]<=0;
            if (accept_i && kind==F_NEW) begin
                wptr<=wptr+1'b1; next_seq<=seq_add(next_seq,8'd1);
                if (new_pid_i==PID_IO) begin last_of[P_IO]<=own; pending_o[P_IO]<=1; end
                if (new_pid_i==PID_CM) begin last_of[P_CM]<=own; pending_o[P_CM]<=1; end
            end
            // Next flit to send. A flit that was still waiting on RDI when a
            // restart was requested belongs to the old stream and is sent again.
            if (start_replay || !link_active_i) send_seq<=seq_add(ackd,8'd1);
            else if (progress && seq_dist(ackd_seq,send_seq)<=ack_steps) send_seq<=seq_add(ackd,8'd1);
            else if (accept_payload && !restart_o && own==send_seq) send_seq<=seq_add(send_seq,8'd1);

            if (start_replay) begin
                restart_o<=1; replay_count_o<=replay_count_o+1;
            end else if (restart_done_i || !link_active_i) restart_o<=0;

            if (progress || start_replay || unacked==0) replay_timer<='0;
            else if (link_active_i && waiting) replay_timer<=replay_timer+1'b1;
            if (progress || unacked==0) replays<='0;
            else if (start_replay) begin
                if (int'(replays)+1>=MAX_REPLAYS) begin retrain_req_o<=1; replays<='0; end
                else replays<=replays+1'b1;
            end
            // Error Log 1 "Retry Timeout": counts in RDI Active while flits wait.
            if (ack_seen || unacked==0) link_timer<=0;
            else if (link_active_i && link_timer<TIMEOUT_CYCLES) link_timer<=link_timer+1;
            timeout_o<=link_timer>=TIMEOUT_CYCLES-1 && unacked!=0;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            expect_seq<=8'd1; rx_last<=8'd255; rx_last_known<=0;
            nak_scheduled<=0; nak_pending<=0; ack_pending<=0; ack_wait<='0;
            nak_timer<='0; nak_left<='0; nak_count_o<=0; bad_count_o<=0; duplicate_count_o<=0;
        end else if (rx_clear_i) begin
            expect_seq<=8'd1; rx_last<=8'd255; rx_last_known<=0;
            nak_scheduled<=0; nak_pending<=0; ack_pending<=0; ack_wait<='0;
            nak_timer<='0; nak_left<='0;
        end else begin
            logic lost;
            nak_timer<=nak_scheduled && !nak_pending && nak_left!=0 ? nak_timer+1'b1 : '0;
            if (nak_scheduled && nak_left!=0 && nak_timer>=(TMR_W'(NAK_REPEAT_BEATS)<<beat_shift_i)) begin
                nak_pending<=1; nak_timer<='0; nak_left<=nak_left-1'b1;
            end
            // The header is fixed at the grant, so later events need a new Ack/Nak.
            if (grant_i && carry) begin
                ack_pending<=0; nak_pending<=0;
                if (nak_pending) nak_count_o<=nak_count_o+1;
            end
            ack_wait<=!ack_pending || (grant_i && carry) ? '0 :
                      ack_wait==8'hff ? ack_wait : ack_wait+1'b1;
            lost=0;
            if (rx_payload) begin
                rx_last<=rx_seq; rx_last_known<=rx_known;
                if (!rx_known) lost=1;
                else if (rx_ahead==0) begin
                    expect_seq<=seq_add(expect_seq,8'd1); ack_pending<=1;
                    nak_scheduled<=0; nak_pending<=0;
                end else if (rx_ahead<8'd128) lost=1;    // a flit before this one is missing
                else begin ack_pending<=1; duplicate_count_o<=duplicate_count_o+1; end
            end
            if (bad_i) begin
                rx_last_known<=0; bad_count_o<=bad_count_o+1; lost=1;
            end
            if (lost && (!nak_scheduled || deliver_o)) begin
                nak_scheduled<=1; nak_pending<=1; nak_left<=2'(NAK_REPEATS);
            end
            // Outside Active both streams restart, and the sender replays by itself.
            if (!link_active_i) begin rx_last_known<=0; nak_scheduled<=0; nak_pending<=0; end
        end
    end
`ifndef SYNTHESIS
    initial if (DEPTH<2 || DEPTH>64 || (DEPTH & (DEPTH-1))!=0)
        $fatal(1,"DEPTH must be a power of two from 2 to 64");
    assert property (@(posedge clk) disable iff(!rst_n || tx_clear_i) int'(unacked)<=DEPTH)
        else $fatal(1,"Replay buffer overflow");
    assert property (@(posedge clk) disable iff(!rst_n || tx_clear_i)
        grant_i && !grant_own_i |-> new_ok_o)
        else $fatal(1,"New flit granted without replay buffer space");
    assert property (@(posedge clk) disable iff(!rst_n || tx_clear_i) !(grant_i && restart_o))
        else $fatal(1,"Flit granted while the byte stream is being closed");
`endif
endmodule
