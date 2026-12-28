# FPGA HDMI 车牌识别与彩条测试

本仓库包含两个独立的 PDS 工程。**第一次上板建议先跑彩条测试**，确认 HDMI 输出正常，再接入视频源运行车牌识别。

| 用途 | PDS 工程入口 | 顶层模块 | 预期画面 |
| --- | --- | --- | --- |
| 车牌识别 | [HDMI_Plate_Recognition.pds](HDMI_Plate_Recognition/HDMI_Plate_Recognition.pds) | [hdmi_plate_top](HDMI_Plate_Recognition/rtl/hdmi_plate_top.v) | HDMI 输入画面、识别窗口、车牌框和识别文字 |
| 彩条测试 | [project.pds](project/project.pds) | [hdmi_color](project/source/hdmi_color.v) | FPGA 本地生成的八色竖条，无需 HDMI 输入或 DDR3 |

## 硬件与工具

- **开发工具**：Pango Design Suite（PDS），工程文件记录的版本为 `2022.2-SP6.4`。
- **目标器件**：Logos2 系列 PG2L100H，FBG676 封装，速度等级 `-6`。
- **板上资源**：两个工程均使用 27 MHz 系统时钟和 MS7210 HDMI 发送芯片。车牌识别还需要 MS7200 HDMI 接收芯片、32 位 DDR3 和 125 MHz 差分参考时钟。
- **视频格式**：1280 × 720，逐行扫描，60 Hz，像素时钟 74.25 MHz。彩条源码中有旧的 1080p 注释，实际配置以顶层时序参数和 [像素 PLL](project/ipcore/pix_pll/pix_pll.idf) 为准。

下载前请对照开发板原理图检查 [车牌识别约束](HDMI_Plate_Recognition/constraints/board_FBG676.fdc) 或 [彩条测试约束](project/project.fdc)，尤其是时钟、I/O 电平和 DDR3 引脚。不同板卡即使 FPGA 型号相同，也不能直接套用引脚分配。

## 上板运行

1. 将开发板的 **HDMI OUT** 接到显示器。运行车牌识别时，再把电脑的 HDMI 输出接到开发板的 **HDMI IN**，将电脑的实际输出信号设为 **720p60**。
2. 用 PDS 打开上表中对应的 `.pds` 文件，确认顶层、约束和 IP 已加载。建议直接打开工程，彩条工程的 `impl.tcl` 含原开发环境的绝对路径。
3. 依次完成编译、综合、器件映射和布局布线，检查时序报告，再生成位流。通过 JTAG 下载所选工程的 `.sbit` 文件：
   - 彩条测试：`project/generate_bitstream/hdmi_color.sbit`
   - 车牌识别：`HDMI_Plate_Recognition/generate_bitstream/hdmi_plate_top.sbit`
4. 对照下面的画面特征验证输出。切换工程时，重新下载对应的位流即可。

### 彩条测试

从左到右应依次看到**白、黄、青、绿、品红、红、蓝、黑**八条等宽色带。MS7210 配置完成后，`led_int` 开始闪烁。若颜色或顺序异常，可对照 [彩条发生器](project/source/pattern_vg.v) 检查 RGB 通道与引脚映射。

### 车牌识别

在电脑上打开一张清晰、正面的**蓝底白字七位车牌**图片，把整块车牌移入画面中央的黄色窗口，保持几帧。图片由电脑通过 HDMI 显示，FPGA 接收的是视频像素流，不直接读取图片文件。

- **黄色窗口**是固定识别区域（ROI），不是检测结果。以画面左上角为原点，窗口覆盖 `x = 320…959`、`y = 120…599`，共 640 × 480 像素。
- **红框**标出检测到的车牌，**绿线**分隔七个字符槽。框上方显示经多帧投票确认的文字，未确认的位置可能暂时留空。左上角可预览上一帧归一化后的 160 × 48 灰度车牌。
- **字库有限**：首位支持京、川、桂、沪、浙、粤、豫、黑；第二位匹配字母，后五位匹配数字或字母。字母表不含 E、I、O、W。可先用 `京A12345` 这类样例测试。当前设计不针对八位新能源车牌。

## 视频处理与调试

MS7200 输出的 RGB888 像素先压缩为 RGB565，写入 [DDR3 帧缓存](HDMI_Plate_Recognition/rtl/frame_buffer/video_frame_buffer.v)。[本地 720p 时序](HDMI_Plate_Recognition/rtl/video/video_timing_720p.v) 独立读帧，[画面叠加模块](HDMI_Plate_Recognition/rtl/video/plate_roi_overlay.v) 只将窗口内的有效像素送入 [识别模块](HDMI_Plate_Recognition/rtl/recognition/plate_recognition.v)。识别模块结合蓝色色差、边缘投影和颜色候选定位车牌，再按七个字符槽提取特征、匹配模板并逐字投票。叠加后的图像扩展为 RGB888，由 MS7210 输出。

以下开关位于 [hdmi_plate_top.v](HDMI_Plate_Recognition/rtl/hdmi_plate_top.v)，修改后须重新生成并下载位流。

| 参数 | 默认值 | 用途 |
| --- | --- | --- |
| `LPR_ENABLE` | 1 | 设为 0 跳过识别，保留视频显示。 |
| `LPR_DEBUG_ROI_BORDER` | 1 | 设为 0 隐藏黄框，不改变识别范围。 |
| `LPR_DEBUG_VIEW` | 0 | 0 显示识别结果，1 显示黑白二值图，2 用品红色标出前景。 |
| `LPR_PLATE_CB_THRESHOLD` | 150 | 只影响调试视图 1 和 2。实际定位支路的阈值在 `plate_recognition.v` 的 `u1_pixel_threshold` 中。 |
| `DBG_OUT_PATTERN` | 0 | 设为 1 输出本地坐标渐变图，绕过帧缓存像素和识别结果，但显示时序仍需 DDR3 初始化完成。 |

**彩条正常，识别工程却黑屏？** 先检查 `ddr_init_done` 是否为高，再检查 `init_over_rx`（MS7200）和 `hdmi_int_led`（MS7210）是否指示配置完成。`heart_beat_led` 闪烁只说明 DDR3 初始化后用户时钟在运行，不代表 HDMI 输入已锁定。

**有黄框但没有红框？** 先确认车牌完整落在窗口内，再将 `LPR_DEBUG_VIEW` 设为 2，观察蓝底是否被标为品红色。若已有红框但缺字，先核对 [字符模板](HDMI_Plate_Recognition/rtl/recognition/characters/character_matcher.v)，再检查画面清晰度和字符槽位置。
