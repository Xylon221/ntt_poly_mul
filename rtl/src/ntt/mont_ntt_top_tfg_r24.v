`timescale 1ns / 1ps
// =============================================================================
// Montgomery NTT TFG+R2/4 — BRAM-scheduled proposed core
//
// Three innovations:
//   1. Online Montgomery-domain TFG (mont_twiddle_gen) — NO ROM
//   2. Layer-Merged Mixed R2/4 scheduling
//   3. Per-prime parameter interface (ready for Runtime RNS)
//
// R4 macro-stage merges two consecutive R2 stages.
//   Sub-stage 1 (≈ R2 stage s):    BF(d0,d2,W1), BF(d1,d3,W2)
//   Sub-stage 2 (≈ R2 stage s+1):  BF(u0,u1,W3), BF(v0,v1,W3)
//
// Twiddle scheme (forward DIF):
//   W1_k = R * step_s^k
//   W2_k = R * step_s^{k+r4_sub}    (sub-stage 1 pair 1)
//   W3_k = R * step_{s+1}^k         (sub-stage 2 both pairs)
//
//   k=0: W1=R, W2=mm(R,r4_w2_init[idx]), W3=R
//   k→k+1: W1=mm(W1,step_s), W2=mm(W2,step_s), W3=mm(W3,step_{s+1})
//
// Verified: N=8 full polynomial-multiply pipeline matches the golden model.
// The datapath uses explicit registered-read memory scheduling so Vivado can
// infer BRAM without relying on same-cycle asynchronous array reads.
// =============================================================================

module mont_ntt_top_tfg_r24 #(
    parameter N = 8192,
    parameter WIDTH = 64,
    parameter LOGN = 13,
    parameter ENABLE_2N_STORAGE = 1,
    parameter ENABLE_ACTIVITY_GATING = 1,
    parameter ENABLE_MM_SHARING = 1,
    parameter ENABLE_R24_FORWARD = 1,
    parameter USE_STORED_TWIDDLE = 0,
    parameter SHARE_TFG_MM = 0,
    parameter TWIDDLE_ROM_FILE = ""
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             start,
    output wire             done,
    output wire             busy,
    output wire [3:0]       debug_phase,

    input  wire [LOGN+1:0]  host_addr,
    input  wire [WIDTH-1:0] host_wdata,
    input  wire             host_we,
    output wire [WIDTH-1:0] host_rdata,

    input  wire [WIDTH-1:0] param_Q,
    input  wire [WIDTH-1:0] param_MU,
    input  wire [2:0]       debug_stop,

    input  wire [WIDTH-1:0] tw_base_R2,
    input  wire [WIDTH-1:0] tw_base_R,
    input  wire [WIDTH-1:0] tw_step_psi,
    input  wire [WIDTH-1:0] tw_step_psi_inv,
    input  wire [WIDTH-1:0] tw_step_omega,
    input  wire [WIDTH-1:0] tw_step_omega_inv,
    input  wire [WIDTH-1:0] tw_n_inv,

    input  wire [LOGN:0]    step_addr,
    input  wire [WIDTH-1:0] step_wdata,
    input  wire             step_we
);

    // Two physical polynomial buffers are sufficient. After both forward
    // transforms, pointwise multiplication consumes A_hat exactly once and
    // overwrites that slot with the product; inverse NTT and final scaling
    // continue in-place. Legacy host result reads remain at logical 2*N.
    localparam MEM_SIZE = (ENABLE_2N_STORAGE != 0) ? 2 * N : 3 * N;
    localparam MEM_AW   = LOGN + 2;
    localparam N_R4     = LOGN >> 1;
    localparam RESULT_BASE = (ENABLE_2N_STORAGE != 0) ? 0 : 2 * N;

    // ── Behavioral BRAM ──
    reg             mem_we_a;               // write enable
    reg [MEM_AW-1:0] mem_waddr;            // write address
    reg [WIDTH-1:0]  mem_wdata;            // write data
    reg [MEM_AW-1:0] mem_raddr;            // read address
    wire [WIDTH-1:0] mem_rdata;            // read data (1-cycle latency)

    // Behavioral simple dual-port RAM with 1-cycle read latency.
    // Vivado infers Block RAM from this pattern with ram_style attribute.
    (* ram_style = "block" *) reg [WIDTH-1:0] mem_array [0:MEM_SIZE-1];
    reg [WIDTH-1:0] mem_rdata_sync;
    wire [MEM_AW-1:0] host_phys_addr =
        ((ENABLE_2N_STORAGE != 0) &&
         (host_addr >= 2*N) && (host_addr < 3*N))
        ? host_addr - 2*N : host_addr;

    // Initialize memory to 0 for simulation (ignored by synthesis)
    integer _mem_init_i;
    initial begin
        for (_mem_init_i = 0; _mem_init_i < MEM_SIZE; _mem_init_i = _mem_init_i + 1)
            mem_array[_mem_init_i] = 0;
    end

    assign mem_rdata = mem_rdata_sync;

    // ── States ──
    localparam S_IDLE=4'd0, S_INIT=4'd9, S_TWIST_A=4'd1, S_TWIST_B=4'd2,
               S_NTT=4'd3, S_PW_MUL=4'd5, S_POST=4'd7, S_DONE=4'd8;
    reg [3:0] state;
    reg [LOGN-1:0] r2_stage;
    reg             ntt_inverse;

    // ── Standalone Montgomery request ──
    reg             sm_valid;
    reg  [WIDTH-1:0] sm_a, sm_b;
    wire [WIDTH-1:0] sm_result;
    wire             sm_valid_out;

    // ── TFG ──
    reg             tw_init, tw_advance;
    reg  [WIDTH-1:0] tw_base_first, tw_base_step;
    wire [WIDTH-1:0] tw_data;
    wire             tw_ready;
    wire             tfg_mm_valid;
    wire [WIDTH-1:0] tfg_mm_a, tfg_mm_b;
    wire             tfg_mm_ready, tfg_mm_valid_out;
    wire [WIDTH-1:0] tfg_mm_result;
    wire [1:0] tw_sequence =
        ((state == S_NTT) && ntt_inverse) ? 2'd2 :
        (state == S_NTT) ? 2'd1 :
        (state == S_POST) ? 2'd3 : 2'd0;
    generate
        if (USE_STORED_TWIDDLE != 0) begin : g_stored_twiddle
            stored_twiddle_provider #(
                .N(N), .WIDTH(WIDTH), .LOGN(LOGN),
                .ROM_FILE(TWIDDLE_ROM_FILE)
            ) u_tw (
                .clk(clk), .rst_n(rst_n),
                .init(tw_init), .advance(tw_advance),
                .sequence_sel(tw_sequence), .stage_index(r2_stage),
                .twiddle(tw_data), .ready(tw_ready)
            );
            assign tfg_mm_valid=1'b0;
            assign tfg_mm_a={WIDTH{1'b0}};
            assign tfg_mm_b={WIDTH{1'b0}};
        end else if (SHARE_TFG_MM != 0) begin : g_shared_online_twiddle
            mont_twiddle_gen_shared #(.WIDTH(WIDTH)) u_tw (
                .clk(clk), .rst_n(rst_n),
                .base_first(tw_base_first), .base_step(tw_base_step),
                .init(tw_init), .advance(tw_advance),
                .twiddle(tw_data), .ready(tw_ready),
                .mm_valid(tfg_mm_valid), .mm_a(tfg_mm_a), .mm_b(tfg_mm_b),
                .mm_ready(tfg_mm_ready), .mm_valid_out(tfg_mm_valid_out),
                .mm_result(tfg_mm_result)
            );
        end else begin : g_dedicated_online_twiddle
            mont_twiddle_gen #(
                .WIDTH(WIDTH), .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
            ) u_tw (
                .clk(clk), .rst_n(rst_n),
                .base_first(tw_base_first), .base_step(tw_base_step),
                .param_Q(param_Q), .param_MU(param_MU),
                .init(tw_init), .advance(tw_advance),
                .twiddle(tw_data), .ready(tw_ready)
            );
            assign tfg_mm_valid=1'b0;
            assign tfg_mm_a={WIDTH{1'b0}};
            assign tfg_mm_b={WIDTH{1'b0}};
        end
    endgenerate

    // ── NTT step tables ──
    reg [WIDTH-1:0] fwd_step [0:LOGN-1];
    reg [WIDTH-1:0] inv_step [0:LOGN-1];
    reg [WIDTH-1:0] r4_w2_init [0:N_R4-1];  // W2_0 per R4 stage
    reg [WIDTH-1:0] r4_step2    [0:N_R4-1];  // step_{s+1} for W3 adv

    // ── Butterfly ──
    reg             bf_valid, bf_mode;
    reg  [WIDTH-1:0] bf_a, bf_b, bf_w;
    wire [WIDTH-1:0] bf_res_a, bf_res_b;
    wire             bf_valid_out;
    wire             bf_mm_valid, bf_mm_valid_out;
    wire [WIDTH-1:0] bf_mm_a, bf_mm_b, bf_mm_Q, bf_mm_MU;
    wire [WIDTH-1:0] bf_mm_result;
    mont_butterfly_shared #(.WIDTH(WIDTH)) u_bf (
        .clk(clk), .rst_n(rst_n),
        .valid_in(bf_valid), .mode(bf_mode),
        .a(bf_a), .b(bf_b), .w(bf_w),
        .Q(param_Q), .MU(param_MU),
        .mm_valid(bf_mm_valid), .mm_a(bf_mm_a), .mm_b(bf_mm_b),
        .mm_Q(bf_mm_Q), .mm_MU(bf_mm_MU),
        .mm_valid_out(bf_mm_valid_out), .mm_result(bf_mm_result),
        .res_a(bf_res_a), .res_b(bf_res_b),
        .valid_out(bf_valid_out)
    );

    // The FSM never overlaps standalone work with a butterfly request. Sharing
    // their Montgomery datapath removes one complete 64-bit multiplier chain.
    localparam SHARED_MONT_LATENCY = (WIDTH == 64) ? 17 : 5;
    wire shared_mm_select_tfg = (SHARE_TFG_MM != 0) && tfg_mm_valid &&
                                !bf_mm_valid && !sm_valid;
    wire shared_mm_valid = bf_mm_valid | sm_valid | shared_mm_select_tfg;
    wire shared_mm_select_bf = bf_mm_valid;
    wire shared_mm_valid_out;
    wire [WIDTH-1:0] shared_mm_result;
    reg [SHARED_MONT_LATENCY-1:0] shared_owner_pipe;
    reg [SHARED_MONT_LATENCY-1:0] shared_tfg_owner_pipe;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            begin shared_owner_pipe <= 0; shared_tfg_owner_pipe <= 0; end
        else begin
            shared_owner_pipe <= {
                shared_owner_pipe[SHARED_MONT_LATENCY-2:0],
                shared_mm_select_bf && shared_mm_valid
            };
            shared_tfg_owner_pipe <= {
                shared_tfg_owner_pipe[SHARED_MONT_LATENCY-2:0],
                shared_mm_select_tfg && shared_mm_valid
            };
        end
    end
    wire shared_owner_out = shared_owner_pipe[SHARED_MONT_LATENCY-1];
    wire shared_tfg_owner_out = shared_tfg_owner_pipe[SHARED_MONT_LATENCY-1];
    assign tfg_mm_ready = (ENABLE_MM_SHARING != 0) &&
                          (SHARE_TFG_MM != 0) &&
                          !bf_mm_valid && !sm_valid;

    generate
        if (ENABLE_MM_SHARING != 0) begin : g_shared_mm
            mont_mult #(
                .WIDTH(WIDTH),
                .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
            ) u_shared_mm (
                .clk(clk), .rst_n(rst_n), .valid_in(shared_mm_valid),
                .a(shared_mm_select_bf ? bf_mm_a :
                   (shared_mm_select_tfg ? tfg_mm_a : sm_a)),
                .b(shared_mm_select_bf ? bf_mm_b :
                   (shared_mm_select_tfg ? tfg_mm_b : sm_b)),
                .Q(shared_mm_select_bf ? bf_mm_Q : param_Q),
                .MU(shared_mm_select_bf ? bf_mm_MU : param_MU),
                .result(shared_mm_result), .valid_out(shared_mm_valid_out)
            );
            assign bf_mm_result = shared_mm_result;
            assign bf_mm_valid_out = shared_mm_valid_out && shared_owner_out;
            assign sm_result = shared_mm_result;
            assign sm_valid_out = shared_mm_valid_out && !shared_owner_out &&
                                  !shared_tfg_owner_out;
            assign tfg_mm_result = shared_mm_result;
            assign tfg_mm_valid_out = shared_mm_valid_out && shared_tfg_owner_out;
        end else begin : g_dedicated_mm
            wire [WIDTH-1:0] bf_private_result;
            wire [WIDTH-1:0] sm_private_result;
            wire bf_private_valid_out;
            wire sm_private_valid_out;

            mont_mult #(
                .WIDTH(WIDTH),
                .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
            ) u_bf_mm (
                .clk(clk), .rst_n(rst_n), .valid_in(bf_mm_valid),
                .a(bf_mm_a), .b(bf_mm_b), .Q(bf_mm_Q), .MU(bf_mm_MU),
                .result(bf_private_result), .valid_out(bf_private_valid_out)
            );
            mont_mult #(
                .WIDTH(WIDTH),
                .ENABLE_ACTIVITY_GATING(ENABLE_ACTIVITY_GATING)
            ) u_sm_mm (
                .clk(clk), .rst_n(rst_n), .valid_in(sm_valid),
                .a(sm_a), .b(sm_b), .Q(param_Q), .MU(param_MU),
                .result(sm_private_result), .valid_out(sm_private_valid_out)
            );

            assign shared_mm_result = bf_private_valid_out
                                    ? bf_private_result : sm_private_result;
            assign shared_mm_valid_out = bf_private_valid_out |
                                         sm_private_valid_out;
            assign bf_mm_result = bf_private_result;
            assign bf_mm_valid_out = bf_private_valid_out;
            assign sm_result = sm_private_result;
            assign sm_valid_out = sm_private_valid_out;
            assign tfg_mm_result = {WIDTH{1'b0}};
            assign tfg_mm_valid_out = 1'b0;
        end
    endgenerate

    assign busy = (state != S_IDLE && state != S_DONE);
    assign done = (state == S_DONE);
    assign debug_phase = state;
    assign host_rdata = ((state == S_IDLE) || (state == S_DONE)) ? mem_rdata : {WIDTH{1'b0}};

    // ── FSM registers ──
    reg [LOGN:0]    stride, group, offset;
    reg [LOGN:0]    group_limit, offset_limit;
    reg [MEM_AW-1:0] base_addr, group_base, loop_cnt;
    reg [5:0]       sub_phase;
    reg             stage_init_pending;
    reg [WIDTH-1:0] r4_d0, r4_d1, r4_d2, r4_d3;
    reg [WIDTH-1:0] r4_W1, r4_W2, r4_W3;
    reg [WIDTH-1:0] r4_W1_next, r4_W2_next, r4_W3_next;
    reg             r4_bf_launched;
    reg [1:0]       r4_bf_idx;

    // ── Derived ──
    wire is_inv = ntt_inverse;
    wire has_trailing = LOGN[0];
    wire is_r4 = (ENABLE_R24_FORWARD != 0) && !is_inv &&
                 (!has_trailing || (r2_stage < LOGN - 1));
    wire [WIDTH-1:0] cur_step;
    assign cur_step = is_inv ? inv_step[LOGN-1 - r2_stage] : fwd_step[r2_stage];
    wire [LOGN-2:0] r4_idx = r2_stage >> 1;

    // R4 addressing
    wire [MEM_AW-1:0] r4_sub = stride >> 1;
    wire [MEM_AW-1:0] r4_pair = stride;
    wire [MEM_AW-1:0] r4_group_stride = r4_pair << 1;
    wire [MEM_AW-1:0] r4_gbase = group_base;
    wire [MEM_AW-1:0] r4_a0 = r4_gbase + offset;
    wire [MEM_AW-1:0] r4_a1 = r4_a0 + r4_sub;
    wire [MEM_AW-1:0] r4_a2 = r4_a0 + r4_pair;
    wire [MEM_AW-1:0] r4_a3 = r4_a2 + r4_sub;
    wire [LOGN:0] r4_fwd_groups;
    assign r4_fwd_groups = 1 << (2 * r4_idx);

    // R2 addressing
    wire [MEM_AW-1:0] r2_gbase = group_base;
    wire [MEM_AW-1:0] r2_a0 = r2_gbase + offset;
    wire [MEM_AW-1:0] r2_a1 = r2_a0 + stride;

    // Keep BRAM ports idle while arithmetic pipelines are draining. This
    // preserves the registered-read schedule and lets Vivado infer EN gating.
    wire active_mem_read =
        (state == S_IDLE) || (state == S_DONE) ||
        ((state == S_TWIST_A) && (sub_phase == 1)) ||
        ((state == S_TWIST_B) && (sub_phase == 2)) ||
        ((state == S_NTT) && is_r4 &&
         (sub_phase >= 2) && (sub_phase <= 5)) ||
        ((state == S_NTT) && !is_r4 &&
         ((sub_phase == 2) || (sub_phase == 3))) ||
        ((state == S_PW_MUL) &&
         ((sub_phase == 1) || (sub_phase == 2))) ||
        ((state == S_POST) && (sub_phase == 2));
    wire mem_read_en = (ENABLE_ACTIVITY_GATING == 0) || active_mem_read;

    // Registered-read memory model used for BRAM inference.
    always @(posedge clk) begin
        if (mem_we_a)
            mem_array[mem_waddr] <= mem_wdata;
        if (mem_read_en) begin
            if ((state == S_IDLE) || (state == S_DONE))
                mem_rdata_sync <= mem_array[host_phys_addr];
            else
                mem_rdata_sync <= mem_array[mem_raddr];
        end
    end

    // ── Main FSM ──
    // Synchronous reset keeps BRAM address/control registers on timed paths and
    // avoids asynchronous-control corruption warnings on inferred RAM ports.
    always @(posedge clk) begin
        if (!rst_n) begin
            state <= S_IDLE;
            bf_valid <= 0; bf_mode <= 0; bf_a <= 0; bf_b <= 0; bf_w <= 0;
            r2_stage <= 0; stride <= 0; group <= 0; offset <= 0;
            group_limit <= 0; offset_limit <= 0;
            base_addr <= 0; group_base <= 0; loop_cnt <= 0; sub_phase <= 0;
            ntt_inverse <= 0;
            tw_init <= 0; tw_advance <= 0;
            tw_base_first <= 0; tw_base_step <= 0;
            stage_init_pending <= 0;
            mem_we_a <= 0; mem_waddr <= 0; mem_wdata <= 0;
            mem_raddr <= 0;
            r4_d0 <= 0; r4_d1 <= 0; r4_d2 <= 0; r4_d3 <= 0;
            r4_W1 <= 0; r4_W2 <= 0; r4_W3 <= 0;
            r4_W1_next <= 0; r4_W2_next <= 0; r4_W3_next <= 0;
            r4_bf_launched <= 0; r4_bf_idx <= 0;
            sm_valid <= 0; sm_a <= 0; sm_b <= 0;
        end else begin
            mem_we_a <= 0;
            bf_valid <= 0;
            tw_advance <= 0;  // auto-clear: single-cycle pulse

            case (state)

                S_IDLE: begin
                    tw_init <= 0;
                    mem_raddr <= host_phys_addr;
                    if (host_we && host_addr < 2*N) begin
                        mem_we_a <= 1; mem_waddr <= host_phys_addr; mem_wdata <= host_wdata;
                    end
                    if (start) begin state <= S_INIT; sub_phase <= 0; end
                end

                S_INIT: begin
                    if (sub_phase == 0) begin
                        tw_base_first <= tw_base_R2; tw_base_step <= tw_step_psi;
                        tw_init <= 1; sub_phase <= 1;
                    end else begin
                        tw_init <= 0;
                        state <= S_TWIST_A; loop_cnt <= 0; sub_phase <= 0;
                    end
                end

                // ── TWIST A / B ──
                S_TWIST_A: begin
                    if (sub_phase == 0 && tw_ready) begin
                        mem_raddr <= loop_cnt; sub_phase <= 1;
                    end else if (sub_phase == 1) begin
                        sub_phase <= 2;
                    end else if (sub_phase == 2) begin
                        sm_a <= mem_rdata; sm_b <= tw_data;
                        sm_valid <= 1; tw_advance <= (loop_cnt < N-1); sub_phase <= 3;
                    end else if (sub_phase == 3) begin sm_valid <= 0; sub_phase <= 4; end
                    else if (sub_phase == 4 && sm_valid_out) begin
                        mem_we_a <= 1; mem_waddr <= loop_cnt; mem_wdata <= sm_result;
                        if (loop_cnt == N-1) begin
                            state <= (debug_stop == 3'd1)?S_DONE:S_TWIST_B; loop_cnt <= N;
                            tw_base_first <= tw_base_R2; tw_base_step <= tw_step_psi; tw_init <= 1; sub_phase <= 0;
                        end else begin loop_cnt <= loop_cnt + 1; sub_phase <= 0; end
                    end
                end

                S_TWIST_B: begin
                    if (sub_phase == 0) begin tw_init <= 0; sub_phase <= 1; end
                    else if (sub_phase == 1 && tw_ready) begin
                        mem_raddr <= loop_cnt; sub_phase <= 2;
                    end else if (sub_phase == 2) begin
                        sub_phase <= 3;
                    end else if (sub_phase == 3) begin
                        sm_a <= mem_rdata; sm_b <= tw_data;
                        sm_valid <= 1; tw_advance <= (loop_cnt < 2*N-1); sub_phase <= 4;
                    end else if (sub_phase == 4) begin sm_valid <= 0; sub_phase <= 5; end
                    else if (sub_phase == 5 && sm_valid_out) begin
                        mem_we_a <= 1; mem_waddr <= loop_cnt; mem_wdata <= sm_result;
                        if (loop_cnt == 2*N-1) begin
                            if (debug_stop == 3'd2) state <= S_DONE;
                            else begin
                                state <= S_NTT; base_addr <= 0; group_base <= 0; r2_stage <= 0;
                                ntt_inverse <= 0;
                                stride <= N >> 1; group <= 0; offset <= 0;
                                group_limit <= 1;
                                offset_limit <= (ENABLE_R24_FORWARD != 0) ?
                                                (N >> 2) : (N >> 1);
                                tw_base_first <= tw_base_R; tw_base_step <= fwd_step[0];
                                tw_init <= 0; stage_init_pending <= 1; sub_phase <= 0;
                            end
                        end else begin loop_cnt <= loop_cnt + 1; sub_phase <= 1; end
                    end
                end

                // ══════════════════════════════════════════════
                // S_NTT — Layer-Merged Mixed R2/4
                // ==============================================
                // sub_phase map:
                //   0,24-25: stage/group TFG init handshake
                //   20:      W2_0 computation wait
                //   1-9:     registered BRAM reads for d0..d3
                //   10-15:   four radix-2 butterflies for the merged R2/4 stage
                //   16-18:   W2/W3 advancement (if another offset follows)
                //   19,21-23: write 4 results + loop transfer
                // ══════════════════════════════════════════════
                S_NTT: begin
                    // Stage done?
                    if (r2_stage >= LOGN && !r4_bf_launched) begin
                        if (is_inv) begin
                            state <= (debug_stop == 3'd6)?S_DONE:S_POST;
                            loop_cnt <= 0; sub_phase <= 0;
                            tw_base_first <= tw_n_inv; tw_base_step <= tw_step_psi_inv; tw_init <= 1;
                        end else if (base_addr == 0) begin
                            state <= (debug_stop == 3'd3)?S_DONE:S_NTT;
                            base_addr <= N; group_base <= N; r2_stage <= 0;
                            ntt_inverse <= 0;
                            stride <= N >> 1; group <= 0; offset <= 0;
                            group_limit <= 1;
                            offset_limit <= (ENABLE_R24_FORWARD != 0) ?
                                            (N >> 2) : (N >> 1);
                            tw_base_first <= tw_base_R; tw_base_step <= fwd_step[0];
                            tw_init <= 0; stage_init_pending <= 1; sub_phase <= 0;
                        end else begin
                            state <= (debug_stop == 3'd4)?S_DONE:S_PW_MUL;
                            loop_cnt <= 0; sub_phase <= 0;
                        end
                    end

                    // ── W2_0 wait (must be before stage_init_pending check) ──
                    else if (sub_phase == 20) begin
                        sm_valid <= 0;
                        if (sm_valid_out) begin
                            r4_W2 <= sm_result;
                            stage_init_pending <= 0;
                            sub_phase <= 1;
                        end
                    end

                    // ── Stage/Group init ──
                    else if (stage_init_pending && !r4_bf_launched) begin
                        if (sub_phase == 0) begin
                            tw_base_first <= tw_base_R;
                            tw_base_step <= cur_step;
                            tw_init <= 1;
                            sub_phase <= 24;
                        end else if (sub_phase == 24) begin
                            tw_init <= 0;
                            sub_phase <= 25;
                        end else if (sub_phase == 25 && tw_ready) begin
                            if (is_r4) begin
                                r4_W1 <= tw_data;  r4_W3 <= tw_data;
                                sm_valid <= 1; sm_a <= tw_data; sm_b <= r4_w2_init[r4_idx];
                                sub_phase <= 20;
                            end else begin
                                stage_init_pending <= 0;
                                sub_phase <= 1;
                            end
                        end
                    end

                    // ═══════════════════════════════════════
                    // R4 MACRO-STAGE
                    // ═══════════════════════════════════════
                    else if (is_r4) begin
                        case (sub_phase)
                            // Read 4 elements through the registered BRAM read port.
                            // Addresses are issued back-to-back; data is captured one cycle later.
                            1: begin mem_raddr <= r4_a0; sub_phase <= 2; end
                            2: begin mem_raddr <= r4_a1; sub_phase <= 3; end
                            3: begin r4_d0 <= mem_rdata; mem_raddr <= r4_a2; sub_phase <= 4; end
                            4: begin
                                r4_d1 <= mem_rdata; mem_raddr <= r4_a3;
                                if (offset + 1 < offset_limit) tw_advance <= 1;
                                sub_phase <= 5;
                            end
                            5: begin r4_d2 <= mem_rdata; sub_phase <= 6; end
                            6: begin r4_d3 <= mem_rdata; sub_phase <= 10; end

                            // Sub-stage 1: launch the two independent butterflies back-to-back.
                            10: begin
                                bf_a <= r4_d0; bf_b <= r4_d2; bf_w <= r4_W1;
                                bf_mode <= is_inv; bf_valid <= 1;
                                r4_bf_launched <= 1; r4_bf_idx <= 0;
                                sub_phase <= 11;
                            end
                            11: begin
                                bf_a <= r4_d1; bf_b <= r4_d3; bf_w <= r4_W2;
                                bf_mode <= is_inv; bf_valid <= 1;
                                r4_bf_idx <= 1; sub_phase <= 12;
                            end
                            12: if (bf_valid_out) begin
                                r4_d0 <= bf_res_a; r4_d2 <= bf_res_b;
                                sub_phase <= 13;
                            end
                            13: if (bf_valid_out) begin
                                r4_d1 <= bf_res_a; r4_d3 <= bf_res_b;
                                sub_phase <= 14;
                            end

                            // Sub-stage 2: results from sub-stage 1 are ready; again launch back-to-back.
                            14: begin
                                bf_a <= r4_d0; bf_b <= r4_d1; bf_w <= r4_W3;
                                bf_mode <= is_inv; bf_valid <= 1;
                                r4_bf_idx <= 0; sub_phase <= 15;
                            end
                            15: begin
                                bf_a <= r4_d2; bf_b <= r4_d3; bf_w <= r4_W3;
                                bf_mode <= is_inv; bf_valid <= 1;
                                r4_bf_idx <= 1; sub_phase <= 26;
                            end
                            26: if (bf_valid_out) begin
                                r4_d0 <= bf_res_a; r4_d1 <= bf_res_b;
                                sub_phase <= 27;
                            end
                            27: if (bf_valid_out) begin
                                r4_d2 <= bf_res_a; r4_d3 <= bf_res_b;
                                r4_bf_launched <= 0;
                                if (offset + 1 < offset_limit) sub_phase <= 16;
                                else sub_phase <= 19;
                            end

                            // Advance W2/W3 through the existing fully-pipelined
                            // multiplier in consecutive cycles. Results return
                            // in launch order, so no extra multiplier is needed.
                            16: begin
                                sm_valid <= 1; sm_a <= r4_W2; sm_b <= fwd_step[r4_idx * 2];
                                sub_phase <= 17;
                            end
                            17: begin
                                sm_valid <= 1; sm_a <= r4_W3; sm_b <= r4_step2[r4_idx];
                                sub_phase <= 18;
                            end
                            18: begin
                                sm_valid <= 0;
                                if (sm_valid_out) begin
                                    r4_W2_next <= sm_result;
                                    sub_phase <= 28;
                                end
                            end
                            28: begin
                                sm_valid <= 0;
                                if (sm_valid_out) begin
                                    r4_W3_next <= sm_result;
                                    sub_phase <= 19;
                                end
                            end

                            // Write 4 results
                            19: begin
                                mem_we_a <= 1; mem_waddr <= r4_a0; mem_wdata <= r4_d0;
                                if (tw_ready) r4_W1_next <= tw_data;
                                sub_phase <= 21;
                            end
                            21: begin mem_we_a <= 1; mem_waddr <= r4_a1; mem_wdata <= r4_d1; sub_phase <= 22; end
                            22: begin mem_we_a <= 1; mem_waddr <= r4_a2; mem_wdata <= r4_d2; sub_phase <= 23; end
                            23: begin
                                mem_we_a <= 1; mem_waddr <= r4_a3; mem_wdata <= r4_d3;
                                if (offset + 1 < offset_limit) begin
                                    r4_W1 <= r4_W1_next;
                                    r4_W2 <= r4_W2_next;
                                    r4_W3 <= r4_W3_next;
                                    offset <= offset + 1; sub_phase <= 1;
                                end else begin
                                    offset <= 0;
                                    if (group + 1 < group_limit) begin
                                        group <= group + 1;
                                        group_base <= group_base + r4_group_stride;
                                        stage_init_pending <= 1; sub_phase <= 0;
                                    end else begin
                                        group <= 0; group_base <= base_addr; stride <= stride >> 2;
                                        group_limit <= group_limit << 2; offset_limit <= offset_limit >> 2;
                                        r2_stage <= r2_stage + 2; stage_init_pending <= 1; sub_phase <= 0;
                                    end
                                end
                            end
                            default: sub_phase <= 0;
                        endcase
                    end

                    // ═══════════════════════════════════════
                    // TRAILING R2 (or Inverse pure R2)
                    // ═══════════════════════════════════════
                    else begin
                        case (sub_phase)
                            1: begin mem_raddr <= r2_a0; sub_phase <= 2; end
                            2: begin mem_raddr <= r2_a1; sub_phase <= 3; end
                            3: begin r4_d0 <= mem_rdata; sub_phase <= 4; end
                            4: begin
                                bf_a <= r4_d0; bf_b <= mem_rdata; bf_w <= tw_data;
                                bf_mode <= is_inv; bf_valid <= 1;
                                tw_advance <= (offset+1 < offset_limit);
                                r4_bf_launched <= 1; sub_phase <= 6;
                            end
                            6: if (bf_valid_out) begin
                                r4_d0 <= bf_res_a; r4_d1 <= bf_res_b;
                                r4_bf_launched <= 0; sub_phase <= 7;
                            end
                            7: begin mem_we_a <= 1; mem_waddr <= r2_a0; mem_wdata <= r4_d0; sub_phase <= 8; end
                            8: begin
                                mem_we_a <= 1; mem_waddr <= r2_a1; mem_wdata <= r4_d1;
                                if (offset+1 < offset_limit) begin
                                    offset <= offset+1; sub_phase <= 1;
                                end else begin
                                    offset <= 0;
                                    if (group+1 < group_limit) begin
                                        group <= group+1;
                                        group_base <= group_base + (stride << 1);
                                        stage_init_pending <= 1; sub_phase <= 0;
                                    end else begin
                                        group <= 0; group_base <= base_addr;
                                        if (is_inv) begin
                                            stride <= stride << 1;
                                            group_limit <= group_limit >> 1;
                                            offset_limit <= offset_limit << 1;
                                        end else begin
                                            stride <= stride >> 1;
                                            group_limit <= group_limit << 1;
                                            offset_limit <= offset_limit >> 1;
                                        end
                                        r2_stage <= r2_stage+1; stage_init_pending <= 1; sub_phase <= 0;
                                    end
                                end
                            end
                            default: sub_phase <= 0;
                        endcase
                    end
                end

                // ── PW_MUL ──
                S_PW_MUL: begin
                    if (sub_phase == 0) begin mem_raddr <= loop_cnt; sub_phase <= 1; end
                    else if (sub_phase == 1) begin mem_raddr <= N+loop_cnt; sub_phase <= 2; end
                    else if (sub_phase == 2) begin
                        sm_a <= mem_rdata; sub_phase <= 3;
                    end else if (sub_phase == 3) begin
                        sm_b <= mem_rdata; sm_valid <= 1; sub_phase <= 5;
                    end else if (sub_phase == 5) begin sm_valid <= 0; sub_phase <= 6; end
                    else if (sub_phase == 6 && sm_valid_out) begin
                        // A_hat is dead after this coefficient is consumed, so
                        // reuse buffer A for the pointwise product.
                        mem_we_a <= 1; mem_waddr <= RESULT_BASE + loop_cnt; mem_wdata <= sm_result;
                        if (loop_cnt == N-1) begin
                            state <= (debug_stop == 3'd5)?S_DONE:S_NTT;
                            base_addr <= RESULT_BASE; group_base <= RESULT_BASE;
                            r2_stage <= 0; stride <= 1;
                            ntt_inverse <= 1;
                            group <= 0; offset <= 0;
                            group_limit <= N >> 1; offset_limit <= 1;
                            tw_base_first <= tw_base_R; tw_base_step <= inv_step[LOGN-1];
                            tw_init <= 0; stage_init_pending <= 1; sub_phase <= 0;
                        end else begin loop_cnt <= loop_cnt+1; sub_phase <= 0; end
                    end
                end

                // ── POST ──
                S_POST: begin
                    if (sub_phase == 0) begin tw_init <= 0; sub_phase <= 1; end
                    else if (sub_phase == 1 && tw_ready) begin
                        mem_raddr <= RESULT_BASE + loop_cnt; sub_phase <= 2;
                    end else if (sub_phase == 2) begin sub_phase <= 3; end
                    else if (sub_phase == 3) begin
                        sm_a <= mem_rdata; sm_b <= tw_data;
                        sm_valid <= 1; tw_advance <= (loop_cnt < N-1); sub_phase <= 4;
                    end else if (sub_phase == 4) begin sm_valid <= 0; sub_phase <= 5; end
                    else if (sub_phase == 5 && sm_valid_out) begin
                        mem_we_a <= 1; mem_waddr <= RESULT_BASE + loop_cnt; mem_wdata <= sm_result;
                        if (loop_cnt == N-1) begin state <= S_DONE; sub_phase <= 0; end
                        else begin loop_cnt <= loop_cnt+1; sub_phase <= 1; end
                    end
                end

                S_DONE: begin
                    mem_raddr <= host_phys_addr;
                    if (host_we && host_addr < 2*N) begin
                        mem_we_a <= 1; mem_waddr <= host_phys_addr; mem_wdata <= host_wdata;
                    end
                    if (start) begin state <= S_INIT; sub_phase <= 0; end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // ── Step load ──
    always @(posedge clk) begin
        if (step_we) begin
            if (step_addr < LOGN)
                fwd_step[step_addr] <= step_wdata;
            else if (step_addr < 2*LOGN)
                inv_step[step_addr - LOGN] <= step_wdata;
            else if (step_addr < 2*LOGN + N_R4)
                r4_w2_init[step_addr - 2*LOGN] <= step_wdata;
            else if (step_addr < 2*LOGN + 2*N_R4)
                r4_step2[step_addr - 2*LOGN - N_R4] <= step_wdata;
        end
    end

`ifndef SYNTHESIS
    // Simulation-time safety properties for the phase-shared Montgomery path
    // and the 2N coefficient-memory binding. These checks are excluded from
    // synthesis and therefore do not change the implementation results.
    reg [SHARED_MONT_LATENCY-1:0] assert_shared_valid_pipe;
    reg assert_done_seen;
    integer assert_shared_requests;
    integer assert_shared_outputs;
    integer assert_memory_writes;
    integer assert_pointwise_overwrites;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            assert_shared_valid_pipe <= 0;
            assert_done_seen <= 0;
            assert_shared_requests <= 0;
            assert_shared_outputs <= 0;
            assert_memory_writes <= 0;
            assert_pointwise_overwrites <= 0;
        end else begin
            assert_shared_valid_pipe <= {
                assert_shared_valid_pipe[SHARED_MONT_LATENCY-2:0],
                shared_mm_valid
            };

            if ((bf_mm_valid === 1'b1) && (sm_valid === 1'b1))
                $fatal(1, "E7 shared-MM request collision: butterfly and standalone requests overlap");

            if ((bf_mm_valid === 1'b1) && (state != S_NTT))
                $fatal(1, "E7 butterfly multiplier request outside the NTT phase");

            if ((sm_valid === 1'b1) &&
                !((state == S_TWIST_A) || (state == S_TWIST_B) ||
                  (state == S_NTT) || (state == S_PW_MUL) ||
                  (state == S_POST)))
                $fatal(1, "E7 standalone multiplier request outside an allowed phase");

            if ((shared_mm_valid_out === 1'b1) &&
                (assert_shared_valid_pipe[SHARED_MONT_LATENCY-1] !== 1'b1))
                $fatal(1, "E7 shared-MM produced an output without a matching request");

            if ((shared_mm_valid_out === 1'b1) &&
                ((bf_mm_valid_out + sm_valid_out + tfg_mm_valid_out) != 1))
                $fatal(1, "E7 shared-MM result must have exactly one owner");

            if ((shared_mm_valid_out === 1'b1) &&
                (bf_mm_valid_out !== shared_owner_out))
                $fatal(1, "E7 shared-MM owner tag and butterfly result route disagree");

            if ((shared_mm_valid_out === 1'b1) &&
                (sm_valid_out !== (!shared_owner_out && !shared_tfg_owner_out)))
                $fatal(1, "E7 shared-MM owner tag and standalone result route disagree");

            if ((shared_mm_valid_out === 1'b1) &&
                (tfg_mm_valid_out !== shared_tfg_owner_out))
                $fatal(1, "E7 shared-MM owner tag and TFG result route disagree");

            if ((mem_we_a === 1'b1) && (mem_waddr >= MEM_SIZE))
                $fatal(1, "E7 physical coefficient-memory write exceeds the 2N allocation");

            if ((ENABLE_2N_STORAGE != 0) && (state == S_PW_MUL) &&
                (sub_phase == 6) && (sm_valid_out === 1'b1) &&
                (loop_cnt >= N))
                $fatal(1, "E7 pointwise product did not overwrite the dead A_hat slot");

            if ((state == S_POST) && (sub_phase == 5) &&
                (sm_valid_out === 1'b1) &&
                ((RESULT_BASE + loop_cnt) >= MEM_SIZE))
                $fatal(1, "E7 post-scale write escaped the in-place output buffer");

            if (shared_mm_valid === 1'b1)
                assert_shared_requests <= assert_shared_requests + 1;
            if (shared_mm_valid_out === 1'b1)
                assert_shared_outputs <= assert_shared_outputs + 1;
            if (mem_we_a === 1'b1)
                assert_memory_writes <= assert_memory_writes + 1;
            if ((state == S_PW_MUL) && (sub_phase == 6) &&
                (sm_valid_out === 1'b1))
                assert_pointwise_overwrites <= assert_pointwise_overwrites + 1;

            if (state != S_DONE)
                assert_done_seen <= 0;
            else if (!assert_done_seen) begin
                assert_done_seen <= 1;
                if (assert_shared_requests != assert_shared_outputs)
                    $fatal(1, "E7 shared-MM request/output count mismatch at completion");
                if (assert_pointwise_overwrites != N)
                    $fatal(1, "E7 pointwise phase must overwrite exactly N A_hat slots");
                $display("E7_ASSERTIONS_PASS REQUESTS=%0d OUTPUTS=%0d MEM_WRITES=%0d PW_OVERWRITES=%0d",
                         assert_shared_requests, assert_shared_outputs,
                         assert_memory_writes, assert_pointwise_overwrites);
            end
        end
    end
`endif

`ifdef FORMAL
    always @(posedge clk) if (rst_n) begin
        if (mem_we_a)
            assert(mem_waddr < MEM_SIZE);
        if ((state == S_PW_MUL) && mem_we_a)
            assert(mem_waddr < N);
        if ((state == S_POST) && mem_we_a)
            assert(mem_waddr < N);
        if (shared_mm_valid_out)
            assert((bf_mm_valid_out + sm_valid_out + tfg_mm_valid_out) == 1);
        if (tfg_mm_valid && !tfg_mm_ready)
            assert(!shared_mm_select_tfg);
    end
`endif

endmodule
