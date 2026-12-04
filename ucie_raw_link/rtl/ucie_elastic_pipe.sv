`timescale 1ns/1ps

// Registered data pipeline with one storage slot per stage. Backpressure may
// propagate combinationally upstream; data never advances into an occupied slot
// unless that slot's current word is also advancing. Latency is STAGES cycles
// without stalls. Reset discards every in-flight word.
module ucie_elastic_pipe #(
    parameter int DATA_WIDTH = 512,
    parameter int STAGES = 2
) (
    input  logic                  clk,
    input  logic                  rst_n,
    input  logic [DATA_WIDTH-1:0] s_data_i,
    input  logic                  s_valid_i,
    output logic                  s_ready_o,
    output logic [DATA_WIDTH-1:0] m_data_o,
    output logic                  m_valid_o,
    input  logic                  m_ready_i
);
    logic [DATA_WIDTH-1:0] data_q [STAGES];
    logic [STAGES-1:0] valid_q;
    logic [STAGES:0] ready;

    assign ready[STAGES] = m_ready_i;
    assign s_ready_o = rst_n && ready[0];
    assign m_valid_o = rst_n && valid_q[STAGES-1];
    assign m_data_o = data_q[STAGES-1];

    for (genvar g = 0; g < STAGES; g++) begin : gen_stage
        logic [DATA_WIDTH-1:0] incoming_data;
        logic incoming_valid;

        assign ready[g] = !valid_q[g] || ready[g+1];
        if (g == 0) begin : gen_first
            assign incoming_data = s_data_i;
            assign incoming_valid = s_valid_i;
        end else begin : gen_later
            assign incoming_data = data_q[g-1];
            assign incoming_valid = valid_q[g-1];
        end

        always_ff @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                valid_q[g] <= 1'b0;
                data_q[g] <= '0;
            end else if (ready[g]) begin
                valid_q[g] <= incoming_valid;
                if (incoming_valid)
                    data_q[g] <= incoming_data;
            end
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (DATA_WIDTH < 1 || STAGES < 1)
            $fatal(1, "Elastic pipe requires positive DATA_WIDTH and STAGES");
    end
    assert property (@(posedge clk) disable iff (!rst_n)
        m_valid_o && !m_ready_i |=> m_valid_o && $stable(m_data_o))
        else $fatal(1, "Channel changed a stalled output");
`endif
endmodule
