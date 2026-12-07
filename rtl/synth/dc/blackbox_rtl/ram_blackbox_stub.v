// INTENTIONAL RAM BLACK BOX: 16384 words x 64 bits, not a zero-area SRAM.
// Contract: synchronous write; enabled one-cycle synchronous read;
// same-address read/write returns old data; re=0 holds the previous output.
// Addresses >=16384: write has no effect; enabled read is unspecified.
// No initialized power-up contents are guaranteed in ASIC hardware.
// Replace with the actual memory macro/model before full-chip timing/simulation.
(* black_box = 1 *)
module nttr24_ram_16384x64_blackbox (
    input wire clk, input wire we, input wire [14:0] waddr,
    input wire [63:0] wdata, input wire re, input wire [14:0] raddr,
    output wire [63:0] rdata
);
endmodule
