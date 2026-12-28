// 车牌定位时 per_img_Y 接蓝色色差 Cb。超过阈值为前景 1，其余为背景 0。
module pixel_threshold (
    input            clk,
    input            rst_n,
    input            per_frame_vsync,
    input            per_frame_href,
    input            per_frame_clken,
    input      [7:0] per_img_Y,
    output reg       post_frame_vsync,
    output reg       post_frame_href,
    output reg       post_frame_clken,
    output reg       post_img_Bit,
    input      [7:0] Binary_Threshold
);

    // 比较条件为严格大于。阈值为 150 时，150 输出 0，151 输出 1。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) post_img_Bit <= 1'b0;
        else begin
            if (per_img_Y > Binary_Threshold) post_img_Bit <= 1'b1;
            else post_img_Bit <= 1'b0;
        end
    end

    // 比较结果和控制信号各寄存一级。只有 post_frame_clken 为高时，下游才取这个结果。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            post_frame_vsync <= 1'd0;
            post_frame_href  <= 1'd0;
            post_frame_clken <= 1'd0;
        end else begin
            post_frame_vsync <= per_frame_vsync;
            post_frame_href  <= per_frame_href;
            post_frame_clken <= per_frame_clken;
        end
    end

endmodule
