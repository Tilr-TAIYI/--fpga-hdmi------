// 从完整视频流选出感兴趣区域（ROI），在原画面上叠加识别结果。
// 保留整帧时序。识别模块只在 ROI 内收到有效像素。

`timescale 1ns / 1ps

module plate_roi_overlay #(
    // FRAME 表示原图尺寸，ROI 表示识别窗口，起点使用从零开始的坐标。
    parameter       FRAME_WIDTH        = 12'd1280,
    parameter       FRAME_HEIGHT       = 12'd720,
    parameter       ROI_WIDTH          = 12'd640,
    parameter       ROI_HEIGHT         = 12'd480,
    parameter       ROI_X_START        = 12'd320,
    parameter       ROI_Y_START        = 12'd120,
    parameter       MIX_LATENCY        = 4,
    parameter       LPR_ENABLE         = 1'b1,
    parameter       LPR_OVERLAY_ONLY   = 1'b1,
    parameter       DEBUG_ROI_BORDER   = 1'b1,
    parameter [1:0] DEBUG_VIEW         = 2'd0,
    parameter [7:0] PLATE_CB_THRESHOLD = 8'd150,
    parameter       SHOW_NORMALIZED    = 1'b1
) (
    input         clk,
    input         rst_n,
    input         in_vsync,
    input         in_href,
    input         in_clken,
    input  [15:0] in_rgb,
    output        out_vsync,
    output        out_href,
    output        out_clken,
    output [15:0] out_rgb
);

    // 1  用整屏的有效像素恢复坐标
    // 在顶层 in_href 和 in_clken 都接 read_pixel_valid。消隐期不计入横坐标。
    reg        in_vsync_d;
    reg        in_href_d;
    reg [11:0] x_cnt;
    reg [11:0] y_cnt;

    // 场同步上升沿标记一帧开始，行有效下降沿标记一行结束。
    wire frame_start = (~in_vsync_d) & in_vsync;
    wire line_end    = in_href_d & (~in_href);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            in_vsync_d <= 1'b0;
            in_href_d  <= 1'b0;
        end else begin
            in_vsync_d <= in_vsync;
            in_href_d  <= in_href;
        end
    end

    // 帧首坐标归零。每接收一个像素，列号加一。每行结束，行号加一。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_cnt <= 12'd0;
            y_cnt <= 12'd0;
        end else if (frame_start) begin
            x_cnt <= 12'd0;
            y_cnt <= 12'd0;
        end else if (line_end) begin
            x_cnt <= 12'd0;
            if (y_cnt < FRAME_HEIGHT - 1'b1) y_cnt <= y_cnt + 1'b1;
            else y_cnt <= y_cnt;
        end else if (in_clken) begin
            x_cnt <= x_cnt + 1'b1;
        end
    end

    // 2  在中心窗口内打开识别使能
    // 整屏 (320,120) 对应识别模块的 (0,0)，整屏 (959,599) 对应 (639,479)。
    // 坐标范围左闭右开。起点加宽度恰好是窗口外的第一列。
    wire roi_href =
        in_href &&
        (x_cnt >= ROI_X_START) &&
        (x_cnt <  ROI_X_START + ROI_WIDTH) &&
        (y_cnt >= ROI_Y_START) &&
        (y_cnt <  ROI_Y_START + ROI_HEIGHT);
    wire        roi_clken = roi_href && in_clken;
    wire        lpr_vsync;
    wire        lpr_hsync;
    wire        lpr_de;
    wire [15:0] lpr_rgb;
    wire        norm_valid, norm_sof, norm_eof;
    wire [7:0]  norm_gray;
    wire [12:0] norm_addr;
    wire        preview_show;
    wire [15:0] preview_rgb;
    wire        dbg_vsync;
    wire        dbg_hsync;
    wire        dbg_de;
    wire [15:0] dbg_rgb;

    // 识别支路保留原帧同步，用 roi_href 和 roi_clken 代替整帧行有效和像素使能。
    generate
        if (LPR_ENABLE) begin : gen_lpr
            plate_recognition u_plate_recognition (
                .clk             (clk),
                .rst_n           (rst_n),
                .pre_frame_vsync (in_vsync),
                .pre_frame_hsync (roi_href),
                .pre_frame_de    (roi_clken),
                .pre_rgb         (in_rgb),
                .xpos            (11'd0),
                .ypos            (11'd0),
                .post_frame_vsync(lpr_vsync),
                .post_frame_hsync(lpr_hsync),
                .post_frame_de   (lpr_de),
                .post_rgb        (lpr_rgb),
                .norm_valid      (norm_valid),
                .norm_sof        (norm_sof),
                .norm_eof        (norm_eof),
                .norm_gray       (norm_gray),
                .norm_addr       (norm_addr)
            );

        end else begin : gen_lpr_bypass
            assign lpr_vsync = 1'b0;
            assign lpr_hsync = 1'b0;
            assign lpr_de    = 1'b0;
            assign lpr_rgb   = 16'd0;
            assign norm_valid = 1'b0;
            assign norm_sof   = 1'b0;
            assign norm_eof   = 1'b0;
            assign norm_gray  = 8'd0;
            assign norm_addr  = 13'd0;
        end
    endgenerate

    // 3  在识别窗口上方显示 160 × 48 的上一帧车牌
    // 先读左上角预览，再写下方识别区的新数据，预览使用上一幅完整车牌。
    generate
        if (SHOW_NORMALIZED && LPR_ENABLE && DEBUG_VIEW == 0) begin : gen_preview
            plate_preview #(.MIX_LATENCY(MIX_LATENCY)) u_preview (
                .clk   (clk),
                .rst_n (rst_n),
                .vsync (in_vsync),
                .x     (x_cnt),
                .y     (y_cnt),
                .active(in_href && in_clken),
                .valid (norm_valid),
                .sof   (norm_sof),
                .eof   (norm_eof),
                .gray  (norm_gray),
                .addr  (norm_addr),
                .show  (preview_show),
                .pixel (preview_rgb)
            );
        end else begin : gen_no_preview
            assign preview_show = 1'b0;
            assign preview_rgb = 16'd0;
        end
    endgenerate

    // 4  观察定位前的蓝色区域
    // 调试支路单独计算 Cb 二值图。模式 1 显示黑白图，模式 2 用品红标出前景。
    generate
        if (DEBUG_VIEW != 2'd0) begin : gen_debug_cb_binary
            wire       dbg_ycbcr_vsync;
            wire       dbg_ycbcr_hsync;
            wire       dbg_ycbcr_de;
            wire [7:0] dbg_img_y;
            wire [7:0] dbg_img_cb;
            wire [7:0] dbg_img_cr;
            wire       dbg_bin_bit;
            rgb_to_ycbcr u_debug_color (
                .clk             (clk),
                .rst_n           (rst_n),
                .pre_frame_vsync (in_vsync),
                .pre_frame_hsync (roi_href),
                .pre_frame_de    (roi_clken),
                .img_red         (in_rgb[15:11]),
                .img_green       (in_rgb[10:5]),
                .img_blue        (in_rgb[4:0]),
                .post_frame_vsync(dbg_ycbcr_vsync),
                .post_frame_hsync(dbg_ycbcr_hsync),
                .post_frame_de   (dbg_ycbcr_de),
                .img_y           (dbg_img_y),
                .img_cb          (dbg_img_cb),
                .img_cr          (dbg_img_cr)
            );

            pixel_threshold u_debug_threshold (
                .clk             (clk),
                .rst_n           (rst_n),
                .per_frame_vsync (dbg_ycbcr_vsync),
                .per_frame_href  (dbg_ycbcr_hsync),
                .per_frame_clken (dbg_ycbcr_de),
                .per_img_Y       (dbg_img_cb),
                .post_frame_vsync(dbg_vsync),
                .post_frame_href (dbg_hsync),
                .post_frame_clken(dbg_de),
                .post_img_Bit    (dbg_bin_bit),
                .Binary_Threshold(PLATE_CB_THRESHOLD)
            );

            assign dbg_rgb = dbg_bin_bit ? 16'hffff : 16'h0000;
        end else begin : gen_debug_none
            assign dbg_vsync = 1'b0;
            assign dbg_hsync = 1'b0;
            assign dbg_de    = 1'b0;
            assign dbg_rgb   = 16'd0;
        end
    endgenerate

    // 5  将原图延时到和框线同一拍
    // 原像素、坐标和有效标志经过同样的寄存器链，便于逐像素合成。
    reg        vsync_pipe[0:MIX_LATENCY];
    reg        href_pipe [0:MIX_LATENCY];
    reg        clken_pipe[0:MIX_LATENCY];
    reg        roi_pipe  [0:MIX_LATENCY];
    reg [11:0] x_pipe    [0:MIX_LATENCY];
    reg [11:0] y_pipe    [0:MIX_LATENCY];
    reg [15:0] rgb_pipe  [0:MIX_LATENCY];
    integer        i;

    // 输入在第 N 个上升沿进入第 0 级。MIX_LATENCY 为 4 时，第 N+4 个沿后到达末级。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i <= MIX_LATENCY; i = i + 1) begin
                vsync_pipe[i] <= 1'b0;
                href_pipe[i]  <= 1'b0;
                clken_pipe[i] <= 1'b0;
                roi_pipe[i]   <= 1'b0;
                x_pipe[i]     <= 12'd0;
                y_pipe[i]     <= 12'd0;
                rgb_pipe[i]   <= 16'd0;
            end
        end else begin
            vsync_pipe[0] <= in_vsync;
            href_pipe[0]  <= in_href;
            clken_pipe[0] <= in_clken;
            roi_pipe[0]   <= roi_clken;
            x_pipe[0]     <= x_cnt;
            y_pipe[0]     <= y_cnt;
            rgb_pipe[0]   <= in_rgb;
            for (i = 1; i <= MIX_LATENCY; i = i + 1) begin
                vsync_pipe[i] <= vsync_pipe[i-1];
                href_pipe[i]  <= href_pipe[i-1];
                clken_pipe[i] <= clken_pipe[i-1];
                roi_pipe[i]   <= roi_pipe[i-1];
                x_pipe[i]     <= x_pipe[i-1];
                y_pipe[i]     <= y_pipe[i-1];
                rgb_pipe[i]   <= rgb_pipe[i-1];
            end
        end
    end

    // 6  根据优先级为每个像素选择唯一的颜色
    // 先看窗口边框，再看预览、调试层、识别层，最后保留原图。
    // 只画矩形内侧的首末行和首末列，四个角各占一个像素。
    wire roi_border = roi_pipe[MIX_LATENCY] && (
        (x_pipe[MIX_LATENCY] == ROI_X_START) ||
        (x_pipe[MIX_LATENCY] == ROI_X_START + ROI_WIDTH - 1'b1) ||
        (y_pipe[MIX_LATENCY] == ROI_Y_START) ||
        (y_pipe[MIX_LATENCY] == ROI_Y_START + ROI_HEIGHT - 1'b1)
    );

    // 只叠加红、绿、蓝、黄四种标记色。这里以颜色值和 lpr_de 判断是否覆盖原像素。
//此代码是调试代码，对颜色进行判断是否叠加。实际中不需要颜色判断
//    wire lpr_overlay_pixel = lpr_de && (
//      (lpr_rgb == 16'hf800) || (lpr_rgb == 16'h07e0) ||
//      (lpr_rgb == 16'h001f) || (lpr_rgb == 16'hf00f)
//  );

    wire lpr_overlay_pixel = lpr_de;


    // 把每种显示条件单独列出。多种条件同时成立时，黄框优先。
    wire show_border = (DEBUG_ROI_BORDER && roi_border);
    wire show_binary = (DEBUG_VIEW == 2'd1 && roi_pipe[MIX_LATENCY] && dbg_de);
    wire show_mask   = (DEBUG_VIEW == 2'd2 && roi_pipe[MIX_LATENCY] && dbg_de && (dbg_rgb == 16'hffff));
    wire show_lpr    = (LPR_ENABLE && roi_pipe[MIX_LATENCY] &&
                        ((LPR_OVERLAY_ONLY && lpr_overlay_pixel) ||
                         (!LPR_OVERLAY_ONLY && lpr_de)));

    assign out_vsync = vsync_pipe[MIX_LATENCY];
    assign out_href  = href_pipe[MIX_LATENCY];
    assign out_clken = clken_pipe[MIX_LATENCY];
    assign out_rgb   = show_border ? 16'hffe0 :
                       preview_show ? preview_rgb :
                       (show_binary ? dbg_rgb :
                       (show_mask   ? 16'hf81f :
                       (show_lpr    ? lpr_rgb : rgb_pipe[MIX_LATENCY])));

endmodule
