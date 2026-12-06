# TF 卡高清静态母版场景包（1128×568 原生 720p DDR2 + 60 fps 硬件 2D PPU 版）

本目录 `IMAGES/` 下存放 **16 张生态箱气候静态母版**标准 24-bit 无压缩 Windows BMP（`1128×568`，单张约 1.83 MiB，总计约 29.3 MiB；DDR2 仅占 16 槽 × 1.25 MiB = **20 MiB / 128 MiB**）。所有文件均可直接在 Windows 画图 / Photoshop / Aseprite 中打开修改。

所有动态元素（飘云、16 相抗锯齿风电叶片、小船浮沉/搁浅、3 款热带鱼镜像游动、海鸥、炊烟、灯塔柔光扫射、60 fps 海面扫描线折射水波纹、BOX-02 萤火虫孢子及暴雨/闪电/飘雪/霜花/雾气/气流/Doom 火焰）均由 FPGA 硬件 2D PPU 在 **720p@60Hz** 下实时渲染叠加。

## 目录结构

```text
<TF卡根目录>\
  IMAGES\
    B1_DAY.BMP   (BOX-01 海岛箱·晴日，DDR2 slot 0)
    B1_NGT.BMP   (BOX-01 海岛箱·暗夜极光，DDR2 slot 1)
    B1_HOT.BMP   (BOX-01 海岛箱·高温，DDR2 slot 2)
    B1_CLD.BMP   (BOX-01 海岛箱·霜寒，DDR2 slot 3)
    B1_WET.BMP   (BOX-01 海岛箱·暴雨，DDR2 slot 4)
    B1_DRY.BMP   (BOX-01 海岛箱·干旱，DDR2 slot 5)
    B2_DAY.BMP   (BOX-02 植物玻璃箱·晴日，DDR2 slot 6)
    B2_NGT.BMP   (BOX-02 植物玻璃箱·暗夜荧光，DDR2 slot 7)
    B2_HOT.BMP   (BOX-02 植物玻璃箱·高温，DDR2 slot 8)
    B2_CLD.BMP   (BOX-02 植物玻璃箱·霜寒，DDR2 slot 9)
    B2_WET.BMP   (BOX-02 植物玻璃箱·高湿，DDR2 slot 10)
    B2_DRY.BMP   (BOX-02 植物玻璃箱·干旱，DDR2 slot 11)
    B1_CDR.BMP   (BOX-01 海岛箱·干冷无水纯雪，DDR2 slot 12)
    B2_CDR.BMP   (BOX-02 植物玻璃箱·干冷霜寒，DDR2 slot 13)
    B1_HDR.BMP   (BOX-01 海岛箱·干热无水焦土，DDR2 slot 14)
    B2_HDR.BMP   (BOX-02 植物玻璃箱·干热焦土，DDR2 slot 15)
  AUDIO\
    VOICE.BIN    (可选，中英双语女声包，~900 KB，DDR2 基址 24 MiB；缺失自动回退片上多音调警笛)
  LOGS\
    ENVLOG.BIN   (可选，缺失不影响读图)
```

## 快速上卡（将整个 `IMAGES` 文件夹复制到 FAT32 格式 TF 卡根目录）

> 注意：`tf_card/IMAGES/*.BMP`（约 29.3 MiB）与 `tf_card/AUDIO/VOICE.BIN`（约 900 KB）不随 Git 入库。首次克隆仓库后，先运行以下命令本地一键生成并校验：
> ```powershell
> python tools\gen_tf_scenes.py
> python tools\gen_voice_pack.py
> python tools\card_tool.py check tf_card\IMAGES
> ```

1. 将 TF 卡格式化为 **FAT32**（例如盘符 `E:\`）。
2. 直接把本仓库的 `tf_card\IMAGES` 整个文件夹复制到 `E:\`（确保卡内路径为 `E:\IMAGES\B1_DAY.BMP`），或者运行工具自动校验并拷贝：
   ```powershell
   python tools\card_tool.py prepare E:\ --no-log --overwrite
   ```
3. 插卡上电：FPGA 默认以 **25 MHz SPI** 前台优先加载当前场景（约 **0.6 秒**首图出画），随后后台约 **9 秒**静默预加载全部 16 槽至 DDR2，切箱/切气候 **0 ms 瞬切**。如遇极少数老卡 25 MHz 读卡不稳定，可将 **`SW[12]` 拨到 1** 实时降速至 12.5 MHz。
4. 缺气候图时自动回退同箱 `DAY`；拔卡或空卡时自动无缝回退片上 `vga_scene_rom`，不黑屏、不报错。

## 电脑端自定义改图

- 用任意绘图软件打开 `IMAGES\B1_DAY.BMP` 等文件修改后，保持 **1128×568、24 位无压缩 BMP** 保存即可。
- 也可将任意 PNG/BMP 一键转换为合规格式并校验：
  ```powershell
  python tools\gen_tf_scenes.py --convert my_art.png --out tf_card\IMAGES\B1_DAY.BMP
  python tools\card_tool.py check tf_card\IMAGES
  ```
