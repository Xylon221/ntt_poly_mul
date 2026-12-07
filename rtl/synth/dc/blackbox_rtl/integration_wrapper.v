// Fixed default-configuration integration wrapper; RAM remains a black box.
// The DC timing/area reports and SDC apply to the logic block, excluding RAM.
module mont_ntt_top_tfg_r24 (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             start,
    output wire             done,
    output wire             busy,
    output wire [3:0]       debug_phase,

    input  wire [14:0]  host_addr,
    input  wire [63:0] host_wdata,
    input  wire             host_we,
    output wire [63:0] host_rdata,

    input  wire [63:0] param_Q,
    input  wire [63:0] param_MU,
    input  wire [2:0]       debug_stop,

    input  wire [63:0] tw_base_R2,
    input  wire [63:0] tw_base_R,
    input  wire [63:0] tw_step_psi,
    input  wire [63:0] tw_step_psi_inv,
    input  wire [63:0] tw_step_omega,
    input  wire [63:0] tw_step_omega_inv,
    input  wire [63:0] tw_n_inv,

    input  wire [13:0]    step_addr,
    input  wire [63:0] step_wdata,
    input  wire             step_we
);
    wire ram_we, ram_re;
    wire [14:0] ram_waddr, ram_raddr;
    wire [63:0] ram_wdata, ram_rdata;
    mont_ntt_top_tfg_r24_logic u_logic (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),
        .done(done),
        .busy(busy),
        .debug_phase(debug_phase),
        .host_addr(host_addr),
        .host_wdata(host_wdata),
        .host_we(host_we),
        .host_rdata(host_rdata),
        .param_Q(param_Q),
        .param_MU(param_MU),
        .debug_stop(debug_stop),
        .tw_base_R2(tw_base_R2),
        .tw_base_R(tw_base_R),
        .tw_step_psi(tw_step_psi),
        .tw_step_psi_inv(tw_step_psi_inv),
        .tw_step_omega(tw_step_omega),
        .tw_step_omega_inv(tw_step_omega_inv),
        .tw_n_inv(tw_n_inv),
        .step_addr(step_addr),
        .step_wdata(step_wdata),
        .step_we(step_we),
        .ram_we(ram_we),
        .ram_waddr(ram_waddr),
        .ram_wdata(ram_wdata),
        .ram_re(ram_re),
        .ram_raddr(ram_raddr),
        .ram_rdata(ram_rdata));
    nttr24_ram_16384x64_blackbox u_coefficient_ram (
        .clk(clk), .we(ram_we), .waddr(ram_waddr), .wdata(ram_wdata),
        .re(ram_re), .raddr(ram_raddr), .rdata(ram_rdata));
endmodule
