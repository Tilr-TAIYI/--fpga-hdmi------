// 在 640 × 480 识别区内定位蓝色车牌，提取七位字符并在原图上叠加结果。
// 从 pre_rgb 开始。下面几条路径并行接收同一个像素，各自完成一部分工作。
//
//   u1  找位置     Cb 二值图 → 腐蚀 → Sobel → 膨胀 → 行列投影 ─┐
//                 RGB565 → 强蓝和深蓝候选 ─────────────────┴→ 场同步时确定框
//   u2  取笔画     原图 + 稳定的框 → 红色阈值 → 按牌宽选用笔画图
//   u3  认字符     七槽网格特征 + 归一化细笔画 → 单帧得分 → 逐字投票
//   u4  画结果     原图 + 车牌框 + 字符槽 + 已确认字模 → post_rgb
//
// 坐标从识别窗口左上角起算。定位结果在场同步期间更新，下一幅有效图像使用稳定的框。
// 要看完整过程，依次搜索 u1_rgb_to_ycbcr、u2_character_threshold、u3_shapes、u4_draw_characters。
module plate_recognition (
    input clk,
    input rst_n,

    // 上游把识别区内每行的有效窗口接到 hsync，把像素使能接到 de。
    // 本模块自行计数，未使用 xpos 和 ypos。
    input         pre_frame_vsync,
    input         pre_frame_hsync,
    input         pre_frame_de,
    input  [15:0] pre_rgb,
    input  [10:0] xpos,
    input  [10:0] ypos,
    output        post_frame_vsync,
    output        post_frame_hsync,
    output        post_frame_de,
    output [15:0] post_rgb,

    // 灰度支路只在 norm_valid 有效时输出一个字节，地址从 0 到 7679。
    output        norm_valid,
    output        norm_sof,
    output        norm_eof,
    output [7:0]  norm_gray,
    output [12:0] norm_addr
);

    // 定位分支沿途传递帧、行和像素使能，让各级图像与时序对应。
    wire       ycbcr_vsync;
    wire       ycbcr_hsync;
    wire       ycbcr_de;
    wire [7:0] img_y;
    wire [7:0] img_cb;
    wire [7:0] img_cr;
    wire       binarization_vsync;
    wire       binarization_hsync;
    wire       binarization_de;
    wire       binarization_bit;
    wire       erosion_vsync;
    wire       erosion_hsync;
    wire       erosion_de;
    wire       erosion_bit;
    wire       sobel_vsync;
    wire       sobel_hsync;
    wire       sobel_de;
    wire       sobel_bit;
    wire       dilation_vsync;
    wire       dilation_hsync;
    wire       dilation_de;
    wire       dilation_bit;
    wire       projection_vsync;
    wire       projection_hsync;
    wire       projection_de;
    wire       projection_bit;

    // 投影得到边缘位置，补回滤波和边框占用的余量，再送往字符分割和显示。
    wire [9:0] max_line_up;
    wire [9:0] max_line_down;
    wire [9:0] max_line_left;
    wire [9:0] max_line_right;
    wire [9:0] plate_boarder_up;
    wire [9:0] plate_boarder_down;
    wire [9:0] plate_boarder_left;
    wire [9:0] plate_boarder_right;
    wire       plate_exist_flag;
    wire [9:0] plate_width;
    wire [9:0] plate_height;
    wire [9:0] plate_right_ext;

    // 字符分支从原图再次取色，char_bin、char_ero、char_dila 分别表示二值化、腐蚀和膨胀结果。
    wire char_bin_vsync;
    wire char_bin_hsync;
    wire char_bin_de;
    wire char_bin_bit;
    wire char_ero_vsync;
    wire char_ero_hsync;
    wire char_ero_de;
    wire char_ero_bit;
    wire char_dila_vsync;
    wire char_dila_hsync;
    wire char_dila_de;
    wire char_dila_bit;
    wire char_proj_vsync;
    wire char_proj_hsync;
    wire char_proj_de;
    wire char_proj_bit;

    // 区分两组坐标。投影给出候选边界，带 _adj 的信号给出实际分槽边界。
    wire [9:0] char_line_up;
    wire [9:0] char_line_down;
    wire [9:0] char1_line_left;
    wire [9:0] char1_line_right;
    wire [9:0] char2_line_left;
    wire [9:0] char2_line_right;
    wire [9:0] char3_line_left;
    wire [9:0] char3_line_right;
    wire [9:0] char4_line_left;
    wire [9:0] char4_line_right;
    wire [9:0] char5_line_left;
    wire [9:0] char5_line_right;
    wire [9:0] char6_line_left;
    wire [9:0] char6_line_right;
    wire [9:0] char7_line_left;
    wire [9:0] char7_line_right;
    wire [9:0] char_line_up_adj;
    wire [9:0] char_line_down_adj;
    wire [9:0] char_line_up_eigen;
    wire [9:0] char_line_down_eigen;
    wire [9:0] char1_line_left_adj;
    wire [9:0] char1_line_right_adj;
    wire [9:0] char2_line_left_adj;
    wire [9:0] char2_line_right_adj;
    wire [9:0] char3_line_left_adj;
    wire [9:0] char3_line_right_adj;
    wire [9:0] char4_line_left_adj;
    wire [9:0] char4_line_right_adj;
    wire [9:0] char5_line_left_adj;
    wire [9:0] char5_line_right_adj;
    wire [9:0] char6_line_left_adj;
    wire [9:0] char6_line_right_adj;
    wire [9:0] char7_line_left_adj;
    wire [9:0] char7_line_right_adj;

    // 每个字符用 40 位描述，每一位对应一个小格内的白色像素密度判断。
    wire [39:0] char1_eigenvalue;
    wire [39:0] char2_eigenvalue;
    wire [39:0] char3_eigenvalue;
    wire [39:0] char4_eigenvalue;
    wire [39:0] char5_eigenvalue;
    wire [39:0] char6_eigenvalue;
    wire [39:0] char7_eigenvalue;
    wire        cal_eigen_vsync;
    wire        cal_eigen_hsync;
    wire        cal_eigen_de;
    wire        cal_eigen_bit;
    wire        template_vsync;
    wire        template_hsync;
    wire        template_de;
    wire        template_bit;

    // 匹配器给出每个位置的单帧模板索引和分数，分数最高为 40。
    wire [5:0] match_index_char1;
    wire [5:0] match_index_char2;
    wire [5:0] match_index_char3;
    wire [5:0] match_index_char4;
    wire [5:0] match_index_char5;
    wire [5:0] match_index_char6;
    wire [5:0] match_index_char7;
    wire [5:0] score_char1;
    wire [5:0] score_char2;
    wire [5:0] score_char3;
    wire [5:0] score_char4;
    wire [5:0] score_char5;
    wire [5:0] score_char6;
    wire [5:0] score_char7;

    // 投票后再显示。每个字符有独立的有效位，允许个别位置暂时留空。
    wire [5:0]  vote_idx_char1;
    wire [5:0]  vote_idx_char2;
    wire [5:0]  vote_idx_char3;
    wire [5:0]  vote_idx_char4;
    wire [5:0]  vote_idx_char5;
    wire [5:0]  vote_idx_char6;
    wire [5:0]  vote_idx_char7;
    wire        vote_valid_char1;
    wire        vote_valid_char2;
    wire        vote_valid_char3;
    wire        vote_valid_char4;
    wire        vote_valid_char5;
    wire        vote_valid_char6;
    wire        vote_valid_char7;
    wire        add_grid_vsync;
    wire        add_grid_href;
    wire        add_grid_de;
    wire [15:0] add_grid_rgb;
    wire        post_frame_href;

    // 框的选择  先看投影，再看颜色候选
    // edge_* 来自下方 u1 的两个投影模块，ink_* 表示与笔画关联的蓝色跨度。
    // 先验明投影边界，再计算宽高，防止无符号减法回绕。
    wire [9:0] edge_left, edge_right, edge_up, edge_down;
    wire [9:0] inner_width  = edge_right > edge_left ? edge_right - edge_left : 10'd0;
    wire [9:0] inner_height = edge_down > edge_up ? edge_down - edge_up : 10'd0;
    // 蓝色车身容易让行、列投影分别选中不同区域。并行提取成对的行带与列跨度。
    wire       strong_valid, text_present;
    wire [9:0] strong_left, strong_top, strong_right, strong_bottom;
    wire [9:0] ink_left, ink_top, ink_right, ink_bottom;
    plate_candidates u1_candidates (
        .clk         (clk),
        .rst_n       (rst_n),
        .vsync       (pre_frame_vsync),
        .de          (pre_frame_de),
        .rgb565      (pre_rgb),
        .valid       (strong_valid),
        .text_present(text_present),
        .left        (strong_left),
        .top         (strong_top),
        .right       (strong_right),
        .bottom      (strong_bottom),
        .ink_left    (ink_left),
        .ink_right   (ink_right),
        .ink_top     (ink_top),
        .ink_bottom  (ink_bottom)
    );

    // 深蓝底可能没有足够的强蓝点。复用同一个定位器，用更多笔画行换取较低的色差要求。
    // 仅在强蓝支路无证据时，才检查较弱色带的外沿、宽高比及最小尺寸。
    wire       mild_text;
    wire [9:0] mild_left, mild_top, mild_right, mild_bottom;
    plate_candidates #(
        .BLUE_OVER_RED  (9'd40),
        .BLUE_OVER_GREEN(9'd24),
        .MIN_TEXT_ROWS  (10'd24)
    ) u1_dark_blue (
        .clk         (clk),
        .rst_n       (rst_n),
        .vsync       (pre_frame_vsync),
        .de          (pre_frame_de),
        .rgb565      (pre_rgb),
        .valid       (),
        .text_present(mild_text),
        .left        (),
        .top         (),
        .right       (),
        .bottom      (),
        .ink_left    (mild_left),
        .ink_right   (mild_right),
        .ink_top     (mild_top),
        .ink_bottom  (mild_bottom)
    );

    wire [12:0] mild_w     = {3'd0,mild_right} - {3'd0,mild_left} + 13'd1;
    wire [12:0] mild_h     = {3'd0,mild_bottom} - {3'd0,mild_top} + 13'd1;
    wire        mild_valid = !text_present && mild_text && mild_w >= 13'd160 && mild_h >= 13'd48 &&
                      mild_w >= (mild_h << 1) + (mild_h >> 1) && mild_w <= (mild_h << 2) + (mild_h >> 1);
    wire alt_valid = strong_valid || mild_valid;
    // 抵消统计外沿时每侧略去的三个点，给上下边框留两行，末三行仍留给原匹配器。
    wire [9:0] alt_left = strong_valid ? strong_left :
                          (mild_valid && mild_left > 3 ? mild_left - 10'd4 : 10'd0);
    wire [9:0] alt_top = strong_valid ? strong_top :
                         (mild_valid && mild_top > 1 ? mild_top - 10'd2 : 10'd0);
    wire [9:0] alt_right = strong_valid ? strong_right :
                           (!mild_valid ? 10'd0 : mild_right > 635 ? 10'd639 : mild_right + 10'd4);
    wire [9:0] alt_bottom = strong_valid ? strong_bottom :
                            (!mild_valid ? 10'd0 : mild_bottom > 474 ? 10'd476 : mild_bottom + 10'd2);

    // 投影适合找细边，优先保留。没有笔画证据或宽高比失真时再看备用框。
    wire [12:0] proj_w           = {3'd0, inner_width};
    wire [12:0] proj_h           = {3'd0, inner_height};
    wire        projection_valid = text_present && proj_w >= 13'd64 && proj_h >= 13'd16 &&
                            proj_w >= (proj_h << 1) + (proj_h >> 1) && proj_w <= (proj_h << 2) + proj_h;

    // 边缘是滤波后的坐标。向左和向上补偿窗口偏移，再按尺寸留出边框。
    // 右、下边界分别限在 639、476，末尾三行留给匹配器锁存结果。
    wire [9:0] extra_x  = (inner_width >> 6) + 10'd1;
    wire [9:0] extra_y  = (inner_height >> 5) + 10'd1;
    wire [9:0] pad_left = extra_x + 10'd8;
    wire [9:0] pad_top  = extra_y + 10'd4;
    wire [9:0] end_x    = edge_right + extra_x;
    wire [9:0] end_y    = edge_down + extra_y;
    // 在场消隐期间分两步锁存，先取投影框，再检查色带是否超出框。
    // 使用整个场同步高电平等待两路统计稳定，有效图像期间不再改坐标。
    reg [9:0] x0, y0, x1, y1;
    reg       proj_ok;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x0 <= 0;
            y0 <= 0;
            x1 <= 0;
            y1 <= 0;
            proj_ok <= 0;
        end else if (pre_frame_vsync) begin
            x0 <= edge_left > pad_left ? edge_left - pad_left : 10'd0;
            y0 <= edge_up > pad_top ? edge_up - pad_top : 10'd0;
            x1 <= end_x > 10'd639 ? 10'd639 : end_x;
            y1 <= end_y > 10'd476 ? 10'd476 : end_y;
            proj_ok <= projection_valid;
        end
    end

    // 色带在框外至少三个像素且离框不超过边长的 1/8，才补到该侧蓝底外沿。
    // 若色带与投影相距过远，则视为背景干扰，保留原边。
    wire [9:0] limit_x  = inner_width >> 3;
    wire [9:0] limit_y  = inner_height >> 3;
    wire       fix_l    = ink_left + 10'd2 < x0 && x0 <= ink_left + limit_x;
    wire       fix_r    = ink_right > x1 + 10'd2 && ink_right <= x1 + limit_x;
    wire       fix_t    = ink_top + 10'd2 < y0 && y0 <= ink_top + limit_y;
    wire       fix_b    = ink_bottom > y1 + 10'd2 && ink_bottom <= y1 + limit_y;
    wire [9:0] border_y = inner_height >> 4;
    wire [9:0] outer_x  = ink_right + extra_x;
    wire [9:0] outer_y  = ink_bottom + border_y;
    reg  [9:0] final_left, final_right, final_top, final_bottom;
    reg        use_rescue, final_valid;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            final_left <= 0;
            final_right <= 0;
            final_top <= 0;
            final_bottom <= 0;
            use_rescue <= 0;
            final_valid <= 0;
        end else if (pre_frame_vsync) begin
            use_rescue <= !proj_ok && alt_valid;
            final_valid <= proj_ok || alt_valid;
            if (proj_ok) begin
                final_left <= fix_l ? (ink_left > extra_x ? ink_left - extra_x : 10'd0) : x0;
                final_top <= fix_t ? (ink_top > border_y ? ink_top - border_y : 10'd0) : y0;
                final_right <= fix_r ? (outer_x > 10'd639 ? 10'd639 : outer_x) : x1;
                final_bottom <= fix_b ? (outer_y > 10'd476 ? 10'd476 : outer_y) : y1;
            end else begin
                final_left <= alt_left;
                final_right <= alt_right;
                final_top <= alt_top;
                final_bottom <= alt_bottom;
            end
        end
    end

    assign max_line_left    = final_left;
    assign max_line_right   = final_right;
    assign max_line_up      = final_top;
    assign max_line_down    = final_bottom;
    assign plate_width      = max_line_right - max_line_left;
    assign plate_height     = max_line_down - max_line_up;
    assign plate_right_ext  = max_line_right;
    assign plate_exist_flag = final_valid;

    // 两条采样路径共用一个框
    // 路径 A 按上一帧定位结果采样原图，灰度流同时送到笔画匹配器和左上角预览。
    // 注意上面的 plate_width 表示坐标差。归一化器计算含首尾像素的宽度时会加 1。
    plate_normalizer u_normalizer (
        .clk      (clk),
        .rst_n    (rst_n),
        .vsync    (pre_frame_vsync),
        .de       (pre_frame_de),
        .rgb565   (pre_rgb),
        .box_valid(plate_exist_flag),
        .left     (max_line_left),
        .top      (max_line_up),
        .right    (max_line_right),
        .bottom   (max_line_down),
        .valid    (norm_valid),
        .sof      (norm_sof),
        .eof      (norm_eof),
        .gray     (norm_gray),
        .addr     (norm_addr)
    );

    // 路径 B 在原图上划出七个初始槽，供网格特征和绿色分隔线使用。
    // 把车牌宽或高按 512 等份换算成像素偏移。
    // 两个 10 位数相乘先保留 20 位，再取乘积右移 9 位后的低 10 位。
    function [9:0] frac_pos;
        input [9:0]  base;
        input [9:0]  span;
        input [9:0]  frac;
        reg   [19:0] prod;
        begin
            prod     = span * frac;
            frac_pos = base + prod[18:9];
        end
    endfunction

    // 用固定比例得到七个字符槽。第二槽结束于 143，第三槽起于 170，留出分隔点的位置。
    // 例如车牌宽 256 像素，第一槽的左右边界距车牌左边分别为 6 和 38 像素。
    wire [9:0] char1_slot_left  = frac_pos(max_line_left, plate_width, 10'd12);
    wire [9:0] char1_slot_right = frac_pos(max_line_left, plate_width, 10'd76);
    wire [9:0] char2_slot_left  = frac_pos(max_line_left, plate_width, 10'd78);
    wire [9:0] char2_slot_right = frac_pos(max_line_left, plate_width, 10'd143);
    wire [9:0] char3_slot_left  = frac_pos(max_line_left, plate_width, 10'd170);
    wire [9:0] char3_slot_right = frac_pos(max_line_left, plate_width, 10'd235);
    wire [9:0] char4_slot_left  = frac_pos(max_line_left, plate_width, 10'd237);
    wire [9:0] char4_slot_right = frac_pos(max_line_left, plate_width, 10'd301);
    wire [9:0] char5_slot_left  = frac_pos(max_line_left, plate_width, 10'd303);
    wire [9:0] char5_slot_right = frac_pos(max_line_left, plate_width, 10'd367);
    wire [9:0] char6_slot_left  = frac_pos(max_line_left, plate_width, 10'd369);
    wire [9:0] char6_slot_right = frac_pos(max_line_left, plate_width, 10'd434);
    wire [9:0] char7_slot_left  = frac_pos(max_line_left, plate_width, 10'd436);
    wire [9:0] char7_slot_right = frac_pos(max_line_left, plate_width, 10'd500);

    // 字符区上下各留出约 80/512 的车牌高度，减少边框对笔画的干扰。
    wire [9:0] char_v_margin  = frac_pos(10'd0, plate_height, 10'd80);
    assign char_line_up_adj   = max_line_up + char_v_margin;
    assign char_line_down_adj = (max_line_down > char_v_margin) ? (max_line_down - char_v_margin) :
        max_line_down;
    // 细笔画在腐蚀时容易断开。小牌直接采样二值图，大牌使用开运算后的图。
    // 两级 3×3 窗口的中心落后原图两行。延时后的原始二值图与其有效信号同步。
    wire       small_plate = plate_width < 10'd360;
    reg  [7:0] ink_delay;
    always @(posedge clk) ink_delay <= {ink_delay[6:0], char_bin_bit};
    wire feature_ink            = small_plate ? ink_delay[7] : char_dila_bit;
    assign char_line_up_eigen   = char_line_up_adj + (small_plate ? 10'd0 : 10'd2);
    assign char_line_down_eigen = char_line_down_adj + (small_plate ? 10'd0 : 10'd2);

    assign char1_line_left_adj  = char1_slot_left;
    assign char1_line_right_adj = char1_slot_right;
    assign char2_line_left_adj  = char2_slot_left;
    assign char2_line_right_adj = char2_slot_right;
    assign char3_line_left_adj  = char3_slot_left;
    assign char3_line_right_adj = char3_slot_right;
    assign char4_line_left_adj  = char4_slot_left;
    assign char4_line_right_adj = char4_slot_right;
    assign char5_line_left_adj  = char5_slot_left;
    assign char5_line_right_adj = char5_slot_right;
    assign char6_line_left_adj  = char6_slot_left;
    assign char6_line_right_adj = char6_slot_right;
    assign char7_line_left_adj  = char7_slot_left;
    assign char7_line_right_adj = char7_slot_right;

    // 1  定位车牌
    // 拆开 RGB565，转换为亮度和两个色差分量。
    rgb_to_ycbcr u1_rgb_to_ycbcr (
        .clk             (clk),
        .rst_n           (rst_n),
        .pre_frame_vsync (pre_frame_vsync),
        .pre_frame_hsync (pre_frame_hsync),
        .pre_frame_de    (pre_frame_de),
        .img_red         (pre_rgb[15:11]),
        .img_green       (pre_rgb[10:5]),
        .img_blue        (pre_rgb[4:0]),
        .post_frame_vsync(ycbcr_vsync),
        .post_frame_hsync(ycbcr_hsync),
        .post_frame_de   (ycbcr_de),
        .img_y           (img_y),
        .img_cb          (img_cb),
        .img_cr          (img_cr)
    );

    // 注意端口名 per_img_Y，这里实际接入蓝色色差 Cb。Cb 大于 150 时标成前景。
    pixel_threshold u1_pixel_threshold (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (ycbcr_vsync),
        .per_frame_href  (ycbcr_hsync),
        .per_frame_clken (ycbcr_de),
        .per_img_Y       (img_cb),
        .post_frame_vsync(binarization_vsync),
        .post_frame_href (binarization_hsync),
        .post_frame_clken(binarization_de),
        .post_img_Bit    (binarization_bit),
        .Binary_Threshold(8'd150)
    );

    // 先腐蚀二值区域，减少孤立亮点。
    binary_erosion #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u1_binary_erosion (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (binarization_vsync),
        .per_frame_href  (binarization_hsync),
        .per_frame_clken (binarization_de),
        .per_img_Bit     (binarization_bit),
        .post_frame_vsync(erosion_vsync),
        .post_frame_href (erosion_hsync),
        .post_frame_clken(erosion_de),
        .post_img_Bit    (erosion_bit)
    );

    // 把二值位复制成 8 位灰度值 0 或 255，再用 Sobel 检测边缘。
    sobel_edges #(
        .SOBEL_THRESHOLD(8'd128)
    ) u1_sobel_edges (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (erosion_vsync),
        .per_frame_href  (erosion_hsync),
        .per_frame_clken (erosion_de),
        .per_img_y       ({8{erosion_bit}}),
        .post_frame_vsync(sobel_vsync),
        .post_frame_href (sobel_hsync),
        .post_frame_clken(sobel_de),
        .post_img_bit    (sobel_bit)
    );

    // 对边缘做膨胀，便于在行列方向上统计成片的边缘。
    binary_dilation #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u1_binary_dilation (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (sobel_vsync),
        .per_frame_href  (sobel_hsync),
        .per_frame_clken (sobel_de),
        .per_img_Bit     (sobel_bit),
        .post_frame_vsync(dilation_vsync),
        .post_frame_href (dilation_hsync),
        .post_frame_clken(dilation_de),
        .post_img_Bit    (dilation_bit)
    );

    // 按行统计边缘，寻找车牌上、下边界。统计时略去左右两侧。
    plate_row_projection #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u1_plate_row_projection (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (dilation_vsync),
        .per_frame_href  (dilation_hsync),
        .per_frame_clken (dilation_de),
        .per_img_Bit     (dilation_bit),
        .post_frame_vsync(projection_vsync),
        .post_frame_href (projection_hsync),
        .post_frame_clken(projection_de),
        .post_img_Bit    (projection_bit),
        .max_line_up     (edge_up),
        .max_line_down   (edge_down),
        .horizon_start   (10'd10),
        .horizon_end     (10'd630)
    );

    // 同一幅膨胀图并行送到列投影，寻找左、右边界。统计时略去上下两侧。
    plate_column_projection #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u1_plate_column_projection (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (dilation_vsync),
        .per_frame_href  (dilation_hsync),
        .per_frame_clken (dilation_de),
        .per_img_Bit     (dilation_bit),
        .post_frame_vsync(),
        .post_frame_href (),
        .post_frame_clken(),
        .post_img_Bit    (),
        .max_line_left   (edge_left),
        .max_line_right  (edge_right),
        .vertical_start  (10'd10),
        .vertical_end    (10'd470)
    );

    // 2  分离白色笔画
    // 回到原 RGB565，把 5 位红色分量低位补 111。
    // 内边距跟随牌宽和牌高。小车牌不会因为固定裁去十个像素而丢失笔画。
    wire [9:0] inset_x = plate_width >> 5;
    wire [9:0] inset_y = plate_height >> 3;
    character_threshold #(
        .BIN_THRESHOLD(8'd160)
    ) u2_character_threshold (
        .clk                (clk),
        .rst_n              (rst_n),
        .per_frame_vsync    (pre_frame_vsync),
        .per_frame_href     (pre_frame_hsync),
        .per_frame_clken    (pre_frame_de),
        .per_frame_Red      ({pre_rgb[15:11], 3'b111}),
        .plate_boarder_up   (max_line_up + inset_y),
        .plate_boarder_down (max_line_down - inset_y),
        .plate_boarder_left (max_line_left + inset_x),
        .plate_boarder_right(plate_right_ext - inset_x),
        .plate_exist_flag   (plate_exist_flag),
        .post_frame_vsync   (char_bin_vsync),
        .post_frame_href    (char_bin_hsync),
        .post_frame_clken   (char_bin_de),
        .post_frame_Bit     (char_bin_bit)
    );

    // 对字符二值图先腐蚀再膨胀，抑制小块噪点。观察过细笔画是否也被滤掉。
    binary_erosion #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u2_binary_erosion (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (char_bin_vsync),
        .per_frame_href  (char_bin_hsync),
        .per_frame_clken (char_bin_de),
        .per_img_Bit     (char_bin_bit),
        .post_frame_vsync(char_ero_vsync),
        .post_frame_href (char_ero_hsync),
        .post_frame_clken(char_ero_de),
        .post_img_Bit    (char_ero_bit)
    );

    binary_dilation #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u2_binary_dilation (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (char_ero_vsync),
        .per_frame_href  (char_ero_hsync),
        .per_frame_clken (char_ero_de),
        .per_img_Bit     (char_ero_bit),
        .post_frame_vsync(char_dila_vsync),
        .post_frame_href (char_dila_hsync),
        .post_frame_clken(char_dila_de),
        .post_img_Bit    (char_dila_bit)
    );

    // 保留按行投影估计字符上下边界的分支，便于和比例分槽法比较。
    character_row_projection #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u2_character_row_projection (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (char_dila_vsync),
        .per_frame_href  (char_dila_hsync),
        .per_frame_clken (char_dila_de),
        .per_img_Bit     (char_dila_bit),
        .post_frame_vsync(char_proj_vsync),
        .post_frame_href (char_proj_hsync),
        .post_frame_clken(char_proj_de),
        .post_img_Bit    (char_proj_bit),
        .max_line_up     (char_line_up),
        .max_line_down   (char_line_down),
        .horizon_start   (10'd10),
        .horizon_end     (10'd630)
    );

    // 列投影只在调整后的字符高度范围内统计。这里得到的候选列边界没有接到特征提取器。
    character_column_projection #(
        .IMG_HDISP(10'd640),
        .IMG_VDISP(10'd480)
    ) u2_character_column_projection (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (char_dila_vsync),
        .per_frame_href  (char_dila_hsync),
        .per_frame_clken (char_dila_de),
        .per_img_Bit     (char_dila_bit),
        .vertical_start  (char_line_up_adj),
        .vertical_end    (char_line_down_adj),
        .char1_line_left (char1_line_left),
        .char1_line_right(char1_line_right),
        .char2_line_left (char2_line_left),
        .char2_line_right(char2_line_right),
        .char3_line_left (char3_line_left),
        .char3_line_right(char3_line_right),
        .char4_line_left (char4_line_left),
        .char4_line_right(char4_line_right),
        .char5_line_left (char5_line_left),
        .char5_line_right(char5_line_right),
        .char6_line_left (char6_line_left),
        .char6_line_right(char6_line_right),
        .char7_line_left (char7_line_left),
        .char7_line_right(char7_line_right),
        .post_frame_vsync(),
        .post_frame_href (),
        .post_frame_clken(),
        .post_img_Bit    ()
    );

    // 3  识别七个位置的字符
    // 根据牌宽选择取样支路，在比例槽内细化笔画窗口，分成 8 行 × 5 列。
    character_features #(
        .HOR_SPLIT(8),
        .VER_SPLIT(5)
    ) u3_character_features (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (char_dila_vsync),
        .per_frame_href  (char_dila_hsync),
        .per_frame_clken (char_dila_de),
        .per_frame_bit   (feature_ink),
        .char_line_up    (char_line_up_eigen),
        .char_line_down  (char_line_down_eigen),
        .char1_line_left (char1_line_left_adj),
        .char1_line_right(char1_line_right_adj),
        .char2_line_left (char2_line_left_adj),
        .char2_line_right(char2_line_right_adj),
        .char3_line_left (char3_line_left_adj),
        .char3_line_right(char3_line_right_adj),
        .char4_line_left (char4_line_left_adj),
        .char4_line_right(char4_line_right_adj),
        .char5_line_left (char5_line_left_adj),
        .char5_line_right(char5_line_right_adj),
        .char6_line_left (char6_line_left_adj),
        .char6_line_right(char6_line_right_adj),
        .char7_line_left (char7_line_left_adj),
        .char7_line_right(char7_line_right_adj),
        .post_frame_vsync(cal_eigen_vsync),
        .post_frame_href (cal_eigen_hsync),
        .post_frame_clken(cal_eigen_de),
        .post_frame_bit  (cal_eigen_bit),
        .char1_eigenvalue(char1_eigenvalue),
        .char2_eigenvalue(char2_eigenvalue),
        .char3_eigenvalue(char3_eigenvalue),
        .char4_eigenvalue(char4_eigenvalue),
        .char5_eigenvalue(char5_eigenvalue),
        .char6_eigenvalue(char6_eigenvalue),
        .char7_eigenvalue(char7_eigenvalue)
    );

    // 将七个 40 位特征和各自的候选模板比较，统计对应位相同的个数。
    wire [5:0] grid_index [0:6];
    wire [5:0] grid_score [0:6];
    character_matcher #(
        .HOR_SPLIT(8),
        .VER_SPLIT(5)
    ) u3_character_matcher (
        .clk                (clk),
        .rst_n              (rst_n),
        .per_frame_vsync    (cal_eigen_vsync),
        .per_frame_href     (cal_eigen_hsync),
        .per_frame_clken    (cal_eigen_de),
        .per_frame_bit      (cal_eigen_bit),
        .plate_boarder_up   (max_line_up),
        .plate_boarder_down (max_line_down),
        .plate_boarder_left (max_line_left),
        .plate_boarder_right(plate_right_ext),
        .plate_exist_flag   (plate_exist_flag),
        .char1_eigenvalue   (char1_eigenvalue),
        .char2_eigenvalue   (char2_eigenvalue),
        .char3_eigenvalue   (char3_eigenvalue),
        .char4_eigenvalue   (char4_eigenvalue),
        .char5_eigenvalue   (char5_eigenvalue),
        .char6_eigenvalue   (char6_eigenvalue),
        .char7_eigenvalue   (char7_eigenvalue),
        .post_frame_vsync   (template_vsync),
        .post_frame_href    (template_hsync),
        .post_frame_clken   (template_de),
        .post_frame_bit     (template_bit),
        .match_index_char1  (grid_index[0]),
        .match_index_char2  (grid_index[1]),
        .match_index_char3  (grid_index[2]),
        .match_index_char4  (grid_index[3]),
        .match_index_char5  (grid_index[4]),
        .match_index_char6  (grid_index[5]),
        .match_index_char7  (grid_index[6]),
        .score_char1        (grid_score[0]),
        .score_char2        (grid_score[1]),
        .score_char3        (grid_score[2]),
        .score_char4        (grid_score[3]),
        .score_char5        (grid_score[4]),
        .score_char6        (grid_score[5]),
        .score_char7        (grid_score[6])
    );

    // 在同一像素时钟下比较归一化后的细笔画。每个字符占 6 位，最低 6 位对应第一字。
    // 例如 [12 +: 6] 取出 [17:12]，即第三字的索引或分数。
    // 完整灰度帧才启动匹配。小车牌未产生灰度图时，使用网格匹配结果。
    wire        shape_ready;
    wire [41:0] shape_indices, shape_scores;
    normalized_matcher u3_shapes (
        .clk     (clk),
        .rst_n   (rst_n),
        .vsync   (pre_frame_vsync),
        .de      (pre_frame_de),
        .valid   (norm_valid),
        .sof     (norm_sof),
        .eof     (norm_eof),
        .gray    (norm_gray),
        .addr    (norm_addr),
        .features({char7_eigenvalue, char6_eigenvalue, char5_eigenvalue,
                   char4_eigenvalue, char3_eigenvalue, char2_eigenvalue, char1_eigenvalue}),
        .ready  (shape_ready),
        .indices(shape_indices),
        .scores (shape_scores)
    );

    assign match_index_char1 = shape_ready ? shape_indices[ 0 +: 6] : grid_index[0];
    assign match_index_char2 = shape_ready ? shape_indices[ 6 +: 6] : grid_index[1];
    assign match_index_char3 = shape_ready ? shape_indices[12 +: 6] : grid_index[2];
    assign match_index_char4 = shape_ready ? shape_indices[18 +: 6] : grid_index[3];
    assign match_index_char5 = shape_ready ? shape_indices[24 +: 6] : grid_index[4];
    assign match_index_char6 = shape_ready ? shape_indices[30 +: 6] : grid_index[5];
    assign match_index_char7 = shape_ready ? shape_indices[36 +: 6] : grid_index[6];

    assign score_char1 = shape_ready ? shape_scores[ 0 +: 6] : grid_score[0];
    assign score_char2 = shape_ready ? shape_scores[ 6 +: 6] : grid_score[1];
    assign score_char3 = shape_ready ? shape_scores[12 +: 6] : grid_score[2];
    assign score_char4 = shape_ready ? shape_scores[18 +: 6] : grid_score[3];
    assign score_char5 = shape_ready ? shape_scores[24 +: 6] : grid_score[4];
    assign score_char6 = shape_ready ? shape_scores[30 +: 6] : grid_score[5];
    assign score_char7 = shape_ready ? shape_scores[36 +: 6] : grid_score[6];

    // 按位置跨帧投票。单帧得分至少 24 才能投票，候选票数达到 3 时确认。
    character_vote #(
        .CONF_THRESHOLD(6'd24),
        .CONFIRM_CNT   (4'd3),
        .CNT_MAX       (4'd12)
    ) u3_character_vote (
        .clk             (clk),
        .rst_n           (rst_n),
        .per_frame_vsync (template_vsync),
        .plate_exist_flag(plate_exist_flag),
        .idx_char1       (match_index_char1),
        .idx_char2       (match_index_char2),
        .idx_char3       (match_index_char3),
        .idx_char4       (match_index_char4),
        .idx_char5       (match_index_char5),
        .idx_char6       (match_index_char6),
        .idx_char7       (match_index_char7),
        .score_char1     (score_char1),
        .score_char2     (score_char2),
        .score_char3     (score_char3),
        .score_char4     (score_char4),
        .score_char5     (score_char5),
        .score_char6     (score_char6),
        .score_char7     (score_char7),
        .vote_idx_char1  (vote_idx_char1),
        .vote_idx_char2  (vote_idx_char2),
        .vote_idx_char3  (vote_idx_char3),
        .vote_idx_char4  (vote_idx_char4),
        .vote_idx_char5  (vote_idx_char5),
        .vote_idx_char6  (vote_idx_char6),
        .vote_idx_char7  (vote_idx_char7),
        .vote_valid_char1(vote_valid_char1),
        .vote_valid_char2(vote_valid_char2),
        .vote_valid_char3(vote_valid_char3),
        .vote_valid_char4(vote_valid_char4),
        .vote_valid_char5(vote_valid_char5),
        .vote_valid_char6(vote_valid_char6),
        .vote_valid_char7(vote_valid_char7)
    );

    // 4  在原图上叠加线框和文字
    // 底图取原始 RGB565，红框线宽 2 像素，字符槽线宽 1 像素。
    // 画面展示的是比例槽，特征提取器在槽内细化的窗口没有回传到此处。
    draw_boundaries #(
        .PLATE_WIDTH(10'd2),
        .CHAR_WIDTH (10'd1)
    ) u4_draw_boundaries (
        .clk                (clk),
        .rst_n              (rst_n),
        .per_frame_vsync    (pre_frame_vsync),
        .per_frame_href     (pre_frame_hsync),
        .per_frame_clken    (pre_frame_de),
        .per_frame_rgb      (pre_rgb),
        .plate_boarder_up   (max_line_up),
        .plate_boarder_down (max_line_down),
        .plate_boarder_left (max_line_left),
        .plate_boarder_right(plate_right_ext),
        .plate_exist_flag   (plate_exist_flag),
        .char_line_up       (char_line_up_adj),
        .char_line_down     (char_line_down_adj),
        .char1_line_left    (char1_line_left_adj),
        .char1_line_right   (char1_line_right_adj),
        .char2_line_left    (char2_line_left_adj),
        .char2_line_right   (char2_line_right_adj),
        .char3_line_left    (char3_line_left_adj),
        .char3_line_right   (char3_line_right_adj),
        .char4_line_left    (char4_line_left_adj),
        .char4_line_right   (char4_line_right_adj),
        .char5_line_left    (char5_line_left_adj),
        .char5_line_right   (char5_line_right_adj),
        .char6_line_left    (char6_line_left_adj),
        .char6_line_right   (char6_line_right_adj),
        .char7_line_left    (char7_line_left_adj),
        .char7_line_right   (char7_line_right_adj),
        .post_frame_vsync   (add_grid_vsync),
        .post_frame_href    (add_grid_href),
        .post_frame_clken   (add_grid_de),
        .post_frame_rgb     (add_grid_rgb)
    );

    // 在框线图上叠加文字。字模索引和有效位都来自投票模块。
    draw_characters u4_draw_characters (
        .clk                (clk),
        .rst_n              (rst_n),
        .per_frame_vsync    (add_grid_vsync),
        .per_frame_href     (add_grid_href),
        .per_frame_clken    (add_grid_de),
        .per_frame_rgb      (add_grid_rgb),
        .plate_boarder_up   (max_line_up),
        .plate_boarder_down (max_line_down),
        .plate_boarder_left (max_line_left),
        .plate_boarder_right(plate_right_ext),
        .plate_exist_flag   (plate_exist_flag),
        .match_index_char1  (vote_idx_char1),
        .match_index_char2  (vote_idx_char2),
        .match_index_char3  (vote_idx_char3),
        .match_index_char4  (vote_idx_char4),
        .match_index_char5  (vote_idx_char5),
        .match_index_char6  (vote_idx_char6),
        .match_index_char7  (vote_idx_char7),
        .char_valid1        (vote_valid_char1),
        .char_valid2        (vote_valid_char2),
        .char_valid3        (vote_valid_char3),
        .char_valid4        (vote_valid_char4),
        .char_valid5        (vote_valid_char5),
        .char_valid6        (vote_valid_char6),
        .char_valid7        (vote_valid_char7),
        .post_frame_vsync   (post_frame_vsync),
        .post_frame_href    (post_frame_hsync),
        .post_frame_clken   (post_frame_de),
        .post_frame_rgb     (post_rgb)
    );

endmodule
