`timescale 1ns / 1ps

// Online twiddle generator using an externally shared Montgomery pipeline.
// Requests remain asserted until accepted, so datapath traffic can take
// priority without dropping a twiddle recurrence.
module mont_twiddle_gen_shared #(
    parameter WIDTH = 16
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] base_first,
    input  wire [WIDTH-1:0] base_step,
    input  wire             init,
    input  wire             advance,
    output wire [WIDTH-1:0] twiddle,
    output wire             ready,
    output wire             mm_valid,
    output wire [WIDTH-1:0] mm_a,
    output wire [WIDTH-1:0] mm_b,
    input  wire             mm_ready,
    input  wire             mm_valid_out,
    input  wire [WIDTH-1:0] mm_result
);
    localparam S_IDLE=2'd0, S_READY=2'd1, S_REQUEST=2'd2, S_WAIT=2'd3;
    reg [1:0] state;
    reg [WIDTH-1:0] current;

    assign twiddle=current;
    assign ready=(state==S_READY);
    assign mm_valid=(state==S_REQUEST) || ((state==S_READY) && advance);
    assign mm_a=current;
    assign mm_b=base_step;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state<=S_IDLE;
            current<=0;
        end else if (init) begin
            current<=base_first;
            state<=S_READY;
        end else begin
            case (state)
                S_IDLE: state<=S_IDLE;
                S_READY: if (advance)
                    state<=mm_ready ? S_WAIT : S_REQUEST;
                S_REQUEST: if (mm_ready) state<=S_WAIT;
                S_WAIT: if (mm_valid_out) begin
                    current<=mm_result;
                    state<=S_READY;
                end
                default: state<=S_IDLE;
            endcase
        end
    end
endmodule
