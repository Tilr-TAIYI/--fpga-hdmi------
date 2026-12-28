// 将整行读写请求拆成短突发。当前一行 80 拍，分成 5 次传输，每次 16 拍。
// 行长度填写总拍数，突发长度字段填写拍数减一。
// 例  行首地址为 A，五次突发地址依次是 A、A+128、A+256、A+384、A+512。
// 每拍传输 8 个 32 位地址单位，所以下一行从 A+640 开始。

`timescale 1ns / 1ps

module line_burst_splitter #(
    parameter CTRL_ADDR_WIDTH = 28,
    parameter MEM_DQ_WIDTH    = 16
) (
    input clk,
    input rstn,

    // 写侧接收行命令与缓存数据。wr_data_re 返回给缓存，表示控制器正在取数。
    input             wr_cmd_en,
    input      [CTRL_ADDR_WIDTH-1:0] wr_cmd_addr,
    input      [31:0] wr_cmd_len,
    output reg        wr_cmd_ready,
    output reg        wr_cmd_done,
    input             wr_bac,
    input      [MEM_DQ_WIDTH*8-1:0] wr_ctrl_data,
    output            wr_data_re,
    output reg        wr_en = 0,
    output reg [CTRL_ADDR_WIDTH-1:0] wr_addr = 0,
    output reg [3:0]  wr_id = 0,
    output reg [3:0]  wr_len = 0,
    output reg        wr_data_en = 0,
    output     [MEM_DQ_WIDTH*8-1:0] wr_data,
    input             wr_ready,
    input             wr_done,

    // 读侧接收行命令。read_en 指示返回数据有效，rd_done_p 来自读地址调度逻辑。
    input             rd_cmd_en,
    input      [CTRL_ADDR_WIDTH-1:0] rd_cmd_addr,
    input      [31:0] rd_cmd_len,
    output reg        rd_cmd_ready = 1,
    output reg        rd_cmd_done = 0,
    input             read_en,
    output reg        rd_en = 0,
    output reg [CTRL_ADDR_WIDTH-1:0] rd_addr = 0,
    output reg [3:0]  rd_id = 0,
    output reg [3:0]  rd_len = 0,
    input             rd_done_p
);

    // 1  接收一行的写命令
    // 写读两侧均靠命令上升沿启动，触发条件没有用 ready 门控。
    // 上游应让同方向两次行触发之间留足时间，允许上一行传输完成。
    reg         wr_done_1d;
    reg         wr_cmd_en_1d;
    reg  [15:0] wr_cnt;
    reg         write_enable;
    reg  [31:0] wr_trans_len;
    wire        wr_cmd_trig;

    always @(posedge clk) begin
        wr_done_1d   <= wr_done;
        wr_cmd_en_1d <= wr_cmd_en;
        if (wr_cmd_trig) wr_trans_len <= wr_cmd_len;
        else wr_trans_len <= wr_trans_len;
    end

    assign wr_cmd_trig = ~wr_cmd_en_1d & wr_cmd_en;

    // 新行先发第一个突发。每次检测到 wr_done 上升沿，若还有余量就继续发下一次。
    always @(posedge clk) begin
        if (~rstn) wr_en <= 1'd0;
        else if (wr_cmd_trig) wr_en <= 1'd1;
        else if (wr_cnt < wr_trans_len && (~wr_done_1d && wr_done)) wr_en <= 1'd1;
        else wr_en <= 1'd0;
    end

    always @(posedge clk) begin
        if (~rstn) write_enable <= 1'd0;
        else if (wr_cmd_trig) write_enable <= 1'd1;
        else if (wr_cnt >= wr_trans_len - 16 && (~wr_done_1d && wr_done)) write_enable <= 1'd0;
        else write_enable <= write_enable;
    end

    // 2  调度写突发
    // wr_cnt 表示已安排的累计拍数，依次为 16、32、48、64、80。
    // 检测 wr_done 上升沿时，当前周期的判断都使用更新前的 wr_cnt。
    always @(posedge clk) begin
        if (~rstn) wr_cnt <= 16'd0;
        else if (wr_cmd_trig) wr_cnt <= 16'd16;
        else if (write_enable && (~wr_done_1d && wr_done)) begin
            if (wr_cnt >= wr_trans_len - 16) wr_cnt <= wr_cmd_len;
            else wr_cnt <= wr_cnt + 16'd16;
        end else wr_cnt <= wr_cnt;
    end

    // 累计拍数达到行长后，还要等最后一次突发的完成沿，才给出整行写完成脉冲。
    always @(posedge clk) begin
        if (~rstn) wr_cmd_done <= 1'd0;
        else begin
            if (wr_cnt == wr_trans_len && (~wr_done_1d && wr_done)) wr_cmd_done <= 1'd1;
            else wr_cmd_done <= 1'd0;
        end
    end

    // 写命令开始时拉低 ready，整行写完再恢复。触发条件本身只检测命令上升沿。
    always @(posedge clk) begin
        if (~rstn) wr_cmd_ready <= 1'd1;
        else begin
            if (wr_cmd_trig) wr_cmd_ready <= 1'd0;
            else if (wr_cmd_done) wr_cmd_ready <= 1'd1;
            else wr_cmd_ready <= wr_cmd_ready;
        end
    end

    // 从行首地址发起传输，首段长度编码 15，表示 16 拍。
    always @(posedge clk) begin
        if (~rstn) begin
            wr_addr <= {CTRL_ADDR_WIDTH{1'b0}};
            wr_id   <= 'd0;
            wr_len  <= 4'd15;
        end else if (wr_cmd_trig) begin
            wr_addr <= wr_cmd_addr;
            wr_id   <= 'd0;
            wr_len  <= 4'd15;
        end else begin

            // 按剩余拍数计算下一段长度。地址按本段的旧长度推进，每拍跨 8 个地址单位。
            if (~wr_done_1d && wr_done) begin
                if (wr_cnt >= wr_trans_len - 16) wr_len <= wr_trans_len - wr_cnt - 1'b1;
                else wr_len <= 4'd15;
                wr_addr <= wr_addr + {wr_len, 3'd0} + 4'b1000;
            end else begin
                wr_addr <= wr_addr;
            end
        end
    end

    // 3  将写数据和取数节拍直接转发给两端
    // 观察真实取数时刻应看 wr_data_re。内部的 wr_data_re_reg 没有驱动该端口。
    reg [3:0] burst_cnt;
    reg       wr_data_re_reg;

    always @(posedge clk) begin
        if (~rstn) wr_data_re_reg <= 1'b0;
        else if (wr_ready) begin
            if (burst_cnt == wr_len && wr_data_re_reg) wr_data_re_reg <= 1'b0;
            else wr_data_re_reg <= 1'b1;
        end else wr_data_re_reg <= 1'b0;
    end

    assign wr_data_re = wr_ready;

    always @(posedge clk) begin
        if (wr_data_re) wr_data_en <= 1'b1;
        else wr_data_en <= 1'b0;
    end

    // 在突发内按取数请求计数，计到 wr_len 后从零重新开始。
    always @(posedge clk) begin
        if (~rstn) burst_cnt <= 1'b0;
        else if (wr_data_re && wr_ready) begin
            if (burst_cnt == wr_len) burst_cnt <= 1'b0;
            else burst_cnt <= burst_cnt + 1'b1;
        end else if (wr_bac) burst_cnt <= burst_cnt - 1'b1;
        else burst_cnt <= burst_cnt;
    end

    assign wr_data = wr_ctrl_data;

    // 4  接收一行的读命令
    // rd_cnt 统计已安排的拍数。rd_data_cnt 统计实际收到的拍数，两者可以不同步。
    reg         read_enable;
    reg  [15:0] rd_cnt;
    reg         rd_done_1d;
    reg         rd_cmd_en_1d;
    reg  [31:0] rd_trans_len;
    wire        rd_cmd_trig;
    assign rd_cmd_trig = ~rd_cmd_en_1d & rd_cmd_en;

    always @(posedge clk) begin
        rd_done_1d   <= rd_done_p;
        rd_cmd_en_1d <= rd_cmd_en;
        if (rd_cmd_trig) rd_trans_len <= rd_cmd_len;
        else rd_trans_len <= rd_trans_len;
        if (~rstn) read_enable <= 1'b0;
        else if (rd_cmd_trig) read_enable <= 1'b1;
        else if (rd_cnt >= rd_trans_len - 16 && (~rd_done_1d && rd_done_p)) read_enable <= 1'b0;
        else read_enable <= read_enable;
    end

    reg read_enable_1d;

    // read_enable 的上升沿启动首段，其余段由 rd_done_p 的上升沿依次启动。
    always @(posedge clk) begin
        read_enable_1d <= read_enable;
        if (~rstn) rd_en <= 1'd0;
        else if (~read_enable_1d && read_enable) rd_en <= 1'd1;
        else if (rd_cnt < rd_trans_len && (~rd_done_1d && rd_done_p)) rd_en <= 1'd1;
        else rd_en <= 1'd0;
    end

    // 5  根据有效数据拍判定整行读完成
    // 第 80 拍返回前，rd_data_cnt 为 79。如果 read_en 为 0，保持计数并等待末拍。
    reg [15:0] rd_data_cnt;

    always @(posedge clk) begin
        if (~rstn) rd_data_cnt <= 1'd0;
        else if (rd_cmd_trig) rd_data_cnt <= 1'd0;
        else if (read_en) begin
            if (rd_data_cnt == rd_trans_len - 1'b1) rd_data_cnt <= 1'd0;
            else rd_data_cnt <= rd_data_cnt + 1'd1;
        end else rd_data_cnt <= rd_data_cnt;
    end

    // 只在最后一个有效数据拍到达时结束本行，防止末拍等待期间反复增加行地址。
    always @(posedge clk) begin
        if (~rstn) rd_cmd_done <= 1'd0;
        else begin
            if (read_en && rd_data_cnt == rd_trans_len - 1'b1) rd_cmd_done <= 1'd1;
            else rd_cmd_done <= 1'd0;
        end
    end

    // 6  根据地址调度进度恢复 ready 并计算下一段地址
    // 末段 rd_done_p 可先于最后一拍数据到达。帧内行地址只能由 rd_cmd_done 推进。
    always @(posedge clk) begin
        if (~rstn) rd_cmd_ready <= 1'd1;
        else begin
            if (rd_cmd_trig) rd_cmd_ready <= 1'd0;
            else if (rd_cnt == rd_trans_len && (~rd_done_1d && rd_done_p)) rd_cmd_ready <= 1'd1;
            else rd_cmd_ready <= rd_cmd_ready;
        end
    end

    // rd_cnt 跟踪已安排的拍数，按每段 16 拍推进，尾段按整行总长度收尾。
    always @(posedge clk) begin
        if (~rstn) rd_cnt <= 16'd0;
        else if (~read_enable_1d && read_enable) rd_cnt <= 16'd16;
        else if (read_enable && (~rd_done_1d && rd_done_p)) begin
            if (rd_cnt >= rd_cmd_len - 16) rd_cnt <= rd_cmd_len;
            else rd_cnt <= rd_cnt + 16'd16;
        end else rd_cnt <= rd_cnt;
    end

    // 首段使用行首地址，后续每次按上一段的实际拍数乘 8 递增地址。
    always @(posedge clk) begin
        if (~rstn) begin
            rd_addr <= {CTRL_ADDR_WIDTH{1'b0}};
            rd_id   <= 'd0;
            rd_len  <= 4'd15;
        end else if (~read_enable_1d && read_enable) begin
            rd_addr <= rd_cmd_addr;
            rd_id   <= 'd0;
            rd_len  <= 4'd15;
        end else begin
            if (~rd_done_1d && rd_done_p) begin
                if (rd_cnt >= rd_cmd_len - 16) rd_len <= rd_cmd_len - rd_cnt - 1'b1;
                else rd_len <= 4'd15;
                rd_addr <= rd_addr + {rd_len, 3'd0} + 4'b1000;
            end else begin
                rd_addr <= rd_addr;
            end
        end
    end

endmodule
