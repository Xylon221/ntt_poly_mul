`timescale 1ns / 1ps
// Fully-pipelined unsigned multiplier. The 64-bit implementation explicitly
// breaks the DSP cascade with registers between a 16-bit partial-product tree.
module wide_mult_pipe #(
    parameter WIDTH = 64,
    parameter ENABLE_ACTIVITY_GATING = 1
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 valid_in,
    input  wire [WIDTH-1:0]     a,
    input  wire [WIDTH-1:0]     b,
    output wire [2*WIDTH-1:0]   result,
    output wire                 valid_out
);

    generate
        if (WIDTH == 64) begin : g_u64
            reg [31:0] pp [0:15];
            reg [127:0] sum_l1 [0:7];
            reg [127:0] sum_l2 [0:3];
            reg [127:0] sum_l3 [0:1];
            reg [127:0] product_r;
            reg [4:0] valid_pipe;
            integer i;

            always @(posedge clk) begin
                if (!rst_n) begin
                    for (i = 0; i < 16; i = i + 1) pp[i] <= 0;
                    for (i = 0; i < 8; i = i + 1) sum_l1[i] <= 0;
                    for (i = 0; i < 4; i = i + 1) sum_l2[i] <= 0;
                    for (i = 0; i < 2; i = i + 1) sum_l3[i] <= 0;
                    product_r <= 0;
                    valid_pipe <= 0;
                end else begin
                    valid_pipe <= {valid_pipe[3:0], valid_in};
                    if (valid_in || !ENABLE_ACTIVITY_GATING) begin
                        pp[0]  <= a[15:0]  * b[15:0];
                        pp[1]  <= a[15:0]  * b[31:16];
                        pp[2]  <= a[15:0]  * b[47:32];
                        pp[3]  <= a[15:0]  * b[63:48];
                        pp[4]  <= a[31:16] * b[15:0];
                        pp[5]  <= a[31:16] * b[31:16];
                        pp[6]  <= a[31:16] * b[47:32];
                        pp[7]  <= a[31:16] * b[63:48];
                        pp[8]  <= a[47:32] * b[15:0];
                        pp[9]  <= a[47:32] * b[31:16];
                        pp[10] <= a[47:32] * b[47:32];
                        pp[11] <= a[47:32] * b[63:48];
                        pp[12] <= a[63:48] * b[15:0];
                        pp[13] <= a[63:48] * b[31:16];
                        pp[14] <= a[63:48] * b[47:32];
                        pp[15] <= a[63:48] * b[63:48];
                    end
                    if (valid_pipe[0] || !ENABLE_ACTIVITY_GATING) begin
                        sum_l1[0] <= {{96{1'b0}}, pp[0]} + ({{96{1'b0}}, pp[1]} << 16);
                        sum_l1[1] <= ({{96{1'b0}}, pp[2]} << 32) + ({{96{1'b0}}, pp[3]} << 48);
                        sum_l1[2] <= ({{96{1'b0}}, pp[4]} << 16) + ({{96{1'b0}}, pp[5]} << 32);
                        sum_l1[3] <= ({{96{1'b0}}, pp[6]} << 48) + ({{96{1'b0}}, pp[7]} << 64);
                        sum_l1[4] <= ({{96{1'b0}}, pp[8]} << 32) + ({{96{1'b0}}, pp[9]} << 48);
                        sum_l1[5] <= ({{96{1'b0}}, pp[10]} << 64) + ({{96{1'b0}}, pp[11]} << 80);
                        sum_l1[6] <= ({{96{1'b0}}, pp[12]} << 48) + ({{96{1'b0}}, pp[13]} << 64);
                        sum_l1[7] <= ({{96{1'b0}}, pp[14]} << 80) + ({{96{1'b0}}, pp[15]} << 96);
                    end
                    if (valid_pipe[1] || !ENABLE_ACTIVITY_GATING) begin
                        for (i = 0; i < 4; i = i + 1)
                            sum_l2[i] <= sum_l1[2*i] + sum_l1[2*i+1];
                    end
                    if (valid_pipe[2] || !ENABLE_ACTIVITY_GATING) begin
                        sum_l3[0] <= sum_l2[0] + sum_l2[1];
                        sum_l3[1] <= sum_l2[2] + sum_l2[3];
                    end
                    if (valid_pipe[3] || !ENABLE_ACTIVITY_GATING)
                        product_r <= sum_l3[0] + sum_l3[1];
                end
            end

            assign result = product_r;
            assign valid_out = valid_pipe[4];
        end else begin : g_short
            reg [2*WIDTH-1:0] product_r;
            reg valid_r;
            always @(posedge clk) begin
                if (!rst_n) begin
                    product_r <= 0;
                    valid_r <= 0;
                end else begin
                    valid_r <= valid_in;
                    if (valid_in || !ENABLE_ACTIVITY_GATING) product_r <= a * b;
                end
            end
            assign result = product_r;
            assign valid_out = valid_r;
        end
    endgenerate
endmodule
