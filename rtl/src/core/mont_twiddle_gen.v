`timescale 1ns / 1ps
// =============================================================================
// Montgomery 域在线旋转因子生成器 (Twiddle Factor Generator)
//
// 用 O(1) 基值存储 + 运行时 Montgomery 递推生成，替代 7N 项 ROM。
//
// 支持 4 种模式:
//   TWIST:    twiddle[i]   = psi^i * R^2 mod Q   (预/后旋乘, 含域转换)
//   NTT_FWD:  twiddle[p]   = omega^p * R mod Q    (正向 NTT)
//   NTT_INV:  twiddle[p]   = omega^{-p} * R mod Q (逆向 NTT)
//   POST:     twiddle[i]   = psi^{-i} * N^{-1} mod Q (plain, 域转回)
//
// 接口:
//   init:    加载 base_first, 1 cycle 后 ready=1
//   advance: 开始计算 mont_mul(current, base_step), 3 cycles 后 ready=1
//
// 时序:
//   调用者读取 twiddle (ready=1) → 拉高 advance → 等 3 cycles → ready=1 → 读取下一个
//   对于顺序访问 (offset 递增), 这 3 cycles 延迟被蝶形流水线完全隐藏
//
// BRAM 节省: 7N×WIDTH → 8 个 WIDTH-bit 寄存器 (基值 + 配置)
//            对 N=8192, WIDTH=64: 3.67 Mbit → 512 bit = 99.99% 节省
// =============================================================================

module mont_twiddle_gen #(
    parameter WIDTH = 16,
    parameter ENABLE_ACTIVITY_GATING = 1
) (
    input  wire             clk,
    input  wire             rst_n,

    // 基值 (由主机在启动前写入)
    // mode=TWIST:  first = R^2 mod Q,       step = psi * R mod Q
    // mode=NTT_FWD: first = R mod Q,         step = omega^(2^s) * R mod Q (每 stage 更新)
    // mode=NTT_INV: first = R mod Q,         step = omega^{-(2^s)} * R mod Q
    // mode=POST:   first = N^{-1} mod Q,     step = psi^{-1} * R mod Q
    input  wire [WIDTH-1:0] base_first,
    input  wire [WIDTH-1:0] base_step,

    // Montgomery 参数
    input  wire [WIDTH-1:0] param_Q,
    input  wire [WIDTH-1:0] param_MU,

    // 控制
    input  wire             init,       // 加载 base_first 作为当前值, 1 cycle 后 ready
    input  wire             advance,    // 开始计算 next = mont_mul(current, base_step)

    // 输出
    output wire [WIDTH-1:0] twiddle,    // 当前旋转因子
    output wire             ready       // twiddle 有效 (init 完成或 advance 的 mont_mult 完成)
);

    // ── 内部 mont_mult 实例 ──
    reg             mm_valid;
    reg  [WIDTH-1:0] mm_a, mm_b;
    wire [WIDTH-1:0] mm_result;
    wire             mm_valid_out;

    mont_mult #(
        .WIDTH(WIDTH), .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
    ) u_mm (
        .clk       (clk),
        .rst_n     (rst_n),
        .valid_in  (mm_valid),
        .a         (mm_a),
        .b         (mm_b),
        .Q         (param_Q),
        .MU        (param_MU),
        .result    (mm_result),
        .valid_out (mm_valid_out)
    );

    // ── 状态机 ──
    localparam S_IDLE    = 2'd0;  // 等待 init
    localparam S_READY   = 2'd1;  // twiddle 有效, 等待 advance
    localparam S_ADVANCE = 2'd2;  // mont_mult 运行中 (3 cycles)

    reg [1:0]       state;
    reg [WIDTH-1:0] current;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= S_IDLE;
            current <= 0;
            mm_valid <= 0;
            mm_a    <= 0;
            mm_b    <= 0;
        end else begin
            case (state)

                S_IDLE: begin
                    mm_valid <= 0;
                    if (init) begin
                        current <= base_first;
                        state   <= S_READY;
                    end
                end

                S_READY: begin
                    mm_valid <= 0;
                    if (init) begin
                        // 允许在 READY 状态重新初始化 (例如 NTT 切换到新 stage)
                        current <= base_first;
                    end else if (advance) begin
                        // 启动 mont_mult 计算下一个 twiddle
                        mm_a    <= current;
                        mm_b    <= base_step;
                        mm_valid <= 1;
                        state   <= S_ADVANCE;
                    end
                end

                S_ADVANCE: begin
                    mm_valid <= 0;  // de-assert after 1 cycle
                    if (init) begin
                        // init overrides ongoing advance (phase transition)
                        current <= base_first;
                        state   <= S_READY;
                    end else if (mm_valid_out) begin
                        current <= mm_result;
                        state   <= S_READY;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    assign twiddle = current;
    assign ready   = (state == S_READY);

endmodule
