# Nexys A7 环境监测与报警系统

基于 Digilent Nexys A7-100T 的 Verilog 工程。系统采集温度、相对湿度和照度，在 720p VGA 菜单、OLED、数码管与 USB 串口显示读数，并驱动 WS2812B 灯带、双向风扇、加湿器继电器和有源蜂鸣器。VGA 菜单可调整报警阈值，也可注入模拟读数，直接测试外设。

## 快速上板

1. 下载仓库内的 [top.bit](bitstream/top.bit)。它适用于 Nexys A7-100T，器件型号为 `xc7a100tcsg324-1`。
2. 给开发板上电，用数据线连接 **PROG/UART** 口。在 Vivado Hardware Manager 中选择 **Open Target → Auto Connect → Program Device**，选择刚下载的位流。JTAG 配置在掉电后清除。
3. 接上 VGA 显示器。在 HOME 页按右键依次进入 DATA、CONFIG。CONFIG 中用上下键选中外设，按中键切换模式；DATA 中可编辑温度、湿度和光照上下限。板载背景可直接显示，无需插卡。

Windows 用户也可在 **Vivado Command Prompt** 中，从仓库根目录运行 `.\tools\program_board.bat` 下载位流。

## 接线与控制

| 接线 | 外设 | 用途 |
|---|---|---|
| JA / JB / JC | Pmod OLED / HYGRO / ALS | 显示、温湿度采集、光照采集 |
| JD4 · G3 | WS2812B 灯带第一颗 DIN | 25 颗灯共用同一颜色；外部 5 V 供电，与板卡共地 |
| JD3 · G1 / JD2 · H1 | 风扇 H 桥 IN1 / IN2 | `10` 正转、`01` 反转、`00` 停止，换向间隔至少 250 ms |
| JD1 · H4 | 加湿器继电器 IN | 低电平吸合，复位时释放 |
| JD7 · H2 | 有源蜂鸣器控制输入 | 报警提示；SW10 为蜂鸣允许，SW11 为全局静音 |

从 3.3 V 在左的方向看，JD 上排依次是 **3.3 V、GND、灯带、风扇 IN1、风扇 IN2、继电器**。蜂鸣器接下排最右、JD1 正下方。板载 LD0–LD3 以二进制显示报警等级，LD4–LD7 分别表示温度、湿度、光照越限和传感器故障。LD8 在蜂鸣允许、未静音且报警等级达到 2 时常亮。LD9–LD15 指示 SD、DDR 场景加载与日志状态。[完整引脚分配](docs/引脚分配.md)

### 自动联动

在 CONFIG 页开启总自动联动，并把外设设置为 AUTO。默认正常区间为 **18–30 °C、35–75% RH、80–650 lux**，包含上下限端点。

| 条件 | 灯带 | 风扇与加湿器 |
|---|---|---|
| 温湿度正常 | 暗时全白，每通道 96；正常时半白，每通道 48；过亮时熄灭 | 默认待机 |
| 温度越限 | 高温红，低温蓝 | 高温触发风扇正转 |
| 湿度越限 | 高湿绿，低湿黄 | 高湿触发风扇正转，低湿触发加湿 |
| 温湿度都越限 | 先温度色、后湿度色，各保持一秒，连续交替 | 各自按触发条件执行 |

温湿度报警颜色优先于光照。手动模式下，灯带和加湿器支持 ON、OFF；风扇支持 FWD、OFF、REV。[灯带接线与颜色说明](docs/ws2812_dimmer.md)

### 用按键逐个测试外设

从 HOME 按两次 BTNR 到 CONFIG，用 BTNU、BTND 移到对应行。每按一次 BTNC 切换一档。

| 选中的行 | 从 AUTO 开始依次切换 | 观察结果 |
|---|---|---|
| 补光灯 | ON → OFF → AUTO | 全白、熄灭、恢复自动配色 |
| 风扇 | FWD → OFF → REV → AUTO | 正转、停止、反转、恢复自动控制 |
| 加湿器 | ON → OFF → AUTO | 继电器吸合并加湿、继电器释放、恢复自动控制 |

### 用拨码测试

将 SW0–SW6 全部拨下、SW7–SW9 全部拨上，再将 SW13 拨上进入 TEST。拨上为 1。默认阈值下，此时灯带应为半亮白光。测试输入会实际驱动风扇和继电器。

- 每次单独拨上一个开关。SW1 高温红、SW2 低温蓝、SW3 高湿绿、SW4 低湿黄、SW5 强光熄灯、SW6 弱光全白。每次观察后将该位拨回。
- 同时拨上 SW1 和 SW4，灯带应红黄各亮一秒，风扇正转，继电器吸合。再拨上 SW5，红黄交替应继续。
- 清除 SW1–SW6，将 SW13 拨下，恢复真实传感器输入。

## 从源码重建

本项目使用 **Vivado 2026.1**，需要安装 Artix-7 器件支持。以下 Windows 命令从仓库根目录运行。可以使用 Vivado Command Prompt，也可以把环境变量 `VIVADO` 设为本机 `vivado.bat` 的完整路径。

```powershell
.\scripts\create_project.bat
.\scripts\build_bitstream.bat
```

第一条命令创建 `work/sys_proj/sys_proj.xpr`，并从 [MIG 配置](scripts/mig_ddr2.prj) 生成 DDR2 IP；第二条完成综合、布局布线、时序检查和位流生成。输出为 `bitstream/top.bit`、`bitstream/top.bin` 和 `reports/` 下的实现报告。重新构建会更新本地位流。

直接使用 Vivado 命令行时，依次运行以下命令。

```sh
vivado -mode batch -source scripts/create_project.tcl
vivado -mode batch -source scripts/build_bitstream.tcl
```

## 仿真与版本校验

创建工程后，在 Vivado 选择 **Run Simulation → Run Behavioral Simulation**。默认仿真顶层为 `sys_tb`，完成后显示 `SYS TEST PASSED`。将仿真顶层改为 `tb_ws2812_drv`，可单独检查灯带线上 GRB 数据、脉宽、帧间锁存及报警交替。安装 Icarus Verilog 后也可运行 `.\scripts\sim_iverilog.bat`。

随附位流已下载至 Nexys A7-100T，读回 `DONE=1`、`CRC_ERROR=0`。对应整机仿真通过 83 项检查。可用以下 SHA-256 核对下载的位流。

```text
6072193ca500351a12b232e895ee9f1ad9c26ab87f945014c3563a3770c180a7
```

## 仓库导航

| 位置 | 内容 |
|---|---|
| [top](top)、[common](common)、[modules](modules) | 系统顶层、共用逻辑、各模块 RTL、仿真用例和显示 ROM |
| [xdc](xdc)、[scripts](scripts) | 板级引脚、时钟约束、建工程与构建脚本 |
| [docs](docs) | 接口、接线、操作说明与示例波形 |
| [tools](tools)、[tf_card](tf_card) | 串口监视、下载、字库及可选 SD 卡素材工具 |

USB 串口配置为 **115200、8N1**。可选的 88 段中英语音包可在 Windows 上通过 `python tools/gen_voice_pack.py --backend sapi` 生成。高清背景可使用自备图片转换，所需格式及卡目录见 [TF 卡说明](tf_card/README.md)。

工程沿用 [MIT 许可证](LICENSE)。随附字体及派生字模的授权和来源见 [第三方声明](THIRD_PARTY_NOTICES.md)。
