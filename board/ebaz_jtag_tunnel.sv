module ebaz_jtag_tunnel (
    output wire jtag_tck,
    output reg  jtag_tms = 1'b0,
    output wire jtag_tdi,
    output wire jtag_trst,
    input  wire jtag_tdo
);
    wire scan_clock;
    wire scan_selected;
    wire scan_shift;
    wire scan_input;
    reg [7:0] rising_count = 8'hff;
    reg [7:0] falling_count = 8'hff;
    reg [6:0] scan_length = 7'd0;
    reg instruction_scan = 1'b0;
    reg shift_at_rising = 1'b0;
    reg sampled_tdi = 1'b0;

    BSCANE2 #(
        .JTAG_CHAIN(4)
    ) user_scan (
        .TCK(scan_clock),
        .SEL(scan_selected),
        .SHIFT(scan_shift),
        .TDI(scan_input),
        .TDO(jtag_tdo),
        .CAPTURE(),
        .DRCK(),
        .RESET(jtag_trst),
        .RUNTEST(),
        .TMS(),
        .UPDATE()
    );

    BUFGCE tap_clock (
        .I(scan_clock),
        .CE(scan_selected),
        .O(jtag_tck)
    );

    assign jtag_tdi = sampled_tdi;

    // Use the buffered TCK for both edge domains. The raw BSCAN clock
    // must not drive fabric registers through ordinary routing.
    always @(posedge jtag_tck) begin
        sampled_tdi <= scan_input;
        shift_at_rising <= scan_shift;
        if (!scan_shift) begin
            rising_count <= 8'hff;
            scan_length <= 7'd0;
            instruction_scan <= 1'b0;
        end else begin
            rising_count <= rising_count + 8'd1;
            if (rising_count == 8'd0)
                instruction_scan <= !scan_input;
            if (rising_count >= 8'd1 && rising_count <= 8'd7)
                scan_length <= {scan_input, scan_length[6:1]};
        end
    end

    always @(negedge jtag_tck) begin
        if (!shift_at_rising) begin
            falling_count <= 8'hff;
            jtag_tms <= 1'b0;
        end else begin
            falling_count <= falling_count + 8'd1;
            if (falling_count == 8'd3)
                jtag_tms <= 1'b1;
            else
                jtag_tms <= (instruction_scan && falling_count == 8'd4) ||
                            ((falling_count >= 8'd8) &&
                             ((falling_count == {1'b0, scan_length} +
                                            8'd6) ||
                              (falling_count == {1'b0, scan_length} +
                                            8'd7)));
        end
    end
endmodule