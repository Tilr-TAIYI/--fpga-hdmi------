// 在蓝色牌面上用红色分量提取亮笔画，上一帧的亮度范围决定本帧阈值。
module character_threshold #(
    // 上层把固定阈值设为 160。启用自适应后，对比度不足时仍使用这个固定值。
    parameter BIN_THRESHOLD = 128,
    parameter ADAPT_EN      = 1,
    parameter MIN_CONTRAST  = 8'd40
) (
    input             clk,
    input             rst_n,
    input             per_frame_vsync,
    input             per_frame_href,
    input             per_frame_clken,
    input       [7:0] per_frame_Red,
    input       [9:0] plate_boarder_up,
    input       [9:0] plate_boarder_down,
    input       [9:0] plate_boarder_left,
    input       [9:0] plate_boarder_right,
    input             plate_exist_flag,
    output wire       post_frame_vsync,
    output wire       post_frame_href,
    output wire       post_frame_clken,
    output reg        post_frame_Bit
);

    // 1  延迟像素和时序，生成帧内坐标
    // 比较器使用第一级红色分量，二值结果与第二级控制信号同步输出。
    reg        per_frame_vsync_r;
    reg        per_frame_href_r;
    reg        per_frame_clken_r;
    reg  [7:0] per_frame_Red_r;
    reg        per_frame_vsync_r2;
    reg        per_frame_href_r2;
    reg        per_frame_clken_r2;
    reg  [7:0] per_frame_Red_r2;
    wire       vsync_pos_flag;
    wire       vsync_neg_flag;
    wire       hrefr_neg_flag;
    assign post_frame_vsync = per_frame_vsync_r2;
    assign post_frame_href  = per_frame_href_r2;
    assign post_frame_clken = per_frame_clken_r2;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r  <= 0;
            per_frame_href_r   <= 0;
            per_frame_clken_r  <= 0;
            per_frame_Red_r    <= 0;
            per_frame_vsync_r2 <= 0;
            per_frame_href_r2  <= 0;
            per_frame_clken_r2 <= 0;
            per_frame_Red_r2   <= 0;
        end else begin
            per_frame_vsync_r  <= per_frame_vsync;
            per_frame_href_r   <= per_frame_href;
            per_frame_clken_r  <= per_frame_clken;
            per_frame_Red_r    <= per_frame_Red;
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_frame_Red_r2   <= per_frame_Red_r;
        end

    // 帧同步下降沿标记新一帧，行有效下降沿标记一行结束。
    assign vsync_pos_flag = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsync_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_neg_flag = (~per_frame_href_r) & per_frame_href_r2;

    // 只在像素使能时推进列号。换行时清零列号，行号加一。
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

    // 2  统计框内红色分量的最小值和最大值
    // 只对有效车牌统计，四条边界线上的像素不参与求极值。
    wire in_plate_box = plate_exist_flag && (y_cnt > plate_boarder_up) && (y_cnt < plate_boarder_down) &&
        (x_cnt > plate_boarder_left) && (x_cnt < plate_boarder_right);
    reg [7:0] red_min;
    reg [7:0] red_max;
    reg [7:0] adapt_thr;

    // 帧开始时把最小值设为 255、最大值设为 0，便于第一个有效像素更新两者。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            red_min <= 8'hFF;
            red_max <= 8'h00;
        end else if (vsync_neg_flag) begin
            red_min <= 8'hFF;
            red_max <= 8'h00;
        end else if (per_frame_clken_r && in_plate_box) begin
            if (per_frame_Red_r < red_min) red_min <= per_frame_Red_r;
            if (per_frame_Red_r > red_max) red_max <= per_frame_Red_r;
        end

    // 3  用前一帧的极值计算阈值
    // 两个 8 位数的和最多为 510，需要第 9 位保存进位。
    // 例如 7 与 255 的中点是 131。先截掉进位再除以 2 会误算成 3。
    wire [8:0] red_sum        = {1'b0, red_min} + {1'b0, red_max};
    wire [8:0] contrast_floor = {1'b0, red_min} + {1'b0, MIN_CONTRAST};

    // 帧同步下降沿读取上一帧的极值，同时启动下一帧统计。对比度恰好等于门限时仍用固定阈值。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) adapt_thr <= BIN_THRESHOLD;
        else if (vsync_neg_flag) begin
            if ({1'b0, red_max} > contrast_floor) adapt_thr <= red_sum[8:1];
            else adapt_thr <= BIN_THRESHOLD;
        end

    // 关闭自适应时，比较器始终选用固定阈值。
    wire [7:0] cur_thr = (ADAPT_EN != 0) ? adapt_thr : BIN_THRESHOLD;

    // 4  比较像素与阈值，输出单比特笔画图
    // 有车牌时仅保留框内亮笔画。红色分量等于阈值时输出 0，读取结果时还要看像素使能。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) post_frame_Bit <= 1'b0;
        else if (plate_exist_flag)
            if ((y_cnt > plate_boarder_up) && (y_cnt < plate_boarder_down) &&
                (x_cnt > plate_boarder_left) && (x_cnt < plate_boarder_right)) begin
                if (per_frame_Red_r > cur_thr) post_frame_Bit <= 1'b1;
                else post_frame_Bit <= 1'b0;
            end else post_frame_Bit <= 1'b0;

        // 没有有效车牌框时，仍对整个识别区二值化。后级投票另用有牌标志控制。
        else begin
            if (per_frame_Red_r > cur_thr) post_frame_Bit <= 1'b1;
            else post_frame_Bit <= 1'b0;
        end

endmodule
