// 二值膨胀把前景向邻域扩展，可连接边缘上的小间隙。
// 在本工程中，车牌边缘图和字符二值图都使用这个模块。

`timescale 1ns / 1ns

module binary_dilation #(
    parameter [9:0] IMG_HDISP = 10'd640,
    parameter [9:0] IMG_VDISP = 10'd480
) (
    input  clk,
    input  rst_n,
    input  per_frame_vsync,
    input  per_frame_href,
    input  per_frame_clken,
    input  per_img_Bit,
    output post_frame_vsync,
    output post_frame_href,
    output post_frame_clken,
    output post_img_Bit
);

    wire matrix_frame_vsync;
    wire matrix_frame_href;
    wire matrix_frame_clken;
    wire matrix_p11, matrix_p12, matrix_p13;
    wire matrix_p21, matrix_p22, matrix_p23;
    wire matrix_p31, matrix_p32, matrix_p33;

    // 1  用两行缓存和三列寄存器构造 3 × 3 窗口。最新输入在右下角，中心样本在 p22。
    binary_window_3x3 u_binary_window_3x3 (
        .clk               (clk),
        .rst_n             (rst_n),
        .per_frame_vsync   (per_frame_vsync),
        .per_frame_href    (per_frame_href),
        .per_frame_clken   (per_frame_clken),
        .per_img_y         (per_img_Bit),
        .matrix_frame_vsync(matrix_frame_vsync),
        .matrix_frame_href (matrix_frame_href),
        .matrix_frame_clken(matrix_frame_clken),
        .matrix_p11        (matrix_p11),
        .matrix_p12        (matrix_p12),
        .matrix_p13        (matrix_p13),
        .matrix_p21        (matrix_p21),
        .matrix_p22        (matrix_p22),
        .matrix_p23        (matrix_p23),
        .matrix_p31        (matrix_p31),
        .matrix_p32        (matrix_p32),
        .matrix_p33        (matrix_p33)
    );

    // 2  先逐行做或运算，再合并三行。单个前景点能使覆盖它的窗口都输出前景。
    reg post_img_Bit1, post_img_Bit2, post_img_Bit3;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            post_img_Bit1 <= 1'b0;
            post_img_Bit2 <= 1'b0;
            post_img_Bit3 <= 1'b0;
        end else begin
            post_img_Bit1 <= matrix_p11 | matrix_p12 | matrix_p13;
            post_img_Bit2 <= matrix_p21 | matrix_p22 | matrix_p23;
            post_img_Bit3 <= matrix_p31 | matrix_p32 | matrix_p33;
        end
    end

    // 非阻塞赋值使这里读到的是上一拍的三个行结果。
    reg post_img_Bit4;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) post_img_Bit4 <= 1'b0;
        else post_img_Bit4 <= post_img_Bit1 | post_img_Bit2 | post_img_Bit3;
    end

    // 3  控制信号跟随两级运算。行无效时输出置零，行内按 post_frame_clken 取样。
    reg [1:0] per_frame_vsync_r;
    reg [1:0] per_frame_href_r;
    reg [1:0] per_frame_clken_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r <= 0;
            per_frame_href_r  <= 0;
            per_frame_clken_r <= 0;
        end else begin
            per_frame_vsync_r <= {per_frame_vsync_r[0], matrix_frame_vsync};
            per_frame_href_r  <= {per_frame_href_r[0], matrix_frame_href};
            per_frame_clken_r <= {per_frame_clken_r[0], matrix_frame_clken};
        end
    end

    assign post_frame_vsync = per_frame_vsync_r[1];
    assign post_frame_href  = per_frame_href_r[1];
    assign post_frame_clken = per_frame_clken_r[1];
    assign post_img_Bit     = post_frame_href ? post_img_Bit4 : 1'b0;

endmodule
