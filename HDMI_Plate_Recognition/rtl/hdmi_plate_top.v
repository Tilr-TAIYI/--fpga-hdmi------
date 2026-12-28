// 入口  HDMI 输入和输出均为 1280 × 720 逐行、60 Hz。板上 MS7200 解码，MS7210 发送。
//
// 先沿一行像素读代码，三个时钟域通过帧缓存交换数据。
//
//   pixclk_in       MS7200  → 输入寄存 → RGB888 取高位 → write_rgb565
//                                                           ↓
//   core_clk        帧缓存写通道 → DDR3 存储 → 帧缓存读通道
//                                                   ↓
//   pix_clk         read_rgb565 → plate_roi_overlay → overlay_rgb565 → MS7210
//                         ↑
//                   video_timing_720p 用 de_re 请求下一批像素
//
// 从哪里开始
//   看视频通路    在本文件找 u_video_frame_buffer、u_plate_roi_overlay 和输出寄存器。
//   看识别算法    从 plate_roi_overlay 进入 plate_recognition，再沿 u1 到 u4 阅读。
//   看上电顺序    locked → startup_ready → ddr_init_done → display_rst_n。
//   看时钟约束    对照 constraints/board_FBG676.fdc 末尾的时钟定义和同步入口。
//   看芯片配置    在 rtl/hdmi 下找 hdmi_chip_config，沿 I²C 跟踪两颗芯片的配置。

