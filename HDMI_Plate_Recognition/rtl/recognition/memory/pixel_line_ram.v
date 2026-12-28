// 按列地址存放 8 位像素，供相邻两行的窗口运算使用。
// A 口受使能控制写入，B 口同步读出。数组没有初值，使用前要先写入。

`timescale 1ns / 1ps

module pixel_line_ram (
    input            clka,
    input            wea,
    input      [9:0] addra,
    input      [7:0] dina,
    input            clkb,
    input      [9:0] addrb,
    output reg [7:0] doutb
);

    // 本工程把列号用作地址，640 列用到地址 0～639。行首要回到地址 0。
    reg [7:0] mem[0:1023];

    always @(posedge clka) begin
        if (wea) mem[addra] <= dina;
    end

    // 在 clkb 上升沿采样地址，doutb 在该沿之后更新。
    // pixel_line_delay 把两口接到同一时钟，写地址落后于读地址，先读历史像素再更新该列。
    always @(posedge clkb) begin
        doutb <= mem[addrb];
    end

endmodule
