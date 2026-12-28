// 在给定横向范围内逐行统计白点数，估计字符区域的上下边界。
// 行投影和列投影并行处理同一幅二值图。当前字槽的上下界按车牌高度计算，行投影结果供对照。

`timescale 1ns / 1ns

module character_row_projection #(
    parameter [9:0] IMG_HDISP = 10'd640,
    parameter [9:0] IMG_VDISP = 10'd480
) (
    input             clk,
    input             rst_n,
    input             per_frame_vsync,
    input             per_frame_href,
    input             per_frame_clken,
    input             per_img_Bit,
    output wire       post_frame_vsync,
    output wire       post_frame_href,
    output wire       post_frame_clken,
    output wire       post_img_Bit,
    output reg  [9:0] max_line_up,
    output reg  [9:0] max_line_down,
    input       [9:0] horizon_start,
    input       [9:0] horizon_end
);

    // 1  对齐二值像素和控制信号，在帧同步上升沿复位坐标
    // 像素、帧同步、行有效和像素使能都经过两级寄存器。
    reg per_frame_vsync_r;
    reg per_frame_href_r;
    reg per_frame_clken_r;
    reg per_img_Bit_r;
    reg per_frame_vsync_r2;
    reg per_frame_href_r2;
    reg per_frame_clken_r2;
    reg per_img_Bit_r2;
    assign post_frame_vsync = per_frame_vsync_r2;
    assign post_frame_href  = per_frame_href_r2;
    assign post_frame_clken = per_frame_clken_r2;
    assign post_img_Bit     = per_img_Bit_r2;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r2 <= 1'b0;
            per_frame_href_r2  <= 1'b0;
            per_frame_clken_r2 <= 1'b0;
            per_img_Bit_r2     <= 1'b0;
        end else begin
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_img_Bit_r2     <= per_img_Bit_r;
        end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r <= 1'b0;
            per_frame_href_r  <= 1'b0;
            per_frame_clken_r <= 1'b0;
            per_img_Bit_r     <= 1'b0;
        end else begin
            per_frame_vsync_r <= per_frame_vsync;
            per_frame_href_r  <= per_frame_href;
            per_frame_clken_r <= per_frame_clken;
            per_img_Bit_r     <= per_img_Bit;
        end

    // 用前后两级信号检测边沿，一个边沿只产生一个时钟宽度的标志。
    wire vsync_pos_flag;
    wire vsync_neg_flag;
    wire hrefr_pos_flag;
    wire hrefr_neg_flag;
    assign vsync_pos_flag = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsync_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_pos_flag = per_frame_href_r & (~per_frame_href_r2);
    assign hrefr_neg_flag = (~per_frame_href_r) & per_frame_href_r2;

    // 本模块在帧同步上升沿清零坐标。每行结束后行号加一，有效像素到来时列号加一。
    reg [9:0] x_cnt;
    reg [9:0] y_cnt;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (vsync_pos_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (hrefr_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= y_cnt + 1'b1;
        end else if (per_frame_clken_r) begin
            x_cnt <= x_cnt + 1'b1;
        end

    // 保存前一拍坐标，给投影存储器写地址和后面的边界计算使用。
    reg [9:0] x_cnt_r;
    reg [9:0] y_cnt_r;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x_cnt_r <= 10'd0;
            y_cnt_r <= 10'd0;
        end else begin
            x_cnt_r <= x_cnt;
            y_cnt_r <= y_cnt;
        end

    // 2  将每行的白点总数写入投影 RAM
    // 第一行用于清零。中间各行在同一行地址反复写入当前累计值，最后一行停止写入并读表。
    reg        ram_wr;
    reg  [9:0] ram_wr_data;
    wire [9:0] ram_rd_data;
    wire [9:0] ram_wr_addr;
    wire [9:0] ram_rd_addr;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) ram_wr <= 1'b0;
        else if (per_frame_clken && (y_cnt != IMG_VDISP - 1'b1)) ram_wr <= 1'b1;
        else ram_wr <= 1'b0;

    // 每行开始时清空累加器，只在 horizon_start 与 horizon_end 之间累加二值像素。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ram_wr_data <= 10'd0;
        end else if (y_cnt == 10'd0) ram_wr_data <= 10'd0;
        else if (hrefr_pos_flag) ram_wr_data <= 10'd0;
        else if ((x_cnt > horizon_start) && (x_cnt < horizon_end))
            ram_wr_data <= ram_wr_data + per_img_Bit_r;
    end

    // 最后一行用横坐标 x_cnt 扫描 RAM，此时地址代表待检查的行号。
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

    // 3  在最后一行检查相邻投影值，找出上下边界
    // 三拍缓存保留连续的计数值，便于检测笔画密度的突变。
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

    // 用 edge_cnt 记录搜索进度。上边界候选保存在 min_y_first，下边界候选保存在 min_y_last。
    reg [9:0] max_y_first;
    reg [9:0] min_y_first;
    reg [9:0] min_y_last;
    reg [9:0] max_y_last;
    reg [3:0] edge_cnt;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            max_y_first <= 10'd0;
            min_y_first <= 10'd0;
            min_y_last  <= 10'd0;
            max_y_last  <= 10'd0;
            edge_cnt    <= 4'd0;
        end else if (per_frame_clken) begin
            // 在图像最后一行搜索。此时扫描到的表地址代表纵坐标，减 3 用于补偿流水延迟。
            if (y_cnt == IMG_VDISP - 1'b1) begin
                case (edge_cnt)

                    // 状态 0 检查从零到高密度的突变，或超过 30 个白点后的下降。
                    4'd0: begin
                        if (rd_data_d3 == 10'd0 && rd_data_d1 > 10'd150) begin
                            min_y_first <= x_cnt_r - 3;
                            edge_cnt    <= edge_cnt + 1'b1;
                        end else if ((rd_data_d2 > rd_data_d1) && (rd_data_d2 > 10'd30)) begin
                            max_y_first <= x_cnt_r - 3;
                            edge_cnt    <= edge_cnt + 1'b1;
                        end
                    end

                    // 状态 1 和 2 依次记录两次增幅超过 8 的位置。
                    4'd1: begin
                        if (rd_data_d2 + 10'd8 < rd_data_d1) begin
                            min_y_first <= x_cnt_r - 3;
                            edge_cnt    <= edge_cnt + 1'b1;
                        end
                    end
                    4'd2: begin
                        if (rd_data_d2 + 10'd8 < rd_data_d1) begin
                            min_y_last <= x_cnt_r - 3;
                            edge_cnt   <= edge_cnt + 1'b1;
                        end
                    end

                    // 状态 3 等待较高投影值回落。状态 4 继续检查后续变化，允许修正下边界。
                    4'd3: begin
                        if ((rd_data_d2 > rd_data_d1) && (rd_data_d2 > 10'd30)) begin
                            max_y_last <= x_cnt_r - 3;
                            edge_cnt   <= edge_cnt + 1'b1;
                        end
                    end
                    4'd4: begin
                        if (rd_data_d1 == 10'd0 && rd_data_d3 >= 10'd150) min_y_last <= x_cnt_r - 3;
                        else if ((rd_data_d2 + 10'd8 < rd_data_d1) && (rd_data_d2 != 10'd0)) begin
                            min_y_last <= x_cnt_r - 3;
                            edge_cnt   <= 4'd3;
                        end
                    end
                    default: edge_cnt <= 4'd0;
                endcase
            end else begin
                edge_cnt <= 4'd0;
            end
        end else if (vsync_neg_flag) begin
            max_y_first <= 10'd0;
            min_y_first <= 10'd0;
            min_y_last  <= 10'd0;
            max_y_last  <= 10'd0;
        end

    // 4  在帧同步上升沿锁存搜索结果
    // 输出使用 min_y_first 与 min_y_last。帧同步下降沿清空内部候选，输出保持到下次锁存。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            max_line_up   <= 10'd0;
            max_line_down <= 10'd0;
        end else if (vsync_pos_flag) begin
            max_line_up   <= min_y_first;
            max_line_down <= min_y_last;
        end

endmodule
