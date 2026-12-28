// I²C 主机按字节收发寄存器地址和数据。把一次操作分成起始、发送、应答、接收与停止。

`timescale 1ns / 1ps

module i2c_master #(
    parameter CLK_FRE   = 27'd50_000_000,
    parameter IIC_FREQ  = 20'd400_000,
    parameter T_WR      = 10'd5,
    parameter ADDR_BYTE = 2'd1,
    parameter LEN_WIDTH = 8'd3,
    parameter DATA_BYTE = 2'd1
) (
    input            clk,
    input            rstn,
    input            pluse,
    input      [7:0] device_id,
    input            w_r,
    input      [LEN_WIDTH:0] byte_len,
    input      [ADDR_BYTE*8-1:0] addr,
    input      [7:0] data_in,
    output reg       busy = 0,
    output reg       byte_over = 0,
    output reg [7:0] data_out,
    output           scl,
    input            sda_in,
    output reg       sda_out = 1'b1,
    output           sda_out_en
);

    // 1  在 clk 域产生各总线相位的单拍使能
    // 本工程 CLK_DIV 为 62，DATA_SET 为 15。fre_cnt 依次经过 14、30、45、61，
    // 分别产生 start_h、half_cycle、dsu、full_cycle。SCL 在半周期和整周期处翻转。
    localparam        CLK_DIV      = CLK_FRE / IIC_FREQ;
    localparam        ID_ADDR_BYTE = ADDR_BYTE + 1'b1;
    localparam        DATA_SET     = CLK_DIV >> 2;
    localparam        T_WR_DELAY   = T_WR * CLK_FRE / 1000_000;
    reg        [20:0] fre_cnt;

    always @(posedge clk) begin
        if (!rstn) fre_cnt <= #1 21'd0;
        else if (fre_cnt == CLK_DIV - 1'b1) fre_cnt <= #1 21'd0;
        else fre_cnt <= #1 fre_cnt + 1'b1;
    end

    wire full_cycle;
    wire half_cycle;

    // 一周期内设置四个时刻，分别用于改变 SDA、采样和切换 SCL。
    assign full_cycle = (fre_cnt == CLK_DIV - 1'b1) ? 1'b1 : 1'b0;
    assign half_cycle = (fre_cnt == (CLK_DIV >> 1'b1) - 1'b1) ? 1'b1 : 1'b0;
    wire start_h;
    wire dsu;
    assign start_h = (fre_cnt == DATA_SET - 1'b1) ? 1'b1 : 1'b0;
    assign dsu     = (fre_cnt == (CLK_DIV >> 1'b1) + DATA_SET - 1'b1) ? 1'b1 : 1'b0;

    // 2  接收一次寄存器访问请求
    // 将 pluse 的上升沿锁存为 start_en，等到 full_cycle 再启动。
    // w_r 为 1 表示写，为 0 表示读。寄存器地址和数据在发送各字节时取用。
    wire start;
    reg  start_en;
    reg  pluse_1d, pluse_2d, pluse_3d;

    always @(posedge clk) begin
        if (!rstn) begin
            pluse_1d <= #1 1'b0;
            pluse_2d <= #1 1'b0;
            pluse_3d <= #1 1'b0;
        end else begin
            pluse_1d <= #1 pluse;
            pluse_2d <= #1 pluse_1d;
            pluse_3d <= #1 pluse_2d;
        end
    end

    always @(posedge clk) begin
        if (start || (!rstn)) start_en <= #1 1'b0;
        else if (~pluse_3d & pluse_2d) start_en <= #1 1'b1;
        else start_en <= #1 start_en;
    end

    assign start = (start_en & full_cycle) ? 1'b1 : 1'b0;
    reg w_r_1d = 1'b0, w_r_2d = 1'b0;

    always @(posedge clk) begin
        if (!rstn) begin
            w_r_1d <= #1 1'b0;
            w_r_2d <= #1 1'b0;
        end else begin
            w_r_1d <= #1 w_r;
            w_r_2d <= #1 w_r_1d;
        end
    end

    // 3  组织发送、接收与应答阶段
    // S_ACK 让出 SDA 给从机，R_ACK 由主机回应读出的字节。
    // 当前状态机按总线相位推进，S_ACK 中没有根据 SDA 的应答电平重试。
    localparam       IDLE    = 3'd0;
    localparam       S_START = 3'd1;
    localparam       SEND    = 3'd2;
    localparam       S_ACK   = 3'd3;
    localparam       RECEIV  = 3'd4;
    localparam       R_ACK   = 3'd5;
    localparam       STOP    = 3'd6;
    reg        [2:0] state;
    reg        [2:0] state_n;
    reg        [2:0] trans_bit = 3'd0;
    reg        [LEN_WIDTH:0] trans_byte = 5'd0;
    reg        [LEN_WIDTH:0] trans_byte_max = 5'd0;
    reg              restart = 1'b0;
    reg        [7:0] send_data = 8'd0;
    reg        [7:0] receiv_data = 8'd0;
    reg              trans_en = 0;
    reg              trans_over = 0;
    reg              scl_out = 1'b1  /*synthesis PAP_MARK_DEBUG="true"*/;
    assign scl = scl_out;

    // 按状态和分频相位产生外部 SCL。
    always @(posedge clk) begin
        if (start) trans_en <= #1 1'b1;
        else if (state == STOP && start_h) trans_en <= #1 1'b0;
        else trans_en <= #1 trans_en;
    end

    // 4  在 STOP 后计入访问间隔
    // 读写共用等待计数器。busy 在间隔结束后才拉低，上层以此下降沿推进下一条命令。
    reg        twr_en = 0;
    reg [26:0] twr_cnt = 0;

    always @(posedge clk) begin
        if (state == STOP && dsu) twr_en <= #1 1'b1;
        else if (twr_cnt == T_WR_DELAY) twr_en <= #1 1'b0;
        else twr_en <= #1 twr_en;
    end

    always @(posedge clk) begin
        if (twr_en) begin
            if (twr_cnt == T_WR_DELAY) twr_cnt <= #1 1'b0;
            else twr_cnt <= #1 twr_cnt + 1'b1;
        end else twr_cnt <= #1 twr_cnt;
    end

    always @(posedge clk) begin
        if (start_en) busy <= #1 1'b1;
        else if (twr_cnt == T_WR_DELAY) busy <= #1 1'b0;
        else busy <= #1 busy;
    end

    always @(posedge clk) begin
        if (trans_en) begin
            if (half_cycle || full_cycle) scl_out <= ~scl_out;
            else scl_out <= scl_out;
        end else scl_out <= 1'b1;
    end

    // 等待从机应答或接收数据时，主机释放 SDA。
    assign sda_out_en = ((state == S_ACK) || (state == RECEIV)) ? 1'b0 : 1'b1;

    // 5  按传输顺序选择字节
    // 本工程 ADDR_BYTE 为 2。先发设备写地址，再发寄存器低字节、寄存器高字节。
    // 写操作接着发数据。读操作插入重复起始，再发设备读地址。
    always @(posedge clk) begin
        if (start) send_data <= #1{device_id[7:1], 1'b0};
        else if (state == S_ACK && full_cycle) begin
            if (ADDR_BYTE == 2'd1) begin
                case (trans_byte)
                    5'd0:    send_data <= #1{device_id[7:1], 1'b0};
                    5'd1:    send_data <= #1 addr[7:0];
                    5'd2:    send_data <= #1 (w_r_2d) ? data_in : {device_id[7:1], 1'b1};
                    default: send_data <= #1 data_in;
                endcase
            end else begin
                case (trans_byte)
                    5'd0:    send_data <= #1{device_id[7:1], 1'b0};
                    5'd1:    send_data <= #1 addr[7:0];
                    5'd2:    send_data <= #1 addr[15:8];
                    5'd3:    send_data <= #1 (w_r_2d) ? data_in : {device_id[7:1], 1'b1};
                    default: send_data <= #1 data_in;
                endcase
            end
        end else send_data <= #1 send_data;
    end

    // 读操作还要再次发送设备地址，因此总字节数与写操作不同。
    always @(posedge clk) begin
        if (start) begin
            if (w_r_2d) trans_byte_max <= #1 ADDR_BYTE + byte_len + 2'd1;
            else trans_byte_max <= #1 ADDR_BYTE + byte_len + 2'd2;
        end else trans_byte_max <= #1 trans_byte_max;
    end

    // 6  在 SDA 上逐位传输
    // 每个字节内部高位先发。起始和停止条件在 SCL 为高时改变 SDA。
    always @(posedge clk) begin
        case (state)
            IDLE: begin
                sda_out <= #1 1'b1;
            end
            S_START: begin
                if (start_h) sda_out <= #1 1'b0;
                else if (dsu) sda_out <= #1 send_data[7-trans_bit];
                else sda_out <= #1 sda_out;
            end
            SEND: begin
                sda_out <= #1 send_data[7-trans_bit];
            end
            S_ACK: begin
                if (trans_byte == ID_ADDR_BYTE && dsu && !w_r_2d) sda_out <= #1 1'b1;
                else sda_out <= #1 1'h0;
            end
            R_ACK: begin
                if (trans_byte < trans_byte_max) sda_out <= #1 1'b0;
                else begin
                    if (dsu) sda_out <= #1 1'b0;
                    else sda_out <= #1 1'b1;
                end
            end
            STOP: begin
                if (start_h) sda_out <= #1 1'b1;
                else sda_out <= #1 sda_out;
            end
            default: sda_out <= #1 1'b1;
        endcase
    end

    // 逐位移入接收寄存器。收满一个字节再更新 data_out。
    always @(posedge clk) begin
        if (state == RECEIV) begin
            if (full_cycle) receiv_data <= #1{receiv_data[6:0], sda_in};
            else receiv_data <= #1 receiv_data;
        end else receiv_data <= #1 8'd0;
    end

    always @(posedge clk) begin
        if (state == RECEIV && trans_bit == 3'd7 && half_cycle) data_out <= #1 receiv_data;
        else data_out <= #1 data_out;
    end

    // byte_over 标识单个字节结束，busy 标识整次访问的占用状态。
    always @(posedge clk) begin
        if (w_r_2d) begin
            if (trans_byte > ID_ADDR_BYTE - 1'b1 && dsu && trans_bit == 3'd7) byte_over <= #1 1'b1;
            else byte_over <= #1 1'b0;
        end else begin
            if (trans_byte > ID_ADDR_BYTE && dsu && trans_bit == 3'd7) byte_over <= #1 1'b1;
            else byte_over <= #1 1'b0;
        end
    end

    // 位计数到 7 后回绕，字节计数在每个字节的最后一位推进。
    always @(posedge clk) begin
        if (state == SEND || state == RECEIV) begin
            if (dsu) trans_bit <= #1 trans_bit + 1'b1;
            else trans_bit <= #1 trans_bit;
        end else trans_bit <= #1 3'd0;
    end

    always @(posedge clk) begin
        if (start) trans_byte <= #1 5'd0;
        else if (state == SEND || state == RECEIV) begin
            if (dsu && trans_bit == 3'd7) trans_byte <= #1 trans_byte + 1'b1;
            else trans_byte <= #1 trans_byte;
        end else trans_byte <= #1 trans_byte;
    end

    always @(posedge clk) begin
        if (!rstn) state <= #1 IDLE;
        else state <= #1 state_n;
    end

    // 7  状态转移
    // 收发完 8 位后进入对应的应答阶段。读操作在地址写完时由 S_ACK 跳回 S_START。
    // 接收最后一个数据字节后，经 R_ACK 和 STOP 回到空闲。
    always @(*) begin
        state_n = state;
        case (state)
            IDLE: begin
                if (start) state_n = S_START;
                else state_n = state;
            end
            S_START: begin
                if (dsu) state_n = SEND;
                else state_n = state;
            end
            SEND: begin
                if (trans_bit == 3'd7 & dsu) state_n = S_ACK;
                else state_n = state;
            end
            S_ACK: begin
                if (dsu) begin
                    if (w_r_2d) begin
                        if (trans_byte < ID_ADDR_BYTE) state_n = SEND;
                        else if (trans_byte < trans_byte_max) state_n = SEND;
                        else state_n = STOP;
                    end else begin
                        if (trans_byte < ID_ADDR_BYTE) state_n = SEND;
                        else if (trans_byte == ID_ADDR_BYTE) state_n = S_START;
                        else state_n = RECEIV;
                    end
                end else state_n = state;
            end
            RECEIV: begin
                if (trans_bit == 3'd7 & dsu) state_n = R_ACK;
                else state_n = state;
            end
            R_ACK: begin
                if (dsu) begin
                    if (trans_byte < trans_byte_max) state_n = RECEIV;
                    else state_n = STOP;
                end else state_n = state;
            end
            STOP: begin
                if (dsu) state_n = IDLE;
                else state_n = state;
            end
            default: state_n = IDLE;
        endcase
    end

endmodule
