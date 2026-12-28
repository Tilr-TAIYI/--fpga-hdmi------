// 对七个字符分别跨帧投票，每个位置独立保存候选字符、票数和已确认结果。

`timescale 1ns / 1ps

module character_vote #(
    // 分数决定能否投票，票数决定能否确认。上限限制旧候选对后续帧的影响。
    parameter [5:0] CONF_THRESHOLD = 6'd24,
    parameter [3:0] CONFIRM_CNT    = 4'd3,
    parameter [3:0] CNT_MAX        = 4'd12,
    parameter [5:0] NO_VOTE_CLR    = 6'd30
) (
    input        clk,
    input        rst_n,
    input        per_frame_vsync,
    input        plate_exist_flag,
    input  [5:0] idx_char1,
    input  [5:0] idx_char2,
    input  [5:0] idx_char3,
    input  [5:0] idx_char4,
    input  [5:0] idx_char5,
    input  [5:0] idx_char6,
    input  [5:0] idx_char7,
    input  [5:0] score_char1,
    input  [5:0] score_char2,
    input  [5:0] score_char3,
    input  [5:0] score_char4,
    input  [5:0] score_char5,
    input  [5:0] score_char6,
    input  [5:0] score_char7,
    output [5:0] vote_idx_char1,
    output [5:0] vote_idx_char2,
    output [5:0] vote_idx_char3,
    output [5:0] vote_idx_char4,
    output [5:0] vote_idx_char5,
    output [5:0] vote_idx_char6,
    output [5:0] vote_idx_char7,
    output       vote_valid_char1,
    output       vote_valid_char2,
    output       vote_valid_char3,
    output       vote_valid_char4,
    output       vote_valid_char5,
    output       vote_valid_char6,
    output       vote_valid_char7
);

    // 1  将七对单帧索引和分数接到数组
    // 下标 0 对应省份，1 对应字母，2～6 对应后五个位置。
    wire [5:0] idx  [0:6];
    wire [5:0] score[0:6];
    assign idx[0]   = idx_char1;
    assign idx[1]   = idx_char2;
    assign idx[2]   = idx_char3;
    assign idx[3]   = idx_char4;
    assign idx[4]   = idx_char5;
    assign idx[5]   = idx_char6;
    assign idx[6]   = idx_char7;
    assign score[0] = score_char1;
    assign score[1] = score_char2;
    assign score[2] = score_char3;
    assign score[3] = score_char4;
    assign score[4] = score_char5;
    assign score[5] = score_char6;
    assign score[6] = score_char7;

    // 2  在帧同步下降沿采样一次
    // 只有车牌框有效时才投票。没有车牌时，候选票数和低分计数均保持。
    reg per_frame_vsync_r;
    reg per_frame_vsync_r2;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            per_frame_vsync_r  <= 1'b0;
            per_frame_vsync_r2 <= 1'b0;
        end else begin
            per_frame_vsync_r  <= per_frame_vsync;
            per_frame_vsync_r2 <= per_frame_vsync_r;
        end
    wire vsync_neg_flag = (~per_frame_vsync_r) & per_frame_vsync_r2;
    wire sample_strobe  = vsync_neg_flag & plate_exist_flag;

    // 3  累计支持票，抵消反对票，连续低分时撤销确认
    // cand 和 cnt 保存候选及票数，stable 和 valid 保存确认结果，miss 统计连续低分采样次数。
    reg [5:0] cand                                                       [0:6];
    reg [3:0] cnt                                                        [0:6];
    reg [5:0] stable                                                     [0:6];
    reg       valid                                                      [0:6];
    reg [5:0] miss                                                       [0:6];

    // generate 展开七套并行电路，一个位置的错误不会改变其他位置的票数。
    genvar g;

    generate
        for (g = 0; g < 7; g = g + 1) begin : VOTE_GEN

            always @(posedge clk or negedge rst_n)
                if (!rst_n) begin
                    cand[g]   <= 6'd0;
                    cnt[g]    <= 4'd0;
                    stable[g] <= 6'd0;
                    valid[g]  <= 1'b0;
                    miss[g]   <= 6'd0;
                end else if (sample_strobe) begin
                    // 得分达到门限后清零低分计数。与当前候选一致时加一票，最多累计 CNT_MAX 票。
                    if (score[g] >= CONF_THRESHOLD) begin
                        miss[g] <= 6'd0;
                        if (idx[g] == cand[g]) begin
                            if (cnt[g] < CNT_MAX) cnt[g] <= cnt[g] + 1'b1;

                            // 非阻塞赋值在本次判断后生效。确认门限为 3 时，旧票数为 2 再获一票即可确认。
                            if (cnt[g] >= (CONFIRM_CNT - 1'b1)) begin
                                stable[g] <= idx[g];
                                valid[g]  <= 1'b1;
                            end
                        end
                        // 不同的高分字符先抵消一票。旧票数为零时才更换候选，首票记为 1。
                        else if (cnt[g] == 4'd0) begin
                            cand[g] <= idx[g];
                            cnt[g]  <= 4'd1;
                        end else begin
                            cnt[g] <= cnt[g] - 1'b1;
                        end
                    end
                    // 默认连续 30 次低分采样后撤销有效位并清零票数。中间出现一次高分就重新计数。
                    else begin
                        if (miss[g] >= (NO_VOTE_CLR - 1'b1)) begin
                            valid[g] <= 1'b0;
                            cnt[g]   <= 4'd0;
                            miss[g]  <= 6'd0;
                        end else miss[g] <= miss[g] + 1'b1;
                    end
                end
        end
    endgenerate

    // 4  向绘制模块提供七组独立的索引与有效位
    // 撤销确认时仍保留索引。编号 0 也能表示有效字符，绘制时必须同时检查有效位。
    assign vote_idx_char1   = stable[0];
    assign vote_idx_char2   = stable[1];
    assign vote_idx_char3   = stable[2];
    assign vote_idx_char4   = stable[3];
    assign vote_idx_char5   = stable[4];
    assign vote_idx_char6   = stable[5];
    assign vote_idx_char7   = stable[6];
    assign vote_valid_char1 = valid[0];
    assign vote_valid_char2 = valid[1];
    assign vote_valid_char3 = valid[2];
    assign vote_valid_char4 = valid[3];
    assign vote_valid_char5 = valid[4];
    assign vote_valid_char6 = valid[5];
    assign vote_valid_char7 = valid[6];

endmodule
