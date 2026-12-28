// 帧缓存连接三个时钟域。输入端按像素写，DDR3 按突发传输，输出端按显示时序取像素。
// 写入  wr_data → frame_write_buffer → ddr_burst_controller → axi_wdata
// 读出  axi_rdata → ddr_burst_controller → frame_read_buffer → vout_data
// 两个双时钟 RAM 传递像素数据，帧同步和行触发各自通过寄存器链跨域。

`timescale 1ns / 1ps

module video_frame_buffer #(
    parameter MEM_ROW_WIDTH    = 15,
    parameter MEM_COLUMN_WIDTH = 10,
    parameter MEM_BANK_WIDTH   = 3,
    parameter CTRL_ADDR_WIDTH  = MEM_ROW_WIDTH + MEM_BANK_WIDTH + MEM_COLUMN_WIDTH,
    parameter MEM_DQ_WIDTH     = 32,
    parameter H_NUM            = 12'd1280,
    parameter V_NUM            = 12'd720,
    parameter PIX_WIDTH        = 16
) (
    // 输入像素域。wr_fsync 标记帧边界，wr_en 为高时采集一个像素。
    input      vin_clk,
    input      wr_fsync,
    input      wr_en,
    input      [PIX_WIDTH-1'b1:0] wr_data,
    output reg init_done = 0,

    // 存储器用户时钟域。顶层用 DDR3 初始化完成信号作为这里的低有效复位输入。
    input ddr_clk,
    input ddr_rstn,

    // 显示像素域。rd_en 请求像素，后级按 vout_de 取走有效结果。
    input  vout_clk,
    input  rd_fsync,
    input  rd_en,
    output vout_de,
    output [PIX_WIDTH-1'b1:0] vout_data,

    // 写地址和写数据分开传递。这个 DDR3 控制器从内部给出写突发末拍标志。
    output [CTRL_ADDR_WIDTH-1:0] axi_awaddr,
    output [3:0] axi_awid,
    output [3:0] axi_awlen,
    output [2:0] axi_awsize,
    output [1:0] axi_awburst,
    input        axi_awready,
    output       axi_awvalid,
    output [MEM_DQ_WIDTH*8-1:0] axi_wdata,
    output [MEM_DQ_WIDTH-1:0] axi_wstrb,
    input        axi_wlast,
    output       axi_wvalid,
    input        axi_wready,
    input  [3:0] axi_bid,

    // 读地址通道发出请求，读数据通道用 axi_rvalid 指示返回数据有效。
    output [CTRL_ADDR_WIDTH-1:0] axi_araddr,
    output [3:0] axi_arid,
    output [3:0] axi_arlen,
    output [2:0] axi_arsize,
    output [1:0] axi_arburst,
    output       axi_arvalid,
    input        axi_arready,
    output       axi_rready,
    input  [MEM_DQ_WIDTH*8-1:0] axi_rdata,
    input        axi_rvalid,
    input        axi_rlast,
    input  [3:0] axi_rid
);

    // 1  帧地址和行命令
    // 一行 1280 × 16 位，占 640 个 32 位地址单位。第 y 行从帧首偏移 y × 640。
    // 低 22 位保存帧内偏移，地址位 22 选择帧区。读写两端各自计帧，按各自的 VS 翻转。
    parameter LEN_WIDTH       = 32;
    parameter LINE_ADDR_WIDTH = 22;
    parameter FRAME_CNT_WIDTH = CTRL_ADDR_WIDTH - LINE_ADDR_WIDTH;
    wire      ddr_wreq;
    wire      [CTRL_ADDR_WIDTH-1'b1:0] ddr_waddr;
    wire      [LEN_WIDTH-1'b1:0] ddr_wr_len;
    wire      ddr_wrdy;
    wire      ddr_wdone;
    wire      [8*MEM_DQ_WIDTH-1:0] ddr_wdata;
    wire      ddr_wdata_req;

    wire rd_cmd_en;
    wire [CTRL_ADDR_WIDTH-1:0] rd_cmd_addr;
    wire [LEN_WIDTH-1'b1:0] rd_cmd_len;
    wire rd_cmd_ready;
    wire rd_cmd_done;
    wire read_ready = 1'b1;
    wire [MEM_DQ_WIDTH*8-1:0] read_rdata;
    wire read_en;
    wire ddr_wr_bac;

    // 2  输入时钟域 → DDR3 用户时钟域
    // 每行 1280 个 RGB565 像素先拼成 640 个 32 位字，再从宽端读出 80 拍 256 位数据。
    frame_write_buffer #(
        .ADDR_WIDTH     (CTRL_ADDR_WIDTH),
        .ADDR_OFFSET    (32'd0),
        .H_NUM          (H_NUM),
        .V_NUM          (V_NUM),
        .DQ_WIDTH       (MEM_DQ_WIDTH),
        .LEN_WIDTH      (LEN_WIDTH),
        .PIX_WIDTH      (PIX_WIDTH),
        .LINE_ADDR_WIDTH(LINE_ADDR_WIDTH),
        .FRAME_CNT_WIDTH(FRAME_CNT_WIDTH)
    ) u_frame_write_buffer (
        .ddr_clk      (ddr_clk),
        .ddr_rstn     (ddr_rstn),
        .wr_clk       (vin_clk),
        .wr_fsync     (wr_fsync),
        .wr_en        (wr_en),
        .wr_data      (wr_data),
        .rd_bac       (ddr_wr_bac),
        .ddr_wreq     (ddr_wreq),
        .ddr_waddr    (ddr_waddr),
        .ddr_wr_len   (ddr_wr_len),
        .ddr_wrdy     (ddr_wrdy),
        .ddr_wdone    (ddr_wdone),
        .ddr_wdata    (ddr_wdata),
        .ddr_wdata_req(ddr_wdata_req),
        .frame_wcnt   (),
        .frame_wirq   (frame_wirq)
    );

    // init_done 记住写端出现过 frame_wirq。ddr_rstn 则来自 DDR3 的硬件初始化完成信号。
    always @(posedge ddr_clk) begin
        if (frame_wirq) init_done <= 1'b1;
        else init_done <= init_done;
    end

    // 3  DDR3 用户时钟域 → 显示时钟域
    // 帧开始预取首行，显示当前行时预取下一行。rd_en 经两级寄存后成为 vout_de。
    // 当前 frame_read_buffer 保留了 init_done 端口，内部没有用它阻止读请求。
    frame_read_buffer #(
        .ADDR_WIDTH     (CTRL_ADDR_WIDTH),
        .ADDR_OFFSET    (32'h0000_0000),
        .H_NUM          (H_NUM),
        .V_NUM          (V_NUM),
        .DQ_WIDTH       (MEM_DQ_WIDTH),
        .LEN_WIDTH      (LEN_WIDTH),
        .PIX_WIDTH      (PIX_WIDTH),
        .LINE_ADDR_WIDTH(LINE_ADDR_WIDTH),
        .FRAME_CNT_WIDTH(FRAME_CNT_WIDTH)
    ) u_frame_read_buffer (
        .ddr_clk     (ddr_clk),
        .ddr_rstn    (ddr_rstn),
        .vout_clk    (vout_clk),
        .rd_fsync    (rd_fsync),
        .rd_en       (rd_en),
        .vout_de     (vout_de),
        .vout_data   (vout_data),
        .init_done   (init_done),
        .ddr_rreq    (rd_cmd_en),
        .ddr_raddr   (rd_cmd_addr),
        .ddr_rd_len  (rd_cmd_len),
        .ddr_rrdy    (rd_cmd_ready),
        .ddr_rdone   (rd_cmd_done),
        .ddr_rdata   (read_rdata),
        .ddr_rdata_en(read_en)
    );

    // 4  DDR3 行命令 → 突发传输
    // wr_cmd_len 和 rd_cmd_len 均以 256 位数据拍计数。每行 80 拍，分成 5 个 16 拍突发。
    // 行触发没有排队机制，正常工作要求前一行在下一次同方向触发前完成。
    ddr_burst_controller #(
        .CTRL_ADDR_WIDTH(CTRL_ADDR_WIDTH),
        .MEM_DQ_WIDTH   (MEM_DQ_WIDTH)
    ) u_ddr_burst_controller (
        .clk         (ddr_clk),
        .rstn        (ddr_rstn),
        .wr_cmd_en   (ddr_wreq),
        .wr_cmd_addr (ddr_waddr),
        .wr_cmd_len  (ddr_wr_len),
        .wr_cmd_ready(ddr_wrdy),
        .wr_cmd_done (ddr_wdone),
        .wr_bac      (ddr_wr_bac),
        .wr_ctrl_data(ddr_wdata),
        .wr_data_re  (ddr_wdata_req),
        .rd_cmd_en   (rd_cmd_en),
        .rd_cmd_addr (rd_cmd_addr),
        .rd_cmd_len  (rd_cmd_len),
        .rd_cmd_ready(rd_cmd_ready),
        .rd_cmd_done (rd_cmd_done),
        .read_ready  (read_ready),
        .read_rdata  (read_rdata),
        .read_en     (read_en),

        // 连接 DDR3 的写通道。B 通道输入在这里接常量，写完成判据见 ddr_write_burst。
        .axi_awaddr (axi_awaddr),
        .axi_awid   (axi_awid),
        .axi_awlen  (axi_awlen),
        .axi_awsize (axi_awsize),
        .axi_awburst(axi_awburst),
        .axi_awready(axi_awready),
        .axi_awvalid(axi_awvalid),
        .axi_wdata  (axi_wdata),
        .axi_wstrb  (axi_wstrb),
        .axi_wlast  (axi_wlast),
        .axi_wvalid (axi_wvalid),
        .axi_wready (axi_wready),
        .axi_bid    (4'd0),
        .axi_bresp  (2'd0),
        .axi_bvalid (1'b0),
        .axi_bready (),

        // 把读地址送往控制器，将返回的读数据及有效标志送回 frame_read_buffer。
        .axi_araddr (axi_araddr),
        .axi_arid   (axi_arid),
        .axi_arlen  (axi_arlen),
        .axi_arsize (axi_arsize),
        .axi_arburst(axi_arburst),
        .axi_arvalid(axi_arvalid),
        .axi_arready(axi_arready),
        .axi_rready (axi_rready),
        .axi_rdata  (axi_rdata),
        .axi_rvalid (axi_rvalid),
        .axi_rlast  (axi_rlast),
        .axi_rid    (axi_rid),
        .axi_rresp  (2'd0)
    );

endmodule
