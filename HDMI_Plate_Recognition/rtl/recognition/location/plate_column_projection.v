// 垂直投影按列累计前景像素数，沿水平方向扫描各列的计数变化，估计车牌左、右边界。

`timescale 1ns / 1ns

module plate_column_projection #(
    parameter [9:0] IMG_HDISP = 10'd640,
    parameter [9:0] IMG_VDISP = 10'd480
) (
    input            clk,
    input            rst_n,
    input            per_frame_vsync,
    input            per_frame_href,
    input            per_frame_clken,
    input            per_img_Bit,
    output           post_frame_vsync,
    output           post_frame_href,
    output           post_frame_clken,
    output           post_img_Bit,
    output reg [9:0] max_line_left,
    output reg [9:0] max_line_right,
    input      [9:0] vertical_start,
    input      [9:0] vertical_end
);

    // 1  逐像素转发二值图，同时为下一帧统计边界。
    reg [9:0] max_pixel_left;
    reg [9:0] max_pixel_right;
    reg       per_frame_vsync_r;
    reg       per_frame_href_r;
    reg       per_frame_clken_r;
    reg       per_img_Bit_r;
    reg       per_frame_vsync_r2;
    reg       per_frame_href_r2;
    reg       per_frame_clken_r2;
    reg       per_img_Bit_r2;

    // 像素输入 → 后缀 _r → 后缀 _r2 → 像素输出。两组寄存器在同一个时钟沿更新。
    assign post_frame_vsync = per_frame_vsync_r2;
    assign post_frame_href  = per_frame_href_r2;
    assign post_frame_clken = per_frame_clken_r2;
    assign post_img_Bit     = per_img_Bit_r2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r2 <= 0;
            per_frame_href_r2  <= 0;
            per_frame_clken_r2 <= 0;
            per_img_Bit_r2     <= 0;
        end else begin
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_img_Bit_r2     <= per_img_Bit_r;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r <= 0;
            per_frame_href_r  <= 0;
            per_frame_clken_r <= 0;
            per_img_Bit_r     <= 0;
        end else begin
            per_frame_vsync_r <= per_frame_vsync;
            per_frame_href_r  <= per_frame_href;
            per_frame_clken_r <= per_frame_clken;
            per_img_Bit_r     <= per_img_Bit;
        end
    end

    // 比较相邻两拍，区分帧同步上升沿、下降沿和行结束事件。
    wire vsync_pos_flag;
    wire vsync_neg_flag;
    wire hrefr_neg_flag;
    assign vsync_pos_flag = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsync_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_neg_flag = (~per_frame_href_r) & per_frame_href_r2;

    // 2  帧同步下降沿清零坐标。行内按像素使能推进 x，行结束时推进 y。
    reg [9:0] x_cnt;
    reg [9:0] y_cnt;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (vsync_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (hrefr_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= y_cnt + 1'b1;
        end else if (per_frame_clken_r) begin
            x_cnt <= x_cnt + 1'b1;
        end
    end

    // x_cnt_d1 用于写回 RAM，x_cnt_r 用于记录边界位置。
    reg [9:0] x_cnt_d1;
    reg [9:0] y_cnt_d1;
    reg [9:0] x_cnt_r;
    reg [9:0] y_cnt_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_cnt_r <= 10'd0;
            y_cnt_r <= 10'd0;
        end else begin
            x_cnt_d1 <= x_cnt;
            x_cnt_r  <= x_cnt_d1;
            y_cnt_d1 <= y_cnt;
            y_cnt_r  <= y_cnt_d1;
        end
    end

    // 3  按列读出旧计数，加上当前前景位后写回同一列。
    // 写使能延迟两级，和 per_img_Bit_r2 对齐。每个地址只在经过该列时更新。
    reg        clken_d1;
    reg        ram_wr;
    wire [9:0] ram_wr_data;
    wire [9:0] ram_rd_data;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clken_d1 <= 1'b0;
            ram_wr   <= 1'b0;
        end else if (per_frame_clken) begin
            clken_d1 <= 1'b1;
            ram_wr   <= clken_d1;
        end else begin
            clken_d1 <= 1'b0;
            ram_wr   <= clken_d1;
        end
    end

    // 首行把计数清零。定位链只在 10 < y < 470 时累加前景像素，其他行保留旧值。
    assign ram_wr_data = (y_cnt == 10'd0) ? 10'd0 :
                         ((y_cnt > vertical_start) && (y_cnt < vertical_end)) ?
                         (ram_rd_data + per_img_Bit_r2) : ram_rd_data;

    // 每列占一个 RAM 地址。用当前列号读出计数，再用延迟的列号写回。
    projection_count_ram u_projection_count_ram (
        .clka (clk),
        .wea  (ram_wr),
        .addra(x_cnt_d1),
        .dina (ram_wr_data),
        .clkb (clk),
        .addrb(x_cnt),
        .doutb(ram_rd_data)
    );

    // 按像素使能保存连续的列计数。边界判定只比较其中相邻的 d2 和 d1。
    reg [9:0] rd_data_d1;
    reg [9:0] rd_data_d2;
    reg [9:0] rd_data_d3;
    reg [9:0] rd_data_d4;
    reg [9:0] rd_data_d5;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_data_d1 <= 10'd0;
            rd_data_d2 <= 10'd0;
            rd_data_d3 <= 10'd0;
            rd_data_d4 <= 10'd0;
            rd_data_d5 <= 10'd0;
        end else if (per_frame_clken) begin
            rd_data_d1 <= ram_rd_data;
            rd_data_d2 <= rd_data_d1;
            rd_data_d3 <= rd_data_d2;
            rd_data_d4 <= rd_data_d3;
            rd_data_d5 <= rd_data_d4;
        end
    end

    // 4  在最后一行查找投影曲线的变化点，d2 比 d1 早一个样本。
    reg [9:0] max_num1;
    reg [9:0] max_x1;
    reg [9:0] max_num2;
    reg [9:0] max_x2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            max_num1 <= 10'd0;
            max_x1   <= 10'd0;
            max_num2 <= 10'd0;
            max_x2   <= 10'd0;
        end else if (per_frame_clken) begin
            if (y_cnt == IMG_VDISP - 1'b1 && x_cnt_r >= 10'd6) begin

                // 较早的计数须大于 30。左边界取首次满足条件的下降点，右边界随上升点更新。
                // 这里的 x_cnt_r 已延迟两拍。再减 2，把判定位置换算回被扫描的列号。
                if ((rd_data_d2 > rd_data_d1) && (rd_data_d2 > 10'd30) && (max_x1 == 10'd0)) begin
                    max_x1   <= x_cnt_r - 2;
                    max_num1 <= rd_data_d1;
                end
                if ((rd_data_d2 < rd_data_d1) && (rd_data_d2 > 10'd30)) begin
                    max_x2   <= x_cnt_r - 2;
                    max_num2 <= rd_data_d1;
                end
            end
        end else if (vsync_neg_flag) begin
            max_num1 <= 10'd0;
            max_x1   <= 10'd0;
            max_num2 <= 10'd0;
            max_x2   <= 10'd0;
        end
    end

    // 5  帧同步上升沿锁存边界。下一帧扫描期间保持输出，内部候选在下降沿清零。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            max_line_left   <= 10'd0;
            max_line_right  <= 10'd0;
            max_pixel_left  <= 10'd0;
            max_pixel_right <= 10'd0;
        end else if (vsync_pos_flag) begin
            max_line_left   <= max_x1;
            max_pixel_left  <= max_num1;
            max_line_right  <= max_x2;
            max_pixel_right <= max_num2;
        end
    end

endmodule
