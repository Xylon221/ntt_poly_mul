`timescale 1ns / 1ps
// =============================================================================
// Montgomery 蝶形单元 — 参数化位宽 (v3: 5-stage mont_mult 对齐)
//
// 支持 DIF (正向) 和 DIT (逆向) 双模, 所有值在 Montgomery 域 (×R mod Q)。
//
// 正向 (mode=0, DIF):  a' = a + b (mod Q)
//                        b' = (a - b) * w (Montgomery 域) (mod Q)
// 逆向 (mode=1, DIT):  a' = a + b * w (Montgomery 域) (mod Q)
//                        b' = a - b * w (Montgomery 域) (mod Q)
//
// 流水线: 8 级 (mont_mult 5-stage + 3 stages for add/sub/output)
//   S0: 输入寄存 + 模加/减
//   S1-S5: mont_mult 延迟 (shift register 对齐 5-stage mont_mult)
//   S6: 输出选择 (DIF/DIT) + 模加/减
//   S7: 输出寄存
// =============================================================================

module mont_butterfly #(
    parameter WIDTH = 16
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             valid_in,
    input  wire             mode,          // 0=DIF, 1=DIT
    input  wire [WIDTH-1:0] a,
    input  wire [WIDTH-1:0] b,
    input  wire [WIDTH-1:0] w,
    input  wire [WIDTH-1:0] Q,
    input  wire [WIDTH-1:0] MU,
    output wire [WIDTH-1:0] res_a,
    output wire [WIDTH-1:0] res_b,
    output wire             valid_out
);

    localparam MONT_LATENCY = (WIDTH == 64) ? 17 : 5;

    // ============================================================
    // Stage 0: 锁存输入 + 模加/模减
    // ============================================================
    reg [WIDTH-1:0] a_r, b_r, w_r, Q_r, MU_r;
    reg [WIDTH-1:0] add_mod_r, sub_mod_r;
    reg             mode_r;
    reg             valid_r0;

    wire [WIDTH:0] add_raw = {1'b0, a} + {1'b0, b};
    wire [WIDTH:0] add_adj = add_raw - {1'b0, Q};
    wire [WIDTH-1:0] add_mod = add_adj[WIDTH] ? add_raw[WIDTH-1:0] : add_adj[WIDTH-1:0];

    wire [WIDTH:0] sub_raw = {1'b0, a} + {1'b0, Q} - {1'b0, b};
    wire [WIDTH:0] sub_adj = sub_raw - {1'b0, Q};
    wire [WIDTH-1:0] sub_mod = sub_adj[WIDTH] ? sub_raw[WIDTH-1:0] : sub_adj[WIDTH-1:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_r <= 0; b_r <= 0; w_r <= 0; Q_r <= 0; MU_r <= 0;
            add_mod_r <= 0; sub_mod_r <= 0;
            mode_r <= 0; valid_r0 <= 0;
        end else begin
            valid_r0 <= valid_in;
            if (valid_in) begin
                a_r <= a; b_r <= b; w_r <= w; Q_r <= Q; MU_r <= MU;
                add_mod_r <= add_mod;
                sub_mod_r <= sub_mod;
                mode_r <= mode;
            end
        end
    end

    // ============================================================
    // Delay the bypass paths to match the selected Montgomery pipeline.
    // ============================================================
    reg [WIDTH-1:0] add_delay [0:MONT_LATENCY-1];
    reg [WIDTH-1:0] orig_a_delay [0:MONT_LATENCY-1];
    reg [WIDTH-1:0] sub_delay [0:MONT_LATENCY-1];
    reg             mode_delay [0:MONT_LATENCY-1];
    reg             valid_delay [0:MONT_LATENCY-1];
    integer delay_i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (delay_i = 0; delay_i < MONT_LATENCY; delay_i = delay_i + 1) begin
                add_delay[delay_i] <= 0;
                orig_a_delay[delay_i] <= 0;
                sub_delay[delay_i] <= 0;
                mode_delay[delay_i] <= 0;
                valid_delay[delay_i] <= 0;
            end
        end else begin
            add_delay[0] <= add_mod_r;
            orig_a_delay[0] <= a_r;
            sub_delay[0] <= sub_mod_r;
            mode_delay[0] <= mode_r;
            valid_delay[0] <= valid_r0;
            for (delay_i = 1; delay_i < MONT_LATENCY; delay_i = delay_i + 1) begin
                add_delay[delay_i] <= add_delay[delay_i-1];
                orig_a_delay[delay_i] <= orig_a_delay[delay_i-1];
                sub_delay[delay_i] <= sub_delay[delay_i-1];
                mode_delay[delay_i] <= mode_delay[delay_i-1];
                valid_delay[delay_i] <= valid_delay[delay_i-1];
            end
        end
    end

    // ============================================================
    // Stage 1-3: Montgomery 模乘
    //   DIF: mul_in = sub_mod (a-b)
    //   DIT: mul_in = b (与 w 相乘)
    // ============================================================
    wire [WIDTH-1:0] mul_a = mode_r ? b_r : sub_mod_r;
    wire [WIDTH-1:0] mul_b = w_r;

    wire             mont_valid_out;
    wire [WIDTH-1:0] mont_result;

    mont_mult #(.WIDTH(WIDTH)) u_mont (
        .clk(clk), .rst_n(rst_n),
        .valid_in(valid_r0),
        .a(mul_a), .b(mul_b),
        .Q(Q_r), .MU(MU_r),
        .result(mont_result),
        .valid_out(mont_valid_out)
    );

    // ============================================================
    // Stage 4: 使用延迟后的数据 (与 mont_result 对齐, 5-stage pipeline)
    // ============================================================
    wire [WIDTH-1:0] add_mod_aligned = add_delay[MONT_LATENCY-1];
    wire [WIDTH-1:0] orig_a_aligned  = orig_a_delay[MONT_LATENCY-1];
    wire [WIDTH-1:0] sub_mod_aligned = sub_delay[MONT_LATENCY-1];
    wire             mode_aligned    = mode_delay[MONT_LATENCY-1];

    // DIT a': a + b*w = orig_a + mont_result
    wire [WIDTH:0] dit_a_raw = {1'b0, orig_a_aligned} + {1'b0, mont_result};
    wire [WIDTH:0] dit_a_adj = dit_a_raw - {1'b0, Q};
    wire [WIDTH-1:0] dit_a = dit_a_adj[WIDTH] ? dit_a_raw[WIDTH-1:0] : dit_a_adj[WIDTH-1:0];

    // DIT b': a - b*w = orig_a - mont_result
    wire [WIDTH:0] dit_b_raw = {1'b0, orig_a_aligned} + {1'b0, Q} - {1'b0, mont_result};
    wire [WIDTH:0] dit_b_adj = dit_b_raw - {1'b0, Q};
    wire [WIDTH-1:0] dit_b = dit_b_adj[WIDTH] ? dit_b_raw[WIDTH-1:0] : dit_b_adj[WIDTH-1:0];

    // ============================================================
    // Stage 5: 最终输出寄存
    // ============================================================
    reg [WIDTH-1:0] res_a_r, res_b_r;
    reg             valid_out_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            res_a_r <= 0; res_b_r <= 0; valid_out_r <= 0;
        end else begin
            valid_out_r <= mont_valid_out;
            if (mont_valid_out) begin
                if (mode_aligned) begin       // DIT
                    res_a_r <= dit_a;
                    res_b_r <= dit_b;
                end else begin                // DIF
                    res_a_r <= add_mod_aligned;
                    res_b_r <= mont_result;
                end
            end
        end
    end

    assign res_a = res_a_r;
    assign res_b = res_b_r;
    assign valid_out = valid_out_r;

endmodule
