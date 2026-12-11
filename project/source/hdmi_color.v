`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:Meyesemi 
// Engineer: bill
// 
// Create Date: 2024-06-17 16:05  
// Design Name:  
// Module Name: 
// Project Name: 
// Target Devices: Pango
// Tool Versions: 
// Description: 
//      
// Dependencies: 
// 
// Revision:
// Revision 1.0 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////
`define UD #1

module hdmi_color(
    input  wire       sys_clk,
    input  wire       key,

    output wire       rstn_out,
    output wire       hd_scl,
    inout  wire       hd_sda,
    output wire       led_int,

    output wire       pixclk_out,
    output wire       vs_out,
    output wire       hs_out,
    output wire       de_out,
    output wire [7:0] r_out,
    output wire [7:0] g_out,
    output wire [7:0] b_out
);

    parameter X_WIDTH = 12;
    parameter Y_WIDTH = 12;

    // 1920 x 1080 @ 60 Hz
    parameter V_FP   = 12'd5;
    parameter V_BP   = 12'd20;
    parameter V_SYNC = 12'd5;
    parameter V_ACT  = 12'd720;
    parameter H_FP   = 12'd110;
    parameter H_BP   = 12'd220;
    parameter H_SYNC = 12'd40;
    parameter H_ACT  = 12'd1280;

    wire                    cfg_clk /* synthesis PAP_MARK_DEBUG="true" */;
    wire                    pixo_clk;
    wire                    cfg_locked;
    wire                    pixo_locked;
    wire                    init_over /* synthesis PAP_MARK_DEBUG="true" */;
    wire                    hs;
    wire                    vs;
    wire                    de;
    wire [X_WIDTH-1:0]      act_x;
    wire [Y_WIDTH-1:0]      act_y;
    wire                    ctl_rstn /* synthesis PAP_MARK_DEBUG="true" */;
    reg  [15:0]             rstn_1ms;
    reg  [3:0]              key_reg;
    reg  [1:0]              pix_rst_sync;
    reg  [1:0]              sys_rst_sync;
    reg  [1:0]              init_over_sync;
    reg  [24:0]             led_counter;
    wire                    pix_rstn;
    wire                    sys_rstn;

    // 27 MHz input to 10 MHz configuration clock.
  PLL u_cfg_pll (
        .clkout0 (cfg_clk),
        .lock    (cfg_locked),
        .clkin1  (sys_clk)
    );

    // 27 MHz input to 148.5 MHz pixel clock for 1080P60.
    pix_pll u_pix_pll (
        .clkout0 (pixo_clk),
        .lock    (pixo_locked),
        .clkin1  (sys_clk)
    );

    always @(posedge cfg_clk or negedge rstn_out)
    begin
        if (!rstn_out)
            key_reg <= 4'b1111;
        else
            key_reg <= {key_reg[2:0], key};
    end

    // Release the board and video logic 1 ms after both PLLs are locked.
    always @(posedge cfg_clk or negedge cfg_locked or negedge pixo_locked)
    begin
        if (!(cfg_locked && pixo_locked))
            rstn_1ms <= 16'd0;
        else if (rstn_1ms != 16'h2710)
            rstn_1ms <= rstn_1ms + 1'b1;
    end

    assign rstn_out = (rstn_1ms == 16'h2710);
    assign ctl_rstn = rstn_out & key_reg[3];

    // Assert reset immediately and release it synchronously in each domain.
    always @(posedge pixo_clk or negedge rstn_out)
    begin
        if (!rstn_out)
            pix_rst_sync <= 2'b00;
        else
            pix_rst_sync <= {pix_rst_sync[0], 1'b1};
    end

    always @(posedge sys_clk or negedge rstn_out)
    begin
        if (!rstn_out)
            sys_rst_sync <= 2'b00;
        else
            sys_rst_sync <= {sys_rst_sync[0], 1'b1};
    end

    assign pix_rstn = pix_rst_sync[1];
    assign sys_rstn = sys_rst_sync[1];

    // Temporary hardware signature: at 27 MHz the LED changes state about
    // every 0.62 seconds, but only after MS7210 I2C initialization finishes.
    always @(posedge sys_clk)
    begin
        if (!sys_rstn)
            led_counter <= 25'd0;
        else
            led_counter <= led_counter + 1'b1;
    end

    // Synchronize the configuration status before using it in the LED domain.
    always @(posedge sys_clk)
    begin
        if (!sys_rstn)
            init_over_sync <= 2'b00;
        else
            init_over_sync <= {init_over_sync[0], init_over};
    end

    assign led_int = init_over_sync[1] ? led_counter[24] : 1'b0;

    // Only the MS7210 HDMI transmitter is configured in output-only mode.
    ms72xx_ctl u_ms7210_ctl (
        .clk       (cfg_clk),
        .rst_n     (ctl_rstn),
        .init_over (init_over),
        .iic_scl   (hd_scl),
        .iic_sda   (hd_sda)
    );

    sync_time #(
        .VFP   (V_FP),
        .VBP   (V_BP),
        .VSYNC (V_SYNC),
        .VACT  (V_ACT),
        .HFP   (H_FP),
        .HBP   (H_BP),
        .HSYNC (H_SYNC),
        .HACT  (H_ACT)
    ) u_sync_time (
        .pix_clk  (pixo_clk),
        .pix_rstn (pix_rstn),
        .vs       (vs),
        .hs       (hs),
        .de       (de),
        .x_act    (act_x),
        .y_act    (act_y)
    );

    pattern_vg #(
        .COCLOR_DEPP (8),
        .X_BITS      (X_WIDTH),
        .Y_BITS      (Y_WIDTH),
        .H_ACT       (H_ACT),
        .V_ACT       (V_ACT)
    ) u_pattern_vg (
        .rstn   (pix_rstn),
        .pix_clk(pixo_clk),
        .act_x  (act_x),
        .vs_in  (vs),
        .hs_in  (hs),
        .de_in  (de),
        .vs_out (vs_out),
        .hs_out (hs_out),
        .de_out (de_out),
        .r_out  (r_out),
        .g_out  (g_out),
        .b_out  (b_out)
    );

    assign pixclk_out = pixo_clk;

endmodule
