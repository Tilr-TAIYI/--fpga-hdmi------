// 水平投影沿每一行统计前景像素数，用行计数的变化估计车牌上、下边界。
// 本模块与垂直投影并行处理同一幅膨胀后的二值图。

`timescale 1ns / 1ns

module plate_row_projection #(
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
    output reg [9:0] max_line_up,
    output reg [9:0] max_line_down,
    input      [9:0] horizon_start,
    input      [9:0] horizon_end
);

    // 1  逐像素转发二值图，同时为下一帧统计边界。
    reg [9:0] max_pixel_up;
    reg [9:0] max_pixel_down;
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

    // 比较相邻两拍的同步信号，得到帧同步和行有效信号的边沿。
    wire vsync_pos_flag;
    wire vsync_neg_flag;
    wire hrefr_pos_flag;
    wire hrefr_neg_flag;
    assign vsync_pos_flag = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsync_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_pos_flag = per_frame_href_r & (~per_frame_href_r2);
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

    reg [9:0] x_cnt_r;
    reg [9:0] y_cnt_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_cnt_r <= 10'd0;
            y_cnt_r <= 10'd0;
        end else begin
            x_cnt_r <= x_cnt;
            y_cnt_r <= y_cnt;
        end
    end

    // 3  按行累加。每行反复写同一地址，行末留下该行的累计值。
    reg        ram_wr;
    reg  [9:0] ram_wr_data;
    wire [9:0] ram_rd_data;
    wire [9:0] ram_wr_addr;
    wire [9:0] ram_rd_addr;

    // 最后一行只读取投影结果，停止写入。其余行由延迟后的像素使能控制写入。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ram_wr <= 1'b0;
        end else if (per_frame_clken && (y_cnt != IMG_VDISP - 1'b1)) ram_wr <= 1'b1;
        else ram_wr <= 1'b0;
    end

    // 每行开始时清零累加器。定位链只统计 10 < x < 630 的前景像素。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ram_wr_data <= 10'd0;
        end else if (y_cnt == 10'd0) ram_wr_data <= 10'd0;
        else if (hrefr_pos_flag) ram_wr_data <= 10'd0;
        else if ((x_cnt > horizon_start) && (x_cnt < horizon_end))
            ram_wr_data <= ram_wr_data + per_img_Bit_r;
    end

    // 首行用列号遍历 RAM 清零，中间各行按行号写回累计数。
    // 最后一行再次用列号扫表，此时 RAM 地址表示被统计的行号。
    // 例如地址 50 存放第 50 行的计数。这里利用了每行 640 拍足以遍历 480 行。
    assign ram_wr_addr = (y_cnt == 10'd0) ? x_cnt : y_cnt_r;
    assign ram_rd_addr = ((y_cnt == 10'd0) || (y_cnt == IMG_VDISP - 1'b1)) ? x_cnt : y_cnt;
    projection_count_ram u_projection_count_ram (
        .clka (clk),
        .wea  (ram_wr),
        .addra(ram_wr_addr),
        .dina (ram_wr_data),
        .clkb (clk),
        .addrb(ram_rd_addr),
        .doutb(ram_rd_data)
    );

    // 把相邻的投影值依次存入寄存器，d2 保存的样本早于 d1。
    reg [9:0] rd_data_d1;
    reg [9:0] rd_data_d2;
    reg [9:0] rd_data_d3;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_data_d1 <= 10'd0;
            rd_data_d2 <= 10'd0;
        end else if (per_frame_clken) begin
            rd_data_d1 <= ram_rd_data;
            rd_data_d2 <= rd_data_d1;
            rd_data_d3 <= rd_data_d2;
        end
    end

    // 4  在最后一行查找投影曲线的变化点，d2 比 d1 早一个样本。
    reg [9:0] max_num1;
    reg [9:0] max_y1;
    reg [9:0] max_num2;
    reg [9:0] max_y2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            max_y1   <= 10'd0;
            max_num1 <= 10'd0;
            max_y2   <= 10'd0;
            max_num2 <= 10'd0;
        end else if (per_frame_clken) begin
            if (y_cnt == IMG_VDISP - 1'b1 && x_cnt_r >= 10'd6) begin

                // 较早的计数须大于 30。上边界取首次满足条件的下降点，下边界随上升点更新。
                // 扫表坐标用 x_cnt_r 减 3，结果表示纵向位置。
                if ((rd_data_d2 > rd_data_d1) && (rd_data_d2 > 10'd30) && (max_y1 == 10'd0)) begin
                    max_y1   <= x_cnt_r - 3;
                    max_num1 <= rd_data_d1;
                end
                if ((rd_data_d2 < rd_data_d1) && (rd_data_d2 > 10'd30)) begin
                    max_y2   <= x_cnt_r - 3;
                    max_num2 <= rd_data_d1;
                end
            end
        end else if (vsync_neg_flag) begin
            max_y1   <= 10'd0;
            max_num1 <= 10'd0;
            max_y2   <= 10'd0;
            max_num2 <= 10'd0;
        end
    end

    // 5  帧同步上升沿锁存边界。下一帧扫描期间保持输出，内部候选在下降沿清零。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            max_line_up    <= 10'd0;
            max_line_down  <= 10'd0;
            max_pixel_up   <= 10'd0;
            max_pixel_down <= 10'd0;
        end else if (vsync_pos_flag) begin
            max_line_up    <= max_y1;
            max_pixel_up   <= max_num1;
            max_line_down  <= max_y2;
            max_pixel_down <= max_num2;
        end
    end

endmodule
