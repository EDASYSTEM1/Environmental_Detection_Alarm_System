# 接口仿真波形

## UART 发送 0xA5

起始位为 0，随后按最低位优先发送 `1 0 1 0 0 1 0 1`，停止位为 1。此测试台将每个数据位缩短到 100 ns，便于对照虚线边界。实际板上串口为 115200 波特。[UART 测试台](../../tools/wave/tb_wave_uart.v)

![UART 发送 0xA5 的波形](uart_8n1.png)

## OLED 初始化命令

`CS` 拉低、`D/C` 为 0 时，SSD1306 在每个 `SCLK` 上升沿采样一位命令数据，最高位最先发出。测试台缩短了上电和复位等待时间。[OLED 测试台](../../tools/wave/tb_wave_oled.v)

![OLED SPI 初始化波形](oled_spi.png)

## 本地生成波形

Windows 需要 Icarus Verilog 和 Python 3。将 `iverilog`、`vvp` 和 `python` 加入 PATH，在工程根目录执行以下命令。

```bat
python -m pip install pillow
tools\wave\run_wave.bat
```

脚本在 `tools/wave/` 生成两份 VCD、可在浏览器缩放的 `uart.html` 与 `oled.html`，以及 `uart_wave.png` 与 `oled_wave.png`。PNG 渲染默认使用 Windows 的微软雅黑和 Consolas。
