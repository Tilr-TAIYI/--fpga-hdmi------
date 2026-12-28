// 把帧缓存的行命令接到 DDR3 用户接口。先看命令如何分段，再分别看写、读通道。
// 本层只用 DDR3 用户时钟。一行的长度单位是数据拍，单次突发的长度编码是拍数减一。
// 写数据跟随控制器的取数请求，读数据跟随控制器的返回有效标志。

`timescale 1ns / 1ps

module ddr_burst_controller #(
    parameter CTRL_ADDR_WIDTH = 28,
    parameter MEM_DQ_WIDTH    = 16
) (
    input clk,
    input rstn,

    // 行写命令给出首地址和整行拍数。wr_data_re 控制写缓存何时提供下一拍数据。
    input         wr_cmd_en,
    input  [CTRL_ADDR_WIDTH-1:0] wr_cmd_addr,
    input  [31:0] wr_cmd_len,
    output        wr_cmd_ready,
    output        wr_cmd_done,
    output        wr_bac,
    input  [MEM_DQ_WIDTH*8-1:0] wr_ctrl_data,
    output        wr_data_re,

    // 行读命令与返回数据分开。read_en 在本层表示返回数据有效。
    input         rd_cmd_en,
    input  [CTRL_ADDR_WIDTH-1:0] rd_cmd_addr,
    input  [31:0] rd_cmd_len,
    output        rd_cmd_ready,
    output        rd_cmd_done,
    input         read_ready  /* synthesis PAP_MARK_DEBUG="true" */,
    output [MEM_DQ_WIDTH*8-1:0] read_rdata  /* synthesis PAP_MARK_DEBUG="true" */,
    output        read_en  /* synthesis PAP_MARK_DEBUG="true" */,

    // DDR3 写接口。axi_wready 请求取数，axi_wlast 标记控制器给出的末拍。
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
    input  [1:0] axi_bresp,
    input        axi_bvalid,
    output       axi_bready,

    // DDR3 读接口。地址握手后，读数据按 axi_rvalid 独立返回。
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
    input  [3:0] axi_rid,
    input  [1:0] axi_rresp
);

    // 内部命令的长度字段只有 4 位，编码为本次突发的拍数减一。
    wire       wr_en  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [CTRL_ADDR_WIDTH-1:0] wr_addr  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [3:0] wr_id  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [3:0] wr_len  /* synthesis PAP_MARK_DEBUG="true" */;
    wire       wr_done  /* synthesis PAP_MARK_DEBUG="true" */;
    wire       wr_ready  /* synthesis PAP_MARK_DEBUG="true" */;
    wire       wr_data_en  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [MEM_DQ_WIDTH*8-1:0] wr_data  /* synthesis PAP_MARK_DEBUG="true" */;
    wire       rd_en  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [CTRL_ADDR_WIDTH-1:0] rd_addr  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [3:0] rd_id  /* synthesis PAP_MARK_DEBUG="true" */;
    wire [3:0] rd_len  /* synthesis PAP_MARK_DEBUG="true" */;
    wire       rd_done_p  /* synthesis PAP_MARK_DEBUG="true" */;

    // 1  按行接收命令，按突发产生 wr_en 或 rd_en
    // 每行的 80 拍拆为 5 组，wr_len 和 rd_len 每组都填 15。
    line_burst_splitter #(
        .CTRL_ADDR_WIDTH(CTRL_ADDR_WIDTH),
        .MEM_DQ_WIDTH   (MEM_DQ_WIDTH)
    ) u_line_burst_splitter (
        .clk         (clk),
        .rstn        (rstn),
        .wr_cmd_en   (wr_cmd_en),
        .wr_cmd_addr (wr_cmd_addr),
        .wr_cmd_len  (wr_cmd_len),
        .wr_cmd_ready(wr_cmd_ready),
        .wr_cmd_done (wr_cmd_done),
        .wr_bac      (wr_bac),
        .wr_ctrl_data(wr_ctrl_data),
        .wr_data_re  (wr_data_re),
        .wr_en       (wr_en),
        .wr_addr     (wr_addr),
        .wr_id       (wr_id),
        .wr_len      (wr_len),
        .wr_data_en  (wr_data_en),
        .wr_data     (wr_data),
        .wr_ready    (wr_ready),
        .wr_done     (wr_done),

        // rd_done_p 用于安排下一次读突发，read_en 用于统计实际返回的数据拍数。
        .rd_cmd_en   (rd_cmd_en),
        .rd_cmd_addr (rd_cmd_addr),
        .rd_cmd_len  (rd_cmd_len),
        .rd_cmd_ready(rd_cmd_ready),
        .rd_cmd_done (rd_cmd_done),
        .read_en     (read_en),
        .rd_en       (rd_en),
        .rd_addr     (rd_addr),
        .rd_id       (rd_id),
        .rd_len      (rd_len),
        .rd_done_p   (rd_done_p)
    );

    // 2  单次写突发
    // wr_ready 把取数节拍传回拆分模块。wr_done 结束一次突发，wr_cmd_done 结束一整行。
    ddr_write_burst #(
        .CTRL_ADDR_WIDTH(CTRL_ADDR_WIDTH),
        .MEM_DQ_WIDTH   (MEM_DQ_WIDTH)
    ) u_ddr_write_burst (
        .clk          (clk),
        .rst_n        (rstn),
        .wr_en        (wr_en),
        .wr_addr      (wr_addr),
        .wr_id        (wr_id),
        .wr_len       (wr_len),
        .wr_cmd_done  (wr_done),
        .wr_ready     (wr_ready),
        .wr_data_en   (wr_data_en),
        .wr_data      (wr_data),
        .wr_bac       (wr_bac),
        .axi_awaddr   (axi_awaddr),
        .axi_awid     (axi_awid),
        .axi_awlen    (axi_awlen),
        .axi_awsize   (axi_awsize),
        .axi_awburst  (axi_awburst),
        .axi_awready  (axi_awready),
        .axi_awvalid  (axi_awvalid),
        .axi_wdata    (axi_wdata),
        .axi_wstrb    (axi_wstrb),
        .axi_wlast    (axi_wlast),
        .axi_wvalid   (axi_wvalid),
        .axi_wready   (axi_wready),
        .axi_bid      (axi_bid),
        .axi_bresp    (axi_bresp),
        .axi_bvalid   (axi_bvalid),
        .axi_bready   (axi_bready),
        .test_wr_state()
    );

    // 3  单次读突发
    // rd_done_p 通知上层安排后续地址。整行数据是否到齐由拆分模块统计 read_en 决定。
    ddr_read_burst #(
        .CTRL_ADDR_WIDTH(CTRL_ADDR_WIDTH),
        .MEM_DQ_WIDTH   (MEM_DQ_WIDTH)
    ) u_ddr_read_burst (
        .clk  (clk),
        .rst_n(rstn),

        // 此处 rd_en 启动一次读突发，read_en 则从 read_rdata_en 接收数据有效标志。
        .read_addr    (rd_addr),
        .read_id      (rd_id),
        .read_len     (rd_len),
        .read_en      (rd_en),
        .read_done_p  (rd_done_p),
        .read_ready   (read_ready),
        .read_rdata   (read_rdata),
        .read_rdata_en(read_en),
        .axi_araddr   (axi_araddr),
        .axi_arid     (axi_arid),
        .axi_arlen    (axi_arlen),
        .axi_arsize   (axi_arsize),
        .axi_arburst  (axi_arburst),
        .axi_arvalid  (axi_arvalid),
        .axi_arready  (axi_arready),
        .axi_rready   (axi_rready),
        .axi_rdata    (axi_rdata),
        .axi_rvalid   (axi_rvalid),
        .axi_rlast    (axi_rlast),
        .axi_rid      (axi_rid),
        .axi_rresp    (axi_rresp)
    );

endmodule
