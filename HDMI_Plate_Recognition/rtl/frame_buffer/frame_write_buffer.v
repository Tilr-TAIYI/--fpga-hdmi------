// 将输入像素打包进双时钟 RAM，接近行尾时通知 DDR3 取走这一行。
// wr_clk 对应输入像素时钟，ddr_clk 对应 DDR3 用户时钟。

`timescale 1ns / 1ps

// 这里列出模块默认值。video_frame_buffer 实际传入 1280 × 720、每像素 16 位。
module frame_write_buffer #(
    parameter ADDR_WIDTH      = 6'd27,
    parameter ADDR_OFFSET     = 32'h0000_0000,
    parameter H_NUM           = 12'd1920,
    parameter V_NUM           = 12'd1080,
    parameter DQ_WIDTH        = 12'd32,
    parameter LEN_WIDTH       = 12'd16,
    parameter PIX_WIDTH       = 12'd24,
    parameter LINE_ADDR_WIDTH = 16'd19,
    parameter FRAME_CNT_WIDTH = 16'd8
) (
    input  ddr_clk,
    input  ddr_rstn,
    input  wr_clk,
    input  wr_fsync,
    input  wr_en,
    input  [PIX_WIDTH-1'b1:0] wr_data,
    input  rd_bac,
    output ddr_wreq,
    output [ADDR_WIDTH-1'b1:0] ddr_waddr,
    output [LEN_WIDTH-1'b1:0] ddr_wr_len,
    input  ddr_wrdy,
    input  ddr_wdone,
    output [8*DQ_WIDTH-1'b1:0] ddr_wdata,
    input  ddr_wdata_req,
    output [FRAME_CNT_WIDTH-1:0] frame_wcnt,
    output frame_wirq
);

    // 1  一行数据的三种计量单位
    // WR_LINE_NUM 按 RAM 窄口计数，RD_LINE_NUM 按宽口计数。
    // 一行 1280 个像素对应 640 个 32 位字或 80 个 256 位数据拍。
    // 一拍跨 8 个 32 位地址单位，所以下一行的首地址增加 640。
    localparam RAM_WIDTH       = 16'd32;
    localparam DDR_DATA_WIDTH  = DQ_WIDTH * 8;
    localparam WR_LINE_NUM     = H_NUM * PIX_WIDTH / RAM_WIDTH;
    localparam RD_LINE_NUM     = WR_LINE_NUM * RAM_WIDTH / DDR_DATA_WIDTH;
    localparam DDR_ADDR_OFFSET = RD_LINE_NUM * DDR_DATA_WIDTH / DQ_WIDTH;

    // 2  两侧时钟分别识别帧起点
    reg  wr_fsync_1d;
    reg  wr_en_1d;
    wire wr_rst;
    reg  wr_enable = 0;
    reg  ddr_rstn_1d, ddr_rstn_2d;

    // 首次启动时，DDR3 就绪经过两级采样，再等输入帧同步上升沿才开始接收。
    // wr_enable 一旦置位就保持。wr_rst 单独控制行列计数和写指针的归零。
    always @(posedge wr_clk) begin
        wr_fsync_1d <= wr_fsync;
        wr_en_1d    <= wr_en;
        ddr_rstn_1d <= ddr_rstn;
        ddr_rstn_2d <= ddr_rstn_1d;
        if (~wr_fsync_1d & wr_fsync && ddr_rstn_2d) wr_enable <= 1'b1;
        else wr_enable <= wr_enable;
    end

    assign wr_rst = (~wr_fsync_1d & wr_fsync) | (~ddr_rstn_2d);

    // DDR3 侧只比较第二、三级寄存器，以检测输入帧同步的上升沿。
    reg  rd_fsync_1d, rd_fsync_2d, rd_fsync_3d;
    wire rd_rst;

    always @(posedge ddr_clk) begin
        rd_fsync_1d <= wr_fsync;
        rd_fsync_2d <= rd_fsync_1d;
        rd_fsync_3d <= rd_fsync_2d;
    end

    assign rd_rst = (~rd_fsync_3d && rd_fsync_2d) | (~ddr_rstn);

    // 3  wr_clk 域按像素相位拼出 RAM 的一个写入字
    reg [11:0] x_cnt;
    reg [11:0] y_cnt;
    reg [31:0] write_data;
    reg [PIX_WIDTH-1'b1:0] wr_data_1d;
    reg        write_en;
    reg [11:0] wr_addr = 0;

    // 24 位模式每 4 个像素拼成 3 个 32 位字。本工程使用下面的 16 位分支。
    generate
        if (PIX_WIDTH == 6'd24) begin

            always @(posedge wr_clk) begin
                wr_data_1d <= wr_data;
                write_en   <= (x_cnt[1:0] != 0);
                if (x_cnt[1:0] == 2'd1) write_data <= {wr_data[7:0], wr_data_1d};
                else if (x_cnt[1:0] == 2'd2) write_data <= {wr_data[15:0], wr_data_1d[PIX_WIDTH-1'b1:8]};
                else if (x_cnt[1:0] == 2'd3) write_data <= {wr_data, wr_data_1d[PIX_WIDTH-1'b1:16]};
                else write_data <= write_data;
            end
        end else if (PIX_WIDTH == 6'd16) begin

            // x_cnt 从 0 开始。偶数位置暂存 P0，奇数位置拼出 {P1, P0} 并置位 write_en。
            // 下一拍 RAM 同时采到这个字及其写使能。读端按低半字、高半字的顺序还原。
            always @(posedge wr_clk) begin
                wr_data_1d <= wr_data;
                write_en   <= x_cnt[0];
                if (x_cnt[0]) write_data <= {wr_data, wr_data_1d};
                else write_data <= write_data;
            end
        end else begin

            always @(posedge wr_clk) begin
                write_data <= wr_data;
                write_en   <= wr_en;
            end
        end
    endgenerate

    // 新帧从地址 0 开始。每组成一个 32 位字就推进一次写指针，指针按位宽回绕。
    always @(posedge wr_clk) begin
        if (wr_rst) wr_addr <= 12'd0;
        else begin
            if (write_en & wr_enable) wr_addr <= wr_addr + 12'd1;
            else wr_addr <= wr_addr;
        end
    end

    // 一段连续的 wr_en 对应一行。行内逐像素计数，消隐时横坐标清零。
    always @(posedge wr_clk) begin
        if (wr_rst) x_cnt <= 12'd0;
        else if (wr_en & wr_enable) x_cnt <= x_cnt + 1'b1;
        else x_cnt <= 12'd0;
    end

    always @(posedge wr_clk) begin
        if (wr_rst) y_cnt <= 12'd0;
        else if (~wr_en_1d & wr_en & wr_enable) y_cnt <= y_cnt + 1'b1;
        else y_cnt <= y_cnt;
    end

    // 4  行尾提前发出取数通知
    // H_NUM 为 1280 时，严格大于 1260 的第一个计数是 1261。
    // 先让 DDR3 侧准备读取行首，输入端此时还在写入行尾。
    reg rd_pulse;

    always @(posedge wr_clk) begin
        if (x_cnt > H_NUM - 5'd20 & wr_enable) rd_pulse <= 1'b1;
        else rd_pulse <= 1'b0;
    end

    reg  [8:0]   rd_addr = 0;
    wire [255:0] rd_wdata;
    reg  [255:0] rd_wdata_1d = 0;

    // 双时钟 RAM 的输入端写 32 位，DDR3 侧一次读出 256 位，即 16 个像素。
    wr_fram_buf wr_fram_buf (
        .wr_data(write_data),
        .wr_addr(wr_addr),
        .wr_en  (write_en),
        .wr_clk (wr_clk),
        .wr_rst (~ddr_rstn_2d),
        .rd_addr(rd_addr),
        .rd_data(rd_wdata),
        .rd_clk (ddr_clk),
        .rd_rst (~ddr_rstn)
    );

    // 5  ddr_clk 域把持续多个像素的 rd_pulse 转换成单拍 rd_trig
    // 第一级仅用于跨域采样，第二、三级用于边沿检测。
    reg rd_pulse_1d, rd_pulse_2d, rd_pulse_3d;

    always @(posedge ddr_clk) begin
        rd_pulse_1d <= rd_pulse;
        rd_pulse_2d <= rd_pulse_1d;
        rd_pulse_3d <= rd_pulse_2d;
    end

    wire rd_trig;
    assign rd_trig = ~rd_pulse_3d && rd_pulse_2d;
    reg ddr_wr_req = 0;
    reg ddr_wr_req_1d;
    assign ddr_wreq = ddr_wr_req;

    // 行触发置位写请求，等到控制器索取数据时撤销。这里不以 ddr_wrdy 清除请求。
    always @(posedge ddr_clk) begin
        ddr_wr_req_1d <= ddr_wr_req;
        if (rd_trig) ddr_wr_req <= 1'b1;
        else if (ddr_wdata_req) ddr_wr_req <= 1'b0;
        else ddr_wr_req <= ddr_wr_req;
    end

    // 6  对齐同步 RAM 的读延时和 DDR3 的取数请求
    // ddr_wr_req 上升时先推进地址，rd_en_1d 让首个宽字留在 rd_wdata_1d 中。
    // 每次连续取数的首拍从寄存器取，后续拍直接从 RAM 取，见末尾的 ddr_wdata。
    reg rd_en_1d;
    reg ddr_wdata_req_1d;

    always @(posedge ddr_clk) begin
        ddr_wdata_req_1d <= ddr_wdata_req;
        rd_en_1d         <= ~ddr_wr_req_1d & ddr_wr_req;
    end

    always @(posedge ddr_clk) begin
        if (ddr_wdata_req_1d | rd_en_1d) rd_wdata_1d <= rd_wdata;
        else rd_wdata_1d <= rd_wdata_1d;
    end

    // 首行从零地址开始。后续行在触发时回退一格，补偿请求上升沿的预读推进。
    reg line_flag = 0;

    always @(posedge ddr_clk) begin
        if (rd_rst) line_flag <= 1'b0;
        else if (rd_trig) line_flag <= 1'b1;
        else line_flag <= line_flag;
    end

    always @(posedge ddr_clk) begin
        if (rd_rst) rd_addr <= 1'b0;
        else if (~ddr_wr_req_1d & ddr_wr_req) rd_addr <= rd_addr + 1'b1;
        else if (ddr_wdata_req) rd_addr <= rd_addr + 1'b1;
        else if (rd_trig & line_flag) rd_addr <= rd_addr - 1'b1;
        else rd_addr <= rd_addr;
    end

    // 7  组合 DDR3 帧区号与帧内地址
    // 按输入帧同步计数，只取最低位交替选择两个帧存储区。
    reg [FRAME_CNT_WIDTH-1'b1:0] rd_frame_cnt = 1;

    always @(posedge ddr_clk) begin
        if (~ddr_rstn) rd_frame_cnt <= 'd0;
        else if (~rd_fsync_3d && rd_fsync_2d) rd_frame_cnt <= rd_frame_cnt + 1'b1;
        else rd_frame_cnt <= rd_frame_cnt;
    end

    // rd_cnt 是帧内的 DDR3 地址偏移。每收到一次整行写完成信号，就加一个行跨度。
    reg [LINE_ADDR_WIDTH-1'b1:0] rd_cnt;

    always @(posedge ddr_clk) begin
        if (rd_rst) rd_cnt <= 22'd0;
        else if (ddr_wdone) rd_cnt <= rd_cnt + DDR_ADDR_OFFSET;
        else rd_cnt <= rd_cnt;
    end

    // 检测到帧同步下降沿后允许输出帧标志。frame_wirq 跟随延迟后的帧同步高电平。
    reg wirq_en = 0;

    always @(posedge ddr_clk) begin
        if (~rd_fsync_2d && rd_fsync_3d) wirq_en <= 1'b1;
        else wirq_en <= wirq_en;
    end

    // 取数请求刚拉高时选寄存的数据，持续取数时直接用 RAM 输出。
    assign ddr_wdata  = (~ddr_wdata_req_1d & ddr_wdata_req) ? rd_wdata_1d : rd_wdata;
    assign ddr_waddr  = {rd_frame_cnt[0], rd_cnt} + ADDR_OFFSET;
    assign ddr_wr_len = RD_LINE_NUM;
    assign frame_wcnt = rd_frame_cnt;
    assign frame_wirq = wirq_en && rd_fsync_3d;

endmodule
