// 在输出像素时钟域生成 720p 光栅。像素时钟 74.25 MHz 除以 1650 和 750，得到每秒 60 帧。

`timescale 1ns / 1ps

module video_timing_720p #(
    parameter X_BITS = 12,
    parameter Y_BITS = 12,

    // 一行依次经过同步、后肩、有效区和前肩。垂直方向以行为单位。
    parameter V_TOTAL   = 12'd750,
    parameter V_FP      = 12'd5,
    parameter V_BP      = 12'd20,
    parameter V_SYNC    = 12'd5,
    parameter V_ACT     = 12'd720,
    parameter H_TOTAL   = 12'd1650,
    parameter H_FP      = 12'd110,
    parameter H_BP      = 12'd220,
    parameter H_SYNC    = 12'd40,
    parameter H_ACT     = 12'd1280,
    parameter HV_OFFSET = 12'd0
) (
    input                   clk,
    input                   rstn,
    output reg              vs_out,
    output reg              hs_out,
    output reg              de_out,
    output reg              de_re,
    output reg [X_BITS-1:0] x_act,
    output reg [Y_BITS-1:0] y_act
);

    reg [X_BITS-1:0] h_count;
    reg [Y_BITS-1:0] v_count;

    // 1  计数器给出整行和整帧的位置，包含消隐
    // 行计数  0..39 同步    40..259 后肩    260..1539 有效    1540..1649 前肩
    // 场计数  0..4  同步     5..24  后肩     25..744  有效     745..749  前肩
    // 代码中的 #1 是仿真延时，电路级数由寄存器决定。
    // 每拍前进一个像素，行末从 1649 回到 0。
    always @(posedge clk) begin
        if (!rstn) h_count <= #1 0;
        else begin
            if (h_count < H_TOTAL - 1) h_count <= #1 h_count + 1;
            else h_count <= #1 0;
        end
    end

    // 只有一行结束时行号才递增，帧末从 749 回到 0。
    always @(posedge clk) begin
        if (!rstn) v_count <= #1 0;
        else if (h_count == H_TOTAL - 1) begin
            if (v_count == V_TOTAL - 1) v_count <= #1 0;
            else v_count <= #1 v_count + 1;
        end
    end

    // 2  产生正极性的行同步、场同步以及数据有效信号
    // HS 在每行前 40 个像素周期为高。
    always @(posedge clk) begin
        if (!rstn) hs_out <= #1 4'b0;
        else hs_out <= #1 ((h_count < H_SYNC));
    end

    // VS 在帧首置高，经过 5 行后拉低。
    always @(posedge clk) begin
        if (!rstn) vs_out <= #1 4'b0;
        else begin
            if ((v_count == 0) && (h_count == HV_OFFSET)) vs_out <= #1 1'b1;
            else if ((v_count == V_SYNC) && (h_count == HV_OFFSET)) vs_out <= #1 1'b0;
            else vs_out <= #1 vs_out;
        end
    end

    // 有效画面从列 260、行 25 开始，共 1280 × 720 个像素。
    always @(posedge clk) begin
        if (!rstn) de_out <= #1 4'b0;
        else
            de_out <= (((v_count >= V_SYNC + V_BP) && (v_count <= V_TOTAL - V_FP - 1)) &&
                       ((h_count >= H_SYNC + H_BP) && (h_count <= H_TOTAL - H_FP - 1)));
    end

    // 该输出提前两个像素周期给出预读信号。本工程顶层使用上面的 de_out。
    always @(posedge clk) begin
        if (!rstn) de_re <= #1 4'b0;
        else
            de_re <= (((v_count >= V_SYNC + V_BP) && (v_count <= V_TOTAL - V_FP - 1)) &&
                      ((h_count >= H_SYNC + H_BP - 2'd2) && (h_count <= H_TOTAL - H_FP - 3)));
    end

    // 3  从光栅坐标换算成有效图像坐标
    // 减去同步和后肩长度得到画面坐标。仅在有效区内解释 x_act 和 y_act。
    always @(posedge clk) begin
        if (!rstn) x_act <= #1'd0;
        else begin
            if (h_count > (H_SYNC + H_BP - 1'b1)) x_act <= #1 (h_count - (H_SYNC + H_BP));
            else x_act <= #1'd0;
        end
    end

    always @(posedge clk) begin
        if (!rstn) y_act <= #1'd0;
        else begin
            if (v_count > (V_SYNC + V_BP - 1'b1)) y_act <= #1 (v_count - (V_SYNC + V_BP));
            else y_act <= #1'd0;
        end
    end

endmodule
