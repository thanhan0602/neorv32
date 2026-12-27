module ebaz_neorv32_platform #(parameter bit CPU_TOMASULO_EN = 1'b0, parameter integer CPU_CLOCK_HZ = 100000000)(input wire clk,input wire reset_n,input wire button_reset_n,output wire uart0_txd,input wire uart0_rxd,output wire lcd_sclk,output wire lcd_mosi,output wire lcd_cs_n,output wire lcd_dc,output wire lcd_reset_n,input wire [2:0] buttons);
wire jtag_tck,jtag_tms,jtag_tdi,jtag_tdo,jtag_trst; wire combined_reset_n=reset_n&button_reset_n; reg [1:0] reset_sync=2'b00;
always @(posedge clk or negedge combined_reset_n) if(!combined_reset_n) reset_sync<=2'b00; else reset_sync<={reset_sync[0],1'b1};
ebaz_jtag_tunnel tunnel(.jtag_tck(jtag_tck),.jtag_tms(jtag_tms),.jtag_tdi(jtag_tdi),.jtag_tdo(jtag_tdo),.jtag_trst(jtag_trst));
ebaz_neorv32_core #(.CPU_TOMASULO_EN(CPU_TOMASULO_EN),.CPU_CLOCK_HZ(CPU_CLOCK_HZ)) processor(.clk(clk),.reset_n(reset_sync[1]),.jtag_tck(jtag_tck),.jtag_tms(jtag_tms),.jtag_tdi(jtag_tdi),.jtag_tdo(jtag_tdo),.jtag_trst(jtag_trst),.uart0_txd(uart0_txd),.uart0_rxd(uart0_rxd),.lcd_sclk(lcd_sclk),.lcd_mosi(lcd_mosi),.lcd_cs_n(lcd_cs_n),.lcd_dc(lcd_dc),.lcd_reset_n(lcd_reset_n),.buttons(buttons));
endmodule
