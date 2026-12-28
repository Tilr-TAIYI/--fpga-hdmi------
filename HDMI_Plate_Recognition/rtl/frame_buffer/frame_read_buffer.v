// 从 DDR3 预取一行宽数据，放进双时钟 RAM，再按显示节拍拆成像素。
// 这里的写端指 DDR3 数据写入片内 RAM，读端指显示侧取像素。

`timescale 1ns / 1ps

// 本工程由 video_frame_buffer 传入 1280 × 720 和 16 位像素，覆盖下列默认值。
module frame_read_buffer #(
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
    input  vout_clk,
    input  rd_fsync,
    input  rd_en,
    output vout_de,
    output [PIX_WIDTH-1'b1:0] vout_data,
    input  init_done,
    output ddr_rreq,
    output [ADDR_WIDTH-1'b1:0] ddr_raddr,
    output [LEN_WIDTH-1'b1:0] ddr_rd_len,
    input  ddr_rrdy,
    input  ddr_rdone,
    input  [8*DQ_WIDTH-1'b1:0] ddr_rdata,
    input  ddr_rdata_en
);

    // 1  计算行长
    // 与写缓存使用相同的单位。WR_LINE_NUM 是 32 位字数，RD_LINE_NUM 是 256 位拍数。
    // 当前一行需要 80 拍 256 位数据，等于 640 个 32 位字。行地址步长为 640。
    localparam SIM             = 1'b0;
    localparam RAM_WIDTH       = 16'd32;
    localparam DDR_DATA_WIDTH  = DQ_WIDTH * 8;
    localparam WR_LINE_NUM     = H_NUM * PIX_WIDTH / RAM_WIDTH;
    localparam RD_LINE_NUM     = WR_LINE_NUM * RAM_WIDTH / DDR_DATA_WIDTH;
    localparam DDR_ADDR_OFFSET = RD_LINE_NUM * DDR_DATA_WIDTH / DQ_WIDTH;

    // 2  vout_clk 域识别帧起点并延迟像素请求
    // rd_rst 在帧同步上升沿让 RAM 读指针归零。rd_en 的两级寄存与像素返回时刻对齐。
    reg  rd_fsync_1d;
    reg  rd_en_1d, rd_en_2d;
    wire rd_rst;
    reg  ddr_rstn_1d, ddr_rstn_2d;

    always @(posedge vout_clk) begin
        rd_fsync_1d <= rd_fsync;
        rd_en_1d    <= rd_en;
        rd_en_2d    <= rd_en_1d;
        ddr_rstn_1d <= ddr_rstn;
        ddr_rstn_2d <= ddr_rstn_1d;
    end

    assign rd_rst = ~rd_fsync_1d & rd_fsync;

    // 3  ddr_clk 域提前一行发读请求
    // 帧同步和行有效电平分别跨域。第一级只采样，第二、三级生成上升沿脉冲。
    reg         wr_fsync_1d, wr_fsync_2d, wr_fsync_3d;
    wire        wr_rst;
    reg         wr_en_1d, wr_en_2d, wr_en_3d;
    reg         wr_trig;
    reg  [11:0] wr_line;

    // 帧开始时预取一次，后续在行有效上升沿触发。wr_line 达到 V_NUM 时停止。
    always @(posedge ddr_clk) begin
        wr_fsync_1d <= rd_fsync;
        wr_fsync_2d <= wr_fsync_1d;
        wr_fsync_3d <= wr_fsync_2d;
        wr_en_1d    <= rd_en;
        wr_en_2d    <= wr_en_1d;
        wr_en_3d    <= wr_en_2d;
        wr_trig     <= wr_rst || (~wr_en_3d && wr_en_2d && wr_line != V_NUM);
    end

    // 先清零，再计入帧首预取。第 1 至 719 个行起点各预取下一行，末行不再发请求。
    always @(posedge ddr_clk) begin
        if (wr_rst || (~ddr_rstn)) wr_line <= 12'd0;
        else if (wr_trig) wr_line <= wr_line + 12'd1;
    end

    assign wr_rst = ~wr_fsync_3d && wr_fsync_2d;

    // 4  计算 DDR3 读地址
    // 输出帧同步驱动本地帧计数。读写两侧各用自己的帧计数低位选择存储区。
    reg [FRAME_CNT_WIDTH-1'b1:0] wr_frame_cnt = 0;

    always @(posedge ddr_clk) begin
        if (wr_rst) wr_frame_cnt <= wr_frame_cnt + 1'b1;
        else wr_frame_cnt <= wr_frame_cnt;
    end

    reg [1:0] ddr_rdone_cnt;

    always @(posedge ddr_clk) begin
        if (wr_rst) ddr_rdone_cnt <= 2'd0;
        else if (ddr_rdone) ddr_rdone_cnt <= ddr_rdone_cnt + 1'b1;
        else ddr_rdone_cnt <= ddr_rdone_cnt;
    end

    // 每当 ddr_rdone 为高，帧内地址偏移就增加一个行跨度。
    reg [LINE_ADDR_WIDTH-1'b1:0] wr_cnt;

    always @(posedge ddr_clk) begin
        if (wr_rst) wr_cnt <= 22'd0;
        else if (ddr_rdone) wr_cnt <= wr_cnt + DDR_ADDR_OFFSET;
        else wr_cnt <= wr_cnt;
    end

    // 读请求直接取自 wr_trig。这里没有用 init_done 或 ddr_rrdy 对请求进行门控。
    assign ddr_rreq   = wr_trig;
    assign ddr_raddr  = {wr_frame_cnt[0], wr_cnt} + ADDR_OFFSET;
    assign ddr_rd_len = RD_LINE_NUM;

    // 5  双时钟 RAM 接收宽字，输出 32 位窄字
    // wr_addr 按 256 位递增，rd_addr 按 32 位递增。两侧指针按各自位宽循环回绕。
    reg  [8:0]  wr_addr;
    reg  [11:0] rd_addr;
    wire [RAM_WIDTH-1:0] rd_data;

    // DDR3 每返回一拍有效数据，就把 256 位宽字写入 RAM，写指针前进一步。
    always @(posedge ddr_clk) begin
        if (wr_rst) wr_addr <= (SIM == 1'b1) ? 9'd180 : 9'd0;
        else if (ddr_rdata_en) wr_addr <= wr_addr + 9'd1;
        else wr_addr <= wr_addr;
    end

    rd_fram_buf rd_fram_buf (
        .wr_data(ddr_rdata),
        .wr_addr(wr_addr),
        .wr_en  (ddr_rdata_en),
        .wr_clk (ddr_clk),
        .wr_rst (~ddr_rstn),
        .rd_addr(rd_addr),
        .rd_data(rd_data),
        .rd_clk (vout_clk),
        .rd_rst (~ddr_rstn_2d)
    );

    // 6  vout_clk 域逐像素取数
    // rd_cnt 表示一组像素内的相位，消隐时归零。rd_addr 跨行保持，只在需要新字时推进。
    reg  [1:0] rd_cnt;
    wire       read_en;

    always @(posedge vout_clk) begin
        if (rd_en) rd_cnt <= rd_cnt + 1'b1;
        else rd_cnt <= 2'd0;
    end

    always @(posedge vout_clk) begin
        if (rd_rst) rd_addr <= 'd0;
        else if (read_en) rd_addr <= rd_addr + 1'b1;
        else rd_addr <= rd_addr;
    end

    reg [PIX_WIDTH-1'b1:0] read_data;
    reg [RAM_WIDTH-1:0] rd_data_1d;

    always @(posedge vout_clk) begin
        rd_data_1d <= rd_data;
    end

    // 24 位模式用 3 个 32 位字还原 4 个像素，跨字时需要上一次的 RAM 数据。
    generate
        if (PIX_WIDTH == 6'd24) begin
            assign read_en = rd_en && (rd_cnt != 2'd3);

            always @(posedge vout_clk) begin
                if (rd_en_1d) begin
                    if (rd_cnt[1:0] == 2'd1) read_data <= rd_data[PIX_WIDTH-1:0];
                    else if (rd_cnt[1:0] == 2'd2) read_data <= {rd_data[15:0], rd_data_1d[31:PIX_WIDTH]};
                    else if (rd_cnt[1:0] == 2'd3) read_data <= {rd_data[7:0], rd_data_1d[31:16]};
                    else read_data <= rd_data_1d[31:8];
                end else read_data <= 'd0;
            end
        end else if (PIX_WIDTH == 6'd16) begin

            // 本工程取一个字 {P1, P0} 时，rd_cnt[0] 为 0，发出读请求并推进地址。
            // 下一拍相位为 1，输出 rd_data 的低半字 P0，同时寄存整个字。
            // 再下一拍相位回到 0，输出 rd_data_1d 的高半字 P1，并可请求下一字。
            assign read_en = rd_en && (rd_cnt[0] != 1'b1);

            always @(posedge vout_clk) begin
                if (rd_en_1d) begin
                    if (rd_cnt[0]) read_data <= rd_data[15:0];
                    else read_data <= rd_data_1d[31:16];
                end else read_data <= 'd0;
            end
        end else begin
            assign read_en = rd_en;

            always @(posedge vout_clk) begin
                read_data <= rd_data;
            end
        end
    endgenerate

    // 用两级寄存后的 rd_en 标记输出像素有效，后级按 vout_de 对齐图像数据。
    assign vout_de   = rd_en_2d;
    assign vout_data = read_data;

endmodule
