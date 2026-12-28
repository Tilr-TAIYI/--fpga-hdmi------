// 每个地址保存一行或一列的 10 位前景像素计数。
// A 口受使能控制写入，B 口同步读出。数组没有初值，使用前要先写入。

`timescale 1ns / 1ps

module projection_count_ram (
    input            clka,
    input            wea,
    input      [9:0] addra,
    input      [9:0] dina,
    input            clkb,
    input      [9:0] addrb,
    output reg [9:0] doutb
);

    // 10 位地址能分别容纳 640 列或 480 行。10 位计数也能容纳一整行的 640 个前景点。
    reg [9:0] mem[0:1023];

    // 写地址和读地址独立，便于读出计数、累加并写回。
    always @(posedge clka) begin
        if (wea) mem[addra] <= dina;
    end

    // 读地址在这个上升沿采样，下一次写回时要用和 doutb 对应的地址。
    always @(posedge clkb) begin
        doutb <= mem[addrb];
    end

endmodule
