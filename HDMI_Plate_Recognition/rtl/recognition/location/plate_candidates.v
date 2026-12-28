// 蓝牌候选定位器。每行记录最宽的蓝色段，跨行合并后按笔画行数选出一个矩形。
// 输入为 640 × 480 识别区。每行 de 连续有效 640 拍，行间至少留两个空拍。
// 坐标从零开始，右、下端点也包含在框内。场同步上升沿发布上一帧结果。
module plate_candidates #(
    parameter [8:0] BLUE_OVER_RED   = 9'd72,
    parameter [8:0] BLUE_OVER_GREEN = 9'd32,
    parameter [9:0] MIN_TEXT_ROWS   = 10'd8
) (
    input             clk,
    input             rst_n,
    input             vsync,
    input             de,
    input      [15:0] rgb565,
    output reg        valid,
    output reg        text_present,
    output reg [9:0]  left,
    output reg [9:0]  top,
    output reg [9:0]  right,
    output reg [9:0]  bottom,
    // 笔画最多的色带还提供四条辅助边界，用于检查投影是否切字。
    output reg [9:0] ink_left,
    output reg [9:0] ink_right,
    output reg [9:0] ink_top,
    output reg [9:0] ink_bottom
);

    // 1  识别区左上角为 (0, 0)。de 下降沿结算刚结束的一行，再进入下一行。
    reg        vsync_d, de_d;
    reg  [9:0] x, y;
    wire       frame_start = vsync && !vsync_d;
    wire       row_end     = !de && de_d;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            vsync_d <= 0;
            de_d <= 0;
            x <= 0;
            y <= 0;
        end else begin
            vsync_d <= vsync;
            de_d <= de;
            if (frame_start) begin
                x <= 0;
                y <= 0;
            end else if (row_end) begin
                x <= 0;
                y <= y + 1'b1;
            end else if (de) begin
                x <= x + 1'b1;
            end
        end
    end

    // RGB565 低位补零，比较时扩成 9 位，避免高亮像素加阈值后溢出。
    wire [8:0] r     = {1'b0, rgb565[15:11], 3'b0};
    wire [8:0] g     = {1'b0, rgb565[10:5],  2'b0};
    wire [8:0] b     = {1'b0, rgb565[4:0],   3'b0};
    wire       blue  = (b > r + BLUE_OVER_RED) && (b > g + BLUE_OVER_GREEN);
    wire       white = (r > 9'd144) && (g > 9'd144) && (b > 9'd144);

    // 2  每行保留最宽的蓝色段。相邻蓝点间最多允许四个非蓝点，超过就另起一段。
    // blue_count 和 white_count 统计整行，transitions 统计从非蓝到蓝的次数，首列除外。
    reg        prev_blue;
    reg  [9:0] blue_count, white_count, transitions;
    reg  [9:0] run_start, last_blue;
    reg  [9:0] row_left, row_right, row_width;
    wire       new_run    = (blue_count == 0) || (x > last_blue + 10'd5);
    wire [9:0] span_left  = new_run ? x : run_start;
    wire [9:0] span_width = x - span_left + 10'd1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            blue_count <= 0;
            white_count <= 0;
            transitions <= 0;
            prev_blue <= 0;
            run_start <= 0;
            last_blue <= 0;
            row_left <= 0;
            row_right <= 0;
            row_width <= 0;
        end else if (!de) begin
            blue_count <= 0;
            white_count <= 0;
            transitions <= 0;
            prev_blue <= 0;
            row_width <= 0;
        end else begin
            prev_blue <= blue;
            if (white) white_count <= white_count + 1'b1;
            if (blue) begin
                blue_count <= blue_count + 1'b1;
                if (!prev_blue && x != 0) transitions <= transitions + 1'b1;
                run_start <= span_left;
                last_blue <= x;
                if (span_width > row_width) begin
                    row_width <= span_width;
                    row_left <= span_left;
                    row_right <= x;
                end
            end
        end
    end

    // 3  行尾先用本行统计判断是否进入色带。少于 64 个蓝点的行视为空行。
    // 连续第六个空行结束色带。横向范围取色带中最宽的一段，纵向跨越首末有效行。
    // 在第 479 行强制结算，末行也参与评分。下一拍才读取更新后的统计值。
    wire       blue_row = blue_count >= 10'd64;
    wire       ink_row  = transitions >= 10'd5 && white_count >= 10'd16;
    reg        band_open, band_done;
    reg  [9:0] band_top, band_bottom, band_left, band_right, band_width, ink_rows;
    wire       gap_end = band_open && !blue_row && y >= band_bottom + 10'd6;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            band_open <= 0;
            band_done <= 0;
            band_top <= 0;
            band_bottom <= 0;
            band_left <= 0;
            band_right <= 0;
            band_width <= 0;
            ink_rows <= 0;
        end else if (frame_start) begin
            band_open <= 0;
            band_done <= 0;
        end else begin
            band_done <= 0;
            if (row_end) begin
                if (blue_row) begin
                    band_open <= 1;
                    if (!band_open) band_top <= y;
                    band_bottom <= y;
                    ink_rows <= (band_open ? ink_rows : 10'd0) + {9'd0, ink_row};
                    if (!band_open || row_width > band_width) begin
                        band_left <= row_left;
                        band_right <= row_right;
                        band_width <= row_width;
                    end
                end
                if (gap_end || y == 10'd479) begin
                    band_done <= band_open || blue_row;
                    band_open <= 0;
                end
            end
        end
    end

    // 4  候选框至少宽 120、高 36，宽高比在 2 至 5 之间，至少四分之一的行含笔画。
    // 仅用移位和加法比较，避免在像素通路使用除法器。
    wire [12:0] h        = {3'b0,band_bottom} - {3'b0,band_top} + 13'd1;
    wire [12:0] w        = {3'b0,band_width};
    wire        shape_ok = w >= 13'd120 && h >= 13'd36 &&
                    w >= (h << 1) && w <= (h << 2) + h && {1'b0,ink_rows,2'b0} >= h;

    // 5  边框可能被铆钉、白字或反光截断。每行左右各忽略三个蓝点，再取各行的外边界。
    // 第四个蓝点作为左边界，倒数第四个蓝点作为右边界。
    reg [9:0] fourth, prev1, prev2, prev3;
    reg [9:0] outer_left, outer_right;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fourth <= 0;
            prev1 <= 0;
            prev2 <= 0;
            prev3 <= 0;
            outer_left <= 0;
            outer_right <= 0;
        end else if (de && blue) begin
            if (blue_count == 10'd3) fourth <= x;
            prev1 <= last_blue;
            prev2 <= prev1;
            prev3 <= prev2;
        end else if (row_end && blue_row) begin
            if (!band_open || fourth < outer_left) outer_left <= fourth;
            if (!band_open || prev3 > outer_right) outer_right <= prev3;
        end
    end

    // 这条辅助支路只比较笔画行数，不要求 shape_ok。达到 MIN_TEXT_ROWS 后才能补边。
    reg [9:0] max_ink, ink_x0, ink_x1, ink_y0, ink_y1;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            max_ink <= 0;
            ink_x0 <= 0;
            ink_x1 <= 0;
            ink_y0 <= 0;
            ink_y1 <= 0;
            ink_left <= 0;
            ink_right <= 0;
            ink_top <= 0;
            ink_bottom <= 0;
        end else if (frame_start) begin
            max_ink <= 0;
            ink_left <= max_ink >= MIN_TEXT_ROWS ? ink_x0 : 10'd0;
            ink_right <= max_ink >= MIN_TEXT_ROWS ? ink_x1 : 10'd0;
            ink_top <= max_ink >= MIN_TEXT_ROWS ? ink_y0 : 10'd0;
            ink_bottom <= max_ink >= MIN_TEXT_ROWS ? ink_y1 : 10'd0;
        end else if (band_done && ink_rows > max_ink) begin
            max_ink <= ink_rows;
            ink_x0 <= outer_left;
            ink_x1 <= outer_right;
            ink_y0 <= band_top;
            ink_y1 <= band_bottom;
        end
    end

    // 6  主框只从 shape_ok 的色带中选，笔画行数相同时保留上方候选。
    // 宽度的 1/64 和高度的 1/16 分别作为横向、纵向余量，下边界最多取第 476 行。
    reg  [9:0] best_score, best_left, best_right, best_top, best_bottom;
    wire [9:0] margin_x = band_width >> 6;
    wire [9:0] margin_y = h[9:0] >> 4;
    wire [9:0] end_x    = band_right + margin_x;
    wire [9:0] end_y    = band_bottom + margin_y;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            best_score <= 0;
            best_left <= 0;
            best_right <= 0;
            best_top <= 0;
            best_bottom <= 0;
        end else if (frame_start) begin
            best_score <= 0;
        end else if (band_done) begin
            if (shape_ok && ink_rows > best_score) begin
                best_score <= ink_rows;
                best_left <= (band_left > margin_x) ? band_left - margin_x : 10'd0;
                best_top <= (band_top > margin_y) ? band_top - margin_y : 10'd0;
                best_right <= (end_x > 10'd639) ? 10'd639 : end_x;
                best_bottom <= (end_y > 10'd476) ? 10'd476 : end_y;
            end
        end
    end

    // 7  在场同步上升沿同时发布两种判据。valid 对应主框，text_present 对应笔画辅助框。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid <= 0;
            text_present <= 0;
            left <= 0;
            right <= 0;
            top <= 0;
            bottom <= 0;
        end else if (frame_start) begin
            valid <= best_score != 0;
            text_present <= max_ink >= MIN_TEXT_ROWS;
            left <= best_score != 0 ? best_left : 10'd0;
            right <= best_score != 0 ? best_right : 10'd0;
            top <= best_score != 0 ? best_top : 10'd0;
            bottom <= best_score != 0 ? best_bottom : 10'd0;
        end
    end
endmodule
