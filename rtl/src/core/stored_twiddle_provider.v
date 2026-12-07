`timescale 1ns / 1ps

// Stored-twiddle baseline for the unified polynomial-multiplier controller.
// The table reuses one twist sequence for A/B and one forward sequence for
// both forward transforms. Layout: twist N, forward N-1, inverse N-1, post N.
module stored_twiddle_provider #(
    parameter N = 1024,
    parameter WIDTH = 16,
    parameter LOGN = 10,
    parameter ROM_FILE = ""
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             init,
    input  wire             advance,
    input  wire [1:0]       sequence_sel,
    input  wire [LOGN-1:0]  stage_index,
    output wire [WIDTH-1:0] twiddle,
    output wire             ready
);
    localparam ROM_DEPTH = 4 * N - 2;
    localparam ROM_AW = $clog2(ROM_DEPTH);
    localparam SEQ_TWIST = 2'd0;
    localparam SEQ_FWD   = 2'd1;
    localparam SEQ_INV   = 2'd2;

    (* rom_style = "block" *) reg [WIDTH-1:0] rom [0:ROM_DEPTH-1];
    reg [ROM_AW-1:0] addr;
    reg [WIDTH-1:0] current;
    reg load_pending;
    reg ready_r;
    integer init_i;

    function [ROM_AW-1:0] sequence_base;
        input [1:0] seq;
        input [LOGN-1:0] stage;
        begin
            case (seq)
                SEQ_TWIST: sequence_base = 0;
                SEQ_FWD:   sequence_base = 2*N - (N >> stage);
                SEQ_INV:   sequence_base = 2*N + (1 << stage) - 2;
                default:   sequence_base = 3*N - 2;
            endcase
        end
    endfunction

    initial begin
        if (ROM_FILE != "")
            $readmemh(ROM_FILE, rom);
        else
            for (init_i = 0; init_i < ROM_DEPTH; init_i = init_i + 1)
                rom[init_i] = 0;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            addr <= 0;
            current <= 0;
            load_pending <= 0;
            ready_r <= 0;
        end else if (init) begin
            addr <= sequence_base(sequence_sel, stage_index);
            load_pending <= 1;
            ready_r <= 0;
        end else if (load_pending) begin
            current <= rom[addr];
            load_pending <= 0;
            ready_r <= 1;
        end else if (advance && ready_r) begin
            addr <= addr + 1'b1;
            load_pending <= 1;
            ready_r <= 0;
        end
    end

    assign twiddle = current;
    assign ready = ready_r;
endmodule
