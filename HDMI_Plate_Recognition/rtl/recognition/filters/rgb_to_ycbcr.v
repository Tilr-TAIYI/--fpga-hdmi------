// 把 RGB565 转为亮度 Y 和两个色差分量 Cb、Cr。
// 蓝色区域的 Cb 通常较大，车牌定位用它来筛选像素。
module rgb_to_ycbcr (
    input        clk,
    input        rst_n,
    input        pre_frame_vsync,
    input        pre_frame_hsync,
    input        pre_frame_de,
    input  [4:0] img_red,
    input  [5:0] img_green,
    input  [4:0] img_blue,
    output       post_frame_vsync,
    output       post_frame_hsync,
    output       post_frame_de,
    output [7:0] img_y,
    output [7:0] img_cb,
    output [7:0] img_cr
);

    // 定点运算把系数统一放大 256 倍。下标 m0、m1、m2 分别用于 Y、Cb、Cr。
    reg  [15:0] rgb_r_m0, rgb_r_m1, rgb_r_m2;
    reg  [15:0] rgb_g_m0, rgb_g_m1, rgb_g_m2;
    reg  [15:0] rgb_b_m0, rgb_b_m1, rgb_b_m2;
    reg  [15:0] img_y0;
    reg  [15:0] img_cb0;
    reg  [15:0] img_cr0;
    reg  [7:0]  img_y1;
    reg  [7:0]  img_cb1;
    reg  [7:0]  img_cr1;
    reg  [2:0]  pre_frame_vsync_d;
    reg  [2:0]  pre_frame_hsync_d;
    reg  [2:0]  pre_frame_de_d;
    wire [7:0]  rgb888_r;
    wire [7:0]  rgb888_g;
    wire [7:0]  rgb888_b;

    // 把高位复制到低位，展开为 RGB888。这样满量程的 5 位红色也能得到 255。
    assign rgb888_r = {img_red, img_red[4:2]};
    assign rgb888_g = {img_green, img_green[5:4]};
    assign rgb888_b = {img_blue, img_blue[4:2]};

    // hsync 在这一级表示行有效窗口。行外置零，行内还要看 post_frame_de。
    assign post_frame_vsync = pre_frame_vsync_d[2];
    assign post_frame_hsync = pre_frame_hsync_d[2];
    assign post_frame_de    = pre_frame_de_d[2];
    assign img_y            = post_frame_hsync ? img_y1 : 8'd0;
    assign img_cb           = post_frame_hsync ? img_cb1 : 8'd0;
    assign img_cr           = post_frame_hsync ? img_cr1 : 8'd0;

    // 1  并行计算乘积。左移 7 位相当于乘 128。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rgb_r_m0 <= 16'd0;
            rgb_r_m1 <= 16'd0;
            rgb_r_m2 <= 16'd0;
            rgb_g_m0 <= 16'd0;
            rgb_g_m1 <= 16'd0;
            rgb_g_m2 <= 16'd0;
            rgb_b_m0 <= 16'd0;
            rgb_b_m1 <= 16'd0;
            rgb_b_m2 <= 16'd0;
        end else begin
            rgb_r_m0 <= rgb888_r * 8'd77;
            rgb_r_m1 <= rgb888_r * 8'd43;
            rgb_r_m2 <= rgb888_r << 3'd7;
            rgb_g_m0 <= rgb888_g * 8'd150;
            rgb_g_m1 <= rgb888_g * 8'd85;
            rgb_g_m2 <= rgb888_g * 8'd107;
            rgb_b_m0 <= rgb888_b * 8'd29;
            rgb_b_m1 <= rgb888_b << 3'd7;
            rgb_b_m2 <= rgb888_b * 8'd21;
        end
    end

    // 2  分别按下面三个式子累加，同一像素的乘积在同一拍参与运算。
    // 256 × Y  =  77R + 150G +  29B
    // 256 × Cb = −43R −  85G + 128B + 32768
    // 256 × Cr = 128R − 107G −  21B + 32768
    // 常量 32768 对应输出偏置 128，使灰色像素的 Cb 为 128。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            img_y0  <= 16'd0;
            img_cb0 <= 16'd0;
            img_cr0 <= 16'd0;
        end else begin
            img_y0  <= rgb_r_m0 + rgb_g_m0 + rgb_b_m0;
            img_cb0 <= rgb_b_m1 - rgb_r_m1 - rgb_g_m1 + 16'd32768;
            img_cr0 <= rgb_r_m2 - rgb_g_m2 - rgb_b_m2 + 16'd32768;
        end
    end

    // 3  取高 8 位，相当于除以 256 并舍去小数。纯蓝输入 16'h001f 对应 Cb = 255。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            img_y1  <= 8'd0;
            img_cb1 <= 8'd0;
            img_cr1 <= 8'd0;
        end else begin
            img_y1  <= img_y0[15:8];
            img_cb1 <= img_cb0[15:8];
            img_cr1 <= img_cr0[15:8];
        end
    end

    // 帧同步、行有效和像素使能也经过三级寄存，与对应的颜色分量一同输出。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pre_frame_vsync_d <= 3'd0;
            pre_frame_hsync_d <= 3'd0;
            pre_frame_de_d    <= 3'd0;
        end else begin
            pre_frame_vsync_d <= {pre_frame_vsync_d[1:0], pre_frame_vsync};
            pre_frame_hsync_d <= {pre_frame_hsync_d[1:0], pre_frame_hsync};
            pre_frame_de_d    <= {pre_frame_de_d[1:0], pre_frame_de};
        end
    end

endmodule
