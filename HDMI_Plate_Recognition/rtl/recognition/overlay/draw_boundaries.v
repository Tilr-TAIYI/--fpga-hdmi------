// 在原始 RGB565 像素流上画出车牌框和七个字符槽。用颜色区分左、右边界，便于检查分槽位置。
module draw_boundaries #(
    // 线宽以像素为单位。plate_recognition 例化时把车牌框设为 2，字符线设为 1。
    parameter [9:0] PLATE_WIDTH = 10'd5,
    parameter [9:0] CHAR_WIDTH  = 10'd3
) (
    input             clk,
    input             rst_n,
    input             per_frame_vsync,
    input             per_frame_href,
    input             per_frame_clken,
    input      [15:0] per_frame_rgb,
    input      [9:0]  plate_boarder_up,
    input      [9:0]  plate_boarder_down,
    input      [9:0]  plate_boarder_left,
    input      [9:0]  plate_boarder_right,
    input             plate_exist_flag,
    input      [9:0]  char_line_up,
    input      [9:0]  char_line_down,
    input      [9:0]  char1_line_left,
    input      [9:0]  char1_line_right,
    input      [9:0]  char2_line_left,
    input      [9:0]  char2_line_right,
    input      [9:0]  char3_line_left,
    input      [9:0]  char3_line_right,
    input      [9:0]  char4_line_left,
    input      [9:0]  char4_line_right,
    input      [9:0]  char5_line_left,
    input      [9:0]  char5_line_right,
    input      [9:0]  char6_line_left,
    input      [9:0]  char6_line_right,
    input      [9:0]  char7_line_left,
    input      [9:0]  char7_line_right,
    output            post_frame_vsync,
    output            post_frame_href,
    output            post_frame_clken,
    output reg [15:0] post_frame_rgb
);

    // 1  第一级保存底图，第二级选择颜色。同步信号经过两级寄存，与着色后的像素对齐。
    reg        per_frame_vsync_r;
    reg        per_frame_href_r;
    reg        per_frame_clken_r;
    reg [15:0] per_frame_rgb_r;
    reg        per_frame_vsync_r2;
    reg        per_frame_href_r2;
    reg        per_frame_clken_r2;
    reg [15:0] per_frame_rgb_r2;
    assign post_frame_vsync = per_frame_vsync_r2;
    assign post_frame_href  = per_frame_href_r2;
    assign post_frame_clken = per_frame_clken_r2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r2 <= 0;
            per_frame_href_r2  <= 0;
            per_frame_clken_r2 <= 0;
            per_frame_rgb_r2   <= 0;
        end else begin
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_frame_rgb_r2   <= per_frame_rgb_r;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r <= 0;
            per_frame_href_r  <= 0;
            per_frame_clken_r <= 0;
            per_frame_rgb_r   <= 0;
        end else begin
            per_frame_vsync_r <= per_frame_vsync;
            per_frame_href_r  <= per_frame_href;
            per_frame_clken_r <= per_frame_clken;
            per_frame_rgb_r   <= per_frame_rgb;
        end
    end

    // 2  坐标以识别区左上角为原点。帧同步上升沿重置坐标，行有效下降沿换行。
    wire vsync_pos_flag;
    wire vsync_neg_flag;
    wire href_pos_flag;
    wire hrefr_neg_flag;
    assign vsync_pos_flag = per_frame_vsync & (~per_frame_vsync_r);
    assign vsync_neg_flag = (~per_frame_vsync) & per_frame_vsync_r;
    assign href_pos_flag  = per_frame_href_r & (~per_frame_href_r2);
    assign hrefr_neg_flag = (~per_frame_href_r) & per_frame_href_r2;

    // 横坐标只在像素使能有效时推进，行间的空闲时钟不计入图像宽度。
    reg [9:0] x_cnt;
    reg [9:0] y_cnt;

    always @(posedge clk or negedge rst_n) begin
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
    end

    // 3  车牌框、字符槽和有牌标志一起寄存。
    // 这里显示上层分配的槽边界，特征提取器在各槽内还会细调采样范围。
    reg [9:0] plate_boarder_up_r;
    reg [9:0] plate_boarder_down_r;
    reg [9:0] plate_boarder_left_r;
    reg [9:0] plate_boarder_right_r;
    reg       plate_exist_flag_r;
    reg [9:0] char_line_up_r;
    reg [9:0] char_line_down_r;
    reg [9:0] char1_line_left_r;
    reg [9:0] char1_line_right_r;
    reg [9:0] char2_line_left_r;
    reg [9:0] char2_line_right_r;
    reg [9:0] char3_line_left_r;
    reg [9:0] char3_line_right_r;
    reg [9:0] char4_line_left_r;
    reg [9:0] char4_line_right_r;
    reg [9:0] char5_line_left_r;
    reg [9:0] char5_line_right_r;
    reg [9:0] char6_line_left_r;
    reg [9:0] char6_line_right_r;
    reg [9:0] char7_line_left_r;
    reg [9:0] char7_line_right_r;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            plate_boarder_up_r    <= 10'd0;
            plate_boarder_down_r  <= 10'd0;
            plate_boarder_left_r  <= 10'd0;
            plate_boarder_right_r <= 10'd0;
            plate_exist_flag_r    <= 1'b0;
            char_line_up_r        <= 10'd0;
            char_line_down_r      <= 10'd0;
            char1_line_left_r     <= 10'd0;
            char1_line_right_r    <= 10'd0;
            char2_line_left_r     <= 10'd0;
            char2_line_right_r    <= 10'd0;
            char3_line_left_r     <= 10'd0;
            char3_line_right_r    <= 10'd0;
            char4_line_left_r     <= 10'd0;
            char4_line_right_r    <= 10'd0;
            char5_line_left_r     <= 10'd0;
            char5_line_right_r    <= 10'd0;
            char6_line_left_r     <= 10'd0;
            char6_line_right_r    <= 10'd0;
            char7_line_left_r     <= 10'd0;
            char7_line_right_r    <= 10'd0;
        end else begin
            plate_boarder_up_r    <= plate_boarder_up;
            plate_boarder_down_r  <= plate_boarder_down;
            plate_boarder_left_r  <= plate_boarder_left;
            plate_boarder_right_r <= plate_boarder_right;
            plate_exist_flag_r    <= plate_exist_flag;
            char_line_up_r        <= char_line_up;
            char_line_down_r      <= char_line_down;
            char1_line_left_r     <= char1_line_left;
            char1_line_right_r    <= char1_line_right;
            char2_line_left_r     <= char2_line_left;
            char2_line_right_r    <= char2_line_right;
            char3_line_left_r     <= char3_line_left;
            char3_line_right_r    <= char3_line_right;
            char4_line_left_r     <= char4_line_left;
            char4_line_right_r    <= char4_line_right;
            char5_line_left_r     <= char5_line_left;
            char5_line_right_r    <= char5_line_right;
            char6_line_left_r     <= char6_line_left;
            char6_line_right_r    <= char6_line_right;
            char7_line_left_r     <= char7_line_left;
            char7_line_right_r    <= char7_line_right;
        end

    // 4  线条从边界向内绘制，四角重叠时按红、绿、蓝的顺序取色。
    // 例如左边界为 30、线宽为 2，左边线占第 30 和第 31 列。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) post_frame_rgb <= 16'd0;
        else begin
            // 红色标出车牌外框。四个条件依次对应左、右、上、下四条边。
            if (
                ((x_cnt >= plate_boarder_left_r) && (x_cnt < plate_boarder_left_r + PLATE_WIDTH) &&
                 (y_cnt >= plate_boarder_up_r) && (y_cnt <= plate_boarder_down_r)) ||
                ((x_cnt <= plate_boarder_right_r) && (x_cnt > plate_boarder_right_r - PLATE_WIDTH) &&
                 (y_cnt >= plate_boarder_up_r) && (y_cnt <= plate_boarder_down_r)) ||
                ((y_cnt >= plate_boarder_up_r) && (y_cnt < plate_boarder_up_r + PLATE_WIDTH) &&
                 (x_cnt >= plate_boarder_left_r) && (x_cnt <= plate_boarder_right_r)) ||
                ((y_cnt <= plate_boarder_down_r) && (y_cnt > plate_boarder_down_r - PLATE_WIDTH) &&
                 (x_cnt >= plate_boarder_left_r) && (x_cnt <= plate_boarder_right_r))
            )
                post_frame_rgb <= plate_exist_flag_r ? 16'hf800 : per_frame_rgb_r;

            // 绿色标出字符区的上下边界和每个槽的左边界。
            else if (plate_exist_flag_r &&
                (((y_cnt >= char_line_up_r) && (y_cnt < char_line_up_r + CHAR_WIDTH) &&
                 (x_cnt >= char1_line_left_r) && (x_cnt <= char7_line_right_r)) ||
                ((y_cnt <= char_line_down_r) && (y_cnt > char_line_down_r - CHAR_WIDTH) &&
                 (x_cnt >= char1_line_left_r) && (x_cnt <= char7_line_right_r)) ||
                ((x_cnt >= char1_line_left_r) && (x_cnt < char1_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt >= char2_line_left_r) && (x_cnt < char2_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt >= char3_line_left_r) && (x_cnt < char3_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt >= char4_line_left_r) && (x_cnt < char4_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt >= char5_line_left_r) && (x_cnt < char5_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt >= char6_line_left_r) && (x_cnt < char6_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt >= char7_line_left_r) && (x_cnt < char7_line_left_r + CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r))
            ))
                post_frame_rgb <= 16'h07e0;

            // 蓝色标出每个槽的右边界。其余像素保留原图颜色。
            else if (plate_exist_flag_r &&
                (((x_cnt <= char1_line_right_r) && (x_cnt > char1_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt <= char2_line_right_r) && (x_cnt > char2_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt <= char3_line_right_r) && (x_cnt > char3_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt <= char4_line_right_r) && (x_cnt > char4_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt <= char5_line_right_r) && (x_cnt > char5_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt <= char6_line_right_r) && (x_cnt > char6_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r)) ||
                ((x_cnt <= char7_line_right_r) && (x_cnt > char7_line_right_r - CHAR_WIDTH) &&
                 (y_cnt >= char_line_up_r) && (y_cnt <= char_line_down_r))
            ))
                post_frame_rgb <= 16'h001f;
            else post_frame_rgb <= per_frame_rgb_r;
        end

endmodule
