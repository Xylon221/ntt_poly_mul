`timescale 1ns / 1ps
// Montgomery multiplication: result = a*b*R^-1 mod Q, R=2^WIDTH.
// The 64-bit path uses three registered 16-bit-limb multiplier trees so that
// Vivado cannot place a long, unregistered DSP48 cascade inside one cycle.
module mont_mult #(
    parameter WIDTH = 64,
    parameter ENABLE_ACTIVITY_GATING = 1
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 valid_in,
    input  wire [WIDTH-1:0]     a,
    input  wire [WIDTH-1:0]     b,
    input  wire [WIDTH-1:0]     Q,
    input  wire [WIDTH-1:0]     MU,
    output wire [WIDTH-1:0]     result,
    output wire                 valid_out
);

`ifdef FORMAL
    localparam FORMAL_LATENCY = (WIDTH == 64) ? 17 : 5;
    reg [FORMAL_LATENCY-1:0] formal_valid_pipe;
    (* anyseq *) reg [WIDTH-1:0] formal_result;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            formal_valid_pipe <= 0;
        else
            formal_valid_pipe <= {
                formal_valid_pipe[FORMAL_LATENCY-2:0], valid_in
            };
    end
    assign result = formal_result;
    assign valid_out = formal_valid_pipe[FORMAL_LATENCY-1];
`else

    localparam MUL_LATENCY = (WIDTH == 64) ? 5 : 1;

    wire [2*WIDTH-1:0] t_product;
    wire t_valid;
    wide_mult_pipe #(
        .WIDTH(WIDTH), .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
    ) u_mul_t (
        .clk(clk), .rst_n(rst_n), .valid_in(valid_in),
        .a(a), .b(b), .result(t_product), .valid_out(t_valid)
    );

    reg [WIDTH-1:0] q_t [0:MUL_LATENCY-1];
    reg [WIDTH-1:0] mu_t [0:MUL_LATENCY-1];
    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < MUL_LATENCY; i = i + 1) begin
                q_t[i] <= 0;
                mu_t[i] <= 0;
            end
        end else begin
            q_t[0] <= Q;
            mu_t[0] <= MU;
            for (i = 1; i < MUL_LATENCY; i = i + 1) begin
                q_t[i] <= q_t[i-1];
                mu_t[i] <= mu_t[i-1];
            end
        end
    end

    wire [2*WIDTH-1:0] m_product;
    wire m_valid;
    wide_mult_pipe #(
        .WIDTH(WIDTH), .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
    ) u_mul_m (
        .clk(clk), .rst_n(rst_n), .valid_in(t_valid),
        .a(t_product[WIDTH-1:0]), .b(mu_t[MUL_LATENCY-1]),
        .result(m_product), .valid_out(m_valid)
    );

    reg [WIDTH-1:0] t_hi_m [0:MUL_LATENCY-1];
    reg [WIDTH-1:0] q_m [0:MUL_LATENCY-1];
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < MUL_LATENCY; i = i + 1) begin
                t_hi_m[i] <= 0;
                q_m[i] <= 0;
            end
        end else begin
            t_hi_m[0] <= t_product[2*WIDTH-1:WIDTH];
            q_m[0] <= q_t[MUL_LATENCY-1];
            for (i = 1; i < MUL_LATENCY; i = i + 1) begin
                t_hi_m[i] <= t_hi_m[i-1];
                q_m[i] <= q_m[i-1];
            end
        end
    end

    wire [2*WIDTH-1:0] u_product;
    wire u_valid;
    wide_mult_pipe #(
        .WIDTH(WIDTH), .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
    ) u_mul_u (
        .clk(clk), .rst_n(rst_n), .valid_in(m_valid),
        .a(m_product[WIDTH-1:0]), .b(q_m[MUL_LATENCY-1]),
        .result(u_product), .valid_out(u_valid)
    );

    reg [WIDTH-1:0] t_hi_u [0:MUL_LATENCY-1];
    reg [WIDTH-1:0] q_u [0:MUL_LATENCY-1];
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < MUL_LATENCY; i = i + 1) begin
                t_hi_u[i] <= 0;
                q_u[i] <= 0;
            end
        end else begin
            t_hi_u[0] <= t_hi_m[MUL_LATENCY-1];
            q_u[0] <= q_m[MUL_LATENCY-1];
            for (i = 1; i < MUL_LATENCY; i = i + 1) begin
                t_hi_u[i] <= t_hi_u[i-1];
                q_u[i] <= q_u[i-1];
            end
        end
    end

    reg [WIDTH:0] sum_r;
    reg [WIDTH-1:0] q_sum_r;
    reg sum_valid_r;
    wire low_half_carry = |u_product[WIDTH-1:0];
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum_r <= 0;
            q_sum_r <= 0;
            sum_valid_r <= 0;
        end else begin
            sum_valid_r <= u_valid;
            if (u_valid) begin
                sum_r <= {1'b0, t_hi_u[MUL_LATENCY-1]}
                       + {1'b0, u_product[2*WIDTH-1:WIDTH]}
                       + {{WIDTH{1'b0}}, low_half_carry};
                q_sum_r <= q_u[MUL_LATENCY-1];
            end
        end
    end

    wire [WIDTH:0] reduced = sum_r - {1'b0, q_sum_r};
    reg [WIDTH-1:0] result_r;
    reg valid_r;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result_r <= 0;
            valid_r <= 0;
        end else begin
            valid_r <= sum_valid_r;
            if (sum_valid_r)
                result_r <= reduced[WIDTH] ? sum_r[WIDTH-1:0] : reduced[WIDTH-1:0];
        end
    end

    assign result = result_r;
    assign valid_out = valid_r;
`endif
endmodule
