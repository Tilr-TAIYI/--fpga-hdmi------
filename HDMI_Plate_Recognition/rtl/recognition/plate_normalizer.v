// 在原始 RGB565 像素流上按车牌框取样。输出按行优先排列，一帧 160 × 48 字节。
// 输入是 640 × 480 识别区。每个 de 推进一个像素，不要求消隐有固定长度。
// 四个框坐标都包含端点，须在首个 de 前至少一拍稳定，之后本帧不再更新。
// 仅支持缩小或等大。无牌、越界、反向、宽高不足时整帧不输出。
`timescale 1ns / 1ps

module plate_normalizer (
    input             clk,
    input             rst_n,
    input             vsync,
    input             de,
    input      [15:0] rgb565,
    input             box_valid,
    input      [9:0]  left,
    input      [9:0]  top,
    input      [9:0]  right,
    input      [9:0]  bottom,
    output reg        valid,
    output reg        sof,
    output reg        eof,
    output reg [7:0]  gray,
    output reg [12:0] addr
);

    localparam [10:0] X_STEP    = 11'd320;  // 2 × 160
    localparam [10:0] Y_STEP    = 11'd96;   // 2 × 48
    localparam [12:0] LAST_ADDR = 13'd7679;

    // 1  确认本帧的车牌框
    // 从场同步到首个有效像素之间，等待上一帧统计给出的新框。
    // 复位可能发生在一行中间，必须等下一次场同步才能重新计数。
    reg        armed, started;
    reg [9:0]  x, y;
    reg [9:0]  x0, x1, y0, y1;
    reg [9:0]  width;
    reg [10:0] x_refill, y_refill;
    reg [10:0] x_phase, y_phase;
    reg        use_box;

    wire [9:0] new_width  = right - left + 10'd1;
    wire [9:0] new_height = bottom - top + 10'd1;
    wire       legal      = box_valid && left <= right && top <= bottom &&
                 right < 10'd640 && bottom < 10'd480 &&
                 new_width >= 10'd160 && new_height >= 10'd48;

    // 2  找到每个采样格的中心
    // 例如源框宽 320，输出宽 160 时，依次选取框内第 1、3、5、…、319 列（从 0 计）。
    // 对宽 W 的车牌，第 u 个输出点选取原图列 floor((2u+1)W / 320)。
    // 相位表示下一个格子中心到当前源像素左边的距离，单位为 1/320 像素。
    // 向右走一列减 320，命中格子中心时再加 2W。相等时取右侧像素。
    // 纵向以 1/96 行为单位，每 640 个 de 才推进一次。
    wire in_x   = (x >= x0 && x <= x1);
    wire in_y   = (y >= y0 && y <= y1);
    wire take_x = (x_phase < X_STEP);
    wire take_y = (y_phase < Y_STEP);
    wire sample = armed && !vsync && de && use_box && in_x && in_y && take_x && take_y;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            armed   <= 1'b0;
            started <= 1'b0;
            x <= 10'd0;
            y <= 10'd0;
        end else if (vsync) begin
            armed   <= 1'b1;
            started <= 1'b0;
            x <= 10'd0;
            y <= 10'd0;
        end else if (armed && de) begin
            started <= 1'b1;
            if (x == 10'd639) begin
                x <= 10'd0;
                y <= y + 10'd1;
                if (y == 10'd479) armed <= 1'b0;
            end else x <= x + 10'd1;
        end
    end

    // 同一行每个输入像素推进横向相位，行尾恢复初值并推进纵向相位。
    // 即使两次 sample 相隔多拍，输出地址也只在 sample 为 1 时递增。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            use_box <= 1'b0;
            x0 <= 10'd0;
            x1 <= 10'd0;
            y0 <= 10'd0;
            y1 <= 10'd0;
            width    <= 10'd0;
            x_refill <= 11'd0;
            y_refill <= 11'd0;
            x_phase  <= 11'd0;
            y_phase  <= 11'd0;
        end else if (vsync || (armed && !started && !de)) begin
            use_box <= legal;
            x0 <= left;
            x1 <= right;
            y0 <= top;
            y1 <= bottom;
            width    <= new_width;
            x_refill <= {new_width,  1'b0} - X_STEP;
            y_refill <= {new_height, 1'b0} - Y_STEP;
            x_phase  <= {1'b0, new_width};
            y_phase  <= {1'b0, new_height};
        end else if (armed && de && use_box) begin
            if (x == 10'd639) begin
                x_phase <= {1'b0, width};
                if (in_y)
                    y_phase <= take_y ? y_phase + y_refill : y_phase - Y_STEP;
            end else if (in_x) begin
                x_phase <= take_x ? x_phase + x_refill : x_phase - X_STEP;
            end
        end
    end

    // 3  将选中像素转换为灰度，Y = (77R + 150G + 29B + 128) >> 8
    // RGB565 扩至 8 位时复制高位。乘法、部分和、最后求和各寄存一次。
    // 最大加权和为 255 × 256 + 128，16 位足够。加 128 使右移取最近整数。
    wire [7:0]  red   = {rgb565[15:11], rgb565[15:13]};
    wire [7:0]  green = {rgb565[10:5],  rgb565[10:9]};
    wire [7:0]  blue  = {rgb565[4:0],   rgb565[4:2]};
    reg  [15:0] r_term, g_term, b_term;
    reg  [15:0] rg_sum, b_round;
    wire [15:0] luma = rg_sum + b_round;
    always @(posedge clk) begin
        r_term  <= red   * 8'd77;
        g_term  <= green * 8'd150;
        b_term  <= blue  * 8'd29;
        rg_sum  <= r_term + g_term;
        b_round <= b_term + 16'd128;
        gray    <= luma[15:8];
    end

    // 4  把地址和首尾标志延时到灰度输出的同一拍
    // 若第 N 个上升沿接收选中像素，则第 N+2 个上升沿后数据和标记同时有效。
    // 输出不支持反压，只有 valid 为 1 时才向下游提交一个字节。
    reg        take_d1, take_d2;
    reg [12:0] next_addr, addr_d1, addr_d2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            take_d1  <= 1'b0;
            take_d2  <= 1'b0;
            valid    <= 1'b0;
            sof      <= 1'b0;
            eof      <= 1'b0;
            addr     <= 13'd0;
            addr_d1  <= 13'd0;
            addr_d2  <= 13'd0;
            next_addr <= 13'd0;
        end else begin
            take_d1 <= sample;
            take_d2 <= take_d1;
            valid   <= take_d2;
            sof     <= take_d2 && addr_d2 == 13'd0;
            eof     <= take_d2 && addr_d2 == LAST_ADDR;
            addr_d1 <= next_addr;
            addr_d2 <= addr_d1;
            addr    <= addr_d2;
            if (vsync)
                next_addr <= 13'd0;
            else if (sample)
                next_addr <= next_addr + 13'd1;
        end
    end
endmodule
