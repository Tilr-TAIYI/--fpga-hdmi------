// 发出一次 DDR3 读地址，按控制器给出的有效信号转发读数据。
// 读命令之间的等待时间和读数据实际返回的时间要分别观察。

`timescale 1ns / 1ps

module ddr_read_burst #(
    parameter CTRL_ADDR_WIDTH = 28,
    parameter MEM_DQ_WIDTH    = 16
) (
    input clk,
    input rst_n,

    // read_en 触发新地址。read_done_p 告知上层可以推进突发调度。
    input      [CTRL_ADDR_WIDTH-1:0] read_addr,
    input      [3:0] read_id,
    input      [3:0] read_len,
    input            read_en,
    output reg       read_done_p = 0,
    input            read_ready,
    output     [MEM_DQ_WIDTH*8-1:0] read_rdata,
    output           read_rdata_en,
    output reg [CTRL_ADDR_WIDTH-1:0] axi_araddr = 0,
    output reg [3:0] axi_arid = 0,
    output reg [3:0] axi_arlen = 0,
    output     [2:0] axi_arsize,
    output     [1:0] axi_arburst,
    output reg       axi_arvalid = 0,
    input            axi_arready,
    output           axi_rready,
    input      [MEM_DQ_WIDTH*8-1:0] axi_rdata,
    input            axi_rvalid,
    input            axi_rlast,
    input      [3:0] axi_rid,
    input      [1:0] axi_rresp
);

    localparam E_IDLE = 3'd0;
    localparam E_RD   = 3'd1;
    localparam E_END  = 3'd2;
    localparam DQ_NUM = MEM_DQ_WIDTH / 8;

    // 这里给出固定的突发属性，工程顶层没有连接这两个输出。
    assign axi_arburst = 2'b01;
    assign axi_arsize  = 3'b110;
    reg [2:0] test_rd_state;
    reg [3:0] rd_delay_cnt;

    // 1  调度一次读突发
    // E_IDLE 采样命令，E_RD 等待地址握手，E_END 拉开相邻地址请求的间隔。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) test_rd_state <= E_IDLE;
        else begin
            case (test_rd_state)
                E_IDLE: begin
                    if (read_en) test_rd_state <= E_RD;
                end
                E_RD: begin
                    if (axi_arvalid & axi_arready) test_rd_state <= E_END;
                end
                E_END: begin
                    if (rd_delay_cnt == 4'd15) test_rd_state <= E_IDLE;
                end
                default: test_rd_state <= E_IDLE;
            endcase
        end
    end

    // E_END 内从 0 数到 15，共 16 个用户时钟周期。计数与 axi_rvalid 无关。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) rd_delay_cnt <= 4'b0;
        else if ((test_rd_state == E_END)) rd_delay_cnt <= rd_delay_cnt + 1'b1;
        else rd_delay_cnt <= 4'b0;
    end

    // 2  发出地址
    // 在空闲状态采样首地址、ID 和长度。等待地址握手时保持这些字段不变。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            axi_araddr <= {CTRL_ADDR_WIDTH{1'b0}};
            axi_arid   <= 4'b0;
            axi_arlen  <= 4'b0;
        end else if ((test_rd_state == E_IDLE) & read_en) begin
            axi_arid   <= read_id;
            axi_araddr <= read_addr;
            axi_arlen  <= read_len;
        end
    end

    // E_RD 中保持地址有效直到握手。等待计数结束后，read_done_p 拉高一个周期。
    // 这个脉冲没有使用 axi_rlast，不能用来判定数据已经全部返回。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            axi_arvalid <= 1'b0;
            read_done_p <= 1'b0;
        end else begin
            case (test_rd_state)
                E_IDLE: begin
                    read_done_p <= 1'b0;
                    axi_arvalid <= 1'b0;
                end
                E_RD: begin
                    axi_arvalid <= 1'b1;
                    if (axi_arvalid & axi_arready) axi_arvalid <= 1'b0;
                end
                E_END: begin
                    axi_arvalid <= 1'b0;
                    if (rd_delay_cnt == 4'd15) read_done_p <= 1'b1;
                end
                default: begin
                    axi_arvalid <= 1'b0;
                    read_done_p <= 1'b0;
                end
            endcase
        end
    end

    // 3  直接转发返回数据
    // 每个 axi_rvalid 高电平周期写入一个宽字，即本工程的 16 个 RGB565 像素。
    // read_ready 没有控制 axi_rready，接收端必须能接住连续返回的数据。
    assign axi_ready     = read_ready;
    assign read_rdata    = axi_rdata;
    assign read_rdata_en = axi_rvalid;
    assign axi_rready    = 1'b1;

endmodule
