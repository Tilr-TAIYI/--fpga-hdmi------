`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: Myminieye
// Engineer: Ori
// 
// Create Date: Wednesday, July 08, 2026 14:10:20
// Design Name:    
// Module Name: sync_time
// QQ Group   : 808770961
// Project Name: 
// Target Devices: Gowin
// Tool Versions: 
// Description: 
//      
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

`define UD #1
module sync_time#(
    parameter          HSYNC     =  44,
    parameter          HBP       =  148,
    parameter          HACT      =  1920,
    parameter          HFP       =  88,
                       
    parameter          VSYNC     =  5,
    parameter          VBP       =  36,
    parameter          VACT      =  1080,
    parameter          VFP       =  4 
)(                 
    input              pix_clk   ,
    input              pix_rstn  ,
                       
    output reg         hs        ,
    output reg         vs        ,
    output reg [11:0]  x_act     ,
    output reg [11:0]  y_act     ,
    output reg         de        
);

    localparam HTOTAL = HSYNC + HBP + HACT + HFP; 
    localparam VTOTAL = VSYNC + VBP + VACT + VFP; 
    reg [11:0]  h_cnt;
    reg [11:0]  v_cnt ;
    always @(posedge pix_clk)
    begin
        if(!pix_rstn)
            h_cnt <= 'd0;
        else 
        begin
            if(h_cnt == HTOTAL - 1'b1)
                h_cnt <= 'd0;
            else
                h_cnt <= h_cnt + 'd1;
        end 
    end 
    
    always @(posedge pix_clk)
    begin
        if(!pix_rstn)
            v_cnt <= 'd0;
        else if(h_cnt == HTOTAL - 1'b1)
        begin
            if(v_cnt == VTOTAL - 1'b1)
                v_cnt <= 'd0;
            else
                v_cnt <= v_cnt + 'd1;
        end 
        else
            v_cnt <= v_cnt;
    end
    
    always @(posedge pix_clk)
    begin
        if (!pix_rstn)
            hs <=  1'b0;
        else 
            hs <=  (h_cnt < HSYNC);
    end
    //   vertical sync  //
    always @(posedge pix_clk)
    begin
        if (!pix_rstn)
            vs <=  4'b0;
        else 
        begin
            if (v_cnt == 0)
                vs <=  1'b1;
            else if (v_cnt == VSYNC)
                vs <=  1'b0;
            else
                vs <=  vs;
        end
    end
    //    Data Valid   //
    always @(posedge pix_clk)
    begin
        if (!pix_rstn)
            de <=  4'b0;
        else
            de <= (((v_cnt >= VSYNC + VBP) && (v_cnt <= VTOTAL - VFP - 1)) && 
                      ((h_cnt >= HSYNC + HBP) && (h_cnt <= HTOTAL - HFP - 1)));
    end
    
    // active pixels counter output
    always @(posedge pix_clk)
    begin
        if (!pix_rstn)
            x_act <=  'd0;
        else 
        begin
        /* X coords ?C for a backend pattern generator */
            if(h_cnt > (HSYNC + HBP - 1'b1) && h_cnt < (HSYNC + HBP + HACT))
                x_act <=  (h_cnt - (HSYNC + HBP));
            else
                x_act <=  'd0;
        end
    end
    
    always @(posedge pix_clk)
    begin
        if (!pix_rstn)
            y_act <=  'd0;
        else 
        begin
            /* Y coords ?C for a backend pattern generator */
            if(v_cnt > (VSYNC + VBP - 1'b1) && v_cnt < (VSYNC + VBP + VACT))
                y_act <=  (v_cnt - (VSYNC + VBP));
            else
                y_act <=  'd0;
        end
    end

endmodule
