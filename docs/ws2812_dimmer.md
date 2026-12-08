# WS2812B 光照反相调光灯带（分支 `feature/ws2812-lux-dimmer`）

> 基线：`shy` @ `5898e1e`。本分支只加功能，不覆盖集成线/主干；组员现有模块端口与信号名均未改动。

## 功能

环境照度 **低 → 灯带变亮**，照度 **高 → 灯带变暗**，`≥560 lux` 熄灭，`≤48 lux` 全亮 255：

`brightness = clamp(560 - lux, 0, 512) * 255 / 512`

| lux | 48 | 100 | 200 | 320 | 480 | ≥560 |
|---|---|---|---|---|---|---|
| 亮度 | 255 | 229 | 179 | 119 | 39 | 0 |

- 亮度每 1 s 刷新一次（复用 `tick_1hz`），不影响报警 / OLED / 串口逻辑。
- 灯带按 **25 颗**发（`N_LED=25`）；少于 25 颗多余数据自动忽略，多于 25 颗需改参数重出 bit。
- 颜色为白色（G=R=B=brightness）。

## 彩灯自检模式（调试）

`ws2812_drv` 新增参数 `DEMO_RAINBOW`：

- `0`（正式）：光照反相调光；
- `1`：彩灯自检——25 颗按 8 色环（红/橙/黄/绿/青/蓝/紫/白）轮转，色相 = (秒计数 + 灯序号) % 8，1 s 转一格，整条呈彩带流动；不读光照，用来单独验证灯珠、数据链和 G/R/B 三个颜色通道。

当前 `top/sys_top.v` 例化里写的是 `.DEMO_RAINBOW(1)`；调试完成后改成 `0` 重出 bit 即回到光照调光，其余逻辑不受影响。

## 顶层接口（唯一新增）

| 端口 | 方向 | 约束 | 说明 |
|---|---|---|---|
| `WS2812_DIN` | output | `G3` / `LVCMOS33` | Pmod JD 第 4 脚，接灯带 DIN |

参数：`ALS_HALF_PERIOD_LAST=49`、`ALS_AUTO_INIT_SAMPLE=1`（`light_sensor` 用），`CLK_HZ=100_000_000` 不变。

## 改动文件

| 文件 | 说明 |
|---|---|
| `modules/m_led/rtl/ws2812_drv.v` | 新增：24 bit GRB 归零码发送 + lux→亮度映射（100 MHz：T0H=40 拍、T1H=80 拍、TBIT=125 拍、复位 28000 拍） |
| `modules/m_led/sim/tb_ws2812_drv.v` | 新增：DIN 解码校验、亮度映射、无 tick 不重发、帧间复位 |
| `modules/m_sensor_light/rtl/light_sensor.v` | 空壳（320 lux）→ 成员 B 真驱动（ADC081S021，16 bit 帧，bit3..10，lux 查表） |
| `modules/m_sensor_light/sim/tb_light_sensor.v` | 重写为真驱动版（ADC 行为模型 + 帧序 + 断言） |
| `top/sys_top.v` | 新端口 + 参数 + `u_ws2812` 例化；其余不动 |
| `top/sys_tb.v` | 加 Pmod ALS 模型（码值 124 → 320 lux）与灯带发送检查 |
| `xdc/sys_pins.xdc` | 增加 `WS2812_DIN → G3` |
| `scripts/sim_iverilog.bat` | RTL 列表加 `ws2812_drv.v`，测试 7 → 8 |

## 接线（Nexys A7）

```
灯带 5V  ← 外部 5V（25 颗全白约 1.5 A）
灯带 GND ← 板子 GND（JD 第 5/11 脚，共地）
灯带 DIN ← Pmod JD 第 4 脚（G3），数据线串 330 Ω
```

电源脚并 1000 µF + 0.1 µF；上电顺序：共地 → 灯带 5V → FPGA。3.3V 直驱 5V 灯带属临界，闪烁/错色/不亮时加 74HCT125/245 电平转换（或临时用 4.2V/3.7V 给灯带做验证）。

## 验证

- Icarus：`scripts\sim_iverilog.bat` → 8/8 PASS。
- Vivado 2026.1：WNS **+0.899 ns**、WHS **+0.062 ns**、LUT 703 / FF 446 / IOB 72，`bitstream/top.bit` 已生成并入库。
- 上板：`PROGRAM_OK`；COM19 @115200 输出 `$ENV,T=+25.3,H=55.0,L=0046,A=2,S=03`（真 ALS 在采数）。

> 本机 Vivado BASIC 授权无 xsim，功能仿真是 Icarus；QSPI Flash 烧不进去（老问题），掉电后重新跑 `tools\program_board.bat` 下载 `bitstream\top.bit` 即可。
