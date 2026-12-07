`timescale 1ns / 1ps
// =============================================================================
// RNS Polynomial Multiplier Top — Unified module integrating:
//   1. Online Montgomery-domain twiddle factor generation
//   2. Mixed radix-2/4 forward schedule and two in-place coefficient buffers
//   3. Runtime-configurable RNS (per-prime parameter registers, serial execution)
//
// For each active RNS prime, performs:
//   c = a * b mod (X^N + 1, Q)
//
// The user loads operand polynomials (A, B) and per-prime configuration via
// the host interface.  At start, the FSM serially processes each prime by:
//   load A → load B → load NTT steps → run NTT → stream results to result BRAM.
//
// Parameters:
//   N     = polynomial degree (power of 2)
//   WIDTH = data bit-width
//   LOGN  = log2(N)
//   NUM_PRIMES = maximum RNS chain length (compile-time)
//   PRIME_IDX_WIDTH = ceil(log2(NUM_PRIMES+1)), auto-computed
//   CFG_AW = address width for per-prime configuration
// =============================================================================

module rns_polymul_top #(
    parameter N = 8192,
    parameter WIDTH = 64,
    parameter LOGN = 13,
    parameter NUM_PRIMES = 3,
    parameter PRIME_IDX_WIDTH = (NUM_PRIMES < 4) ? 2 : $clog2(NUM_PRIMES+1),
    parameter CFG_AW = $clog2(9 + 2*LOGN + 2*(LOGN/2))
) (
    input  wire                        clk,
    input  wire                        rst_n,

    // ── Control ──
    input  wire                        start,
    input  wire [PRIME_IDX_WIDTH-1:0]  active_primes,   // 1 .. NUM_PRIMES
    output wire                        busy,
    output wire                        done,
    output wire [3:0]                  debug_state,

    // ── Operand load interface (component: 0=A, 1=B) ──
    input  wire                        op_we,
    input  wire [PRIME_IDX_WIDTH-1:0]  op_prime_idx,
    input  wire                        op_component,    // 0 = A, 1 = B
    input  wire [LOGN-1:0]             op_coeff_idx,
    input  wire [WIDTH-1:0]            op_wdata,

    // ── Per-prime parameter configuration ──
    // Address map:
    //   0: Q, 1: MU, 2: R^2, 3: R, 4: psi, 5: psi_inv,
    //   6: omega, 7: omega_inv, 8: N_inv,
    //   9 .. 9+LOGN-1: forward stage steps,
    //   9+LOGN .. 9+2*LOGN-1: inverse stage steps,
    //   9+2*LOGN .. 9+2*LOGN+LOGN/2-1: R4 W2 initial values,
    //   9+2*LOGN+LOGN/2 .. 9+2*LOGN+2*(LOGN/2)-1: R4 W3 steps.
    input  wire                        cfg_we,
    input  wire [PRIME_IDX_WIDTH-1:0]  cfg_prime,
    input  wire [CFG_AW-1:0]           cfg_addr,
    input  wire [WIDTH-1:0]            cfg_wdata,

    // ── Result read interface ──
    input  wire [PRIME_IDX_WIDTH-1:0]  rd_prime_idx,
    input  wire [LOGN-1:0]             rd_coeff_idx,
    output wire [WIDTH-1:0]            rd_data
);

    // =========================================================================
    // Local parameters
    // =========================================================================
    localparam STEP_COUNT = 2*LOGN + 2*(LOGN/2);
    localparam MEM_AW   = LOGN + 2;        // NTT engine host address width
    localparam OP_SIZE  = NUM_PRIMES * 2 * N;
    localparam RESULT_SIZE = NUM_PRIMES * N;
    localparam RESULT_AW   = LOGN + PRIME_IDX_WIDTH;

    // =========================================================================
    // State machine
    // =========================================================================
    localparam S_IDLE       = 4'd0;
    localparam S_LOAD_A     = 4'd1;
    localparam S_LOAD_B     = 4'd2;
    localparam S_LOAD_STEP  = 4'd3;
    localparam S_START_NTT  = 4'd4;
    localparam S_WAIT_NTT   = 4'd5;
    localparam S_READ_RES   = 4'd6;
    localparam S_PRIME_DONE = 4'd7;
    localparam S_DONE       = 4'd8;
    localparam S_RESET_CORE = 4'd9;

    reg [3:0] state;
    reg       done_r;
    reg [PRIME_IDX_WIDTH-1:0] cur_prime;

    assign busy = (state != S_IDLE && state != S_DONE);
    assign done = done_r;
    assign debug_state = state;

    // =========================================================================
    // Operand memory — behavioral BRAM (synthesises to Block RAM via attribute)
    // =========================================================================
    (* ram_style = "block" *) reg [WIDTH-1:0] op_mem [0:OP_SIZE-1];

    function integer op_addr;
        input [PRIME_IDX_WIDTH-1:0] p;
        input                       comp;  // 0=A, 1=B
        input [LOGN-1:0]            idx;
        begin
            op_addr = (((p * 2) + comp) * N) + idx;
        end
    endfunction

    wire config_allowed = (state == S_IDLE || state == S_DONE);

    always @(posedge clk) begin
        if (op_we && config_allowed && op_prime_idx < NUM_PRIMES)
            op_mem[op_addr(op_prime_idx, op_component, op_coeff_idx)] <= op_wdata;
    end

    // =========================================================================
    // Per-prime configuration register files
    // =========================================================================
    reg [WIDTH-1:0] cfg_Q         [0:NUM_PRIMES-1];
    reg [WIDTH-1:0] cfg_MU        [0:NUM_PRIMES-1];
    reg [WIDTH-1:0] cfg_R2        [0:NUM_PRIMES-1];
    reg [WIDTH-1:0] cfg_R         [0:NUM_PRIMES-1];
    reg [WIDTH-1:0] cfg_psi       [0:NUM_PRIMES-1];   // psi * R mod Q (step for twist)
    reg [WIDTH-1:0] cfg_psi_inv   [0:NUM_PRIMES-1];   // psi^{-1} * R mod Q
    reg [WIDTH-1:0] cfg_omega     [0:NUM_PRIMES-1];   // (kept for interface compatibility)
    reg [WIDTH-1:0] cfg_omega_inv [0:NUM_PRIMES-1];   // (kept for interface compatibility)
    reg [WIDTH-1:0] cfg_N_inv     [0:NUM_PRIMES-1];   // N^{-1} mod Q (plain)
    reg [WIDTH-1:0] cfg_step      [0:NUM_PRIMES-1][0:STEP_COUNT-1];

    always @(posedge clk) begin
        if (cfg_we && config_allowed && cfg_prime < NUM_PRIMES) begin
            case (cfg_addr)
                0: cfg_Q[cfg_prime]         <= cfg_wdata;
                1: cfg_MU[cfg_prime]        <= cfg_wdata;
                2: cfg_R2[cfg_prime]        <= cfg_wdata;
                3: cfg_R[cfg_prime]         <= cfg_wdata;
                4: cfg_psi[cfg_prime]       <= cfg_wdata;
                5: cfg_psi_inv[cfg_prime]   <= cfg_wdata;
                6: cfg_omega[cfg_prime]     <= cfg_wdata;
                7: cfg_omega_inv[cfg_prime] <= cfg_wdata;
                8: cfg_N_inv[cfg_prime]     <= cfg_wdata;
                default: begin
                    if (cfg_addr < 9 + STEP_COUNT)
                        cfg_step[cfg_prime][cfg_addr - 9] <= cfg_wdata;
                end
            endcase
        end
    end

    // =========================================================================
    // NTT engine — final TFG + mixed R2/4 + 2N architecture
    // =========================================================================
    reg              ntt_start;
    reg              ntt_reset_n;
    wire             ntt_done;
    wire             ntt_busy;
    reg              ntt_seen_busy;

    reg  [MEM_AW-1:0] ntt_host_addr;
    reg  [WIDTH-1:0]  ntt_host_wdata;
    reg               ntt_host_we;
    wire [WIDTH-1:0]  ntt_host_rdata;

    reg  [LOGN:0]     ntt_step_addr;
    reg  [WIDTH-1:0]  ntt_step_wdata;
    reg               ntt_step_we;

    mont_ntt_top_tfg_r24 #(
        .N(N), .WIDTH(WIDTH), .LOGN(LOGN),
        .ENABLE_2N_STORAGE(1), .ENABLE_ACTIVITY_GATING(1),
        .ENABLE_MM_SHARING(1), .ENABLE_R24_FORWARD(1),
        .USE_STORED_TWIDDLE(0), .SHARE_TFG_MM(1)
    ) u_ntt (
        .clk              (clk),
        .rst_n            (ntt_reset_n),
        .start            (ntt_start),
        .done             (ntt_done),
        .busy             (ntt_busy),
        .debug_phase      (),
        .host_addr        (ntt_host_addr),
        .host_wdata       (ntt_host_wdata),
        .host_we          (ntt_host_we),
        .host_rdata       (ntt_host_rdata),
        .param_Q          (cfg_Q[cur_prime]),
        .param_MU         (cfg_MU[cur_prime]),
        .debug_stop       (3'd0),
        .tw_base_R2       (cfg_R2[cur_prime]),
        .tw_base_R        (cfg_R[cur_prime]),
        .tw_step_psi      (cfg_psi[cur_prime]),
        .tw_step_psi_inv  (cfg_psi_inv[cur_prime]),
        .tw_step_omega    (cfg_omega[cur_prime]),
        .tw_step_omega_inv(cfg_omega_inv[cur_prime]),
        .tw_n_inv         (cfg_N_inv[cur_prime]),
        .step_addr        (ntt_step_addr),
        .step_wdata       (ntt_step_wdata),
        .step_we          (ntt_step_we)
    );

    // =========================================================================
    // Result memory — behavioral Block RAM with 1-cycle read latency
    // =========================================================================
    reg               res_we;
    reg  [RESULT_AW-1:0] res_waddr;
    reg  [WIDTH-1:0]  res_wdata;
    (* ram_style = "block" *) reg [WIDTH-1:0] res_mem [0:RESULT_SIZE-1];
    reg [WIDTH-1:0] rd_data_r;
    reg [WIDTH-1:0] res_rd_data;

    // Initialize to 0 for simulation
    integer _res_init_i;
    initial begin
        for (_res_init_i = 0; _res_init_i < RESULT_SIZE; _res_init_i = _res_init_i + 1)
            res_mem[_res_init_i] = 0;
    end

    wire [RESULT_AW-1:0] res_rd_addr;
    assign res_rd_addr = (rd_prime_idx << LOGN) + rd_coeff_idx;

    // Synchronous result BRAM access for BRAM inference
    always @(posedge clk) begin
        if (res_we) res_mem[res_waddr] <= res_wdata;
        res_rd_data <= res_mem[res_rd_addr];
    end
    assign rd_data = res_rd_data;

    // =========================================================================
    // FSM registers
    // =========================================================================
    reg [PRIME_IDX_WIDTH-1:0] prime_count;
    reg [LOGN-1:0]            loop_idx;
    reg [LOGN:0]              step_idx;
    reg [3:0]                 sub_phase;

    // =========================================================================
    // Main control FSM
    // =========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_IDLE;
            done_r        <= 0;
            cur_prime     <= 0;
            prime_count   <= 0;
            loop_idx      <= 0;
            step_idx      <= 0;
            sub_phase     <= 0;
            ntt_start     <= 0;
            ntt_reset_n   <= 0;
            ntt_seen_busy <= 0;
            ntt_host_addr <= 0;
            ntt_host_wdata <= 0;
            ntt_host_we   <= 0;
            ntt_step_addr <= 0;
            ntt_step_wdata <= 0;
            ntt_step_we   <= 0;
            res_we        <= 0;
            res_waddr     <= 0;
            res_wdata     <= 0;
        end else begin
            // ── defaults ──
            ntt_reset_n   <= 1;
            ntt_start     <= 0;
            ntt_host_we   <= 0;
            ntt_step_we   <= 0;
            res_we        <= 0;

            case (state)

                // =============================================================
                // S_IDLE — wait for start
                // =============================================================
                S_IDLE: begin
                    done_r <= 0;
                    if (start) begin
                        // Clamp active_primes and check for no-work
                        if (active_primes == 0 || active_primes > NUM_PRIMES) begin
                            state <= S_DONE;
                        end else begin
                            cur_prime <= 0;
                            prime_count <= active_primes;
                            loop_idx  <= 0;
                            ntt_reset_n <= 0;
                            state     <= S_RESET_CORE;
                        end
                    end
                end

                // =============================================================
                // Release the core reset before loading the next residue.
                S_RESET_CORE: state <= S_LOAD_A;

                // =============================================================
                // S_LOAD_A — copy A[p] from op_mem to NTT engine mem[0..N-1]
                // =============================================================
                S_LOAD_A: begin
                    ntt_host_addr  <= loop_idx;
                    ntt_host_wdata <= op_mem[op_addr(cur_prime, 1'b0, loop_idx)];
                    ntt_host_we    <= 1;
                    if (loop_idx == N-1) begin
                        loop_idx  <= 0;
                        state     <= S_LOAD_B;
                    end else begin
                        loop_idx <= loop_idx + 1;
                    end
                end

                // =============================================================
                // S_LOAD_B — copy B[p] from op_mem to NTT engine mem[N..2N-1]
                // =============================================================
                S_LOAD_B: begin
                    ntt_host_addr  <= N + loop_idx;
                    ntt_host_wdata <= op_mem[op_addr(cur_prime, 1'b1, loop_idx)];
                    ntt_host_we    <= 1;
                    if (loop_idx == N-1) begin
                        loop_idx  <= 0;
                        step_idx  <= 0;
                        state     <= S_LOAD_STEP;
                    end else begin
                        loop_idx <= loop_idx + 1;
                    end
                end

                // =============================================================
                // S_LOAD_STEP — load NTT forward/inverse stage steps
                // =============================================================
                S_LOAD_STEP: begin
                    ntt_step_addr <= step_idx;
                    ntt_step_we   <= 1;
                    ntt_step_wdata <= cfg_step[cur_prime][step_idx];

                    if (step_idx == STEP_COUNT-1) begin
                        step_idx  <= 0;
                        state     <= S_START_NTT;
                    end else begin
                        step_idx <= step_idx + 1;
                    end
                end

                // =============================================================
                // S_START_NTT — pulse ntt_start
                // =============================================================
                S_START_NTT: begin
                    ntt_start     <= 1;
                    ntt_seen_busy <= 0;
                    state         <= S_WAIT_NTT;
                end

                // =============================================================
                // S_WAIT_NTT — wait for NTT engine to finish
                // =============================================================
                S_WAIT_NTT: begin
                    // Phase 1: assert ntt_start until NTT engine sees it.
                    // Phase 2: once NTT is running, wait for ntt_done.
                    // Do NOT re-assert ntt_start after ntt_seen_busy, because
                    // ntt_busy drops to 0 when the core enters S_DONE — re-asserting
                    // start would cause the core to restart and loop forever.
                    if (!ntt_seen_busy) begin
                        if (!ntt_busy)
                            ntt_start <= 1;  // keep asserting until NTT wakes
                        else begin
                            ntt_start     <= 0;
                            ntt_seen_busy <= 1;
                        end
                    end else begin
                        if (ntt_done) begin
                            ntt_host_addr <= 2*N;
                            loop_idx      <= 0;
                            sub_phase     <= 0;
                            state         <= S_READ_RES;
                        end
                    end
                end

                // =============================================================
                // S_READ_RES — stream NTT result to result BRAM
                //
                // Core result pipeline in S_DONE:
                //   Cycle 0: rns sets ntt_host_addr <= X (NBA)
                //   Cycle 0→1: core sees host_addr = X, NBA: mem_raddr <= X
                //   Cycle 1→2: core reads mem_array[X]
                //   Cycle 2→3: ntt_host_rdata = mem_array[X]
                //
                // Total: 3 posedge from rns setting addr to data valid.
                //
                // Simple polling: for each coefficient, set addr, wait 2 cycles,
                // capture on the 3rd.  Uses 3 sub-phases per coefficient.
                // =============================================================
                S_READ_RES: begin
                    case (sub_phase)
                        // sub_0: set read address
                        0: begin
                            ntt_host_addr <= 2*N + loop_idx;
                            sub_phase <= 1;
                        end
                        // sub_1: wait (pipeline fill)
                        1: begin
                            sub_phase <= 2;
                        end
                        // sub_2: wait (pipeline fill)
                        2: begin
                            sub_phase <= 3;
                        end
                        // sub_3: capture valid data
                        3: begin
                            res_we    <= 1;
                            res_waddr <= (cur_prime << LOGN) + loop_idx;
                            res_wdata <= ntt_host_rdata;
                            if (loop_idx == N - 1) begin
                                loop_idx  <= 0;
                                sub_phase <= 0;
                                state     <= S_PRIME_DONE;
                            end else begin
                                loop_idx  <= loop_idx + 1;
                                sub_phase <= 0;
                            end
                        end
                        default: sub_phase <= 0;
                    endcase
                end

                // =============================================================
                // S_PRIME_DONE — advance to next prime or finish
                // =============================================================
                S_PRIME_DONE: begin
                    if (cur_prime + 1 < prime_count) begin
                        cur_prime <= cur_prime + 1;
                        loop_idx  <= 0;
                        ntt_reset_n <= 0;
                        state     <= S_RESET_CORE;
                    end else begin
                        state  <= S_DONE;
                    end
                end

                // =============================================================
                // S_DONE — computation complete
                // =============================================================
                S_DONE: begin
                    done_r <= 1;
                    if (!start)
                        state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
