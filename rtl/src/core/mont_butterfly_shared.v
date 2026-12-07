`timescale 1ns / 1ps
// Butterfly arithmetic shell for a Montgomery multiplier shared by the caller.
module mont_butterfly_shared #(
    parameter WIDTH = 16
) (
    input wire clk, input wire rst_n, input wire valid_in, input wire mode,
    input wire [WIDTH-1:0] a, input wire [WIDTH-1:0] b,
    input wire [WIDTH-1:0] w, input wire [WIDTH-1:0] Q,
    input wire [WIDTH-1:0] MU,
    output wire mm_valid, output wire [WIDTH-1:0] mm_a,
    output wire [WIDTH-1:0] mm_b, output wire [WIDTH-1:0] mm_Q,
    output wire [WIDTH-1:0] mm_MU,
    input wire mm_valid_out, input wire [WIDTH-1:0] mm_result,
    output wire [WIDTH-1:0] res_a, output wire [WIDTH-1:0] res_b,
    output wire valid_out
);
    localparam MONT_LATENCY = (WIDTH == 64) ? 17 : 5;
    reg [WIDTH-1:0] a_r, b_r, w_r, Q_r, MU_r;
    reg [WIDTH-1:0] add_mod_r, sub_mod_r;
    reg mode_r, valid_r0;

    wire [WIDTH:0] add_raw = {1'b0,a}+{1'b0,b};
    wire [WIDTH:0] add_adj = add_raw-{1'b0,Q};
    wire [WIDTH-1:0] add_mod = add_adj[WIDTH] ? add_raw[WIDTH-1:0] : add_adj[WIDTH-1:0];
    wire [WIDTH:0] sub_raw = {1'b0,a}+{1'b0,Q}-{1'b0,b};
    wire [WIDTH:0] sub_adj = sub_raw-{1'b0,Q};
    wire [WIDTH-1:0] sub_mod = sub_adj[WIDTH] ? sub_raw[WIDTH-1:0] : sub_adj[WIDTH-1:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_r<=0; b_r<=0; w_r<=0; Q_r<=0; MU_r<=0;
            add_mod_r<=0; sub_mod_r<=0; mode_r<=0; valid_r0<=0;
        end else begin
            valid_r0<=valid_in;
            if (valid_in) begin
                a_r<=a; b_r<=b; w_r<=w; Q_r<=Q; MU_r<=MU;
                add_mod_r<=add_mod; sub_mod_r<=sub_mod; mode_r<=mode;
            end
        end
    end

    reg [WIDTH-1:0] add_delay [0:MONT_LATENCY-1];
    reg [WIDTH-1:0] orig_a_delay [0:MONT_LATENCY-1];
    reg mode_delay [0:MONT_LATENCY-1];
    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i=0;i<MONT_LATENCY;i=i+1) begin
                add_delay[i]<=0; orig_a_delay[i]<=0; mode_delay[i]<=0;
            end
        end else begin
            add_delay[0]<=add_mod_r; orig_a_delay[0]<=a_r; mode_delay[0]<=mode_r;
            for (i=1;i<MONT_LATENCY;i=i+1) begin
                add_delay[i]<=add_delay[i-1];
                orig_a_delay[i]<=orig_a_delay[i-1];
                mode_delay[i]<=mode_delay[i-1];
            end
        end
    end

    assign mm_valid=valid_r0;
    assign mm_a=mode_r ? b_r : sub_mod_r;
    assign mm_b=w_r; assign mm_Q=Q_r; assign mm_MU=MU_r;
    wire [WIDTH-1:0] aa=orig_a_delay[MONT_LATENCY-1];
    wire [WIDTH:0] da_raw={1'b0,aa}+{1'b0,mm_result};
    wire [WIDTH:0] da_adj=da_raw-{1'b0,Q};
    wire [WIDTH-1:0] da=da_adj[WIDTH] ? da_raw[WIDTH-1:0] : da_adj[WIDTH-1:0];
    wire [WIDTH:0] db_raw={1'b0,aa}+{1'b0,Q}-{1'b0,mm_result};
    wire [WIDTH:0] db_adj=db_raw-{1'b0,Q};
    wire [WIDTH-1:0] db=db_adj[WIDTH] ? db_raw[WIDTH-1:0] : db_adj[WIDTH-1:0];
    reg [WIDTH-1:0] res_a_r,res_b_r; reg valid_out_r;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin res_a_r<=0; res_b_r<=0; valid_out_r<=0; end
        else begin
            valid_out_r<=mm_valid_out;
            if (mm_valid_out) begin
                if (mode_delay[MONT_LATENCY-1]) begin res_a_r<=da; res_b_r<=db; end
                else begin res_a_r<=add_delay[MONT_LATENCY-1]; res_b_r<=mm_result; end
            end
        end
    end
    assign res_a=res_a_r; assign res_b=res_b_r; assign valid_out=valid_out_r;
endmodule
