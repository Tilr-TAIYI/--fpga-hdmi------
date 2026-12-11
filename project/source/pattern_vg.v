//////////////////////////////////////////////////////////////////////////////////
// 1920x1080 RGB color-bar generator.
//////////////////////////////////////////////////////////////////////////////////
`timescale 1ns / 1ps
`define UD #1

module pattern_vg #(
    parameter COCLOR_DEPP = 8,
    parameter X_BITS      = 13,
    parameter Y_BITS      = 13,
    parameter V_ACT       = 1080,
    parameter H_ACT       = 1920
)(
    input                            rstn,
    input                            pix_clk,
    input      [X_BITS-1:0]          act_x,
    input                            vs_in,
    input                            hs_in,
    input                            de_in,

    output reg                       vs_out,
    output reg                       hs_out,
    output reg                       de_out,
    output reg [COCLOR_DEPP-1:0]     r_out,
    output reg [COCLOR_DEPP-1:0]     g_out,
    output reg [COCLOR_DEPP-1:0]     b_out
);

    // Register control and pixel data in the same pipeline stage so that the
    // MS7210 sees RGB data aligned with DE, HS and VS.
    always @(posedge pix_clk)
    begin
        if (!rstn)
        begin
            vs_out <= `UD 1'b0;
            hs_out <= `UD 1'b0;
            de_out <= `UD 1'b0;
        end
        else
        begin
            vs_out <= `UD vs_in;
            hs_out <= `UD hs_in;
            de_out <= `UD de_in;
        end
    end

    always @(posedge pix_clk)
    begin
        // RGB does not need a separate reset mux: sync_time keeps de_in low
        // during reset, so the first pixel-clock edge drives a black blanking
        // value.  Avoiding the reset mux also keeps the high-fanout reset net
        // off the 148.5 MHz data path to the I/O registers.
        if (!de_in)
        begin
            r_out <= `UD 8'h00;
            g_out <= `UD 8'h00;
            b_out <= `UD 8'h00;
        end
        else if (act_x < H_ACT/8)
        begin
            r_out <= `UD 8'hff;
            g_out <= `UD 8'hff;
            b_out <= `UD 8'hff;
        end
        else if (act_x < 2*(H_ACT/8))
        begin
            r_out <= `UD 8'hff;
            g_out <= `UD 8'hff;
            b_out <= `UD 8'h00;
        end
        else if (act_x < 3*(H_ACT/8))
        begin
            r_out <= `UD 8'h00;
            g_out <= `UD 8'hff;
            b_out <= `UD 8'hff;
        end
        else if (act_x < 4*(H_ACT/8))
        begin
            r_out <= `UD 8'h00;
            g_out <= `UD 8'hff;
            b_out <= `UD 8'h00;
        end
        else if (act_x < 5*(H_ACT/8))
        begin
            r_out <= `UD 8'hff;
            g_out <= `UD 8'h00;
            b_out <= `UD 8'hff;
        end
        else if (act_x < 6*(H_ACT/8))
        begin
            r_out <= `UD 8'hff;
            g_out <= `UD 8'h00;
            b_out <= `UD 8'h00;
        end
        else if (act_x < 7*(H_ACT/8))
        begin
            r_out <= `UD 8'h00;
            g_out <= `UD 8'h00;
            b_out <= `UD 8'hff;
        end
        else
        begin
            r_out <= `UD 8'h00;
            g_out <= `UD 8'h00;
            b_out <= `UD 8'h00;
        end
    end

endmodule
