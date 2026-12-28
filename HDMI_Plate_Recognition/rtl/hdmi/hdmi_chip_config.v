// 两路芯片配置共用一个 I²C 主机。先配置 MS7200，再把总线交给 MS7210。
// 主机发送寄存器命令，像素数据通过独立的并行视频接口传输。

`timescale 1ns / 1ps

module hdmi_chip_config (
    input  clk,
    input  rst_n,
    output init_over_rx,
    output init_over,
    output iic_scl,
    inout  iic_sda
);

    reg rstn_temp1, rstn_temp2;
    reg rstn;

    // 1  配置时钟域的复位
    // rst_n 拉低时异步清零第一级。后两级由 clk 采样，rstn 驱动接收端和 I²C 主机。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) rstn_temp1 <= 1'b0;
        else rstn_temp1 <= rst_n;
    end

    always @(posedge clk) begin
        rstn_temp2 <= rstn_temp1;
        rstn       <= rstn_temp2;
    end

    // 每组接口包含请求、方向、寄存器地址、写数据，以及返回的忙标志、读数据与字节脉冲。
    wire        iic_trig_rx;
    wire        w_r_rx;
    wire [15:0] addr_rx;
    wire [7:0]  data_in_rx;
    wire        busy_rx;
    wire [7:0]  data_out_rx;
    wire        byte_over_rx;

    wire        iic_trig_tx;
    wire        w_r_tx;
    wire [15:0] addr_tx;
    wire [7:0]  data_in_tx;
    wire        busy_tx;
    wire [7:0]  data_out_tx;
    wire        byte_over_tx;

    wire [7:0]  device_id;
    wire        iic_trig;
    wire        w_r;
    wire [15:0] addr  /*synthesis PAP_MARK_DEBUG="true"*/;
    wire [7:0]  data_in;
    wire        busy;
    wire [7:0]  data_out  /*synthesis PAP_MARK_DEBUG="true"*/;
    wire        byte_over  /*synthesis PAP_MARK_DEBUG="true"*/;

    // 2  接收芯片 MS7200
    // 等写表并完成后续状态检查和设置，init_over_rx 才会拉高，同时释放发送端复位。
    ms7200_config u_ms7200_config (
        .clk      (clk),
        .rstn     (rstn),
        .init_over(init_over_rx),
        .device_id(),
        .iic_trig (iic_trig_rx),
        .w_r      (w_r_rx),
        .addr     (addr_rx),
        .data_in  (data_in_rx),
        .busy     (busy_rx),
        .data_out (data_out_rx),
        .byte_over(byte_over_rx)
    );

    // 3  发送芯片 MS7210
    // 发送端 init_over 引出到顶层作状态指示。该信号不控制视频帧缓存的读写。
    ms7210_config u_ms7210_config (
        .clk      (clk),
        .rstn     (init_over_rx),
        .init_over(init_over),
        .device_id(),
        .iic_trig (iic_trig_tx),
        .w_r      (w_r_tx),
        .addr     (addr_tx),
        .data_in  (data_in_tx),
        .busy     (busy_tx),
        .data_out (data_out_tx),
        .byte_over(byte_over_tx)
    );

    // 4  请求与返回通路成对切换
    // 看 {init_over_rx, init_over}，00 选接收端，10 选发送端，11 回到接收端轮询。
    // 0x56 和 0xB2 是地址字节，主机使用位 [7:1]，最低位按本次访问方向生成。
    // 忙信号、返回数据和字节结束脉冲也按同一条件分配。
    assign device_id    = (init_over_rx == 1'b1 && init_over == 1'b0) ? 8'hB2 : 8'h56;
    assign iic_trig     = (init_over_rx == 1'b1 && init_over == 1'b0) ? iic_trig_tx : iic_trig_rx;
    assign w_r          = (init_over_rx == 1'b1 && init_over == 1'b0) ? w_r_tx : w_r_rx;
    assign addr         = (init_over_rx == 1'b1 && init_over == 1'b0) ? addr_tx : addr_rx;
    assign data_in      = (init_over_rx == 1'b1 && init_over == 1'b0) ? data_in_tx : data_in_rx;
    assign busy_tx      = (init_over_rx == 1'b1 && init_over == 1'b0) ? busy : 0;
    assign data_out_tx  = (init_over_rx == 1'b1 && init_over == 1'b0) ? data_out : 0;
    assign byte_over_tx = (init_over_rx == 1'b1 && init_over == 1'b0) ? byte_over : 0;
    assign busy_rx      = (init_over_rx == 1'b0 || init_over == 1'b1) ? busy : 0;
    assign data_out_rx  = (init_over_rx == 1'b0 || init_over == 1'b1) ? data_out : 0;
    assign byte_over_rx = (init_over_rx == 1'b0 || init_over == 1'b1) ? byte_over : 0;

    wire sda_in  /*synthesis PAP_MARK_DEBUG="true"*/;
    wire sda_out  /*synthesis PAP_MARK_DEBUG="true"*/;
    wire sda_out_en  /*synthesis PAP_MARK_DEBUG="true"*/;

    // 5  共享主机与芯片引脚
    // 每条寄存器命令含两个地址字节和一个数据字节。
    // 分频值按 25 MHz / 400 kHz 取整为 62。本板配置时钟 24.75 MHz，传输时 SCL 约 399 kHz。
    i2c_master #(
        .CLK_FRE  (27'd25_000_000),
        .IIC_FREQ (20'd400_000),
        .T_WR     (10'd1),
        .ADDR_BYTE(2'd2),
        .LEN_WIDTH(8'd3),
        .DATA_BYTE(2'd1)
    ) u_i2c_master (
        .clk       (clk),
        .rstn      (rstn),
        .device_id (device_id),
        .pluse     (iic_trig),
        .w_r       (w_r),
        .byte_len  (4'd1),
        .addr      (addr),
        .data_in   (data_in),
        .busy      (busy),
        .byte_over (byte_over),
        .data_out  (data_out),
        .scl       (iic_scl),
        .sda_in    (sda_in),
        .sda_out   (sda_out),
        .sda_out_en(sda_out_en)
    );

    // 主机释放 SDA 时，从外部引脚采样从机的响应。
    assign iic_sda = sda_out_en ? sda_out : 1'bz;
    assign sda_in  = iic_sda;

endmodule
