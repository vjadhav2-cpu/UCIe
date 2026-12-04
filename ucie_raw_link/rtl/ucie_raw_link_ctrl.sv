`timescale 1ns/1ps

// Local startup model, not the standard UCIe link state machine.
// init_done is independent of peer active, avoiding a circular startup wait.
module ucie_raw_link_ctrl (
    input  logic clk,
    input  logic rst_n,
    input  logic channel_ready_i,
    input  logic peer_init_done_i,
    output logic init_done_o,
    output logic active_o
);
    typedef enum logic [1:0] {RESET, WAIT_CHANNEL, ACTIVE} state_t;
    state_t state_q;

    assign init_done_o = rst_n && (state_q != RESET);
    assign active_o = rst_n && (state_q == ACTIVE) &&
                      channel_ready_i && peer_init_done_i;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            state_q <= RESET;
        else begin
            case (state_q)
                RESET: state_q <= WAIT_CHANNEL;
                WAIT_CHANNEL:
                    if (channel_ready_i && peer_init_done_i)
                        state_q <= ACTIVE;
                ACTIVE:
                    if (!channel_ready_i || !peer_init_done_i)
                        state_q <= WAIT_CHANNEL;
                default: state_q <= RESET;
            endcase
        end
    end
endmodule
