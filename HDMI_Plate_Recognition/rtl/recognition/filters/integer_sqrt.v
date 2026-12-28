// 用按位试探法计算 21 位输入的整数平方根。
// 本模块只有时钟和有效信号，没有复位和反压接口。

`timescale 1ns / 1ps

module integer_sqrt #(
    parameter PIPELINE_DEPTH = 8
) (
    input         aclk,
    input         s_axis_cartesian_tvalid,
    input  [20:0] s_axis_cartesian_tdata,
    output        m_axis_dout_tvalid,
    output [10:0] m_axis_dout_tdata
);

    // 1  从最高位向最低位试填 1。试值的平方不超过输入时才保留该位。
    // 例如输入 25 时，先保留 4，再舍弃 6，最后保留 5。
    // 注意 11 位试值的完整平方可达 22 位，需检查比较时的截断风险。
    function [10:0] isqrt21;
        input [20:0] value;
        integer        bit_idx;
        reg [10:0] root;
        reg [10:0] trial;
        begin
            root = 11'd0;
            for (bit_idx = 10; bit_idx >= 0; bit_idx = bit_idx - 1) begin
                trial = root | (11'd1 << bit_idx);
                if ((trial * trial) <= value) root = trial;
            end
            isqrt21 = root;
        end
    endfunction

    // 2  PIPELINE_DEPTH 控制输出寄存器的级数。全部试探在第一级之前组合完成。
    // 默认深度为 8。在第 N 个上升沿采样输入，第 N+7 个沿后从第 7 号寄存器读出。
    reg [10:0] data_pipe [0:PIPELINE_DEPTH-1];
    reg        valid_pipe[0:PIPELINE_DEPTH-1];
    integer        i;

    // 数据和有效标志每拍一起移位。流水线填满前，输出可能尚未定义。
    always @(posedge aclk) begin
        data_pipe[0]  <= isqrt21(s_axis_cartesian_tdata);
        valid_pipe[0] <= s_axis_cartesian_tvalid;
        for (i = 1; i < PIPELINE_DEPTH; i = i + 1) begin
            data_pipe[i]  <= data_pipe[i-1];
            valid_pipe[i] <= valid_pipe[i-1];
        end
    end

    assign m_axis_dout_tvalid = valid_pipe[PIPELINE_DEPTH-1];
    assign m_axis_dout_tdata  = data_pipe[PIPELINE_DEPTH-1];

endmodule
