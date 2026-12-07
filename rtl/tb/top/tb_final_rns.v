`timescale 1ns / 1ps
module tb_final_rns;
    parameter N = 16, W = 16, L = 4, P = 3;
    localparam C = 9 + 2*L + 2*(L/2);
    localparam CW = $clog2(C);
    localparam PW = (P < 4) ? 2 : $clog2(P+1);
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst_n = 0, start = 0;
    reg [PW-1:0] active_primes = 0;
    wire busy, done;
    reg op_we = 0, op_component = 0, cfg_we = 0;
    reg [PW-1:0] op_prime_idx = 0, cfg_prime = 0, rd_prime_idx = 0;
    reg [L-1:0] op_coeff_idx = 0, rd_coeff_idx = 0;
    reg [CW-1:0] cfg_addr = 0;
    reg [W-1:0] op_wdata = 0, cfg_wdata = 0;
    wire [W-1:0] rd_data;
    reg [W-1:0] config_words [0:P*C-1];
    reg [W-1:0] a [0:P*N-1], b [0:P*N-1], expected [0:P*N-1];
    integer p, i;

    rns_polymul_top #(.N(N), .WIDTH(W), .LOGN(L), .NUM_PRIMES(P)) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .active_primes(active_primes),
        .busy(busy), .done(done), .debug_state(),
        .op_we(op_we), .op_prime_idx(op_prime_idx), .op_component(op_component),
        .op_coeff_idx(op_coeff_idx), .op_wdata(op_wdata),
        .cfg_we(cfg_we), .cfg_prime(cfg_prime), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .rd_prime_idx(rd_prime_idx), .rd_coeff_idx(rd_coeff_idx), .rd_data(rd_data)
    );

    task run_and_check(input integer count);
        integer prime, coeff;
        begin
            @(negedge clk); active_primes = count; start = 1;
            @(negedge clk); start = 0;
            wait (busy);
            @(negedge clk); active_primes = 0;
            wait (done);
            for (prime = 0; prime < count; prime = prime + 1) begin
                for (coeff = 0; coeff < N; coeff = coeff + 1) begin
                    @(negedge clk); rd_prime_idx = prime; rd_coeff_idx = coeff;
                    repeat (2) @(negedge clk);
                    if (rd_data !== expected[prime*N + coeff])
                        $fatal(1, "prime %0d coefficient %0d got %h expected %h",
                               prime, coeff, rd_data, expected[prime*N + coeff]);
                end
            end
            $display("PASS N=%0d WIDTH=%0d primes=%0d coefficients=%0d", N, W, count, N*count);
        end
    endtask

    initial begin
        $readmemh("config.hex", config_words);
        $readmemh("a.hex", a);
        $readmemh("b.hex", b);
        $readmemh("expected.hex", expected);
        repeat (4) @(negedge clk);
        rst_n = 1;
        for (p = 0; p < P; p = p + 1) begin
            for (i = 0; i < C; i = i + 1) begin
                @(negedge clk); cfg_we = 1; cfg_prime = p;
                cfg_addr = i; cfg_wdata = config_words[p*C+i];
            end
            @(negedge clk); cfg_we = 0;
            for (i = 0; i < N; i = i + 1) begin
                @(negedge clk); op_we = 1; op_prime_idx = p;
                op_coeff_idx = i; op_component = 0; op_wdata = a[p*N+i];
                @(negedge clk); op_component = 1; op_wdata = b[p*N+i];
            end
            @(negedge clk); op_we = 0;
        end
        run_and_check(P);
        if (N <= 64) run_and_check(1);
        $finish;
    end

    initial begin
        repeat (P * N * 4096) @(posedge clk);
        $fatal(1, "RNS simulation timeout");
    end
endmodule
