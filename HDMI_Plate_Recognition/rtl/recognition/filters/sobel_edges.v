// 从 3 × 3 窗口计算两个方向的灰度变化，再按梯度幅值判定边缘。
// 定位链把腐蚀结果展开为 0 或 255，并把阈值设为 128。
module sobel_edges #(
    parameter SOBEL_THRESHOLD = 250
) (
    input        clk,
    input        rst_n,
    input        per_frame_vsync,
    input        per_frame_href,
    input        per_frame_clken,
    input  [7:0] per_img_y,
    output       post_frame_vsync,
    output       post_frame_href,
    output       post_frame_clken,
    output       post_img_bit
);

    reg  [9:0]  gx_temp2;
    reg  [9:0]  gx_temp1;
    reg  [9:0]  gx_data;
    reg  [9:0]  gy_temp1;
    reg  [9:0]  gy_temp2;
    reg  [9:0]  gy_data;
    reg  [20:0] gxy_square;
    reg  [15:0] per_frame_vsync_r;
    reg  [15:0] per_frame_href_r;
    reg  [15:0] per_frame_clken_r;
    wire        matrix_frame_vsync;
    wire        matrix_frame_href;
    wire        matrix_frame_clken;
    wire [10:0] dim;
    wire [7:0]  matrix_p11;
    wire [7:0]  matrix_p12;
    wire [7:0]  matrix_p13;
    wire [7:0]  matrix_p21;
    wire [7:0]  matrix_p22;
    wire [7:0]  matrix_p23;
    wire [7:0]  matrix_p31;
    wire [7:0]  matrix_p32;
    wire [7:0]  matrix_p33;
    reg         post_img_bit_r;

    // 行无效时输出 0。同步信号取移位寄存器的第 11 级。
    assign post_frame_vsync = per_frame_vsync_r[10];
    assign post_frame_href  = per_frame_href_r[10];
    assign post_frame_clken = per_frame_clken_r[10];
    assign post_img_bit     = post_frame_href ? post_img_bit_r : 1'b0;

    // 1  窗口第一下标表示行，第二下标表示列。中心点 p22 不参与差分。
    gray_window_3x3 u_gray_window_3x3 (
        .clk               (clk),
        .rst_n             (rst_n),
        .per_frame_vsync   (per_frame_vsync),
        .per_frame_href    (per_frame_href),
        .per_frame_clken   (per_frame_clken),
        .per_img_y         (per_img_y),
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

    // 2  两组加权差并行计算。此处 gy 取右列与左列的差，可检测竖直边缘。
    // 每列按 1、2、1 加权，下一拍取差的绝对值。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            gy_temp1 <= 10'd0;
            gy_temp2 <= 10'd0;
            gy_data  <= 10'd0;
        end else begin
            gy_temp1 <= matrix_p13 + (matrix_p23 << 1) + matrix_p33;
            gy_temp2 <= matrix_p11 + (matrix_p21 << 1) + matrix_p31;
            gy_data  <= (gy_temp1 >= gy_temp2) ? gy_temp1 - gy_temp2 : (gy_temp2 - gy_temp1);
        end
    end

    // gx 取上行与下行的差，可检测水平边缘。每行加权和最大为 4 × 255 = 1020。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            gx_temp1 <= 10'd0;
            gx_temp2 <= 10'd0;
            gx_data  <= 10'd0;
        end else begin
            gx_temp1 <= matrix_p11 + (matrix_p12 << 1) + matrix_p13;
            gx_temp2 <= matrix_p31 + (matrix_p32 << 1) + matrix_p33;
            gx_data  <= (gx_temp1 >= gx_temp2) ? gx_temp1 - gx_temp2 : (gx_temp2 - gx_temp1);
        end
    end

    // 3  求梯度幅值。平方和的保守上界为 2 × 1020²，需 21 位。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) gxy_square <= 21'd0;
        else gxy_square <= gx_data * gx_data + gy_data * gy_data;
    end

    // 开方器每拍采样。下游靠延迟后的图像控制信号判断有效区。
    integer_sqrt u_integer_sqrt (
        .aclk                   (clk),
        .s_axis_cartesian_tvalid(1'b1),
        .s_axis_cartesian_tdata (gxy_square),
        .m_axis_dout_tvalid     (),
        .m_axis_dout_tdata      (dim)
    );

    // 幅值等于阈值也算边缘。这里用一级寄存器保存比较结果。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) post_img_bit_r <= 1'b0;
        else if (dim >= SOBEL_THRESHOLD) post_img_bit_r <= 1'b1;
        else post_img_bit_r <= 1'b0;
    end

    // 4  从窗口输出算起，梯度两级、平方和一级、开方八级、比较一级，共十二级。
    // 控制路径取第十一级。可用突变边缘检查这一拍差异对输出位置的影响。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r <= 0;
            per_frame_href_r  <= 0;
            per_frame_clken_r <= 0;
        end else begin
            per_frame_vsync_r <= {per_frame_vsync_r[14:0], matrix_frame_vsync};
            per_frame_href_r  <= {per_frame_href_r[14:0], matrix_frame_href};
            per_frame_clken_r <= {per_frame_clken_r[14:0], matrix_frame_clken};
        end
    end

endmodule
