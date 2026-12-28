// 把串行二值像素整理成 3 × 3 邻域，供腐蚀和膨胀模块使用。
// p11 位于左上角，p22 是中心，p33 是右下角。
module binary_window_3x3 (
    input      clk,
    input      rst_n,
    input      per_frame_vsync,
    input      per_frame_href,
    input      per_frame_clken,
    input      per_img_y,
    output     matrix_frame_vsync,
    output     matrix_frame_href,
    output     matrix_frame_clken,
    output reg matrix_p11,
    output reg matrix_p12,
    output reg matrix_p13,
    output reg matrix_p21,
    output reg matrix_p22,
    output reg matrix_p23,
    output reg matrix_p31,
    output reg matrix_p32,
    output reg matrix_p33
);

    // 1  将输入整理成同一列的三个样本
    // 第 N 个上升沿采样当前像素，RAM 同步读出同列的两行历史。
    wire [7:0] row1_data;
    wire [7:0] row2_data;
    wire       read_frame_href;
    wire       read_frame_clken;
    reg        row3_data;
    reg  [1:0] per_frame_vsync_r;
    reg  [1:0] per_frame_href_r;
    reg  [1:0] per_frame_clken_r;

    // 控制信号第一级驱动窗口移位，第二级随窗口输出。
    assign read_frame_href    = per_frame_href_r[0];
    assign read_frame_clken   = per_frame_clken_r[0];
    assign matrix_frame_vsync = per_frame_vsync_r[1];
    assign matrix_frame_href  = per_frame_href_r[1];
    assign matrix_frame_clken = per_frame_clken_r[1];

    // 当前行像素先寄存，像素使能为低时保持原值。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) row3_data <= 0;
        else begin
            if (per_frame_clken) row3_data <= per_img_y;
            else row3_data <= row3_data;
        end
    end

    // 把同一个二值像素复制到 8 位以复用行缓存。两个读口均保留完整的 8 位。
    // 每个字节的 8 位相同，移入窗口时只取第 0 位。
    pixel_line_delay u_pixel_line_delay (
        .clock         (clk),
        .clken         (per_frame_clken),
        .per_frame_href(per_frame_href),
        .shiftin       ({8{per_img_y}}),
        .taps0x        (row2_data),
        .taps1x        (row1_data)
    );

    // 2  第 N+1 个上升沿将这一列移入窗口，同时推出第二级控制信号。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            per_frame_vsync_r <= 0;
            per_frame_href_r  <= 0;
            per_frame_clken_r <= 0;
        end else begin
            per_frame_vsync_r <= {per_frame_vsync_r[0], per_frame_vsync};
            per_frame_href_r  <= {per_frame_href_r[0], per_frame_href};
            per_frame_clken_r <= {per_frame_clken_r[0], per_frame_clken};
        end
    end

    // 3  三行同时左移。新像素 (x, y) 在 p33，窗口中心 p22 对应 (x−1, y−1)。
    // 行内暂停时保持窗口，行间清空三列寄存器，避免把上行末尾拼到下行开头。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            {matrix_p11, matrix_p12, matrix_p13} <= 3'd0;
            {matrix_p21, matrix_p22, matrix_p23} <= 3'd0;
            {matrix_p31, matrix_p32, matrix_p33} <= 3'd0;
        end else if (read_frame_href) begin
            if (read_frame_clken) begin
                {matrix_p11, matrix_p12, matrix_p13} <= {matrix_p12, matrix_p13, row1_data[0]};
                {matrix_p21, matrix_p22, matrix_p23} <= {matrix_p22, matrix_p23, row2_data[0]};
                {matrix_p31, matrix_p32, matrix_p33} <= {matrix_p32, matrix_p33, row3_data};
            end else begin
                {matrix_p11, matrix_p12, matrix_p13} <= {matrix_p11, matrix_p12, matrix_p13};
                {matrix_p21, matrix_p22, matrix_p23} <= {matrix_p21, matrix_p22, matrix_p23};
                {matrix_p31, matrix_p32, matrix_p33} <= {matrix_p31, matrix_p32, matrix_p33};
            end
        end else begin
            {matrix_p11, matrix_p12, matrix_p13} <= 3'd0;
            {matrix_p21, matrix_p22, matrix_p23} <= 3'd0;
            {matrix_p31, matrix_p32, matrix_p33} <= 3'd0;
        end
    end

endmodule
