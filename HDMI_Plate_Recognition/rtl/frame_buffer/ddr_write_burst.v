// 将单次写突发接到 DDR3 用户接口。重点跟踪地址握手、取数请求和末拍标志。
// 本工程采用控制器主动取数的连接方式，不能直接套用通用 AXI 写通道时序。

`timescale 1ns / 1ps

module ddr_write_burst #(
    parameter CTRL_ADDR_WIDTH = 28,
    parameter MEM_DQ_WIDTH    = 16
) (
    input        clk,
    input        rst_n,
    input        wr_en,
    input  [CTRL_ADDR_WIDTH-1:0] wr_addr,
    input  [3:0] wr_id,
    input  [3:0] wr_len,
    output       wr_cmd_done,
    output       wr_ready,
    input        wr_data_en,
    input  [MEM_DQ_WIDTH*8-1:0] wr_data,
    output       wr_bac,

    // 地址通道。valid 与 ready 同时为高的时钟沿表示控制器接收地址。
    output reg [CTRL_ADDR_WIDTH-1:0] axi_awaddr = 0,
    output reg [3:0] axi_awid = 0,
    output reg [3:0] axi_awlen = 0,
    output     [2:0] axi_awsize,
    output     [1:0] axi_awburst,
    input            axi_awready,
    output reg       axi_awvalid = 0,

    // 数据通道。axi_wready 和 axi_wlast 都由 DDR3 控制器送入。
    output     [MEM_DQ_WIDTH*8-1:0] axi_wdata,
    output     [MEM_DQ_WIDTH-1:0] axi_wstrb,
    input            axi_wlast,
    output           axi_wvalid,
    input            axi_wready,
    input      [3:0] axi_bid,
    input      [1:0] axi_bresp,
    input            axi_bvalid,
    output reg       axi_bready = 1,
    output reg [2:0] test_wr_state = 0
);

    localparam DQ_NUM = MEM_DQ_WIDTH / 8;
    localparam E_IDLE = 3'd0;
    localparam E_WR   = 3'd1;
    localparam E_END  = 3'd2;

    // 顶层没有连接 awburst 和 awsize。全 1 的写掩码使全部字节有效。
    assign axi_awburst = 2'b01;
    assign axi_awsize  = 3'b110;
    assign axi_wstrb   = {MEM_DQ_WIDTH{1'b1}};
    reg [3:0] cmd_cnt;

    // 1  装入单次写突发命令
    // wr_en 装入地址、ID 和长度。没有新命令时，保持地址有效直到握手。
    // 装入新命令的分支优先，因此上游要等待前一突发结束。
    always @(posedge clk) begin
        if (!rst_n) begin
            axi_awaddr  <= 'b0;
            axi_awid    <= 4'b0;
            axi_awlen   <= 4'b0;
            axi_awvalid <= 1'b0;
        end else if (wr_en) begin
            axi_awid    <= wr_id;
            axi_awaddr  <= wr_addr;
            axi_awlen   <= wr_len;
            axi_awvalid <= 1'b1;
        end else if (axi_awvalid & axi_awready) begin
            axi_awvalid <= 1'b0;
            axi_awid    <= axi_awid;
            axi_awaddr  <= axi_awaddr;
            axi_awlen   <= axi_awlen;
        end else begin
            axi_awvalid <= axi_awvalid;
            axi_awid    <= axi_awid;
            axi_awaddr  <= axi_awaddr;
            axi_awlen   <= axi_awlen;
        end
    end

    // 复位结束后拉高 B 通道就绪信号。当前工程没有用写响应判断完成。
    always @(posedge clk) begin
        if (rst_n == 0) axi_bready <= 1'b0;
        else axi_bready <= 1'b1;
    end

    wire [3:0] trans_len  /* synthesis PAP_MARK_DEBUG="true" */;
    wire       burst_finish;
    assign trans_len = wr_len;

    // 2  区分命令计数与突发内的数据拍计数
    // cmd_cnt 在地址握手时加一，末拍传输时减一。两个条件同时成立时只执行加一分支。
    always @(posedge clk) begin
        if (!rst_n) cmd_cnt <= 4'd0;
        else begin
            if (axi_awvalid & axi_awready) cmd_cnt <= cmd_cnt + 4'd1;
            else if (axi_wlast && axi_wvalid && axi_wready) cmd_cnt <= cmd_cnt - 4'd1;
            else cmd_cnt <= cmd_cnt;
        end
    end

    reg       write_en;
    reg [3:0] axi_data_cnt;

    // write_en 记录内部传输状态，实际取数请求直接取自 axi_wready。
    always @(posedge clk) begin
        if (!rst_n) write_en <= 1'b0;
        else if (axi_awvalid & axi_awready & cmd_cnt == 4'd0) write_en <= 1'b1;
        else if (axi_wvalid && axi_data_cnt == trans_len && axi_wready) write_en <= 1'b0;
    end

    assign wr_ready = axi_wready;

    // 数据拍从 0 开始计数。长度字段为 15 时，第 16 拍对应计数值 15。
    always @(posedge clk) begin
        if (!rst_n) axi_data_cnt <= 4'd0;
        else if (cmd_cnt > 4'd1 && ~write_en) axi_data_cnt <= 4'd0;
        else begin
            if (axi_wready & axi_wvalid) begin
                if (axi_data_cnt == trans_len) axi_data_cnt <= 4'd0;
                else axi_data_cnt <= axi_data_cnt + 1'b1;
            end else axi_data_cnt <= axi_data_cnt;
        end
    end

    // 3  将取数请求和完成标志送回上层
    // 每个 axi_wready 高电平周期取走 256 位数据。中间暂停时上层 RAM 读指针也暂停。
    // burst_finish 检测 ready 的上升沿，实际完成标志 wr_cmd_done 来自 axi_wlast。
    reg axi_wready_1d;
    assign burst_finish = ~axi_wready_1d && axi_wready;

    always @(posedge clk) begin
        axi_wready_1d <= axi_wready;
    end

    // 末拍标志直接作为突发完成信号。顶层未连接这里的 axi_wvalid。
    // 由于本地 valid 等于 ready，wr_bac 的逻辑条件在确定的 0、1 输入下不会成立。
    assign wr_cmd_done = axi_wlast;
    assign axi_wdata   = wr_data;
    assign axi_wvalid  = axi_wready;
    assign wr_bac      = axi_wvalid && (~axi_wready && axi_wready_1d);

endmodule
