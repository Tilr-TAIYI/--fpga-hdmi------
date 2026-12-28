// 用两块 1024 × 8 位 RAM 保存历史行，给滑动窗口提供两个读口。
// 输入第 y 行时，taps0x 给出第 y−1 行，taps1x 给出第 y−2 行，三者列号相同。
// RAM 不随场同步清零，帧首两行还没有完整的本帧历史。
module pixel_line_delay (
    input        clock,
    input        clken,
    input        per_frame_href,
    input  [7:0] shiftin,
    output [7:0] taps0x,
    output [7:0] taps1x
);

    reg [2:0] clken_dly;
    reg [9:0] ram_rd_addr;
    reg [9:0] ram_rd_addr_d0;
    reg [9:0] ram_rd_addr_d1;
    reg [9:0] ram_rd_addr_d2;
    reg [7:0] shiftin_d0;
    reg [7:0] shiftin_d1;
    reg [7:0] shiftin_d2;
    reg [7:0] taps0x_d0;

    // 1  行有效期间每收到一个使能脉冲就前进一列。行间把读地址归零。
    always @(posedge clock) begin
        if (per_frame_href)
            if (clken) ram_rd_addr <= ram_rd_addr + 1;
            else ram_rd_addr <= ram_rd_addr;
        else ram_rd_addr <= 0;
    end

    // 2  读写共用列号，写操作按数据来源延迟
    // 在第 N 个上升沿读列 x，第二块 RAM 在 N+2 收到上一行的第 x 列，
    // 第一块 RAM 在 N+3 收到当前行的第 x 列。地址、使能和数据要一起走。
    always @(posedge clock) begin
        clken_dly <= {clken_dly[1:0], clken};
    end

    // 保留三级列地址，让每个像素写回它原来所在的列。
    always @(posedge clock) begin
        ram_rd_addr_d0 <= ram_rd_addr;
        ram_rd_addr_d1 <= ram_rd_addr_d0;
        ram_rd_addr_d2 <= ram_rd_addr_d1;
    end

    always @(posedge clock) begin
        shiftin_d0 <= shiftin;
        shiftin_d1 <= shiftin_d0;
        shiftin_d2 <= shiftin_d1;
    end

    // 3  第一块 RAM 送出上一行，同时写入延迟三级的当前行。
    pixel_line_ram u_first_line (
        .clka (clock),
        .wea  (clken_dly[2]),
        .addra(ram_rd_addr_d2),
        .dina (shiftin_d2),
        .clkb (clock),
        .addrb(ram_rd_addr),
        .doutb(taps0x)
    );

    // 4  第一块 RAM 的同步读出再寄存一次，作为第二块 RAM 的写数据。
    always @(posedge clock) begin
        taps0x_d0 <= taps0x;
    end

    // 第二块 RAM 的地址和使能都延迟两级。两块 RAM 共用当前读地址。
    pixel_line_ram u_second_line (
        .clka (clock),
        .wea  (clken_dly[1]),
        .addra(ram_rd_addr_d1),
        .dina (taps0x_d0),
        .clkb (clock),
        .addrb(ram_rd_addr),
        .doutb(taps1x)
    );

endmodule
