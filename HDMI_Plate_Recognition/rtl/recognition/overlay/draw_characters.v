// 在车牌框上方绘制七位识别结果。索引来自投票模块，每个位置的有效位单独控制显示。

`timescale 1ns / 1ps

module draw_characters (
    input         clk,
    input         rst_n,
    input         per_frame_vsync,
    input         per_frame_href,
    input         per_frame_clken,
    input  [15:0] per_frame_rgb,
    input  [9:0]  plate_boarder_up,
    input  [9:0]  plate_boarder_down,
    input  [9:0]  plate_boarder_left,
    input  [9:0]  plate_boarder_right,
    input         plate_exist_flag,
    input  [5:0]  match_index_char1,
    input  [5:0]  match_index_char2,
    input  [5:0]  match_index_char3,
    input  [5:0]  match_index_char4,
    input  [5:0]  match_index_char5,
    input  [5:0]  match_index_char6,
    input  [5:0]  match_index_char7,
    input         char_valid1,
    input         char_valid2,
    input         char_valid3,
    input         char_valid4,
    input         char_valid5,
    input         char_valid6,
    input         char_valid7,
    output        post_frame_vsync,
    output        post_frame_href,
    output        post_frame_clken,
    output [15:0] post_frame_rgb
);

    // 字模表和模板匹配器共用同一套索引。修改字符顺序时，两张表需要同步。
    parameter NUM_DISPLAY_CHAR1 = 8;
    parameter NUM_DISPLAY_CHAR2 = 33;

    // 汉字采用 32 × 32 的单色点阵，一个字模占 1024 位。
    reg [1023:0] DISPLAY_CHAR1[NUM_DISPLAY_CHAR1-1:0];

    // 数字和字母采用宽 16、高 32 的点阵，一个字模占 512 位。索引 0～9 为数字。
    reg [511:0] DISPLAY_CHAR2[NUM_DISPLAY_CHAR2-1:0];

    // 1  先寄存带框线的底图。后续选字和查点阵时，底图、行有效与像素使能同步前进。
    reg         per_frame_vsync_r;
    reg         per_frame_href_r;
    reg         per_frame_clken_r;
    reg  [15:0] per_frame_rgb_r;
    reg         per_frame_vsync_r2;
    reg         per_frame_href_r2;
    reg         per_frame_clken_r2;
    reg  [15:0] per_frame_rgb_r2;
    reg  [9:0]  x_cnt;
    reg  [9:0]  x_cnt_r1;
    wire        vsyncr_pos_flag;
    wire        vsyncr_neg_flag;
    wire        hrefr_pos_flag;
    wire        hrefr_neg_flag;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r2 <= 1'b0;
            per_frame_href_r2  <= 1'b0;
            per_frame_clken_r2 <= 1'b0;
            per_frame_rgb_r2   <= 16'd0;
            per_frame_vsync_r  <= 1'b0;
            per_frame_href_r   <= 1'b0;
            per_frame_clken_r  <= 1'b0;
            per_frame_rgb_r    <= 16'd0;
        end else begin
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_frame_rgb_r2   <= per_frame_rgb_r;
            per_frame_vsync_r  <= per_frame_vsync;
            per_frame_href_r   <= per_frame_href;
            per_frame_clken_r  <= per_frame_clken;
            per_frame_rgb_r    <= per_frame_rgb;
        end

    // 相邻两次采样的电平变化用于识别帧同步和行有效边沿。
    assign vsyncr_pos_flag = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsyncr_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_pos_flag  = per_frame_href_r & (~per_frame_href_r2);
    assign hrefr_neg_flag  = (~per_frame_href_r) & per_frame_href_r2;

    // 2  坐标以识别区左上角为原点。帧同步下降沿归零，每个有效像素推进一列。
    reg [9:0] y_cnt;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (vsyncr_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= 10'd0;
        end else if (hrefr_neg_flag) begin
            x_cnt <= 10'd0;
            y_cnt <= y_cnt + 1'b1;
        end else if (per_frame_clken_r) begin
            x_cnt <= x_cnt + 1'b1;
        end

    reg [9:0] y_cnt_r1;
    reg [9:0] x_cnt_r2;
    reg [9:0] y_cnt_r2;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            x_cnt_r1 <= 10'd0;
            y_cnt_r1 <= 10'd0;
            x_cnt_r2 <= 10'd0;
            y_cnt_r2 <= 10'd0;
        end else begin
            x_cnt_r1 <= x_cnt;
            y_cnt_r1 <= y_cnt;
            x_cnt_r2 <= x_cnt_r1;
            y_cnt_r2 <= y_cnt_r1;
        end

    // 3  文字带从车牌左端开始，向上占 32 行。首字宽 32，其余各宽 16，共 128 像素。
    // 上边界小于 32 时，无符号减法会回绕，文字带可能无法显示。
    reg [9:0] char_up;
    reg [9:0] char_down;
    reg [9:0] char_board0;
    reg [9:0] char_board1;
    reg [9:0] char_board2;
    reg [9:0] char_board3;
    reg [9:0] char_board4;
    reg [9:0] char_board5;
    reg [9:0] char_board6;
    reg [9:0] char_board7;

    always @(posedge clk) begin
        char_up     = plate_boarder_up - 10'd32;
        char_down   = plate_boarder_up;
        char_board0 = plate_boarder_left;
        char_board1 = plate_boarder_left + 10'd32;
        char_board2 = plate_boarder_left + 10'd32 + 10'd16;
        char_board3 = plate_boarder_left + 10'd32 + 10'd16 + 10'd16;
        char_board4 = plate_boarder_left + 10'd32 + 10'd16 + 10'd16 + 10'd16;
        char_board5 = plate_boarder_left + 10'd32 + 10'd16 + 10'd16 + 10'd16 + 10'd16;
        char_board6 = plate_boarder_left + 10'd32 + 10'd16 + 10'd16 + 10'd16 + 10'd16 + 10'd16;
        char_board7 = plate_boarder_left + 10'd32 + 10'd16 + 10'd16 + 10'd16 + 10'd16 + 10'd16 + 10'd16;
    end

    // 4  按横坐标选字。每个字符包含左边界，右边界留给下一位。
    // 例如第一位覆盖 char_board0 到 char_board1−1，未确认的位置保留底图。
    reg        char_sel_valid_r;
    reg        char_sel_is_hanzi_r;
    reg [5:0]  char_sel_match_index_r;
    reg [9:0]  char_sel_pixel_index_r;
    reg [15:0] char_sel_rgb_r;
    reg        char_sel_vsync_r;
    reg        char_sel_href_r;
    reg        char_sel_clken_r;
    reg        char_draw_on_r;
    reg [15:0] char_draw_rgb_r;
    reg        char_draw_vsync_r;
    reg        char_draw_href_r;
    reg        char_draw_clken_r;

    // 字模内从高位向低位扫描，位号 = 总位数 − 1 − (字内行号 × 字宽 + 字内列号)。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            char_sel_valid_r       <= 1'b0;
            char_sel_is_hanzi_r    <= 1'b0;
            char_sel_match_index_r <= 6'd0;
            char_sel_pixel_index_r <= 10'd0;
            char_sel_rgb_r         <= 16'd0;
            char_sel_vsync_r       <= 1'b0;
            char_sel_href_r        <= 1'b0;
            char_sel_clken_r       <= 1'b0;
        end else begin
            char_sel_valid_r       <= 1'b0;
            char_sel_is_hanzi_r    <= 1'b0;
            char_sel_match_index_r <= 6'd0;
            char_sel_pixel_index_r <= 10'd0;
            char_sel_rgb_r         <= per_frame_rgb_r;
            char_sel_vsync_r       <= per_frame_vsync_r;
            char_sel_href_r        <= per_frame_href_r;
            char_sel_clken_r       <= per_frame_clken_r;

            // 只有检测到车牌且像素落在文字带内才查字。字模从最高位开始逐行排列，左上角对应最高位。
            if (plate_exist_flag && y_cnt >= char_up && y_cnt < char_down) begin
                if ((x_cnt >= char_board0) && (x_cnt < char_board1) && char_valid1) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_is_hanzi_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char1;
                    char_sel_pixel_index_r <= 10'd1023 -
                        (((y_cnt - char_up) << 5) + x_cnt - char_board0);
                end else if ((x_cnt >= char_board1) && (x_cnt < char_board2) && char_valid2) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char2;
                    char_sel_pixel_index_r <= 10'd511 - (((y_cnt - char_up) << 4) + x_cnt - char_board1);
                end else if ((x_cnt >= char_board2) && (x_cnt < char_board3) && char_valid3) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char3;
                    char_sel_pixel_index_r <= 10'd511 - (((y_cnt - char_up) << 4) + x_cnt - char_board2);
                end else if ((x_cnt >= char_board3) && (x_cnt < char_board4) && char_valid4) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char4;
                    char_sel_pixel_index_r <= 10'd511 - (((y_cnt - char_up) << 4) + x_cnt - char_board3);
                end else if ((x_cnt >= char_board4) && (x_cnt < char_board5) && char_valid5) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char5;
                    char_sel_pixel_index_r <= 10'd511 - (((y_cnt - char_up) << 4) + x_cnt - char_board4);
                end else if ((x_cnt >= char_board5) && (x_cnt < char_board6) && char_valid6) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char6;
                    char_sel_pixel_index_r <= 10'd511 - (((y_cnt - char_up) << 4) + x_cnt - char_board5);
                end else if ((x_cnt >= char_board6) && (x_cnt < char_board7) && char_valid7) begin
                    char_sel_valid_r <= 1'b1;
                    char_sel_match_index_r <= match_index_char7;
                    char_sel_pixel_index_r <= 10'd511 - (((y_cnt - char_up) << 4) + x_cnt - char_board6);
                end
            end
        end

    // 5  上一拍保存了字模编号和位号。点阵位为 1 时显示黄色，否则保留底图。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            char_draw_on_r    <= 1'b0;
            char_draw_rgb_r   <= 16'd0;
            char_draw_vsync_r <= 1'b0;
            char_draw_href_r  <= 1'b0;
            char_draw_clken_r <= 1'b0;
        end else begin
            char_draw_rgb_r   <= char_sel_rgb_r;
            char_draw_vsync_r <= char_sel_vsync_r;
            char_draw_href_r  <= char_sel_href_r;
            char_draw_clken_r <= char_sel_clken_r;
            if (char_sel_valid_r)
                char_draw_on_r <= char_sel_is_hanzi_r ?
                    DISPLAY_CHAR1[char_sel_match_index_r][char_sel_pixel_index_r] :
                    DISPLAY_CHAR2[char_sel_match_index_r][char_sel_pixel_index_r];
            else char_draw_on_r <= 1'b0;
        end

    // 画框两级、选字与查点阵共三级，正好对应混合器的第 0 至 4 级。
    // 在末级直接选颜色，避免再打一拍使整幅标记向右偏移一个像素。
    assign post_frame_vsync = char_draw_vsync_r;
    assign post_frame_href  = char_draw_href_r;
    assign post_frame_clken = char_draw_clken_r;
    assign post_frame_rgb   = char_draw_on_r ? 16'hf00f : char_draw_rgb_r;

    // 6  显示字模。这里的数据描述屏幕上画出的笔画，识别匹配使用独立的特征模板。
    always @(posedge clk) begin
        // 按高位到低位拼接字模。汉字每 8 个十六进制数表示一行，数字和字母每行 4 个。
        // 字模 京
        DISPLAY_CHAR1[0] <= {
            128'h00000000_00000000_00000000_00070000,
            128'h00030000_00038000_0001C000_7FFFFFF8,
            128'h7FFFFFF8_00000000_00000000_03FFFF80,
            128'h03FFFF80_03800380_03800380_03800380,
            128'h03800380_03800380_03FFFF80_03FFFF80,
            128'h00018000_00C18400_01E18F00_03C18780,
            128'h078183C0_0F0181F0_1C018078_38038030,
            128'h101F8000_001F0000_00000000_00000000
        };
        // 字模 川
        DISPLAY_CHAR1[1] <= {
            128'h00000000_00000000_00000018_01C00018,
            128'h01C00018_01C0E018_0180E018_0180E018,
            128'h0180E018_0180E018_0180E018_0180E018,
            128'h0180E018_0180E018_0180E018_0180E018,
            128'h0180E018_0180E018_0380E018_0380E018,
            128'h0380E018_0380E018_0700E018_0700E018,
            128'h0F00E018_0E00E018_1E00E018_3C00E018,
            128'h78000018_18000018_00000000_00000000
        };
        // 字模 桂
        DISPLAY_CHAR1[2] <= {
            128'h00000000_00000000_00001800_01801800,
            128'h01801800_01801800_01801800_0183FFF0,
            128'h0183FFF0_3FF81800_3FF81800_03801800,
            128'h03801800_0387FFF8_0787FFF8_07F00000,
            128'h07F01C00_0DB81C00_0DB81C00_1D901C00,
            128'h3983FFF0_7983FFF0_31801C00_01801C00,
            128'h01801C00_01801C00_018FFFF8_018FFFF8,
            128'h01800000_01800000_00000000_00000000
        };
        // 字模 沪
        DISPLAY_CHAR1[3] <= {
            128'h00000000_00000000_00000800_00003800,
            128'h0E001C00_0F001C00_03C00E00_01800800,
            128'h0083FFF8_0003FFF8_00030018_38030018,
            128'h3E030018_1F030018_07030018_03030018,
            128'h0003FFF8_0003FFF8_00830018_01C70000,
            128'h01C70000_03870000_03060000_070E0000,
            128'h060E0000_0E0C0000_1C1C0000_3C380000,
            128'h18780000_00300000_00000000_00000000
        };
        // 字模 浙
        DISPLAY_CHAR1[4] <= {
            128'h00000000_00000000_00000000_000E0078,
            128'h180E1FF8_1E0E1F80_0F0E1800_070E1800,
            128'h010E1800_007FD800_007FD800_000E1FF8,
            128'h380E1FF8_7C0E1C68_1F0E1860_070ED860,
            128'h020FD860_007F1860_00FE1860_00EE1860,
            128'h068E1860_070E1860_060E3860_0E0E3860,
            128'h0C0E3060_1C0E7060_1C0E7060_387EE060,
            128'h387CE060_383040E0_00000000_00000000
        };
        // 字模 粤
        DISPLAY_CHAR1[5] <= {
            128'h00000000_00000000_00080000_000E0000,
            128'h000E0000_07FFFFC0_060000C0_063110C0,
            128'h061930C0_067FFCC0_067FFCC0_060D20C0,
            128'h063938C0_067108C0_060000C0_07FFFFC0,
            128'h00000000_00000000_70000018_7FFFFFF8,
            128'h00E00000_00E00000_00FFFF80_00FFFF00,
            128'h00000300_00000700_00000700_00000E00,
            128'h0000FE00_0000FC00_00000000_00000000
        };
        // 字模 豫
        DISPLAY_CHAR1[6] <= {
            128'h00000000_00000000_00000000_00007000,
            128'h0000E000_3FF0FFC0_2071FF80_00E38380,
            128'h09C70300_0D8FFFF0_0F1FFFF0_07038C30,
            128'h03038C30_0003FFF0_7FFBFFF0_7FF03000,
            128'h03307040_0371F8E0_036799E0_03063F80,
            128'h03006E80_0301CEC0_03079EC0_031E3E60,
            128'h030C7660_0300E638_03038638_071F0E10,
            128'h1E1C7C00_1C003800_00000000_00000000
        };
        // 字模 黑
        DISPLAY_CHAR1[7] <= {
            128'h00000000_00000000_07FFFFE0_07FFFFE0,
            128'h060380E0_060380E0_06238CE0_06738CE0,
            128'h06739CE0_063398E0_063398E0_07FFFFE0,
            128'h07FFFFE0_07FFFFE0_00038000_00038000,
            128'h07FFFFE0_07FFFFE0_00038020_00038000,
            128'h00038000_7FFFFFF8_7FFFFFF8_00000000,
            128'h08000000_0C1870E0_1C187060_1C183070,
            128'h181C3830_381C2020_00000000_00000000
        };
    end

    always @(posedge clk) begin
        // 字模 0
        DISPLAY_CHAR2[0] <= {
            128'h0000_0000_0000_0000_0000_0100_0FE0_0FE0,
            128'h1FF0_1EF0_3C78_3C78_3838_3838_3838_3838,
            128'h7838_7838_7838_3838_3838_3838_3838_3C78,
            128'h3C78_1EF0_1FF0_0FE0_07E0_0000_0000_0000
        };
        // 字模 1
        DISPLAY_CHAR2[1] <= {
            128'h0000_0000_0000_0000_0000_0078_0078_00F8,
            128'h01F8_03F8_0FF8_3FF8_7FF8_7CF8_78F8_40F8,
            128'h00F8_00F8_00F8_00F8_00F8_00F8_00F8_00F8,
            128'h00F8_00F8_00F8_00F8_00F8_0000_0000_0000
        };
        // 字模 2
        DISPLAY_CHAR2[2] <= {
            128'h0000_0000_0000_0000_0000_0180_07E0_0FF0,
            128'h1FF8_3EF8_3C38_3838_3838_0038_0038_0078,
            128'h0078_00F0_01F0_03E0_07C0_0780_0F00_1F00,
            128'h1E00_3FF8_3FF8_3FF8_3FF8_0000_0000_0000
        };
        // 字模 3
        DISPLAY_CHAR2[3] <= {
            128'h0000_0000_0000_0000_0000_0300_0FC0_1FE0,
            128'h1FF0_3CF0_3878_3878_0078_0070_00F0_03E0,
            128'h03C0_03F0_00F8_0078_0038_0038_3838_7838,
            128'h3878_3CF8_1FF0_1FF0_0FE0_0000_0000_0000
        };
        // 字模 4
        DISPLAY_CHAR2[4] <= {
            128'h0000_0000_0000_0000_0000_0060_00E0_00E0,
            128'h01E0_01E0_03E0_03E0_07E0_07E0_0EE0_0EE0,
            128'h1CE0_1CE0_38E0_38E0_78E0_7FF8_7FF8_7FF8,
            128'h7FF8_00E0_00E0_00E0_00E0_0000_0000_0000
        };
        // 字模 5
        DISPLAY_CHAR2[5] <= {
            128'h0000_0000_0000_0000_0000_0FF8_1FF8_1FF8,
            128'h1FF8_1FF8_1C00_1C00_1C00_3D80_3FE0_3FF0,
            128'h3FF8_3C78_1878_0038_0038_0038_1838_3838,
            128'h3C78_3EF8_1FF0_1FE0_0FC0_0000_0000_0000
        };
        // 字模 6
        DISPLAY_CHAR2[6] <= {
            128'h0000_0000_0000_0000_0000_0180_07E0_0FF0,
            128'h1FF0_1E78_3C78_3C38_3800_3800_39C0_7FE0,
            128'h7FF0_7EF8_7C78_7C38_7838_3838_3838_3C38,
            128'h3C38_1E78_1FF0_0FF0_07E0_0000_0000_0000
        };
        // 字模 7
        DISPLAY_CHAR2[7] <= {
            128'h0000_0000_0000_0000_0000_7FF8_7FF8_7FF8,
            128'h7FF8_7FF8_0070_0070_00E0_00E0_01E0_01C0,
            128'h03C0_0380_0380_0780_0700_0700_0700_0F00,
            128'h0F00_0F00_0E00_0E00_0E00_0000_0000_0000
        };
        // 字模 8
        DISPLAY_CHAR2[8] <= {
            128'h0000_0000_0000_0000_0000_0380_0FE0_1FF0,
            128'h1FF0_3C78_3C78_3838_3838_3C78_1C70_1FF0,
            128'h0FE0_1FF0_1EF8_3C78_3838_7838_7838_3838,
            128'h3838_3C78_3FF8_1FF0_0FE0_0000_0000_0000
        };
        // 字模 9
        DISPLAY_CHAR2[9] <= {
            128'h0000_0000_0000_0000_0000_0300_0FC0_1FE0,
            128'h1FF0_3CF0_3878_3878_3838_7838_3838_3878,
            128'h3C78_3EF8_1FF8_0FB8_0738_0038_0038_3878,
            128'h3878_3CF0_1FF0_1FE0_0FC0_0000_0000_0000
        };
        // 字模 A
        DISPLAY_CHAR2[10] <= {
            128'h0000_0000_0000_0000_0000_0380_0380_0380,
            128'h0380_07C0_07C0_06C0_06C0_06C0_0EE0_0EE0,
            128'h0CE0_0C60_0C60_1C70_1FF0_1FF0_1FF0_1FF0,
            128'h1838_3838_3838_3018_3018_0000_0000_0000
        };
        // 字模 B
        DISPLAY_CHAR2[11] <= {
            128'h0000_0000_0000_0000_0000_7F80_7FE0_7FF0,
            128'h7FF0_7FF0_7038_7038_7038_7038_7070_7FF0,
            128'h7FE0_7FF0_7FF0_7078_7038_7038_7038_7038,
            128'h7038_7FF8_7FF8_7FF0_7FE0_0000_0000_0000
        };
        // 字模 C
        DISPLAY_CHAR2[12] <= {
            128'h0000_0000_0000_0000_0000_0180_07E0_0FF0,
            128'h1FF0_1FF8_1C38_3838_3818_3800_3800_3000,
            128'h3000_7000_3000_3000_3800_3818_3838_3838,
            128'h3C78_1FF8_1FF0_0FF0_07E0_0000_0000_0000
        };
        // 字模 D
        DISPLAY_CHAR2[13] <= {
            128'h0000_0000_0000_0000_0000_7F00_7FC0_7FE0,
            128'h7FF0_7FF0_7078_7038_7038_7038_7038_7038,
            128'h7038_7018_7038_7038_7038_7038_7038_7038,
            128'h7078_7FF0_7FF0_7FE0_7FC0_0000_0000_0000
        };
        // 字模 F
        DISPLAY_CHAR2[14] <= {
            128'h0000_0000_0000_0000_0000_7FF8_7FF8_7FF8,
            128'h7FF8_7FF8_7800_7800_7800_7800_7800_7FF0,
            128'h7FF0_7FF0_7FF0_7800_7800_7800_7800_7800,
            128'h7800_7800_7800_7800_7800_0000_0000_0000
        };
        // 字模 G
        DISPLAY_CHAR2[15] <= {
            128'h0000_0000_0000_0000_0000_0180_07E0_0FF0,
            128'h1FF0_1FF8_3C38_3838_3818_3000_3000_7000,
            128'h7000_70F8_70F8_70F8_30F8_3818_3818_3818,
            128'h3C38_1FF8_1FF8_0FF0_07E0_0000_0000_0000
        };
        // 字模 H
        DISPLAY_CHAR2[16] <= {
            128'h0000_0000_0000_0000_0000_7838_7838_7838,
            128'h7838_7838_7838_7838_7838_7838_7838_7FF8,
            128'h7FF8_7FF8_7FF8_7838_7838_7838_7838_7838,
            128'h7838_7838_7838_7838_7838_0000_0000_0000
        };
        // 编号 17 留空，与匹配器的保留位置一致。数字 1 使用编号 1。
        DISPLAY_CHAR2[17] <= 512'd0;
        // 字模 J
        DISPLAY_CHAR2[18] <= {
            128'h0000_0000_0000_0000_0000_0038_0038_0038,
            128'h0038_0038_0038_0038_0038_0038_0038_0038,
            128'h0038_0038_0038_0038_0038_1838_3838_3838,
            128'h3C78_3FF8_3FF8_1FF0_0FE0_0000_0000_0000
        };
        // 字模 K
        DISPLAY_CHAR2[19] <= {
            128'h0000_0000_0000_0000_0000_7038_7078_7070,
            128'h70F0_70E0_71E0_71C0_7380_7780_7700_7F00,
            128'h7F80_7F80_7FC0_7DC0_79C0_79E0_70E0_70E0,
            128'h70F0_7070_7070_7078_7038_0000_0000_0000
        };
        // 字模 L
        DISPLAY_CHAR2[20] <= {
            128'h0000_0000_0000_0000_0000_7800_7800_7800,
            128'h7800_7800_7800_7800_7800_7800_7800_7800,
            128'h7800_7800_7800_7800_7800_7800_7800_7800,
            128'h7800_7FF8_7FF8_7FF8_7FF8_0000_0000_0000
        };
        // 字模 M
        DISPLAY_CHAR2[21] <= {
            128'h0000_0000_0000_0000_0000_7838_7838_7878,
            128'h7C78_7C78_7C78_7C78_7C78_7C78_7E78_7EF8,
            128'h76D8_76D8_76D8_76D8_76D8_76D8_77D8_7798,
            128'h7398_7398_7398_7398_7398_0000_0000_0000
        };
        // 字模 N
        DISPLAY_CHAR2[22] <= {
            128'h0000_0000_0000_0000_0000_7018_7818_7818,
            128'h7C18_7C18_7C18_7E18_7E18_7F18_7F18_7718,
            128'h7798_7398_73D8_73D8_71D8_71F8_70F8_70F8,
            128'h7078_7078_7078_7038_7038_0000_0000_0000
        };
        // 字模 P
        DISPLAY_CHAR2[23] <= {
            128'h0000_0000_0000_0000_0000_7F80_7FE0_7FF0,
            128'h7FF8_7FF8_7838_7838_7838_7838_7838_7838,
            128'h7FF8_7FF8_7FF0_7FE0_7800_7800_7800_7800,
            128'h7800_7800_7800_7800_7800_0000_0000_0000
        };
        // 字模 Q
        DISPLAY_CHAR2[24] <= {
            128'h0000_0000_0000_0000_0000_0300_07C0_0FE0,
            128'h1FE0_1CF0_3870_3838_3038_3038_3038_7038,
            128'h7018_7038_7038_3038_3138_39B8_39F0_3CF0,
            128'h1FF0_1FF0_0FF8_03B8_0018_0000_0000_0000
        };
        // 字模 R
        DISPLAY_CHAR2[25] <= {
            128'h0000_0000_0000_0000_0000_7F80_7FE0_7FE0,
            128'h7FF0_7FF0_7070_7030_7030_7030_7070_70F0,
            128'h7FF0_7FE0_7FC0_7380_71C0_71E0_70E0_70E0,
            128'h70F0_7070_7070_7038_7038_0000_0000_0000
        };
        // 字模 S
        DISPLAY_CHAR2[26] <= {
            128'h0000_0000_0000_0000_0000_0300_0FE0_1FF0,
            128'h1FF0_3FF8_3878_3838_3838_3C00_3E00_1FC0,
            128'h1FE0_0FF0_03F8_00F8_0038_7038_3818_3838,
            128'h3C38_3FF8_1FF8_1FF0_0FE0_0000_0000_0000
        };
        // 字模 T
        DISPLAY_CHAR2[27] <= {
            128'h0000_0000_0000_0000_0000_7FF8_7FF8_7FF8,
            128'h7FF8_7FF8_0380_0380_0380_0380_0380_0380,
            128'h0380_0380_0380_0380_0380_0380_0380_0380,
            128'h0380_0380_0380_0380_0380_0000_0000_0000
        };
        // 字模 U
        DISPLAY_CHAR2[28] <= {
            128'h0000_0000_0000_0000_0000_7838_7838_7838,
            128'h7838_7838_7838_7838_7838_7838_7838_7838,
            128'h7838_7838_7838_7838_3838_3838_3838_3838,
            128'h3838_3EF8_1FF0_1FF0_0FE0_0000_0000_0000
        };
        // 字模 V
        DISPLAY_CHAR2[29] <= {
            128'h0000_0000_0000_0000_0000_7018_3018_3838,
            128'h3838_3838_3838_1830_1C30_1C70_1C70_1C70,
            128'h0C60_0E60_0EE0_0EE0_0EE0_06C0_06C0_07C0,
            128'h07C0_07C0_0380_0380_0380_0000_0000_0000
        };
        // 字模 X
        DISPLAY_CHAR2[30] <= {
            128'h0000_0000_0000_0000_0000_3838_3838_1C70,
            128'h1C70_1C70_0EE0_0EE0_0EE0_07C0_07C0_07C0,
            128'h0380_0380_07C0_07C0_07C0_0EE0_0EE0_0EE0,
            128'h1C70_1C70_1C78_3838_3838_0000_0000_0000
        };
        // 字模 Y
        DISPLAY_CHAR2[31] <= {
            128'h0000_0000_0000_0000_0000_7818_3838_3838,
            128'h3838_1C70_1C70_1C70_0EE0_0EE0_06E0_07C0,
            128'h07C0_0380_0380_0380_0380_0380_0380_0380,
            128'h0380_0380_0380_0380_0380_0000_0000_0000
        };
        // 字模 Z
        DISPLAY_CHAR2[32] <= {
            128'h0000_0000_0000_0000_0000_3FF8_3FF8_3FF8,
            128'h3FF8_3FF8_0078_00F0_00F0_01E0_01E0_03C0,
            128'h03C0_0780_0780_0F00_0F00_1E00_1E00_3C00,
            128'h3C00_7FF8_7FF8_7FF8_7FF8_0000_0000_0000
        };
    end

endmodule