`timescale 1ns / 1ps

module hdmi_plate_top #(
    parameter MEM_ROW_ADDR_WIDTH = 15,
    parameter MEM_COL_ADDR_WIDTH = 10,
    parameter MEM_BADDR_WIDTH    = 3,
    parameter MEM_DQ_WIDTH       = 32,
    parameter MEM_DQS_WIDTH      = 32 / 8
) (
    // 板上时钟。sys_clk 为 27 MHz，clk_p 和 clk_n 为 125 MHz 差分参考。
    input sys_clk,
    input clk_p,
    input clk_n,
    input rst_in,  // C22 板级预留按键，未接入复位链。

    // 外部 DDR3 总线。DQ 为 32 位，每 8 位数据共用一组 DQS。
    output     mem_rst_n,
    output     mem_ck,
    output     mem_ck_n,
    output     mem_cke,
    output     mem_cs_n,
    output     mem_ras_n,
    output     mem_cas_n,
    output     mem_we_n,
    output     mem_odt,
    output     [MEM_ROW_ADDR_WIDTH-1:0] mem_a,
    output     [MEM_BADDR_WIDTH-1:0] mem_ba,
    inout      [MEM_DQ_WIDTH/8-1:0] mem_dqs,
    inout      [MEM_DQ_WIDTH/8-1:0] mem_dqs_n,
    inout      [MEM_DQ_WIDTH-1:0] mem_dq,
    output     [MEM_DQ_WIDTH/8-1:0] mem_dm,
    output reg heart_beat_led,
    output     ddr_init_done,

    // MS7210 在板上完成 HDMI 发送。FPGA 提供像素时钟和并行 RGB888。
    output           pix_clk,
    output reg       vs_out,
    output reg       hs_out,
    output reg       de_out,
    output reg [7:0] r_out,
    output reg [7:0] g_out,
    output reg [7:0] b_out,

    // MS7200 解码后的并行视频。每个像素的红、绿、蓝分量各占 8 位。
    input       pixclk_in,
    input       vs_in,
    input       hs_in,
    input       de_in,
    input [7:0] r_in,
    input [7:0] g_in,
    input [7:0] b_in,

    // 通过 I²C 配置外部芯片。rstn_out 低电平复位。
    output hd_scl,
    inout  hd_sda,
    output rstn_out,
    output init_over_rx,
    output hdmi_int_led
);

    // 地址宽度由行地址、列地址和 Bank 地址宽度相加得到。
    parameter CTRL_ADDR_WIDTH = MEM_ROW_ADDR_WIDTH + MEM_BADDR_WIDTH + MEM_COL_ADDR_WIDTH;
    // TH_1S 是翻转门限。在 125 MHz 下每隔约 0.264 秒翻转一次，完整亮灭约 0.528 秒。
    parameter TH_1S = 27'd33000000;

    // 课堂实验入口。每次只改一个常量，完成编译与下载后观察画面。
    //   LPR_ENABLE = 0           跳过识别，仍可单独显示黄色窗口。
    //   LPR_OVERLAY_ONLY = 1   仅用识别标记色替换原像素，保留背景。
    //   LPR_DEBUG_ROI_BORDER = 0 隐藏黄色窗口，识别范围不变。
    //   LPR_DEBUG_VIEW = 0 / 1 / 2 依次显示识别结果、黑白二值图、品红色前景。
    //   LPR_PLATE_CB_THRESHOLD 只影响后两种调试画面。定位阈值见 u1_pixel_threshold。
    localparam       LPR_ENABLE             = 1'b1;
    localparam       LPR_OVERLAY_ONLY       = 1'b1;
    localparam       LPR_DEBUG_ROI_BORDER   = 1'b1;
    localparam [1:0] LPR_DEBUG_VIEW         = 2'd0;
    localparam [7:0] LPR_PLATE_CB_THRESHOLD = 8'd150;

    // HDMI 配置和 DDR3 控制器共用 PLL 锁定后的复位计数。
    reg [15:0] startup_count;
    reg        startup_ready;

    // 帧缓存以 write_rgb565 接收像素，以 read_rgb565 返回像素。overlay_* 是叠加结果。
    wire [15:0] read_rgb565;
    wire [15:0] write_rgb565  /*synthesis PAP_MARK_DEBUG="1"*/;
    wire        overlay_vsync;
    wire        overlay_href;
    wire        overlay_valid;
    wire [15:0] overlay_rgb565;
    wire        de_re;

    // DDR3 写通道。AW 发送首地址和长度，W 传输数据，每拍 256 位正好装下 16 个像素。
    wire [CTRL_ADDR_WIDTH-1:0] axi_awaddr;
    wire       axi_awuser_ap;
    wire [3:0] axi_awuser_id;
    wire [3:0] axi_awlen;
    wire       axi_awready;  /*synthesis PAP_MARK_DEBUG="1"*/
    wire       axi_awvalid;  /*synthesis PAP_MARK_DEBUG="1"*/
    wire [MEM_DQ_WIDTH*8-1:0] axi_wdata;
    wire [MEM_DQ_WIDTH*8/8-1:0] axi_wstrb;
    wire       axi_wready;  /*synthesis PAP_MARK_DEBUG="1"*/
    wire [3:0] axi_wusero_id;
    wire       axi_wusero_last;

    // DDR3 读通道。AR 发请求，R 带回数据，最后一拍同时给出 rlast。
    wire [CTRL_ADDR_WIDTH-1:0] axi_araddr;
    wire       axi_aruser_ap;
    wire [3:0] axi_aruser_id;
    wire [3:0] axi_arlen;
    wire       axi_arready;  /*synthesis PAP_MARK_DEBUG="1"*/
    wire       axi_arvalid;  /*synthesis PAP_MARK_DEBUG="1"*/
    wire [MEM_DQ_WIDTH*8-1:0] axi_rdata  /* synthesis syn_keep = 1 */;
    wire       axi_rvalid  /* synthesis syn_keep = 1 */;
    wire [3:0] axi_rid;
    wire       axi_rlast;

    // 心跳计数、时钟与帧缓存状态。
    reg  [26:0] heartbeat_count;
    wire        clk_25M;
    wire        locked;
    wire        core_clk;
    wire        init_done;

    // vs_o、hs_o 属于本地光栅，read_pixel_valid 对齐帧缓存返回的像素。
    wire        vs_o;
    wire        hs_o;
    wire        read_pixel_valid;

    // 1  产生本地时钟
    // 输出像素时钟为 74.25 MHz，配置时钟约为 24.75 MHz。PLL 的第二路输出留空。
    pll u_pll (
        .clkin1 (sys_clk),
        .clkout0(pix_clk),
        .clkout1(),
        .clkout2(clk_25M),
        .lock   (locked)
    );

    // PLL 锁定后累计 10000 个配置时钟周期再释放复位，约为 0.404 ms。
    // 只把寄存后的就绪位送到芯片复位脚，避免计数器多位翻转引起组合毛刺。
    // 从 0 开始，旧值为 9999 的上升沿恰好是锁定后的第 10000 拍。
    always @(posedge clk_25M) begin
        if (!locked) begin
            startup_count <= 16'd0;
            startup_ready <= 1'b0;
        end else if (!startup_ready) begin
            startup_count <= startup_count + 16'd1;
            startup_ready <= (startup_count == 16'd9999);
        end
    end

    assign rstn_out = startup_ready;

    // 2  HDMI 输入与芯片配置
    // 接收端和发送端共用一组 I²C 引脚。这里没有把 init_over 用作帧缓存写使能。
    hdmi_chip_config u_hdmi_chip_config (
        .clk         (clk_25M),
        .rst_n       (rstn_out),
        .init_over_rx(init_over_rx),
        .init_over   (hdmi_int_led),
        .iic_scl     (hd_scl),
        .iic_sda     (hd_sda)
    );

    // 输入由外部 pixclk_in 驱动。同步、有效标志和 RGB 在同一上升沿采样。
    // 帧缓存用 VS 和 DE 标识帧和有效像素，hs_in 端口保留。
    reg       vs_in_r;
    reg       de_in_r;
    reg [7:0] r_in_r;
    reg [7:0] g_in_r;
    reg [7:0] b_in_r;

    always @(posedge pixclk_in) begin
        vs_in_r <= vs_in;
        de_in_r <= de_in;
        r_in_r  <= r_in;
        g_in_r  <= g_in;
        b_in_r  <= b_in;
    end

    // 写端沿用输入像素时钟。RGB565 从红、绿、蓝各取高 5、6、5 位。
    assign write_rgb565 = {r_in_r[7:3], g_in_r[7:2], b_in_r[7:3]};

    // 3  在 DDR3 中缓存视频帧
    // 一行的传输量为 1280 × 16 / 256 = 80 拍。line_burst_splitter 再分为 5 个 16 拍突发。
    // 写入跟随外部视频源，读出跟随本地显示时序。两侧像素时钟相互独立。
    video_frame_buffer u_video_frame_buffer (
        .ddr_clk (core_clk),
        .ddr_rstn(ddr_init_done),
        .vin_clk (pixclk_in),
        .wr_fsync(vs_in_r),
        .wr_en   (de_in_r),
        .wr_data (write_rgb565),

        // de_re 发出读请求，read_pixel_valid 与返回的 read_rgb565 一起送往识别模块。
        .vout_clk (pix_clk),
        .rd_fsync (vs_o),
        .rd_en    (de_re),
        .vout_de  (read_pixel_valid),
        .vout_data(read_rgb565),
        .init_done(init_done),

        // 下列端口接本工程的 DDR3 控制器。写有效和读就绪输出留空。
        .axi_awaddr (axi_awaddr),
        .axi_awid   (axi_awuser_id),
        .axi_awlen  (axi_awlen),
        .axi_awsize (),
        .axi_awburst(),
        .axi_awready(axi_awready),
        .axi_awvalid(axi_awvalid),
        .axi_wdata  (axi_wdata),
        .axi_wstrb  (axi_wstrb),
        .axi_wlast  (axi_wusero_last),
        .axi_wvalid (),
        .axi_wready (axi_wready),
        .axi_bid    (4'd0),
        .axi_araddr (axi_araddr),
        .axi_arid   (axi_aruser_id),
        .axi_arlen  (axi_arlen),
        .axi_arsize (),
        .axi_arburst(),
        .axi_arvalid(axi_arvalid),
        .axi_arready(axi_arready),
        .axi_rready (),
        .axi_rdata  (axi_rdata),
        .axi_rvalid (axi_rvalid),
        .axi_rlast  (axi_rlast),
        .axi_rid    (axi_rid)
    );

    // 4  对齐帧缓存返回的像素、场同步和行同步
    // 从 de_re 往后数，先等读数据，再等识别叠加，最后经过一个 HDMI 输出寄存器。
    // DDR3 就绪后，复位在本地像素域释放。像素数据仍通过帧缓存跨域。
    reg [1:0] display_ready;
    always @(posedge pix_clk or negedge ddr_init_done) begin
        if (!ddr_init_done) display_ready <= 2'b00;
        else display_ready <= {display_ready[0], 1'b1};
    end

    wire display_rst_n = display_ready[1];

    // 读请求到 read_pixel_valid 是两拍。VS 先补两拍，再随像素走混合器。
    // HS 不经过混合器，因此另补第 0 至第 4 级的五拍。帧缓存仍使用原始 vs_o。
    localparam READ_STAGES = 2;
    localparam MIX_LATENCY = 4;
    localparam HS_STAGES   = READ_STAGES + MIX_LATENCY + 1;
    reg        [READ_STAGES-1:0] vs_delay;
    reg        [HS_STAGES-1:0] hs_delay;
    always @(posedge pix_clk) begin
        if (!display_rst_n) begin
            vs_delay <= 0;
            hs_delay <= 0;
        end else begin
            vs_delay <= {vs_delay[READ_STAGES-2:0], vs_o};
            hs_delay <= {hs_delay[HS_STAGES-2:0], hs_o};
        end
    end

    // 只在画面中心做识别。
    // 以左上角为原点，取 x 为 320 至 959、y 为 120 至 599 的像素。
    plate_roi_overlay #(
        .FRAME_WIDTH       (12'd1280),
        .FRAME_HEIGHT      (12'd720),
        .ROI_WIDTH         (12'd640),
        .ROI_HEIGHT        (12'd480),
        .ROI_X_START       (12'd320),
        .ROI_Y_START       (12'd120),
        .MIX_LATENCY       (MIX_LATENCY),
        .LPR_ENABLE        (LPR_ENABLE),
        .LPR_OVERLAY_ONLY  (LPR_OVERLAY_ONLY),
        .DEBUG_ROI_BORDER  (LPR_DEBUG_ROI_BORDER),
        .DEBUG_VIEW        (LPR_DEBUG_VIEW),
        .PLATE_CB_THRESHOLD(LPR_PLATE_CB_THRESHOLD)
    ) u_plate_roi_overlay (
        .clk      (pix_clk),
        .rst_n    (display_rst_n),
        .in_vsync (vs_delay[READ_STAGES-1]),
        .in_href  (read_pixel_valid),
        .in_clken (read_pixel_valid),
        .in_rgb   (read_rgb565),
        .out_vsync(overlay_vsync),
        .out_href (overlay_href),
        .out_clken(overlay_valid),
        .out_rgb  (overlay_rgb565)
    );

    // 5  选择显示内容并送给 MS7210
    // 置 1 时显示坐标渐变，可单独观察输出时序。默认显示真实画面和识别结果。
    localparam        DBG_OUT_PATTERN = 1'b0;
    wire       [11:0] dbg_x_act;
    wire       [11:0] dbg_y_act;
    wire       [15:0] dbg_rgb565 = {dbg_x_act[7:3], dbg_y_act[8:3], dbg_x_act[7:3]};
    wire       [15:0] out_rgb565 = DBG_OUT_PATTERN ? dbg_rgb565 : overlay_rgb565;
    wire              out_vde    = DBG_OUT_PATTERN ? de_re : overlay_valid;
    wire              out_vsync  = DBG_OUT_PATTERN ? vs_o : overlay_vsync;

    wire out_hsync = DBG_OUT_PATTERN ? hs_o : hs_delay[HS_STAGES-1];

    // RGB565 扩展到并行 RGB888，各分量的低位补零。
    wire [23:0] vout_rgb888;
    assign vout_rgb888 = {out_rgb565[15:11], 3'b0, out_rgb565[10:5], 2'b0, out_rgb565[4:0], 3'b0};

    // 用同一个上升沿寄存 HS、VS、DE 和三路颜色。消隐区送黑色。
    // 本地测试图直接取发生器的 HS、VS 和 DE，不经过帧缓存与识别支路。
    always @(posedge pix_clk) begin
        hs_out <= display_rst_n && out_hsync;
        vs_out <= display_rst_n && out_vsync;
        de_out <= display_rst_n && out_vde;
        r_out  <= (display_rst_n && out_vde) ? vout_rgb888[23:16] : 8'd0;
        g_out  <= (display_rst_n && out_vde) ? vout_rgb888[15:8]  : 8'd0;
        b_out  <= (display_rst_n && out_vde) ? vout_rgb888[7:0]   : 8'd0;
    end

    // 6  本地光栅是读端的节拍来源
    // 发生器的 de_out 接到顶层内部线 de_re，用于发起读请求。
    // 发生器另有一个提前两拍的输出也叫 de_re，这里留空。外部 de_out 跟随合成后的颜色。
    video_timing_720p u_video_timing_720p (
        .clk   (pix_clk),
        .rstn  (display_rst_n),
        .vs_out(vs_o),
        .hs_out(hs_o),
        .de_out(de_re),
        .de_re (),
        .x_act (dbg_x_act),
        .y_act (dbg_y_act)
    );

    // 7  DDR3 物理接口与状态指示
    // 差分参考时钟进入输入缓冲，DDR3 控制器输出 core_clk 和初始化标志。
    wire clk_125Mhz;
    GTP_INBUFGDS #(
        .IOSTANDARD("DEFAULT"),
        .TERM_DIFF ("ON")
    ) u_gtp (
        .O (clk_125Mhz),
        .I (clk_p),
        .IB(clk_n)
    );

    // 实际使用的 IP 实例为 ddr3_test。读写控制逻辑位于 video_frame_buffer 内。
    ddr3_test u_ddr3_test_h (
        .ref_clk        (clk_125Mhz),
        .resetn         (rstn_out),
        .ddr_init_done  (ddr_init_done),
        .pll_lock       (pll_lock),
        .core_clk       (core_clk),
        .phy_pll_lock   (phy_pll_lock),
        .gpll_lock      (gpll_lock),
        .rst_gpll_lock  (rst_gpll_lock),
        .ddrphy_cpd_lock(ddrphy_cpd_lock),
        .axi_awaddr     (axi_awaddr),
        .axi_awuser_ap  (1'b0),
        .axi_awuser_id  (axi_awuser_id),
        .axi_awlen      (axi_awlen),
        .axi_awready    (axi_awready),
        .axi_awvalid    (axi_awvalid),
        .axi_wdata      (axi_wdata),
        .axi_wstrb      (axi_wstrb),
        .axi_wready     (axi_wready),
        .axi_wusero_id  (),
        .axi_wusero_last(axi_wusero_last),
        .axi_araddr     (axi_araddr),
        .axi_aruser_ap  (1'b0),
        .axi_aruser_id  (axi_aruser_id),
        .axi_arlen      (axi_arlen),
        .axi_arready    (axi_arready),
        .axi_arvalid    (axi_arvalid),
        .axi_rdata      (axi_rdata),
        .axi_rid        (axi_rid),
        .axi_rlast      (axi_rlast),
        .axi_rvalid     (axi_rvalid),
        // 下面是可选配置与诊断端口。视频读写只使用上面的地址、数据和握手接口。
        .apb_clk   (1'b0),
        .apb_rst_n (1'b1),
        .apb_sel   (1'b0),
        .apb_enable(1'b0),
        .apb_addr  (8'b0),
        .apb_write (1'b0),
        .apb_ready (),
        .apb_wdata (16'b0),
        .apb_rdata (),

        // 这些端口直接连接板上存储器。
        .mem_rst_n(mem_rst_n),
        .mem_ck   (mem_ck),
        .mem_ck_n (mem_ck_n),
        .mem_cke  (mem_cke),
        .mem_cs_n (mem_cs_n),
        .mem_ras_n(mem_ras_n),
        .mem_cas_n(mem_cas_n),
        .mem_we_n (mem_we_n),
        .mem_odt  (mem_odt),
        .mem_a    (mem_a),
        .mem_ba   (mem_ba),
        .mem_dqs  (mem_dqs),
        .mem_dqs_n(mem_dqs_n),
        .mem_dq   (mem_dq),
        .mem_dm   (mem_dm),

        // 调试输入保持原板固定值，未用的监测输出留空。
        .dbg_gate_start         (1'b0),
        .dbg_cpd_start          (1'b0),
        .dbg_ddrphy_rst_n       (1'b1),
        .dbg_gpll_scan_rst      (1'b0),
        .samp_position_dyn_adj  (1'b0),
        .init_samp_position_even(32'd0),
        .init_samp_position_odd (32'd0),
        .wrcal_position_dyn_adj (1'b0),
        .init_wrcal_position    (32'd0),
        .force_read_clk_ctrl    (1'b0),
        .init_slip_step         (16'd0),
        .init_read_clk_ctrl     (12'd0),
        .debug_calib_ctrl       (),
        .dbg_slice_status       (),
        .dbg_slice_state        (),
        .debug_data             (),
        .dbg_dll_upd_state      (),
        .debug_gpll_dps_phase   (),
        .dbg_rst_dps_state      (),
        .dbg_tran_err_rst_cnt   (),
        .dbg_ddrphy_init_fail   (),
        .debug_cpd_offset_adj   (1'b0),
        .debug_cpd_offset_dir   (1'b0),
        .debug_cpd_offset       (10'd0),
        .debug_dps_cnt_dir0     (),
        .debug_dps_cnt_dir1     (),
        .ck_dly_en              (1'b0),
        .init_ck_dly_step       (8'h0),
        .ck_dly_set_bin         (),
        .align_error            (),
        .debug_rst_state        (),
        .debug_cpd_state        ()
    );

    // 8  检查 DDR3 用户时钟是否持续运行
    // 初始化完成后，每累计 TH_1S + 1 个 core_clk 周期翻转一次。心跳灯不检测 HDMI 锁定。
    always @(posedge core_clk) begin
        if (!ddr_init_done) heartbeat_count <= 27'd0;
        else if (heartbeat_count >= TH_1S) heartbeat_count <= 27'd0;
        else heartbeat_count <= heartbeat_count + 27'd1;
    end

    always @(posedge core_clk) begin
        if (!ddr_init_done) heart_beat_led <= 1'd1;
        else if (heartbeat_count >= TH_1S) heart_beat_led <= ~heart_beat_led;
    end

endmodule
