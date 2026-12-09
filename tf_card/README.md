# 可选 microSD 资源

无卡即可使用片上背景、板载显示、补光灯、风扇与加湿器。要使用自定义场景、双语语音或记录日志，请准备 FAT32 卡。下列路径都以卡的根目录为起点。

| 路径 | 内容 |
|---|---|
| `IMAGES/*.BMP` | 两个场景各有 8 个背景文件名。控制器将可用图片读入板载 DDR2。 |
| `AUDIO/VOICE.BIN` | VPK1 格式的中英语音包。缺少语音包时仍可使用片上报警音。 |
| `LOGS/ENVLOG.BIN` | 预分配的二进制日志文件，可在电脑上导出 CSV。 |

## 制作背景

仓库内已包含实现 FPGA 所需的片上显示资源。16 张可选高清场景 BMP 和原始场景渲染模板需另备。可以直接使用自己的 8 位非隔行 RGB/RGBA PNG 或 24 位无压缩 BMP，在工程根目录转换为 1128×568、24 位无压缩 Windows BMP，再校验文件。

```powershell
python tools/gen_tf_scenes.py --convert my_art.png --out tf_card/IMAGES/B1_DAY.BMP
python tools/card_tool.py check tf_card/IMAGES/B1_DAY.BMP
```

文件名前缀为 `B1_`（海岛）或 `B2_`（植物箱）。后缀依次可选 `DAY`（白天）、`NGT`（夜间）、`HOT`（热）、`CLD`（冷）、`WET`（湿）、`DRY`（干）、`CDR`（冷且干）、`HDR`（热且干），扩展名均为 `.BMP`。若持有原始场景模板，可用 Microsoft Edge 一次生成全部背景。所在位置与脚本默认值不同时通过 `--edge` 指定浏览器可执行文件。

```powershell
python tools/gen_tf_scenes.py --html path/to/vga_ui_3page_720p.html
python tools/card_tool.py check tf_card/IMAGES
```

## 生成双语语音

在 Windows 上使用 Python 3 与 Windows PowerShell 的 System.Speech 可离线生成。请先安装可用的中文和英文桌面语音。脚本优先选择 Microsoft Huihui Desktop 和 Microsoft Zira Desktop，找不到指定语音时使用系统可用的语音。以下命令会写出 88 段、16 kHz 单声道的 `tf_card/AUDIO/VOICE.BIN`，并同步工程的 `modules/m_alarm/rtl/voice_clip_ids.vh`。

```powershell
python tools/gen_voice_pack.py --backend sapi
python tools/card_tool.py check tf_card/AUDIO/VOICE.BIN
```

联网使用 Edge TTS 时，先运行 `python -m pip install edge-tts miniaudio`，再运行 `python tools/gen_voice_pack.py --backend edge`。仅需语音时，把生成的 `AUDIO` 文件夹直接复制到 FAT32 卡根目录。

## 上卡与导出日志

准备好至少一张命名正确的背景后，可用下列命令将图片及本地已有的语音包复制到卡上，并预分配默认 16 MiB 的日志文件。请把 `X:\` 替换为已挂载的卡盘符。仅需要图片和语音时可加 `--no-log`。卡上已有同名但内容不同的图片或语音包时，工具会提示是否需要使用 `--overwrite`。

```powershell
python tools/card_tool.py prepare X:\
python tools/card_tool.py export X:\LOGS\ENVLOG.BIN envlog.csv
```

读卡遇到兼容性问题时，将 SW12 拨至 1 可把 SPI 数据时钟从 25 MHz 降到 12.5 MHz。[板上状态灯](../docs/接口协议.md)
