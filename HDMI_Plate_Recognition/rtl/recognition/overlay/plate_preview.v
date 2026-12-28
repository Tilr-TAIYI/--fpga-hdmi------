// 预览上一帧完整的归一化结果。与 HDMI 混合器共用像素时钟和复位。

`timescale 1ns / 1ps

module plate_preview #(
    parameter MIX_LATENCY = 4
) (
    input         clk,
    input         rst_n,
    input         vsync,
    input  [11:0] x,
    input  [11:0] y,
    input         active,
    input         valid,
    input         sof,
    input         eof,
    input  [7:0]  gray,
    input  [12:0] addr,
    output        show,
    output [15:0] pixel
);

    // 1  按整屏坐标安排读写。预览在第 32～79 行读完，第 120 行起才可能收到本帧车牌，
    // 所以一块 7680 字节的 RAM 就能分时读旧帧、写新帧。
    localparam [12:0] SIZE = 13'd7680;
    reg        [7:0]  image [0:7679];
    reg               vsync_d;
    reg               ready;
    reg               bad_frame;
    reg        [12:0] count;
    wire              frame_start = vsync && !vsync_d;
    wire              sample_ok   = (y >= 12'd120) && (count < SIZE) && (addr == count) &&
                     (sof == (count == 13'd0)) && (eof == (count == 13'd7679));

    // 2  只在 valid 为高时收样。像素之间允许空拍，地址必须依次为 0～7679。
    // 帧同步上升沿检查上一帧的总数和首末标记，ready 在本帧内保持。
    // 中途复位、无牌或少写一个像素，都不会把残留数据当成新帧。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            vsync_d   <= 1'b0;
            ready     <= 1'b0;
            bad_frame <= 1'b0;
            count     <= 13'd0;
        end else begin
            vsync_d <= vsync;
            if (frame_start) begin
                ready     <= (count == SIZE) && !bad_frame;
                count     <= 13'd0;
                bad_frame <= 1'b0;
            end else if (!vsync && valid && !bad_frame) begin
                if (sample_ok) count <= count + 1'b1;
                else bad_frame <= 1'b1;
            end
        end
    end

    // 只清控制状态，避免对 RAM 的每个存储单元施加复位。
    always @(posedge clk) begin
        if (rst_n && !vsync && valid && !bad_frame && sample_ok)
            image[addr] <= gray;
    end

    // 3  把屏幕上的 (32, 32) 映射为灰度图左上角，(191, 79) 映射为地址 7679。
    wire visible = ready && !vsync && active &&
                   (x >= 12'd32 && x < 12'd192) &&
                   (y >= 12'd32 && y < 12'd80);
    wire [7:0] col = x[7:0] - 8'd32;
    wire [6:0] row = y[6:0] - 7'd32;
    // 行首地址 = 行号 × (128 + 32)，再加列号。
    wire [12:0] read_addr = {row[5:0], 7'b0} + {2'b0, row[5:0], 5'b0} + {5'b0, col};

    // 4  同步读出的像素占第 0 级，后续每拍前进一级，与混合器的 rgb_pipe 同步。
    reg [7:0] gray_pipe [0:MIX_LATENCY];
    reg       show_pipe [0:MIX_LATENCY];
    integer i, j;
    always @(posedge clk) begin
        if (visible) gray_pipe[0] <= image[read_addr];
        for (i = 1; i <= MIX_LATENCY; i = i + 1)
            gray_pipe[i] <= gray_pipe[i-1];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (j = 0; j <= MIX_LATENCY; j = j + 1)
                show_pipe[j] <= 1'b0;
        end else begin
            show_pipe[0] <= visible;
            for (j = 1; j <= MIX_LATENCY; j = j + 1)
                show_pipe[j] <= show_pipe[j-1];
        end
    end

    // 相同亮度分别取高 5、6、5 位作为 RGB565 三个分量。show 为低时混合器使用原图或其他图层。
    wire [7:0] level = gray_pipe[MIX_LATENCY];
    assign show      = show_pipe[MIX_LATENCY];
    assign pixel     = show ? {level[7:3], level[7:2], level[7:3]} : 16'd0;

endmodule
