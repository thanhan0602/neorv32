// Generic all-Verilog integration point for the converted NEORV32 core.
//
// Generate neorv32_verilog_wrapper.v first with the Makefile in this folder.
// The converted wrapper contains the NEORV32 configuration and has no
// Verilog parameters, so this module is deliberately a small, stable shell
// that can be selected as the FPGA project's top-level entity.

module neorv32_cpu_top (
  input  wire clk_i,
  input  wire rstn_i,
  input  wire uart0_rxd_i,
  output wire uart0_txd_o
);

  // Keep reset asserted for two clock cycles after the external reset is
  // released. This avoids starting the CPU while the board reset input is
  // still settling and keeps the interface entirely synchronous internally.
  reg [1:0] reset_sync;

  always @(posedge clk_i or negedge rstn_i) begin
    if (!rstn_i) begin
      reset_sync <= 2'b00;
    end else begin
      reset_sync <= {reset_sync[0], 1'b1};
    end
  end

  neorv32_verilog_wrapper neorv32_i (
    .clk_i       (clk_i),
    .rstn_i      (reset_sync[1]),
    .uart0_rxd_i (uart0_rxd_i),
    .uart0_txd_o (uart0_txd_o)
  );

endmodule
