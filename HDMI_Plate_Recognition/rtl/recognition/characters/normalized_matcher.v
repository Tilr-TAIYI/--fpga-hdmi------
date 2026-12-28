// 将 160 × 48 灰度车牌切成七个字槽，用笔画重合数和网格差异给每个模板打分。
// 每槽的网格来自 character_features。features[39:0] 对应第一字。
// 七个槽共用一个匹配器，每次并行比较九个水平位置。
module normalized_matcher (
    input clk,
    input rst_n,

    // vsync 与 de 跟随识别区原图，用来定帧。
    input vsync,
    input de,

    // 灰度流允许 valid 间断。每个有效字节有独立地址，首末字节分别带 sof 和 eof。
    input        valid,
    input        sof,
    input        eof,
    input [7:0]  gray,
    input [12:0] addr,

    // START 状态从网格总线取当前槽的 40 位特征。
    input [279:0] features,

    // ready 有效时，从低位到高位每 6 位读一个字符编号及其分数。分数范围为 0～40。
    output reg        ready,
    output reg [41:0] indices,
    output reg [41:0] scores
);

    // 准备灰度图 → 逐行切槽 → 搜索模板 → 写回七个结果
    localparam [3:0] CAPTURE    = 0,
                     SET_LEVEL  = 1,
                     READ_GRAY  = 2,
                     LAST_PIXEL = 3,
                     START      = 4,
                     SCAN       = 5,
                     DRAIN      = 6,
                     MAXIMUM    = 7,
                     COMPARE    = 8,
                     STORE      = 9,
                     FINISHED   = 10;
    reg [3:0] state;

    // 1  检查一帧是否完整，只缓存第 8～39 行的 5120 个像素
    // 前后帧以 vsync 分隔。原图第一个有效像素到来时重新接收，同时撤销上一帧的 ready。
    reg         await_pixel, receiving;
    reg  [12:0] expected;
    wire        first_pixel = await_pixel && de && !vsync;

    // 地址必须从 0 递增至 7679，且首尾标志要匹配。出错后停止接收，等待下一帧。
    wire        in_order = addr == expected && sof == (expected == 0) && eof == (expected == 13'd7679);
    wire        accept   = !vsync && state == CAPTURE && receiving && valid && in_order;
    wire        central  = addr >= 13'd1280 && addr < 13'd6400;
    reg  [7:0]  luminance [0:5119];
    reg  [20:0] sum;
    wire [23:0] scaled_sum = {sum, 3'b000} - {3'b000, sum};
    reg  [7:0]  threshold;
    reg  [12:0] address;
    reg  [7:0]  data;

    // 同步 RAM 的读地址领先 data 一拍，pixel_valid 将这一拍的延迟传到分槽逻辑。
    always @(posedge clk) begin
        if (accept && central) luminance[addr - 13'd1280] <= gray;
        if (state == READ_GRAY) data <= luminance[address];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            await_pixel <= 0;
            receiving <= 0;
            expected <= 0;
            sum <= 0;
            threshold <= 0;
        end else if (vsync) begin
            await_pixel <= 1;
            receiving <= 0;
            expected <= 0;
            sum <= 0;
        end else if (first_pixel) begin
            await_pixel <= 0;
            receiving <= 1;
        end else begin
            if (valid && receiving) begin
                if (!in_order || eof) receiving <= 0;
                if (in_order) expected <= expected + 1'b1;
            end
            if (accept && central) sum <= sum + {13'd0, gray};
            // 均值乘 35/32 等于 sum × 7 / 32768。先移位相减求 7 倍，再截取高位，超过 255 则饱和。
            if (state == SET_LEVEL) threshold <= scaled_sum[23] ? 8'd255 : scaled_sum[22:15];
        end
    end

    // 2  逐行二值化，保存七个 20 × 32 字槽
    // 每行各槽的左端依次为 4、25、53、74、95、115 和 136。第二、三槽之间留出分隔点。
    reg [19:0] rows [0:223];
    reg [7:0]  x;
    reg [4:0]  y;
    reg [2:0]  write_slot;
    reg [18:0] shift;

    // 前 19 个像素加当前像素组成一行。x 到达槽末列时，最高位正好对应槽的最左列。
    wire [19:0] line_bits = {shift, data > threshold};
    wire        end_slot  = x == 8'd23 || x == 8'd44 || x == 8'd72 || x == 8'd93 ||
                    x == 8'd114 || x == 8'd134 || x == 8'd155;
    reg       pixel_valid;
    reg [2:0] slot;
    reg [5:0] glyph;
    reg [4:0] row;
    reg [2:0] pose;

    // pose[2] 选择模板高度，低两位选择样本行偏移 −2、0、+2。
    // 6 位数加 62 等价于减 2。越过 0 或 31 时最高位为 1，该行补零。
    wire [5:0] source_y = {1'b0, row} + (pose[1:0] == 0 ? 6'd62 :
                                      pose[1:0] == 1 ? 6'd0 : 6'd2);
    reg [19:0] source;

    // {槽号, 行号} 等于槽号 × 32 + 行号。写入阶段和搜索阶段复用这块 RAM。
    always @(posedge clk) begin
        if (pixel_valid && end_slot) rows[{write_slot, y}] <= line_bits;
        if (state == SCAN) source <= source_y[5] ? 20'd0 : rows[{slot, source_y[4:0]}];
    end

    // 四位为一组，用四棵小加法树计数。每组最大为 4，四组合计最大为 16。
    function [2:0] count4;
        input [3:0] v;
        begin
            count4 = ({2'b0, v[0]} + {2'b0, v[1]}) + ({2'b0, v[2]} + {2'b0, v[3]});
        end
    endfunction

    function [4:0] count16;
        input [15:0] bits;
        begin
            count16 = ({2'd0, count4(bits[3:0])} + {2'd0, count4(bits[7:4])}) +
                      ({2'd0, count4(bits[11:8])} + {2'd0, count4(bits[15:12])});
        end
    endfunction

    // foreground 累计每个槽全部 32 行的白点数，范围为 0～640。
    reg  [9:0] foreground [0:6];
    wire [4:0] ones = count16(line_bits[15:0]) + count16({12'd0, line_bits[19:16]});
    integer i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pixel_valid <= 0;
            address <= 0;
            x <= 0;
            y <= 0;
            write_slot <= 0;
            shift <= 0;
            for (i = 0; i < 7; i = i + 1) foreground[i] <= 0;
        end else begin
            pixel_valid <= state == READ_GRAY && !vsync;
            if (state == SET_LEVEL) begin
                address <= 0;
                x <= 0;
                y <= 0;
                write_slot <= 0;
                for (i = 0; i < 7; i = i + 1) foreground[i] <= 0;
            end else if (state == READ_GRAY) address <= address + 1'b1;

            if (pixel_valid) begin
                shift <= line_bits[18:0];
                if (end_slot) begin
                    foreground[write_slot] <= foreground[write_slot] + {5'd0, ones};
                    if (write_slot != 6) write_slot <= write_slot + 1'b1;
                end
                if (x == 8'd159) begin
                    x <= 0;
                    y <= y + 1'b1;
                    write_slot <= 0;
                end else x <= x + 1'b1;
            end
        end
    end

    // 3  选择模板高度，让字模行与字槽行同时到达
    // 模板原高 32 行。放大到 38 行后只取中间 32 行，模拟上下边缘被遮挡的字符。
    // 查表的第 n 项等于 floor((2 × (n + 3) + 1) × 32 / 76)，省去运行时除法。
    function [4:0] stretch;
        input [4:0] n;
        begin
            case (n)
                5'd0: stretch = 5'd2;
                5'd1: stretch = 5'd3;
                5'd2: stretch = 5'd4;
                5'd3: stretch = 5'd5;
                5'd4: stretch = 5'd6;
                5'd5: stretch = 5'd7;
                5'd6: stretch = 5'd8;
                5'd7: stretch = 5'd8;
                5'd8: stretch = 5'd9;
                5'd9: stretch = 5'd10;
                5'd10: stretch = 5'd11;
                5'd11: stretch = 5'd12;
                5'd12: stretch = 5'd13;
                5'd13: stretch = 5'd13;
                5'd14: stretch = 5'd14;
                5'd15: stretch = 5'd15;
                5'd16: stretch = 5'd16;
                5'd17: stretch = 5'd17;
                5'd18: stretch = 5'd18;
                5'd19: stretch = 5'd18;
                5'd20: stretch = 5'd19;
                5'd21: stretch = 5'd20;
                5'd22: stretch = 5'd21;
                5'd23: stretch = 5'd22;
                5'd24: stretch = 5'd23;
                5'd25: stretch = 5'd24;
                5'd26: stretch = 5'd24;
                5'd27: stretch = 5'd25;
                5'd28: stretch = 5'd26;
                5'd29: stretch = 5'd27;
                5'd30: stretch = 5'd28;
                5'd31: stretch = 5'd29;
                default: stretch = 0;
            endcase
        end
    endfunction

    wire [15:0] template_row;
    wire [39:0] template_grid;
    shape_rom u_shapes (
        .clk  (clk),
        .glyph(glyph),
        .row  (pose[2] ? stretch(row) : row),
        .bits (template_row),
        .grid (template_grid)
    );

    // 4  并行计算九种水平偏移的逐行重合数
    // 20 位样本两侧各补 2 位，滑动 16 位窗口。k = 4 时对齐中心，k = 0 和 8 分别偏移 −4 和 +4。
    wire [23:0] padded = {2'b0, source, 2'b0};
    reg         row_valid, count_valid;
    reg  [4:0]  row_ink, hits [0:8];
    reg  [9:0]  template_ink, overlap [0:8];
    reg  [39:0] coarse;
    reg  [4:0]  miss_lo, miss_mid, miss_hi;
    reg  [5:0]  grid_misses;

    // 同一字符的网格按位异或后，1 表示该格不匹配。网格误差只需计一次。
    wire [39:0] different = coarse ^ template_grid;
    integer k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            row_valid <= 0;
            count_valid <= 0;
            row_ink <= 0;
            template_ink <= 0;
            coarse <= 0;
            miss_lo <= 0;
            miss_mid <= 0;
            miss_hi <= 0;
            grid_misses <= 0;
            for (k = 0; k < 9; k = k + 1) begin
                hits[k] <= 0;
                overlap[k] <= 0;
            end
        end else begin
            // SCAN 发读地址，row_valid 对齐读出的两行数据，count_valid 再对齐白点计数。
            row_valid <= state == SCAN;
            count_valid <= row_valid;
            if (state == START) begin
                coarse <= features[slot*40 +: 40];
                template_ink <= 0;
                for (k = 0; k < 9; k = k + 1) overlap[k] <= 0;
            end else if (count_valid) begin
                template_ink <= template_ink + {5'd0, row_ink};
                for (k = 0; k < 9; k = k + 1) overlap[k] <= overlap[k] + {5'd0, hits[k]};
            end
            if (row_valid) begin
                row_ink <= count16(template_row);
                for (k = 0; k < 9; k = k + 1)
                    hits[k] <= count16(template_row & padded[23-k -: 16]);
                miss_lo <= count16(different[15:0]);
                miss_mid <= count16(different[31:16]);
                miss_hi <= count16({8'd0, different[39:32]});
            end
            grid_misses <= {1'b0, miss_lo} + {1'b0, miss_mid} + {1'b0, miss_hi};
        end
    end

    // 5  把像素差异和网格差异换算为分数
    // 样本与模板中重合的白点被统计两次。扣除 2 × 重合数，剩下的是仅在一侧出现的白点。
    // 总距离再加 4 × 网格不同位数。距离越小越好，同分时保留先出现的模板。
    reg  [3:0]  lane;
    reg  [9:0]  most;
    reg  [10:0] total, best;
    reg  [5:0]  winner;
    wire [10:0] distance = total - {most, 1'b0};

    // 省份字模在 ROM 中编号 33～40，送入投票模块前换算为省份表的 0～7。
    wire [5:0] last_id = slot == 0 ? 6'd40 : 6'd32;
    wire [5:0] symbol  = slot == 0 ? glyph - 6'd33 : glyph;
    wire [9:0] ink     = foreground[slot];

    // 汉字扣 floor(3 × 距离 / 64) 分，其他字符扣 floor(距离 / 16) 分。
    // 字槽中白点过少、过多或扣分达到 40 时，分数清零。该帧仍有编号，投票时会被拒绝。
    wire [12:0] triple     = {2'b0, best} + {1'b0, best, 1'b0};
    wire [6:0]  penalty    = slot == 0 ? triple[12:6] : best[10:4];
    wire [5:0]  confidence = (ink < 10'd48 || ink > 10'd480 || penalty >= 7'd40)
                             ? 6'd0 : 6'd40 - penalty[5:0];

    // 6  按槽号、模板、纵向位置和行号逐层循环
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= CAPTURE;
            ready <= 0;
            indices <= 0;
            scores <= 0;
            slot <= 0;
            glyph <= 0;
            row <= 0;
            pose <= 0;
            lane <= 0;
            most <= 0;
            total <= 0;
            best <= 11'h7ff;
            winner <= 0;
        end else if (vsync) begin
            state <= CAPTURE;
        end else if (first_pixel) begin
            ready <= 0;
        end else begin
            case (state)
                // 收满 7680 字节后设阈值。LAST_PIXEL 等待同步 RAM 返回第 5120 个像素。
                CAPTURE: if (accept && eof) state <= SET_LEVEL;
                SET_LEVEL: state <= READ_GRAY;
                READ_GRAY: if (address == 13'd5119) state <= LAST_PIXEL;
                LAST_PIXEL: begin
                    slot <= 0;
                    glyph <= 6'd33;
                    pose <= 0;
                    best <= 11'h7ff;
                    state <= START;
                end

                // 每个位置共 46 拍。启动 1 拍，读行 32 拍，排空 3 拍，取最大重合数 9 拍，比较 1 拍。
                START: begin
                    row <= 0;
                    most <= 0;
                    lane <= 0;
                    state <= SCAN;
                end

                SCAN: begin
                    if (row == 5'd31) state <= DRAIN;
                    else row <= row + 1'b1;
                end
                // 最后一行经过计数与累加后，再从九路重合数中选最大值。
                DRAIN: if (!row_valid && !count_valid) state <= MAXIMUM;
                MAXIMUM: begin
                    total <= {1'b0, ink} + {1'b0, template_ink} + {3'd0, grid_misses, 2'd0};
                    if (overlap[lane] > most) most <= overlap[lane];
                    if (lane == 4'd8) state <= COMPARE;
                    else lane <= lane + 1'b1;
                end

                COMPARE: begin
                    if (distance < best) begin
                        best <= distance;
                        winner <= symbol;
                    end
                    // 纵向组合依次为 0、1、2、4、5、6。每次换模板时跳过保留编号 17。
                    state <= START;
                    if (pose == 3'd6) begin
                        pose <= 0;
                        if (glyph == last_id) state <= STORE;
                        else if (glyph == 6'd16) glyph <= 6'd18;
                        else glyph <= glyph + 1'b1;
                    end else if (pose == 3'd2) pose <= 3'd4;
                    else pose <= pose + 1'b1;
                end

                // 一共比较 8 + 22 + 5 × 32 = 190 个候选，每个候选测试 6 个纵向组合。
                // 无中断时从 eof 到 ready 共 5122 + 190 × 6 × 46 + 7 = 57569 拍。
                STORE: begin
                    indices[slot*6 +: 6] <= winner;
                    scores[slot*6 +: 6] <= confidence;
                    if (slot == 6) begin
                        ready <= 1;
                        state <= FINISHED;
                    end else begin
                        // 第二位只允许字母，从第三位开始允许数字和字母。
                        glyph <= slot == 0 ? 6'd10 : 6'd0;
                        slot <= slot + 1'b1;
                        best <= 11'h7ff;
                        state <= START;
                    end
                end

                // 保留结果跨过场消隐，下一帧首个有效像素才清 ready。
                FINISHED: state <= FINISHED;
                default: state <= CAPTURE;
            endcase
        end
    end
endmodule
