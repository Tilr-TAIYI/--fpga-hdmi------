// 测量单个字符的笔画高度，分成八段并给出当前像素所在的行号。
// x、y 为识别区坐标，范围包含左端和上端，排除右端和下端。每个字符用一份本模块。
module character_row_grid (
    input             clk, rst_n,
    input             start_frame, end_line, pixel_on,
    input      [9:0]  x, y, slot_left, slot_right, top, bottom,
    output reg [3:0]  row_index,
    output     [79:0] row_heights
);

    // 1  在字槽内逐行统计白点数
    wire [9:0] slot_width = slot_right - slot_left;
    wire [9:0] height     = bottom - top;
    reg  [9:0] white_count, first_row, end_row;
    reg        found;
    wire       in_slot = (x >= slot_left && x < slot_right && y >= top && y < bottom);

    // 行末判断白点数是否大于 floor(槽宽 / 16)。
    // 例如槽宽 32 时，至少 3 个白点才计入。end_row 记最后一个有效行号加 1。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            white_count <= 0;
            first_row <= 0;
            end_row <= 0;
            found <= 0;
        end else if (start_frame) begin
            white_count <= 0;
            first_row <= 0;
            end_row <= 0;
            found <= 0;
        end else if (end_line) begin
            if (white_count > (slot_width >> 4)) begin
                if (!found) first_row <= y;
                end_row <= y + 1'b1;
                found <= 1;
            end
            white_count <= 0;
        end else if (pixel_on && in_slot) begin
            white_count <= white_count + 1'b1;
        end
    end

    // 2  在新帧开始时选择高度范围
    // 只在笔画跨度位于槽内、至少 8 行且覆盖槽高的 3/4 时收紧窗口，否则沿用公共范围。
    wire [9:0] span  = end_row - first_row;
    wire       valid = found && first_row >= top && end_row <= bottom &&
                 span >= 10'd8 && span >= height - (height >> 2);
    reg [9:0] base_y, used_height;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            base_y <= 0;
            used_height <= 0;
        end else if (start_frame) begin
            base_y <= valid ? first_row : top;
            used_height <= valid ? span : height;
        end
    end

    // 3  将高度分为八段，计算每段的行高和当前行号
    // 先求九条边界再相邻相减。高度为 35 时，首段 4 行，末段 5 行，末行不会丢失。
    reg [9:0] boundary [0:8];
    integer i;

    always @(posedge clk) begin
        for (i = 0; i <= 8; i = i + 1)
            boundary[i] <= base_y + ((used_height * i) >> 3);
    end

    genvar g;
    // 低 10 位表示第一段高度，后续每 10 位对应下一段。
    generate
        for (g = 0; g < 8; g = g + 1) begin : MAKE_HEIGHT
            assign row_heights[10*g +: 10] = boundary[g+1] - boundary[g];
        end
    endgenerate

    // 行号 0～7 对应八段，4'hf 表示该像素落在采样高度以外。
    integer j;

    always @* begin
        row_index = 4'hf;
        for (j = 0; j < 8; j = j + 1)
            if (y >= boundary[j] && y < boundary[j+1]) row_index = j[3:0];
    end
endmodule
