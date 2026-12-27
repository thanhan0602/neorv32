// SPDX-License-Identifier: BSD-3-Clause
`timescale 1ns/1ps

// Functional pin model only. It intentionally does not model the physical
// FPGA TAP, timing, or bit alignment added by the external JTAG chain.
module BSCANE2 #(parameter integer JTAG_CHAIN = 4) (
    output wire TCK, SEL, SHIFT, TDI, CAPTURE, DRCK, RESET, RUNTEST, TMS, UPDATE,
    input wire TDO
);
    assign TCK = tunnel_dtm_tb.outer_tck;
    assign SEL = tunnel_dtm_tb.outer_sel;
    assign SHIFT = tunnel_dtm_tb.outer_shift;
    assign TDI = tunnel_dtm_tb.outer_tdi;
    assign DRCK = TCK & SHIFT;
    assign RESET = tunnel_dtm_tb.outer_reset;
    assign {CAPTURE, RUNTEST, TMS, UPDATE} = 4'b0;
endmodule

module BUFGCE (input wire I, CE, output wire O);
    reg enable = 1'b0;
    always_latch if (!I) enable = CE;
    assign O = I & enable;
endmodule

module tunnel_dtm_tb;
    reg clk = 0, rstn = 0;
    reg outer_tck = 0, outer_sel = 0, outer_shift = 0, outer_tdi = 0;
    reg outer_reset = 0;
    wire tck, tms, tdi, tdo, trst;
    reg [63:0] raw;
    logic dtm_tdi = 0, dtm_tck = 0;
    logic use_real_dm = 0;
    int cpu_phase_ns = 0, tdi_delay_ns = 0, tck_delay_ns = 0;
    int frame_gap_ns = 0;
    initial begin : configure_timing
        int fd, fields;
        fd = $fopen("user4_real_dm.cfg", "r");
        if (fd != 0) begin
            use_real_dm = 1;
            $fclose(fd);
        end
        // Runtime input permits the same elaborated snapshot for every case.
        fd = $fopen("user4_skew.cfg", "r");
        if (fd != 0) begin
            fields = $fscanf(fd, "%d %d %d", cpu_phase_ns, tdi_delay_ns, tck_delay_ns);
            $fclose(fd);
            if (fields != 3 || cpu_phase_ns < 0 || cpu_phase_ns >= 20 ||
                tdi_delay_ns < 0 || tdi_delay_ns >= 500 || tck_delay_ns < 0 || tck_delay_ns >= 500)
                $fatal(1, "Invalid USER4 skew configuration");
        end
            // Model a host pause with TCK held low. A gap that is not a
            // multiple of 20 ns changes the CPU/TCK phase on every frame.
            fd = $fopen("user4_frame_gap.cfg", "r");
            if (fd != 0) begin
                fields = $fscanf(fd, "%d", frame_gap_ns);
                $fclose(fd);
                if (fields != 1 || frame_gap_ns < 0 || frame_gap_ns >= 1000)
                $fatal(1, "Invalid USER4 frame-gap configuration");
            end
        #(cpu_phase_ns);
        forever #10 clk = ~clk;
    end
    // Testbench-only transport delays; preserve every transition.
    always @(tdi) dtm_tdi <= #(tdi_delay_ns) tdi;
    always @(tck) dtm_tck <= #(tck_delay_ns) tck;

    ebaz_jtag_tunnel tunnel (.jtag_tck(tck), .jtag_tms(tms), .jtag_tdi(tdi), .jtag_tdo(tdo), .jtag_trst(trst));
    tunnel_dtm_bridge core (.clk(clk), .rstn(rstn), .tck(dtm_tck), .tms(tms), .tdi(dtm_tdi),
                            .tdo(tdo), .trst(trst), .real_dm(use_real_dm));

    task automatic pulse(input bit shift, input bit din, output logic dout);
        outer_shift = shift;
        outer_tdi = din;
        #500;
        dout = tdo;
        outer_tck = 1;
        #500;
        outer_tck = 0;
    endtask

    task automatic idle(input int clocks);
        logic unused;
        repeat (clocks) pulse(0, 0, unused);
    endtask

    task automatic scan(input bit data_scan, input int width,
                        input logic [40:0] payload, output logic [63:0] captured);
        logic [63:0] frame;
        frame = ({23'b0, payload} << 9) | (64'(width) << 2) | (data_scan ? 64'd2 : 64'd0);
        captured = 0;
        for (int i = 0; i < width + 12; i++) pulse(1, frame[i], captured[i]);
        idle(4);
        if (frame_gap_ns != 0) #(frame_gap_ns);
    endtask

    task automatic dmi(input logic [6:0] addr, input logic [1:0] op,
                       input logic [31:0] data, input logic [31:0] expected);
        logic [63:0] capture;
        scan(1, 41, {addr, data, op}, capture);
        scan(1, 41, 41'b0, capture);
        $display("USER4_MODEL_DMI addr=%02h op=%0d raw=%014h reply=%011h", addr, op, capture, capture[48:8]);
        if (capture[48:8] !== {addr, expected, 2'b00})
            $fatal(1, "Incorrect DMI response in functional tunnel model");
    endtask

    task automatic check_tap_recovery;
        logic unused;
        logic [63:0] frame, captured;
        // Interrupt an IR scan after the inner TAP has entered IR_SHIFT.
        // No DMI data scan is sent during this recovery scenario.
        frame = (64'h10 << 9) | (64'd5 << 2);
        for (int i = 0; i < 10; i++) pulse(1, frame[i], unused);
        idle(1);
        outer_sel = 0;
        outer_reset = 1;
        idle(8);
        outer_reset = 0;
        idle(2);
        outer_sel = 1;
        idle(12);
        scan(0, 5, 41'h10, captured);
        repeat (2) begin
            scan(1, 32, 41'b0, captured);
            $display("USER4_RECOVERY_RAW=%011h DTMCS=%08h", captured[43:0], captured[39:8]);
            if (captured[39:8] !== 32'h00000071)
                $fatal(1, "Inner TAP did not recover after an interrupted USER4 scan");
        end
        $display("TUNNEL_TAP_RECOVERY_SIM_PASS");
    endtask

    initial begin
        #200;
        $display("USER4_SIM_TIMING phase_ns=%0d tdi_delay_ns=%0d tck_delay_ns=%0d",
                 cpu_phase_ns, tdi_delay_ns, tck_delay_ns);
        $display("USER4_SIM_FRAME_GAP_NS=%0d", frame_gap_ns);
        rstn = 1;
        outer_sel = 1;
        idle(12);
        scan(0, 5, 32'h10, raw);
        repeat (2) begin
            scan(1, 32, 0, raw);
            // The inner TAP presents TDO before the first payload bit is sent.
            // This offset is for the functional pin model, not the XSDB chain.
            $display("USER4_MODEL_RAW=%011h DTMCS=%08h", raw[43:0], raw[39:8]);
            if (raw[39:8] !== 32'h00000071)
                $fatal(1, "DTMCS mismatch in functional tunnel model");
        end
        $display("TUNNEL_DTMCS_SIM_PASS");
        scan(0, 5, 41'h11, raw);
        if (use_real_dm) begin
            dmi(7'h11, 2'b01, 32'b0, 32'h00000083);
            dmi(7'h10, 2'b01, 32'b0, 32'b0);
            dmi(7'h10, 2'b10, 32'h00000001, 32'b0);
            dmi(7'h10, 2'b01, 32'b0, 32'h00000001);
            repeat (2) dmi(7'h11, 2'b01, 32'b0, 32'h004c0c83);
            repeat (4) begin
                dmi(7'h16, 2'b01, 32'b0, 32'h02000801);
                dmi(7'h11, 2'b01, 32'b0, 32'h004c0c83);
            end
            dmi(7'h10, 2'b10, 32'b0, 32'h00000001);
            dmi(7'h10, 2'b01, 32'b0, 32'b0);
            dmi(7'h11, 2'b01, 32'b0, 32'h00000083);
            check_tap_recovery();
            $display("TUNNEL_REAL_DM_PREFLIGHT_SIM_PASS");
            $finish;
        end
        dmi(7'h16, 2'b01, 32'b0, 32'h02000801);
        dmi(7'h20, 2'b10, 32'h7b1022f3, 32'b0);
        dmi(7'h21, 2'b10, 32'h00000013, 32'b0);
        dmi(7'h16, 2'b01, 32'b0, 32'h02000801);
        $display("TUNNEL_DMI_SIM_PASS");
        // Mirror the active preflight on EBAZ without reselecting DMI IR.
        dmi(7'h10, 2'b01, 32'b0, 32'b0);
        dmi(7'h10, 2'b10, 32'h00000001, 32'b0);
        dmi(7'h10, 2'b01, 32'b0, 32'h00000001);
        repeat (4) begin
            dmi(7'h16, 2'b01, 32'b0, 32'h02000801);
            dmi(7'h11, 2'b01, 32'b0, 32'h004c0c83);
        end
        dmi(7'h10, 2'b10, 32'b0, 32'b0);
        dmi(7'h10, 2'b01, 32'b0, 32'b0);
        $display("TUNNEL_DMI_ACTIVE_PREFLIGHT_SIM_PASS");
        check_tap_recovery();
        $finish;
    end

    initial begin
        #3000000;
        $fatal(1, "Tunnel test timed out");
    end
endmodule
