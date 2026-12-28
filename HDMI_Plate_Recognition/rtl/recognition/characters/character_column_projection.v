// 在字符高度范围内按列统计白点数，扫描投影曲线，估计七个字符的左右边界。
// 上层的特征提取采用按牌宽划分的字槽。可以把本模块的投影边界与比例槽作对照。

`timescale 1ns / 1ns

module character_column_projection #(
    parameter [9:0] IMG_HDISP = 10'd640,
    parameter [9:0] IMG_VDISP = 10'd480
) (
    input clk,
    input rst_n,
    input per_frame_vsync,
    input per_frame_href,
    input per_frame_clken,
    input per_img_Bit,

    // 上层传入字符区的上下边界，只累计严格位于两条边界之间的行。
    input      [9:0] vertical_start,
    input      [9:0] vertical_end,
    output reg [9:0] char1_line_left,
    output reg [9:0] char1_line_right,
    output reg [9:0] char2_line_left,
    output reg [9:0] char2_line_right,
    output reg [9:0] char3_line_left,
    output reg [9:0] char3_line_right,
    output reg [9:0] char4_line_left,
    output reg [9:0] char4_line_right,
    output reg [9:0] char5_line_left,
    output reg [9:0] char5_line_right,
    output reg [9:0] char6_line_left,
    output reg [9:0] char6_line_right,
    output reg [9:0] char7_line_left,
    output reg [9:0] char7_line_right,
    output           post_frame_vsync,
    output           post_frame_href,
    output           post_frame_clken,
    output           post_img_Bit
);

    // 1  对齐输入视频并生成行列坐标
    // 像素与控制信号一起经过两级寄存，便于同时使用当前和上一拍的采样值。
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

    // 帧同步下降沿开始新帧，行有效下降沿结束一行，上升的帧同步用于发布边界。
    wire vsync_pos_flag;
    wire vsync_neg_flag;
    wire hrefr_neg_flag;
    assign vsync_pos_flag = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsync_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_neg_flag = (~per_frame_href_r) & per_frame_href_r2;

    // 在有效像素上推进列计数器。每行结束后，列号归零、行号递增。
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

    // 保留延迟一拍和两拍的坐标，分别用于写回列计数和计算边缘位置。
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

    // 2  以列号为 RAM 地址，读出旧值、累加像素并写回
    // 像素使能经过 clken_d1 和 ram_wr 两级寄存，控制投影 RAM 的写口。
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

    // 第一行把各列清零，其余行在高度窗口内累加白点，窗口外回写原计数。
    assign
        ram_wr_data = (y_cnt == 10'd0) ? 10'd0 : ((y_cnt > vertical_start) && (y_cnt < vertical_end)) ?
        (ram_rd_data + per_img_Bit_r) : ram_rd_data;

    // 每个 RAM 地址代表一列。读口用当前列号，写口用寄存后的列号。
    projection_count_ram u_projection_count_ram (
        .clka (clk),
        .wea  (ram_wr),
        .addra(x_cnt_d1),
        .dina (ram_wr_data),
        .clkb (clk),
        .addrb(x_cnt),
        .doutb(ram_rd_data)
    );

    // 3  扫描列投影，检测笔画的左右边缘
    // 比较相隔两个有效采样的 d3 和 d1。由空白进入笔画产生 char_posedge，离开时产生 char_negedge。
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

    // 先把七对边界保存在内部寄存器中，等整帧搜索结束后再一起发布。
    reg [5:0] char_edge_cnt;
    reg [9:0] max1_line_left;
    reg [9:0] max1_line_right;
    reg [9:0] max2_line_left;
    reg [9:0] max2_line_right;
    reg [9:0] max3_line_left;
    reg [9:0] max3_line_right;
    reg [9:0] max4_line_left;
    reg [9:0] max4_line_right;
    reg [9:0] max5_line_left;
    reg [9:0] max5_line_right;
    reg [9:0] max6_line_left;
    reg [9:0] max6_line_right;
    reg [9:0] max7_line_left;
    reg [9:0] max7_line_right;

    // 从 0 跳到至少 5 个白点视作进入笔画，由至少 5 个白点降到 0 视作离开。
    wire char_posedge;
    wire char_negedge;
    assign char_posedge = (rd_data_d3 == 10'd0 && rd_data_d1 >= 10'd5);
    assign char_negedge = (rd_data_d3 >= 10'd5 && rd_data_d1 == 10'd0);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            char_edge_cnt   <= 6'd0;
            max1_line_left  <= 10'd0;
            max1_line_right <= 10'd0;
            max2_line_left  <= 10'd0;
            max2_line_right <= 10'd0;
            max3_line_left  <= 10'd0;
            max3_line_right <= 10'd0;
            max4_line_left  <= 10'd0;
            max4_line_right <= 10'd0;
            max5_line_left  <= 10'd0;
            max5_line_right <= 10'd0;
            max6_line_left  <= 10'd0;
            max6_line_right <= 10'd0;
            max7_line_left  <= 10'd0;
            max7_line_right <= 10'd0;
        end
            // 在最后一行扫描整张列投影表。用 x_cnt_r 减 2 补偿数据经过寄存器的延迟。
        else if (per_frame_clken) begin
            if (y_cnt == IMG_VDISP - 1'b1) begin
                case (char_edge_cnt)

                    // 状态 0 和 1 确定第一位的两侧，并在下一次进入笔画时记下第二位左端。
                    6'd0: begin
                        max1_line_left <= char_posedge ? (x_cnt_r - 2) : max1_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max1_line_right <= x_cnt_r - 2;
                        end
                    end
                    6'd1: begin
                        max1_line_right <= char_negedge ? (x_cnt_r - 2) : max1_line_right;
                        if (char_posedge) begin
                            char_edge_cnt  <= char_edge_cnt + 1'b1;
                            max2_line_left <= x_cnt_r - 2;
                        end
                    end
                    6'd2: begin
                        max2_line_left <= char_posedge ? (x_cnt_r - 2) : max2_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max2_line_right <= x_cnt_r - 2;
                        end
                    end

                    // 第二位之后跳过一段前景作为分隔点。若分隔点缺失，后面的字符可能发生错位。
                    6'd3: begin
                        max2_line_right <= char_negedge ? (x_cnt_r - 2) : max2_line_right;
                        if (char_posedge) begin
                            char_edge_cnt <= char_edge_cnt + 1'b1;
                        end
                    end
                    6'd4: begin
                        if (char_negedge) begin
                            char_edge_cnt <= char_edge_cnt + 1'b1;
                        end
                    end
                    6'd5: begin
                        if (char_posedge) begin
                            char_edge_cnt  <= char_edge_cnt + 1'b1;
                            max3_line_left <= x_cnt_r - 2;
                        end
                    end

                    // 从第三位开始，偶数状态寻找右端，奇数状态寻找下一位左端。
                    6'd6: begin
                        max3_line_left <= char_posedge ? (x_cnt_r - 2) : max3_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max3_line_right <= x_cnt_r - 2;
                        end
                    end
                    6'd7: begin
                        max3_line_right <= char_negedge ? (x_cnt_r - 2) : max3_line_right;
                        if (char_posedge) begin
                            char_edge_cnt  <= char_edge_cnt + 1'b1;
                            max4_line_left <= x_cnt_r - 2;
                        end
                    end
                    6'd8: begin
                        max4_line_left <= char_posedge ? (x_cnt_r - 2) : max4_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max4_line_right <= x_cnt_r - 2;
                        end
                    end
                    6'd9: begin
                        max4_line_right <= char_negedge ? (x_cnt_r - 2) : max4_line_right;
                        if (char_posedge) begin
                            char_edge_cnt  <= char_edge_cnt + 1'b1;
                            max5_line_left <= x_cnt_r - 2;
                        end
                    end

                    // 第五、第六位沿用相同的边沿判断，状态编号比字符位置增长得更快。
                    6'd10: begin
                        max5_line_left <= char_posedge ? (x_cnt_r - 2) : max5_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max5_line_right <= x_cnt_r - 2;
                        end
                    end
                    6'd11: begin
                        max5_line_right <= char_negedge ? (x_cnt_r - 2) : max5_line_right;
                        if (char_posedge) begin
                            char_edge_cnt  <= char_edge_cnt + 1'b1;
                            max6_line_left <= x_cnt_r - 2;
                        end
                    end
                    6'd12: begin
                        max6_line_left <= char_posedge ? (x_cnt_r - 2) : max6_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max6_line_right <= x_cnt_r - 2;
                        end
                    end
                    6'd13: begin
                        max6_line_right <= char_negedge ? (x_cnt_r - 2) : max6_line_right;
                        if (char_posedge) begin
                            char_edge_cnt  <= char_edge_cnt + 1'b1;
                            max7_line_left <= x_cnt_r - 2;
                        end
                    end

                    // 第七位只有右端需要继续更新，找到后停留在最后一个状态。
                    6'd14: begin
                        max7_line_left <= char_posedge ? (x_cnt_r - 2) : max7_line_left;
                        if (char_negedge) begin
                            char_edge_cnt   <= char_edge_cnt + 1'b1;
                            max7_line_right <= x_cnt_r - 2;
                        end
                    end
                    6'd15: begin
                        max7_line_right <= char_negedge ? (x_cnt_r - 2) : max7_line_right;
                    end
                    default: char_edge_cnt <= 6'd0;
                endcase
            end else begin
                char_edge_cnt <= 6'd0;
            end
        end

    // 4  帧同步上升沿一起锁存七对边界
    // 缺少某个边沿时，相应的内部寄存器可能保留旧值。观察分隔点是否被检测到有助于解释后续错位。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            char1_line_left  <= 10'd0;
            char1_line_right <= 10'd0;
            char2_line_left  <= 10'd0;
            char2_line_right <= 10'd0;
            char3_line_left  <= 10'd0;
            char3_line_right <= 10'd0;
            char4_line_left  <= 10'd0;
            char4_line_right <= 10'd0;
            char5_line_left  <= 10'd0;
            char5_line_right <= 10'd0;
            char6_line_left  <= 10'd0;
            char6_line_right <= 10'd0;
            char7_line_left  <= 10'd0;
            char7_line_right <= 10'd0;
        end else if (vsync_pos_flag) begin
            char1_line_left  <= max1_line_left;
            char1_line_right <= max1_line_right;
            char2_line_left  <= max2_line_left;
            char2_line_right <= max2_line_right;
            char3_line_left  <= max3_line_left;
            char3_line_right <= max3_line_right;
            char4_line_left  <= max4_line_left;
            char4_line_right <= max4_line_right;
            char5_line_left  <= max5_line_left;
            char5_line_right <= max5_line_right;
            char6_line_left  <= max6_line_left;
            char6_line_right <= max6_line_right;
            char7_line_left  <= max7_line_left;
            char7_line_right <= max7_line_right;
        end

endmodule
