// 把七个字符的 40 位网格分别与模板比较，输出匹配格数和得分最高的模板编号。
// 网格相同的位置每格得 1 分。上层在归一化匹配尚未完成时选择这一路结果。

`timescale 1ns / 1ps

module character_matcher #(
    parameter HOR_SPLIT = 8,
    parameter VER_SPLIT = 5
) (
    input clk,
    input rst_n,
    input per_frame_vsync,
    input per_frame_href,
    input per_frame_clken,
    input per_frame_bit,

    // 本模块用 plate_boarder_down 决定何时搜索，投票模块另行检查车牌是否存在。
    input [9:0] plate_boarder_up,
    input [9:0] plate_boarder_down,
    input [9:0] plate_boarder_left,
    input [9:0] plate_boarder_right,
    input       plate_exist_flag,

    // 每个特征向量有 8 行 × 5 列，位 0 为左上格，位 39 为右下格。
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char1_eigenvalue,
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char2_eigenvalue,
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char3_eigenvalue,
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char4_eigenvalue,
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char5_eigenvalue,
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char6_eigenvalue,
    input [(HOR_SPLIT*VER_SPLIT-1'b1):0] char7_eigenvalue,

    // 视频信号延迟两拍，特征匹配则要等车牌区域扫描完成。
    output post_frame_vsync,
    output post_frame_href,
    output post_frame_clken,
    output post_frame_bit,

    // 索引选择显示字模，分数决定该位置能否参与投票。
    output reg [5:0] match_index_char1,
    output reg [5:0] match_index_char2,
    output reg [5:0] match_index_char3,
    output reg [5:0] match_index_char4,
    output reg [5:0] match_index_char5,
    output reg [5:0] match_index_char6,
    output reg [5:0] match_index_char7,
    output reg [5:0] score_char1,
    output reg [5:0] score_char2,
    output reg [5:0] score_char3,
    output reg [5:0] score_char4,
    output reg [5:0] score_char5,
    output reg [5:0] score_char6,
    output reg [5:0] score_char7
);

    // 1  按字符位置选择候选范围
    // 第一位查 8 个省份简称，第二位查 22 个字母，后五位各查 10 个数字和 22 个字母。
    localparam NUM_EIGEN_CHAR1      = 8;
    localparam NUM_EIGEN_CHAR2      = 33;
    localparam NUM_EIGEN_CHAR2_NUM  = 10;
    localparam NUM_EIGEN_CHAR2_CHAR = NUM_EIGEN_CHAR2 - NUM_EIGEN_CHAR2_NUM;

    // 本表收录的字母为 A、B、C、D、F、G、H、J、K、L、M、N、P、Q、R、S、T、U、V、X、Y、Z。
    // 编号 17 留空。I 和 O 不参与匹配，直竖线在数字位置按 1 处理。
    localparam RESERVED_ID = 17;

    // 省份特征表和 draw_characters 的汉字字模表必须按同一顺序排列。
    reg [39:0] EIGEN_CHAR1[NUM_EIGEN_CHAR1-1:0];

    always @(posedge clk) begin
        EIGEN_CHAR1[0] <= 40'b0010_1100_0000_0000_1110_0001_0011_1000_0000_1100;  // 京
        EIGEN_CHAR1[1] <= 40'b0010_0101_0010_1001_0100_1010_0101_0010_1000_0100;  // 川
        EIGEN_CHAR1[2] <= 40'b0010_0101_0100_1000_1110_0101_0011_1011_1110_0100;  // 桂
        EIGEN_CHAR1[3] <= 40'b0010_1001_0100_0001_0110_1010_0000_0100_1000_1000;  // 沪
        EIGEN_CHAR1[4] <= 40'b0010_1010_0101_0000_1110_1110_0011_0001_1101_1001;  // 浙
        EIGEN_CHAR1[5] <= 40'b0100_0111_1011_1111_1111_1010_1101_0111_1110_0100;  // 粤
        EIGEN_CHAR1[6] <= 40'b0100_1111_0011_1001_1100_0111_0111_1111_1100_1011;  // 豫
        EIGEN_CHAR1[7] <= 40'b0100_1100_0011_1110_1110_0010_0111_1111_1011_1111;  // 黑
    end

    // 数字编号为 0～9，字母从 10 开始。表内下划线便于分组阅读，不影响位序。
    // 读模板 1 时可见每行的中间格为 1，八行连成一条竖线。
    reg [39:0] EIGEN_CHAR2[NUM_EIGEN_CHAR2-1:0];

    always @(posedge clk) begin
        EIGEN_CHAR2[0]  <= 40'b01110_10001_10001_10001_10001_10001_10001_01110;  // 0
        EIGEN_CHAR2[1]  <= 40'b00100_00100_00100_00100_00100_00100_00100_00100;  // 1
        EIGEN_CHAR2[2]  <= 40'b11111_00001_00010_00100_01000_10000_10001_01110;  // 2
        EIGEN_CHAR2[3]  <= 40'b0111_0100_0110_0001_0000_0110_0001_0001_0001_1111;  // 3
        EIGEN_CHAR2[4]  <= 40'b0100_0111_1101_0110_1010_0111_0011_0001_0000_1000;  // 4
        EIGEN_CHAR2[5]  <= 40'b01110_10001_10000_10000_01111_00001_00001_11111;  // 5
        EIGEN_CHAR2[6]  <= 40'b0111_0100_0110_0011_1111_0011_0000_1000_1000_1100;  // 6
        EIGEN_CHAR2[7]  <= 40'b00100_00100_00100_00100_01000_01000_10000_11111;  // 7
        EIGEN_CHAR2[8]  <= 40'b01110_10001_10001_10001_01110_10001_10001_01110;  // 8
        EIGEN_CHAR2[9]  <= 40'b0011_0011_0001_0001_1100_1101_1100_0110_0110_1110;  // 9
        EIGEN_CHAR2[10] <= 40'b1000_1111_1111_0100_1010_0111_0011_1001_1100_0100;  // A
        EIGEN_CHAR2[11] <= 40'b01111_10001_10001_10001_01111_10001_10001_01111;  // B
        EIGEN_CHAR2[12] <= 40'b0001_0000_0100_0010_0001_0000_1000_0110_0110_1110;  // C
        EIGEN_CHAR2[13] <= 40'b0111_1110_0110_0011_0001_1000_1100_0110_0011_1111;  // D
        EIGEN_CHAR2[14] <= 40'b0000_1000_0100_0010_1111_0111_1000_0100_0011_1111;  // F
        EIGEN_CHAR2[15] <= 40'b01110_10001_10001_11101_00001_00001_10001_01110;  // G
        EIGEN_CHAR2[16] <= 40'b10001_10001_10001_10001_11111_10001_10001_10001;  // H
        EIGEN_CHAR2[RESERVED_ID] <= 40'd0;  // 仅占位，不参与匹配
        EIGEN_CHAR2[18] <= 40'b01110_10001_10000_10000_10000_10000_10000_10000;  // J
        EIGEN_CHAR2[19] <= 40'b10001_01001_01001_00111_00111_00101_01001_10001;  // K
        EIGEN_CHAR2[20] <= 40'b1111_1000_0100_0010_0001_0000_1000_0100_0010_0001;  // L
        EIGEN_CHAR2[21] <= 40'b1000_1100_0110_0011_0001_1010_1111_1111_0111_1011;  // M
        EIGEN_CHAR2[22] <= 40'b1100_1110_0111_1011_1101_1011_1101_1110_0111_0011;  // N
        EIGEN_CHAR2[23] <= 40'b0000_1000_0100_0010_1111_1100_1100_0110_0010_1111;  // P
        EIGEN_CHAR2[24] <= 40'b10110_01001_10101_10001_10001_10001_10001_01110;  // Q
        EIGEN_CHAR2[25] <= 40'b10001_01001_01001_00101_01111_10001_10001_01111;  // R
        EIGEN_CHAR2[26] <= 40'b01110_10001_10000_01000_00110_00001_10001_01110;  // S
        EIGEN_CHAR2[27] <= 40'b00100_00100_00100_00100_00100_00100_00100_11111;  // T
        EIGEN_CHAR2[28] <= 40'b0111_0100_0110_0011_0001_1000_1100_0110_0011_0001;  // U
        EIGEN_CHAR2[29] <= 40'b0010_0011_1001_1100_1010_0101_0010_1011_0111_0001;  // V
        EIGEN_CHAR2[30] <= 40'b1101_1010_1001_1100_0100_0110_0011_1001_0101_0011;  // X
        EIGEN_CHAR2[31] <= 40'b0010_0001_0000_1000_0100_0010_0011_1001_0101_0011;  // Y
        EIGEN_CHAR2[32] <= 40'b11111_00001_00010_00100_00100_01000_10000_11111;  // Z
    end

    // 2  对齐视频时序，计算当前扫描行号
    reg  per_frame_vsync_r;
    reg  per_frame_href_r;
    reg  per_frame_clken_r;
    reg  per_frame_bit_r;
    reg  per_frame_vsync_r2;
    reg  per_frame_href_r2;
    reg  per_frame_clken_r2;
    reg  per_frame_bit_r2;
    wire vsyncr_pos_flag;
    wire vsyncr_neg_flag;
    wire hrefr_pos_flag;
    wire hrefr_neg_flag;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r2 <= 1'b0;
            per_frame_href_r2  <= 1'b0;
            per_frame_clken_r2 <= 1'b0;
            per_frame_bit_r2   <= 1'b0;
            per_frame_vsync_r  <= 1'b0;
            per_frame_href_r   <= 1'b0;
            per_frame_clken_r  <= 1'b0;
            per_frame_bit_r    <= 1'b0;
        end else begin
            per_frame_vsync_r2 <= per_frame_vsync_r;
            per_frame_href_r2  <= per_frame_href_r;
            per_frame_clken_r2 <= per_frame_clken_r;
            per_frame_bit_r2   <= per_frame_bit_r;
            per_frame_vsync_r  <= per_frame_vsync;
            per_frame_href_r   <= per_frame_href;
            per_frame_clken_r  <= per_frame_clken;
            per_frame_bit_r    <= per_frame_bit;
        end

    // 用相邻两级的电平检测边沿。行结束和帧开始决定搜索所用的纵坐标。
    assign vsyncr_pos_flag  = per_frame_vsync_r & (~per_frame_vsync_r2);
    assign vsyncr_neg_flag  = (~per_frame_vsync_r) & per_frame_vsync_r2;
    assign hrefr_pos_flag   = per_frame_href_r & (~per_frame_href_r2);
    assign hrefr_neg_flag   = (~per_frame_href_r) & per_frame_href_r2;
    assign post_frame_vsync = per_frame_vsync_r2;
    assign post_frame_href  = per_frame_href_r2;
    assign post_frame_clken = per_frame_clken_r2;
    assign post_frame_bit   = per_frame_bit_r2;

    // 行有效信号下降时行号递增，帧同步下降时坐标回到原点。
    reg [9:0] x_cnt;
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
    reg [9:0] x_cnt_r1;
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

    // 3  并行计算每个候选的得分
    // 把 40 位分成 8 组，每组先数出 5 位中有几个 1，再将各组相加。6 位足以表示 0～40。
    function [5:0] popcount40;
        input [39:0] v;
        reg   [2:0]  g [0:7];
        integer       k;
        begin
            for (k = 0; k < 8; k = k + 1)
                g[k] = ((v[k*5+0] + v[k*5+1]) + (v[k*5+2] + v[k*5+3])) + v[k*5+4];
            popcount40 = ((g[0] + g[1]) + (g[2] + g[3])) + ((g[4] + g[5]) + (g[6] + g[7]));
        end
    endfunction

    // 第二位数组长 23，覆盖编号 10～32。数组下标加 10 才是字模编号，其中 17 为占位项。
    reg [5:0] match_char1[     NUM_EIGEN_CHAR1-1:0];
    reg [5:0] match_char2[NUM_EIGEN_CHAR2_CHAR-1:0];
    reg [5:0] match_char3[     NUM_EIGEN_CHAR2-1:0];
    reg [5:0] match_char4[     NUM_EIGEN_CHAR2-1:0];
    reg [5:0] match_char5[     NUM_EIGEN_CHAR2-1:0];
    reg [5:0] match_char6[     NUM_EIGEN_CHAR2-1:0];
    reg [5:0] match_char7[     NUM_EIGEN_CHAR2-1:0];
    integer m, n, k;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            for (m = 0; m < NUM_EIGEN_CHAR1; m = m + 1) match_char1[m] <= 6'd0;
            for (n = 0; n < NUM_EIGEN_CHAR2_CHAR; n = n + 1) match_char2[n] <= 6'd0;
            for (k = 0; k < NUM_EIGEN_CHAR2; k = k + 1) begin
                match_char3[k] <= 6'd0;
                match_char4[k] <= 6'd0;
                match_char5[k] <= 6'd0;
                match_char6[k] <= 6'd0;
                match_char7[k] <= 6'd0;
            end
        end
        else begin
            // 逐位同或后，相同位置为 1。例如仅有 3 格不同，popcount40 的结果为 37。
            for (m = 0; m < NUM_EIGEN_CHAR1; m = m + 1)
                match_char1[m] <= popcount40(char1_eigenvalue ^~ EIGEN_CHAR1[m]);

            // 第二位的候选数组从 0 开始，对应字模表中从 10 开始的字母。
            // 保留位置的得分恒为 0。后面的搜索只接受严格高于当前最大值的候选。
            for (n = 0; n < NUM_EIGEN_CHAR2_CHAR; n = n + 1) begin
                if (n + NUM_EIGEN_CHAR2_NUM == RESERVED_ID)
                    match_char2[n] <= 6'd0;
                else
                    match_char2[n] <= popcount40(char2_eigenvalue ^~ EIGEN_CHAR2[n+NUM_EIGEN_CHAR2_NUM]);
            end
            for (k = 0; k < NUM_EIGEN_CHAR2; k = k + 1) begin
                if (k == RESERVED_ID) begin
                    match_char3[k] <= 6'd0;
                    match_char4[k] <= 6'd0;
                    match_char5[k] <= 6'd0;
                    match_char6[k] <= 6'd0;
                    match_char7[k] <= 6'd0;
                end else begin
                    match_char3[k] <= popcount40(char3_eigenvalue ^~ EIGEN_CHAR2[k]);
                    match_char4[k] <= popcount40(char4_eigenvalue ^~ EIGEN_CHAR2[k]);
                    match_char5[k] <= popcount40(char5_eigenvalue ^~ EIGEN_CHAR2[k]);
                    match_char6[k] <= popcount40(char6_eigenvalue ^~ EIGEN_CHAR2[k]);
                    match_char7[k] <= popcount40(char7_eigenvalue ^~ EIGEN_CHAR2[k]);
                end
            end
        end

    // 4  统计输入特征中有笔画的格数，防止大片空白仅凭背景相同取得高分
    reg [5:0] eigen_ink_char1;
    reg [5:0] eigen_ink_char2;
    reg [5:0] eigen_ink_char3;
    reg [5:0] eigen_ink_char4;
    reg [5:0] eigen_ink_char5;
    reg [5:0] eigen_ink_char6;
    reg [5:0] eigen_ink_char7;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            eigen_ink_char1 <= 6'd0;
            eigen_ink_char2 <= 6'd0;
            eigen_ink_char3 <= 6'd0;
            eigen_ink_char4 <= 6'd0;
            eigen_ink_char5 <= 6'd0;
            eigen_ink_char6 <= 6'd0;
            eigen_ink_char7 <= 6'd0;
        end else begin
            eigen_ink_char1 <= popcount40(char1_eigenvalue);
            eigen_ink_char2 <= popcount40(char2_eigenvalue);
            eigen_ink_char3 <= popcount40(char3_eigenvalue);
            eigen_ink_char4 <= popcount40(char4_eigenvalue);
            eigen_ink_char5 <= popcount40(char5_eigenvalue);
            eigen_ink_char6 <= popcount40(char6_eigenvalue);
            eigen_ink_char7 <= popcount40(char7_eigenvalue);
        end

    // 不到 4 格满足笔画密度要求的特征，在输出时将分数置零。
    localparam [5:0] EIGEN_INK_MIN = 6'd4;

    // 5  每拍比较一个候选，保留当前最高分和索引
    // 七个位置并行搜索。第 3～7 位的候选表相同，共用一个读取下标。
    reg [5:0] max_match_char1;
    reg [5:0] max_match_char2;
    reg [5:0] max_match_char3;
    reg [5:0] max_match_char4;
    reg [5:0] max_match_char5;
    reg [5:0] max_match_char6;
    reg [5:0] max_match_char7;
    reg [5:0] match_index_char1_t;
    reg [5:0] match_index_char2_t;
    reg [5:0] match_index_char3_t;
    reg [5:0] match_index_char4_t;
    reg [5:0] match_index_char5_t;
    reg [5:0] match_index_char6_t;
    reg [5:0] match_index_char7_t;
    reg [5:0] search_index_char1;
    reg [5:0] search_index_char2;
    reg [5:0] search_index_charN;

    // 从帧同步下降沿到车牌下边界清空搜索寄存器，输出寄存器仍保留上次结果。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            max_match_char1     <= 6'd0;
            max_match_char2     <= 6'd0;
            max_match_char3     <= 6'd0;
            max_match_char4     <= 6'd0;
            max_match_char5     <= 6'd0;
            max_match_char6     <= 6'd0;
            max_match_char7     <= 6'd0;
            match_index_char1_t <= 6'd0;
            match_index_char2_t <= 6'd0;
            match_index_char3_t <= 6'd0;
            match_index_char4_t <= 6'd0;
            match_index_char5_t <= 6'd0;
            match_index_char6_t <= 6'd0;
            match_index_char7_t <= 6'd0;
            search_index_char1  <= 6'd0;
            search_index_char2  <= 6'd0;
            search_index_charN  <= 6'd0;
        end else if (vsyncr_neg_flag || (y_cnt <= plate_boarder_down)) begin
            max_match_char1     <= 6'd0;
            max_match_char2     <= 6'd0;
            max_match_char3     <= 6'd0;
            max_match_char4     <= 6'd0;
            max_match_char5     <= 6'd0;
            max_match_char6     <= 6'd0;
            max_match_char7     <= 6'd0;
            match_index_char1_t <= 6'd0;
            match_index_char2_t <= 6'd0;
            match_index_char3_t <= 6'd0;
            match_index_char4_t <= 6'd0;
            match_index_char5_t <= 6'd0;
            match_index_char6_t <= 6'd0;
            match_index_char7_t <= 6'd0;
            search_index_char1  <= 6'd0;
            search_index_char2  <= 6'd0;
            search_index_charN  <= 6'd0;
        end
        // 越过车牌后用接下来的两行逐项比较。得分相同则保留先找到的结果。
        else if (y_cnt <= plate_boarder_down + 2) begin
            if (match_char1[search_index_char1] > max_match_char1) begin
                max_match_char1     <= match_char1[search_index_char1];
                match_index_char1_t <= search_index_char1;
            end
            if (match_char2[search_index_char2] > max_match_char2) begin
                max_match_char2     <= match_char2[search_index_char2];
                match_index_char2_t <= search_index_char2;
            end
            if (match_char3[search_index_charN] > max_match_char3) begin
                max_match_char3     <= match_char3[search_index_charN];
                match_index_char3_t <= search_index_charN;
            end
            if (match_char4[search_index_charN] > max_match_char4) begin
                max_match_char4     <= match_char4[search_index_charN];
                match_index_char4_t <= search_index_charN;
            end
            if (match_char5[search_index_charN] > max_match_char5) begin
                max_match_char5     <= match_char5[search_index_charN];
                match_index_char5_t <= search_index_charN;
            end
            if (match_char6[search_index_charN] > max_match_char6) begin
                max_match_char6     <= match_char6[search_index_charN];
                match_index_char6_t <= search_index_charN;
            end
            if (match_char7[search_index_charN] > max_match_char7) begin
                max_match_char7     <= match_char7[search_index_charN];
                match_index_char7_t <= search_index_charN;
            end

            // 各计数器在自己的表尾回到 0。最长的表含一个空位，仍用 33 拍扫描一轮。
            search_index_char1 <= (search_index_char1 == NUM_EIGEN_CHAR1 - 1) ? 6'd0 :
                search_index_char1 + 1'b1;
            search_index_char2 <= (search_index_char2 == NUM_EIGEN_CHAR2_CHAR - 1) ? 6'd0 :
                search_index_char2 + 1'b1;
            search_index_charN <= (search_index_charN == NUM_EIGEN_CHAR2 - 1) ? 6'd0 :
                search_index_charN + 1'b1;
        end

    // 6  行号达到车牌下边界加 3 时写出索引和分数
    // 第二位加回 10 映射到字模表。无效的网格只清除得分，下游必须同时检查分数。
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            match_index_char1 <= 6'd0;
            match_index_char2 <= 6'd0;
            match_index_char3 <= 6'd0;
            match_index_char4 <= 6'd0;
            match_index_char5 <= 6'd0;
            match_index_char6 <= 6'd0;
            match_index_char7 <= 6'd0;
            score_char1       <= 6'd0;
            score_char2       <= 6'd0;
            score_char3       <= 6'd0;
            score_char4       <= 6'd0;
            score_char5       <= 6'd0;
            score_char6       <= 6'd0;
            score_char7       <= 6'd0;
        end else if (y_cnt == plate_boarder_down + 3) begin
            match_index_char1 <= match_index_char1_t;
            match_index_char2 <= match_index_char2_t + NUM_EIGEN_CHAR2_NUM;
            match_index_char3 <= match_index_char3_t;
            match_index_char4 <= match_index_char4_t;
            match_index_char5 <= match_index_char5_t;
            match_index_char6 <= match_index_char6_t;
            match_index_char7 <= match_index_char7_t;

            // 近乎空白或全部变白的特征仍可能有索引，但得分为零，后级会拒绝这张选票。
            score_char1       <= (eigen_ink_char1 < EIGEN_INK_MIN || eigen_ink_char1 == 6'd40) ? 6'd0 : max_match_char1;
            score_char2       <= (eigen_ink_char2 < EIGEN_INK_MIN || eigen_ink_char2 == 6'd40) ? 6'd0 : max_match_char2;
            score_char3       <= (eigen_ink_char3 < EIGEN_INK_MIN || eigen_ink_char3 == 6'd40) ? 6'd0 : max_match_char3;
            score_char4       <= (eigen_ink_char4 < EIGEN_INK_MIN || eigen_ink_char4 == 6'd40) ? 6'd0 : max_match_char4;
            score_char5       <= (eigen_ink_char5 < EIGEN_INK_MIN || eigen_ink_char5 == 6'd40) ? 6'd0 : max_match_char5;
            score_char6       <= (eigen_ink_char6 < EIGEN_INK_MIN || eigen_ink_char6 == 6'd40) ? 6'd0 : max_match_char6;
            score_char7       <= (eigen_ink_char7 < EIGEN_INK_MIN || eigen_ink_char7 == 6'd40) ? 6'd0 : max_match_char7;
        end

endmodule
