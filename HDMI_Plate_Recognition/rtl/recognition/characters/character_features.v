// 把每个字符划分为 8 行 × 5 列，用 40 位记录哪些格子的白点占比超过 40%。
// 帧间先按上一帧的笔画范围调整窗口，再用新窗口统计本帧。七个字符并行处理。

`timescale 1ns / 1ps

// HOR_SPLIT 表示行数，VER_SPLIT 表示列数。分格运算和匹配模板均按 8 × 5 设计。
module character_features #(
    parameter HOR_SPLIT = 8,
    parameter VER_SPLIT = 5
) (
    input clk,
    input rst_n,
    input per_frame_vsync,
    input per_frame_href,
    input per_frame_clken,
    input per_frame_bit,

    // 上下边界给定公共高度范围，每个字符的左右边界限定一个初始字槽。
    input  [9:0] char_line_up,
    input  [9:0] char_line_down,
    input  [9:0] char1_line_left,
    input  [9:0] char1_line_right,
    input  [9:0] char2_line_left,
    input  [9:0] char2_line_right,
    input  [9:0] char3_line_left,
    input  [9:0] char3_line_right,
    input  [9:0] char4_line_left,
    input  [9:0] char4_line_right,
    input  [9:0] char5_line_left,
    input  [9:0] char5_line_right,
    input  [9:0] char6_line_left,
    input  [9:0] char6_line_right,
    input  [9:0] char7_line_left,
    input  [9:0] char7_line_right,
    output       post_frame_vsync,
    output       post_frame_href,
    output       post_frame_clken,
    output       post_frame_bit,

    // char1_eigenvalue 对应省份，char2 对应字母，char3～7 对应数字或字母。
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char1_eigenvalue,
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char2_eigenvalue,
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char3_eigenvalue,
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char4_eigenvalue,
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char5_eigenvalue,
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char6_eigenvalue,
    output reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char7_eigenvalue
);

    // 1  用各字符的采样窗口计算列宽和网格面积
    // 带 _use 的左右边界在 scan_done 时更新。纵向八段的高度由各自的 character_row_grid 给出。
    reg [9:0] char1_left_use, char1_right_use;
    reg [9:0] char2_left_use, char2_right_use;
    reg [9:0] char3_left_use, char3_right_use;
    reg [9:0] char4_left_use, char4_right_use;
    reg [9:0] char5_left_use, char5_right_use;
    reg [9:0] char6_left_use, char6_right_use;
    reg [9:0] char7_left_use, char7_right_use;

    // 先寄存字符高度和各自的窗口宽度，后一级用它们计算分格位置。
    reg [9:0] char_height_r;
    reg [9:0] char1_width_r;
    reg [9:0] char2_width_r;
    reg [9:0] char3_width_r;
    reg [9:0] char4_width_r;
    reg [9:0] char5_width_r;
    reg [9:0] char6_width_r;
    reg [9:0] char7_width_r;

    always @(posedge clk) begin
        char_height_r <= char_line_down - char_line_up;
        char1_width_r <= char1_right_use - char1_left_use;
        char2_width_r <= char2_right_use - char2_left_use;
        char3_width_r <= char3_right_use - char3_left_use;
        char4_width_r <= char4_right_use - char4_left_use;
        char5_width_r <= char5_right_use - char5_left_use;
        char6_width_r <= char6_right_use - char6_left_use;
        char7_width_r <= char7_right_use - char7_left_use;
    end

    // 8 行由 9 条水平边界划分。每个窗口的 5 列由 6 条垂直边界划分。
    wire [79:0] row_heights[1:7];
    wire [3:0]  row_index[1:7];
    reg  [9:0]  char1_ver_border[0:VER_SPLIT];
    reg  [9:0]  char2_ver_border[0:VER_SPLIT];
    reg  [9:0]  char3_ver_border[0:VER_SPLIT];
    reg  [9:0]  char4_ver_border[0:VER_SPLIT];
    reg  [9:0]  char5_ver_border[0:VER_SPLIT];
    reg  [9:0]  char6_ver_border[0:VER_SPLIT];
    reg  [9:0]  char7_ver_border[0:VER_SPLIT];
    integer        j;
    reg [16:0] vmul;

    always @(posedge clk) begin
        char1_ver_border[0]         <= char1_left_use;
        char1_ver_border[VER_SPLIT] <= char1_right_use;
        char2_ver_border[0]         <= char2_left_use;
        char2_ver_border[VER_SPLIT] <= char2_right_use;
        char3_ver_border[0]         <= char3_left_use;
        char3_ver_border[VER_SPLIT] <= char3_right_use;
        char4_ver_border[0]         <= char4_left_use;
        char4_ver_border[VER_SPLIT] <= char4_right_use;
        char5_ver_border[0]         <= char5_left_use;
        char5_ver_border[VER_SPLIT] <= char5_right_use;
        char6_ver_border[0]         <= char6_left_use;
        char6_ver_border[VER_SPLIT] <= char6_right_use;
        char7_ver_border[0]         <= char7_left_use;
        char7_ver_border[VER_SPLIT] <= char7_right_use;

        // 内部四条分界线取左边界加 floor(宽度 × j × 51 / 256)。最右边界直接取窗口终点。
        // vmul 用阻塞赋值暂存本次乘积，边界寄存器用非阻塞赋值在时钟沿后一起更新。
        for (j = 1; j < VER_SPLIT; j = j + 1) begin
            vmul = char1_width_r * (j * 51);
            char1_ver_border[j] <= char1_left_use + vmul[16:8];
            vmul = char2_width_r * (j * 51);
            char2_ver_border[j] <= char2_left_use + vmul[16:8];
            vmul = char3_width_r * (j * 51);
            char3_ver_border[j] <= char3_left_use + vmul[16:8];
            vmul = char4_width_r * (j * 51);
            char4_ver_border[j] <= char4_left_use + vmul[16:8];
            vmul = char5_width_r * (j * 51);
            char5_ver_border[j] <= char5_left_use + vmul[16:8];
            vmul = char6_width_r * (j * 51);
            char6_ver_border[j] <= char6_left_use + vmul[16:8];
            vmul = char7_width_r * (j * 51);
            char7_ver_border[j] <= char7_left_use + vmul[16:8];
        end
    end

    // 相邻边界相减得到每列宽度，保留取整造成的列宽差异。
    reg [9:0] char1_seg_w[0:VER_SPLIT-1];
    reg [9:0] char2_seg_w[0:VER_SPLIT-1];
    reg [9:0] char3_seg_w[0:VER_SPLIT-1];
    reg [9:0] char4_seg_w[0:VER_SPLIT-1];
    reg [9:0] char5_seg_w[0:VER_SPLIT-1];
    reg [9:0] char6_seg_w[0:VER_SPLIT-1];
    reg [9:0] char7_seg_w[0:VER_SPLIT-1];

    always @(posedge clk) begin
        for (j = 0; j < VER_SPLIT; j = j + 1) begin
            char1_seg_w[j] <= char1_ver_border[j+1] - char1_ver_border[j];
            char2_seg_w[j] <= char2_ver_border[j+1] - char2_ver_border[j];
            char3_seg_w[j] <= char3_ver_border[j+1] - char3_ver_border[j];
            char4_seg_w[j] <= char4_ver_border[j+1] - char4_ver_border[j];
            char5_seg_w[j] <= char5_ver_border[j+1] - char5_ver_border[j];
            char6_seg_w[j] <= char6_ver_border[j+1] - char6_ver_border[j];
            char7_seg_w[j] <= char7_ver_border[j+1] - char7_ver_border[j];
        end
    end

    // 格子按行编号。第 m 格的列号为 m % 5，行号为 m / 5，面积为列宽乘行高。
    reg [15:0] char1_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char2_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char3_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char4_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char5_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char6_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char7_total_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];

    // scan_done 触发后先等六拍，让窗口、边界和列宽稳定。
    // area_step 为 6～45 时，每拍为七个字符各算一格，46 时停止。计算应在有效图像到来前完成。
    reg        scan_done;
    reg  [5:0] area_step;
    wire [5:0] cell_index = area_step - 6'd6;
    wire [2:0] area_col   = cell_index % 5;
    wire [2:0] area_row   = cell_index / 5;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) area_step <= 6'd46;
        else if (scan_done) area_step <= 0;
        else if (area_step < 6'd46) area_step <= area_step + 1'b1;
    end

    always @(posedge clk) begin
        if (area_step >= 6'd6 && area_step < 6'd46) begin
            char1_total_pixels[cell_index] <= char1_seg_w[area_col] * row_heights[1][10*area_row +: 10];
            char2_total_pixels[cell_index] <= char2_seg_w[area_col] * row_heights[2][10*area_row +: 10];
            char3_total_pixels[cell_index] <= char3_seg_w[area_col] * row_heights[3][10*area_row +: 10];
            char4_total_pixels[cell_index] <= char4_seg_w[area_col] * row_heights[4][10*area_row +: 10];
            char5_total_pixels[cell_index] <= char5_seg_w[area_col] * row_heights[5][10*area_row +: 10];
            char6_total_pixels[cell_index] <= char6_seg_w[area_col] * row_heights[6][10*area_row +: 10];
            char7_total_pixels[cell_index] <= char7_seg_w[area_col] * row_heights[7][10*area_row +: 10];
        end
    end

    // 2  对齐输入视频，按行和列生成像素坐标
    // 两级寄存器同时延迟像素和控制信号。相邻采样值也用于检测帧同步与行有效的边沿。
    reg  per_frame_vsync_r;
    reg  per_frame_href_r;
    reg  per_frame_clken_r;
    reg  per_frame_bit_r;
    reg  per_frame_vsync_r2;
    reg  per_frame_href_r2;
    reg  per_frame_clken_r2;
    reg  per_frame_bit_r2;
    wire vsyncr_pos_flag;
    wire vsyncr_neg_flag;
    wire hrefr_pos_flag;
    wire hrefr_neg_flag;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r2 <= 1'b0;
            per_frame_href_r2  <= 1'b0;
            per_frame_clken_r2 <= 1'b0;
            per_frame_bit_r2   <= 1'b0;
            per_frame_vsync_r  <= 1'b0;
            per_frame_href_r   <= 1'b0;
            per_frame_clken_r  <= 1'b0;
            per_frame_bit_r    <= 1'b0;
        end else begin
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_frame_bit_r2   <= per_frame_bit_r;
            per_frame_vsync_r  <= per_frame_vsync;
            per_frame_href_r   <= per_frame_href;
            per_frame_clken_r  <= per_frame_clken;
            per_frame_bit_r    <= per_frame_bit;
        end
    assign vsyncr_pos_flag  = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsyncr_neg_flag  = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_pos_flag   = per_frame_href_r & (~per_frame_href_r2);
    assign hrefr_neg_flag   = (~per_frame_href_r) & per_frame_href_r2;
    assign post_frame_vsync = per_frame_vsync_r2;
    assign post_frame_href  = per_frame_href_r2;
    assign post_frame_clken = per_frame_clken_r2;
    assign post_frame_bit   = per_frame_bit_r2;

    // 帧同步下降沿清零坐标。行结束时换行，有效像素到来时横坐标递增。
    reg [9:0] x_cnt;
    reg [9:0] y_cnt;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (vsyncr_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (hrefr_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= y_cnt + 1'b1;
        end else if (per_frame_clken_r) begin
            x_cnt <= x_cnt + 1'b1;
        end

    // 3  查找像素所属的网格并寄存命中信息
    // char1_pixels 保存第一字每格的白点数，char1_total_pixels 保存相应面积，其余位置同理。
    reg [15:0] char1_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char2_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char3_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char4_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char5_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char6_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];
    reg [15:0] char7_pixels[(HOR_SPLIT*VER_SPLIT-1'b1):0];

    // 每列包含左端点，排除右端点。未命中时返回 4'hf，避免把槽外像素计入第 0 列。
    function [3:0] find_ver_bin;
        input [9:0] pos;
        input [9:0] b0;
        input [9:0] b1;
        input [9:0] b2;
        input [9:0] b3;
        input [9:0] b4;
        input [9:0] b5;
        begin
            if ((pos >= b0) && (pos < b1)) find_ver_bin = 4'd0;
            else if ((pos >= b1) && (pos < b2)) find_ver_bin = 4'd1;
            else if ((pos >= b2) && (pos < b3)) find_ver_bin = 4'd2;
            else if ((pos >= b3) && (pos < b4)) find_ver_bin = 4'd3;
            else if ((pos >= b4) && (pos < b5)) find_ver_bin = 4'd4;
            else find_ver_bin = 4'hf;
        end
    endfunction

    // 七个槽各查自己的列号。行号 row_index 由下方七个 character_row_grid 并行提供。
    wire [3:0] char1_ver_bin = find_ver_bin(
        x_cnt,
        char1_ver_border[0],
        char1_ver_border[1],
        char1_ver_border[2],
        char1_ver_border[3],
        char1_ver_border[4],
        char1_ver_border[5]
    );

    wire [3:0] char2_ver_bin = find_ver_bin(
        x_cnt,
        char2_ver_border[0],
        char2_ver_border[1],
        char2_ver_border[2],
        char2_ver_border[3],
        char2_ver_border[4],
        char2_ver_border[5]
    );

    wire [3:0] char3_ver_bin = find_ver_bin(
        x_cnt,
        char3_ver_border[0],
        char3_ver_border[1],
        char3_ver_border[2],
        char3_ver_border[3],
        char3_ver_border[4],
        char3_ver_border[5]
    );

    wire [3:0] char4_ver_bin = find_ver_bin(
        x_cnt,
        char4_ver_border[0],
        char4_ver_border[1],
        char4_ver_border[2],
        char4_ver_border[3],
        char4_ver_border[4],
        char4_ver_border[5]
    );

    wire [3:0] char5_ver_bin = find_ver_bin(
        x_cnt,
        char5_ver_border[0],
        char5_ver_border[1],
        char5_ver_border[2],
        char5_ver_border[3],
        char5_ver_border[4],
        char5_ver_border[5]
    );

    wire [3:0] char6_ver_bin = find_ver_bin(
        x_cnt,
        char6_ver_border[0],
        char6_ver_border[1],
        char6_ver_border[2],
        char6_ver_border[3],
        char6_ver_border[4],
        char6_ver_border[5]
    );

    wire [3:0] char7_ver_bin = find_ver_bin(
        x_cnt,
        char7_ver_border[0],
        char7_ver_border[1],
        char7_ver_border[2],
        char7_ver_border[3],
        char7_ver_border[4],
        char7_ver_border[5]
    );

    // 只有像素有效、二值为 1 且行列均命中，才允许更新该格计数。
    wire char_row_hit    = y_cnt >= char_line_up && y_cnt < char_line_down;
    wire char1_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[1] != 4'hf) &&
        (char1_ver_bin != 4'hf);
    wire char2_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[2] != 4'hf) &&
        (char2_ver_bin != 4'hf);
    wire char3_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[3] != 4'hf) &&
        (char3_ver_bin != 4'hf);
    wire char4_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[4] != 4'hf) &&
        (char4_ver_bin != 4'hf);
    wire char5_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[5] != 4'hf) &&
        (char5_ver_bin != 4'hf);
    wire char6_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[6] != 4'hf) &&
        (char6_ver_bin != 4'hf);
    wire char7_pixel_hit = per_frame_clken_r && per_frame_bit_r && (row_index[7] != 4'hf) &&
        (char7_ver_bin != 4'hf);

    // 行号乘 5 加列号得到格子索引。例如零起点第 2 行第 3 列对应第 13 位。
    wire [5:0] char1_pixel_index = char1_pixel_hit ? (row_index[1] * VER_SPLIT + char1_ver_bin) : 6'd0;
    wire [5:0] char2_pixel_index = char2_pixel_hit ? (row_index[2] * VER_SPLIT + char2_ver_bin) : 6'd0;
    wire [5:0] char3_pixel_index = char3_pixel_hit ? (row_index[3] * VER_SPLIT + char3_ver_bin) : 6'd0;
    wire [5:0] char4_pixel_index = char4_pixel_hit ? (row_index[4] * VER_SPLIT + char4_ver_bin) : 6'd0;
    wire [5:0] char5_pixel_index = char5_pixel_hit ? (row_index[5] * VER_SPLIT + char5_ver_bin) : 6'd0;
    wire [5:0] char6_pixel_index = char6_pixel_hit ? (row_index[6] * VER_SPLIT + char6_ver_bin) : 6'd0;
    wire [5:0] char7_pixel_index = char7_pixel_hit ? (row_index[7] * VER_SPLIT + char7_ver_bin) : 6'd0;
    reg        char1_hit_r, char2_hit_r, char3_hit_r, char4_hit_r, char5_hit_r, char6_hit_r, char7_hit_r;
    reg  [5:0] char1_idx_r, char2_idx_r, char3_idx_r, char4_idx_r, char5_idx_r, char6_idx_r, char7_idx_r;

    // 把命中标志和索引一起寄存，下一拍按索引累加。未命中的默认索引 0 不触发计数。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            char1_hit_r <= 1'b0;
            char2_hit_r <= 1'b0;
            char3_hit_r <= 1'b0;
            char4_hit_r <= 1'b0;
            char5_hit_r <= 1'b0;
            char6_hit_r <= 1'b0;
            char7_hit_r <= 1'b0;
            char1_idx_r <= 6'd0;
            char2_idx_r <= 6'd0;
            char3_idx_r <= 6'd0;
            char4_idx_r <= 6'd0;
            char5_idx_r <= 6'd0;
            char6_idx_r <= 6'd0;
            char7_idx_r <= 6'd0;
        end else begin
            char1_hit_r <= char1_pixel_hit;
            char1_idx_r <= char1_pixel_index;
            char2_hit_r <= char2_pixel_hit;
            char2_idx_r <= char2_pixel_index;
            char3_hit_r <= char3_pixel_hit;
            char3_idx_r <= char3_pixel_index;
            char4_hit_r <= char4_pixel_hit;
            char4_idx_r <= char4_pixel_index;
            char5_hit_r <= char5_pixel_hit;
            char5_idx_r <= char5_pixel_index;
            char6_hit_r <= char6_pixel_hit;
            char6_idx_r <= char6_pixel_index;
            char7_hit_r <= char7_pixel_hit;
            char7_idx_r <= char7_pixel_index;
        end

    // 4  标记出现亮笔画的列，为下一帧修正字槽
    // 列标志只记录有无笔画，格子计数则记录白点个数，两路逻辑同时工作。
    reg [9:0] x_cnt_p;
    reg       gate_hit_r;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x_cnt_p    <= 10'd0;
            gate_hit_r <= 1'b0;
        end else begin
            x_cnt_p    <= x_cnt;
            // 统计笔画列时避开上下边缘，减少铆钉对窄字符中心的干扰。
            gate_hit_r <= per_frame_clken_r && per_frame_bit_r && char_row_hit &&
                          y_cnt >= char_line_up + (char_height_r >> 4) &&
                          y_cnt < char_line_down - (char_height_r >> 4);
        end

    // 每列只占 1 位。只要该列出现过白点，标志就保持到扫描完成后清零。
    reg [639:0] col_ink;
    reg         scan_clear;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) col_ink <= 640'd0;
        else if (scan_clear) col_ink <= 640'd0;
        else if (gate_hit_r) col_ink[x_cnt_p] <= 1'b1;

    // 帧同步下降沿启动扫描，依次读出上一帧的 640 列。在新一轮有效像素到来前完成扫描。
    reg       scanning;
    reg [9:0] scan_x;
    reg       scan_q;
    reg [9:0] scan_x_q;
    reg       scan_v;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            scanning   <= 1'b0;
            scan_x     <= 10'd0;
            scan_q     <= 1'b0;
            scan_x_q   <= 10'd0;
            scan_v     <= 1'b0;
            scan_done  <= 1'b0;
            scan_clear <= 1'b0;
        end else begin
            // 最后一列处理完后产生 scan_done，下一拍传到 scan_clear，避免提前清除笔画列。
            scan_done  <= 1'b0;
            scan_clear <= scan_done;
            if (vsyncr_neg_flag) begin
                scanning <= 1'b1;
                scan_x   <= 10'd0;
                scan_v   <= 1'b0;
            end
                // 将列标志、列号和有效位一起送出。最后一列被处理后，才发出扫描完成脉冲。
            else if (scanning) begin
                scan_q   <= col_ink[scan_x];
                scan_x_q <= scan_x;
                scan_v   <= 1'b1;
                if (scan_x == 10'd639) scanning <= 1'b0;
                scan_x <= scan_x + 1'b1;
            end else if (scan_v) begin
                scan_v    <= 1'b0;
                scan_done <= 1'b1;
            end
        end

    // 5  在每个初始字槽内寻找笔画范围
    // 槽号按端口编号从 1 开始。七个字符共用扫描列号，各自保存行高和白点列数最多的笔画段。
    wire [9:0] slot_lft[1:7];
    wire [9:0] slot_rgt[1:7];
    assign slot_lft[1] = char1_line_left;
    assign slot_rgt[1] = char1_line_right;
    assign slot_lft[2] = char2_line_left;
    assign slot_rgt[2] = char2_line_right;
    assign slot_lft[3] = char3_line_left;
    assign slot_rgt[3] = char3_line_right;
    assign slot_lft[4] = char4_line_left;
    assign slot_rgt[4] = char4_line_right;
    assign slot_lft[5] = char5_line_left;
    assign slot_rgt[5] = char5_line_right;
    assign slot_lft[6] = char6_line_left;
    assign slot_rgt[6] = char6_line_right;
    assign slot_lft[7] = char7_line_left;
    assign slot_rgt[7] = char7_line_right;

    // 每个槽的上一帧上下边界决定本帧的八段行高。本帧有效像素同时用于测量下一帧边界。
    genvar glyph;
    generate
        for (glyph = 1; glyph <= 7; glyph = glyph + 1) begin : MEASURE_ROWS
            character_row_grid rows (
                .clk        (clk),
                .rst_n      (rst_n),
                .start_frame(vsyncr_neg_flag),
                .end_line   (hrefr_neg_flag),
                .pixel_on   (per_frame_clken_r && per_frame_bit_r),
                .x          (x_cnt),
                .y          (y_cnt),
                .slot_left  (slot_lft[glyph]),
                .slot_right (slot_rgt[glyph]),
                .top        (char_line_up),
                .bottom     (char_line_down),
                .row_index  (row_index[glyph]),
                .row_heights(row_heights[glyph])
            );
        end
    endgenerate

    // cur 记录当前笔画段，best 记录白点列数最多的一段。段内允许少量空列，空列不计分。
    reg       run_act [1:7];
    reg [1:0] run_gap [1:7];
    reg [9:0] cur_s   [1:7];
    reg [9:0] cur_e   [1:7];
    reg [9:0] cur_ink [1:7];
    reg [9:0] best_s  [1:7];
    reg [9:0] best_e  [1:7];
    reg [9:0] best_ink[1:7];
    genvar gk;

    generate
        for (gk = 1; gk <= 7; gk = gk + 1) begin : RUN_TRK

            always @(posedge clk or negedge rst_n)
                if (!rst_n) begin
                    run_act[gk]  <= 1'b0;
                    run_gap[gk]  <= 2'd0;
                    cur_s[gk]    <= 10'd0;
                    cur_e[gk]    <= 10'd0;
                    cur_ink[gk]  <= 10'd0;
                    best_s[gk]   <= 10'h3FF;
                    best_e[gk]   <= 10'd0;
                    best_ink[gk] <= 10'd0;
                end else if (vsyncr_neg_flag) begin
                    run_act[gk]  <= 1'b0;
                    run_gap[gk]  <= 2'd0;
                    cur_ink[gk]  <= 10'd0;
                    best_s[gk]   <= 10'h3FF;
                    best_e[gk]   <= 10'd0;
                    best_ink[gk] <= 10'd0;
                end
                    // 每组只处理自己槽内的列。遇到第一列白点就开段，后续白点则更新右端点和计数。
                else if (scan_v) begin
                    if ((scan_x_q >= slot_lft[gk]) && (scan_x_q < slot_rgt[gk])) begin
                        if (scan_q) begin
                            run_gap[gk] <= 2'd0;
                            if (run_act[gk]) begin
                                cur_e[gk]   <= scan_x_q;
                                cur_ink[gk] <= cur_ink[gk] + 1'b1;
                            end else begin
                                run_act[gk] <= 1'b1;
                                cur_s[gk]   <= scan_x_q;
                                cur_e[gk]   <= scan_x_q;
                                cur_ink[gk] <= 10'd1;
                            end
                        end
                            // 允许笔画之间有一两列空白，连续第三列空白才结束本段。同分保留先出现的一段。
                        else if (run_act[gk]) begin
                            if (run_gap[gk] == 2'd2) begin
                                if (cur_ink[gk] > best_ink[gk]) begin
                                    best_s[gk]   <= cur_s[gk];
                                    best_e[gk]   <= cur_e[gk];
                                    best_ink[gk] <= cur_ink[gk];
                                end
                                run_act[gk] <= 1'b0;
                                run_gap[gk] <= 2'd0;
                            end else run_gap[gk] <= run_gap[gk] + 1'b1;
                        end
                    end
                        // 离开该槽时也要比较未结束的笔画段，避免遗漏靠近右边界的笔画。
                    else if (run_act[gk]) begin
                        if (cur_ink[gk] > best_ink[gk]) begin
                            best_s[gk]   <= cur_s[gk];
                            best_e[gk]   <= cur_e[gk];
                            best_ink[gk] <= cur_ink[gk];
                        end
                        run_act[gk] <= 1'b0;
                        run_gap[gk] <= 2'd0;
                    end
                end
        end
    endgenerate

    reg [9:0] char1_minw_r, char2_minw_r, char3_minw_r, char4_minw_r;
    reg [9:0] char5_minw_r, char6_minw_r, char7_minw_r;

    // 6  调整左右边界并限制缩小比例
    // 最小窗口宽度取 floor(槽宽 × 192 / 256)，约为原宽的 75%，防止细字被过度放大。
    reg [16:0] mwmul;

    always @(posedge clk) begin
        mwmul = (char1_line_right - char1_line_left) * 8'd192;
        char1_minw_r <= mwmul[16:8];
        mwmul = (char2_line_right - char2_line_left) * 8'd192;
        char2_minw_r <= mwmul[16:8];
        mwmul = (char3_line_right - char3_line_left) * 8'd192;
        char3_minw_r <= mwmul[16:8];
        mwmul = (char4_line_right - char4_line_left) * 8'd192;
        char4_minw_r <= mwmul[16:8];
        mwmul = (char5_line_right - char5_line_left) * 8'd192;
        char5_minw_r <= mwmul[16:8];
        mwmul = (char6_line_right - char6_line_left) * 8'd192;
        char6_minw_r <= mwmul[16:8];
        mwmul = (char7_line_right - char7_line_left) * 8'd192;
        char7_minw_r <= mwmul[16:8];
    end

    // 左右端点均指有白点的列。两端坐标差至少为 3，即包含两端时跨度至少有 4 列。
    localparam [9:0] INK_MIN_WIDTH = 10'd3;

    function automatic [19:0] refine_window;
        input [9:0]  ink_min;
        input [9:0]  ink_max;
        input [9:0]  slot_l;
        input [9:0]  slot_r;
        input [9:0]  min_w;
        reg   [9:0]  wl, wr;
        reg   [10:0] csum;
        reg   [9:0]  c;
        begin
            // 候选段的右端点是最后一列白点。转换为右开区间后，再向左右各扩一列。
            if ((ink_max > ink_min) && ((ink_max - ink_min) >= INK_MIN_WIDTH)) begin
                wl = ink_min > slot_l ? ink_min - 10'd1 : slot_l;
                wr = ink_max + 10'd2 < slot_r ? ink_max + 10'd2 : slot_r;

                // 若扩展后仍太窄，就以段中心为基准补足最小宽度，靠近槽边时改为贴边放置。
                if ((wr - wl) < min_w) begin
                    csum = {1'b0, ink_min} + {1'b0, ink_max} + 11'd1;
                    c    = csum[10:1];
                    if (c < (slot_l + (min_w >> 1))) begin
                        wl = slot_l;
                        wr = slot_l + min_w;
                    end else if ((c + min_w - (min_w >> 1)) > slot_r) begin
                        wr = slot_r;
                        wl = slot_r - min_w;
                    end else begin
                        wl = c - (min_w >> 1);
                        wr = wl + min_w;
                    end
                end
            end else begin
                wl = slot_l;
                wr = slot_r;
            end
            refine_window = {wl, wr};
        end
    endfunction

    // 组合计算和寄存分开，每个槽都有自己的左右坐标。
    wire [19:0] window1 = refine_window(
            best_s[1], best_e[1], char1_line_left, char1_line_right, char1_minw_r
    );

    wire [19:0] window2 = refine_window(
            best_s[2], best_e[2], char2_line_left, char2_line_right, char2_minw_r
    );

    wire [19:0] window3 = refine_window(
            best_s[3], best_e[3], char3_line_left, char3_line_right, char3_minw_r
    );

    wire [19:0] window4 = refine_window(
            best_s[4], best_e[4], char4_line_left, char4_line_right, char4_minw_r
    );

    wire [19:0] window5 = refine_window(
            best_s[5], best_e[5], char5_line_left, char5_line_right, char5_minw_r
    );

    wire [19:0] window6 = refine_window(
            best_s[6], best_e[6], char6_line_left, char6_line_right, char6_minw_r
    );

    wire [19:0] window7 = refine_window(
            best_s[7], best_e[7], char7_line_left, char7_line_right, char7_minw_r
    );

    // 只在 scan_done 时更新七组窗口。拼接结果的高 10 位是左边界，低 10 位是右边界。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            char1_left_use  <= 10'd0;
            char1_right_use <= 10'd0;
            char2_left_use  <= 10'd0;
            char2_right_use <= 10'd0;
            char3_left_use  <= 10'd0;
            char3_right_use <= 10'd0;
            char4_left_use  <= 10'd0;
            char4_right_use <= 10'd0;
            char5_left_use  <= 10'd0;
            char5_right_use <= 10'd0;
            char6_left_use  <= 10'd0;
            char6_right_use <= 10'd0;
            char7_left_use  <= 10'd0;
            char7_right_use <= 10'd0;
        end else if (scan_done) begin
            {char1_left_use, char1_right_use} <= window1;
            {char2_left_use, char2_right_use} <= window2;
            {char3_left_use, char3_right_use} <= window3;
            {char4_left_use, char4_right_use} <= window4;
            {char5_left_use, char5_right_use} <= window5;
            {char6_left_use, char6_right_use} <= window6;
            {char7_left_use, char7_right_use} <= window7;
        end

    // 7  用第 3 节的命中标志和格子索引累计白点数
    // 复位或帧同步下降沿清空计数器，随后每个命中的白点只累加到对应格子。
    integer i;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            for (i = 0; i < (HOR_SPLIT * VER_SPLIT); i = i + 1) begin
                char1_pixels[i] <= 16'd0;
                char2_pixels[i] <= 16'd0;
                char3_pixels[i] <= 16'd0;
                char4_pixels[i] <= 16'd0;
                char5_pixels[i] <= 16'd0;
                char6_pixels[i] <= 16'd0;
                char7_pixels[i] <= 16'd0;
            end
        end else if (vsyncr_neg_flag) begin
            for (i = 0; i < (HOR_SPLIT * VER_SPLIT); i = i + 1) begin
                char1_pixels[i] <= 16'd0;
                char2_pixels[i] <= 16'd0;
                char3_pixels[i] <= 16'd0;
                char4_pixels[i] <= 16'd0;
                char5_pixels[i] <= 16'd0;
                char6_pixels[i] <= 16'd0;
                char7_pixels[i] <= 16'd0;
            end
        end
            // 一次命中只更新对应索引的计数器。七个字符各有自己的计数器组。
        else begin
            if (char1_hit_r) char1_pixels[char1_idx_r] <= char1_pixels[char1_idx_r] + 1'b1;
            if (char2_hit_r) char2_pixels[char2_idx_r] <= char2_pixels[char2_idx_r] + 1'b1;
            if (char3_hit_r) char3_pixels[char3_idx_r] <= char3_pixels[char3_idx_r] + 1'b1;
            if (char4_hit_r) char4_pixels[char4_idx_r] <= char4_pixels[char4_idx_r] + 1'b1;
            if (char5_hit_r) char5_pixels[char5_idx_r] <= char5_pixels[char5_idx_r] + 1'b1;
            if (char6_hit_r) char6_pixels[char6_idx_r] <= char6_pixels[char6_idx_r] + 1'b1;
            if (char7_hit_r) char7_pixels[char7_idx_r] <= char7_pixels[char7_idx_r] + 1'b1;
        end

    // 8  比较白点占比，输出七组 40 位特征
    // 越过字符下边界后先算临时特征，行号达到下边界加 2 时再锁存结果。
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char1_eigenvalue_temp;
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char2_eigenvalue_temp;
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char3_eigenvalue_temp;
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char4_eigenvalue_temp;
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char5_eigenvalue_temp;
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char6_eigenvalue_temp;
    reg [(HOR_SPLIT*VER_SPLIT-1'b1):0] char7_eigenvalue_temp;
    integer                                n;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            for (n = 0; n < (HOR_SPLIT * VER_SPLIT); n = n + 1) begin
                char1_eigenvalue_temp[n] <= 1'b0;
                char2_eigenvalue_temp[n] <= 1'b0;
                char3_eigenvalue_temp[n] <= 1'b0;
                char4_eigenvalue_temp[n] <= 1'b0;
                char5_eigenvalue_temp[n] <= 1'b0;
                char6_eigenvalue_temp[n] <= 1'b0;
                char7_eigenvalue_temp[n] <= 1'b0;
            end
        end
        // 5 × 白点数 > 2 × 面积等价于白点占比严格大于 40%。例如 10 个像素中至少要有 5 个白点。
        else if (y_cnt > char_line_down) begin
            for (n = 0; n < (HOR_SPLIT * VER_SPLIT); n = n + 1) begin
                char1_eigenvalue_temp[n] <= (({3'd0, char1_pixels[n]} << 2) + {3'd0, char1_pixels[n]}) >
                    {2'd0, char1_total_pixels[n], 1'b0};
                char2_eigenvalue_temp[n] <= (({3'd0, char2_pixels[n]} << 2) + {3'd0, char2_pixels[n]}) >
                    {2'd0, char2_total_pixels[n], 1'b0};
                char3_eigenvalue_temp[n] <= (({3'd0, char3_pixels[n]} << 2) + {3'd0, char3_pixels[n]}) >
                    {2'd0, char3_total_pixels[n], 1'b0};
                char4_eigenvalue_temp[n] <= (({3'd0, char4_pixels[n]} << 2) + {3'd0, char4_pixels[n]}) >
                    {2'd0, char4_total_pixels[n], 1'b0};
                char5_eigenvalue_temp[n] <= (({3'd0, char5_pixels[n]} << 2) + {3'd0, char5_pixels[n]}) >
                    {2'd0, char5_total_pixels[n], 1'b0};
                char6_eigenvalue_temp[n] <= (({3'd0, char6_pixels[n]} << 2) + {3'd0, char6_pixels[n]}) >
                    {2'd0, char6_total_pixels[n], 1'b0};
                char7_eigenvalue_temp[n] <= (({3'd0, char7_pixels[n]} << 2) + {3'd0, char7_pixels[n]}) >
                    {2'd0, char7_total_pixels[n], 1'b0};
            end
        end

    // 行计数等于字符下边界加 2 时更新输出特征，其余时间保持，供后级逐个搜索模板。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            for (n = 0; n < (HOR_SPLIT * VER_SPLIT); n = n + 1) begin
                char1_eigenvalue[n] <= 1'b0;
                char2_eigenvalue[n] <= 1'b0;
                char3_eigenvalue[n] <= 1'b0;
                char4_eigenvalue[n] <= 1'b0;
                char5_eigenvalue[n] <= 1'b0;
                char6_eigenvalue[n] <= 1'b0;
                char7_eigenvalue[n] <= 1'b0;
            end
        end else if (y_cnt == char_line_down + 2) begin
            for (n = 0; n < (HOR_SPLIT * VER_SPLIT); n = n + 1) begin
                char1_eigenvalue[n] <= char1_eigenvalue_temp[n];
                char2_eigenvalue[n] <= char2_eigenvalue_temp[n];
                char3_eigenvalue[n] <= char3_eigenvalue_temp[n];
                char4_eigenvalue[n] <= char4_eigenvalue_temp[n];
                char5_eigenvalue[n] <= char5_eigenvalue_temp[n];
                char6_eigenvalue[n] <= char6_eigenvalue_temp[n];
                char7_eigenvalue[n] <= char7_eigenvalue_temp[n];
            end
        end

endmodule
