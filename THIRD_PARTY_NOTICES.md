# 第三方字体与许可

VGA 菜单使用以下三套字体。原始字库保存在 [tools/fonts](tools/fonts/)，由生成脚本转换为 [VGA 字模 ROM](modules/m_disp_vga/rtl/data/)。预编译的 [top.bit](bitstream/top.bit) 也包含这些字模。

| 显示内容 | 原始文件 | 生成的 ROM | 许可与来源 |
| --- | --- | --- | --- |
| 小号英文和数字 | `spleen-6x12.bdf` | `vga_font_aa_sm.mem` | BSD-2-Clause · [Spleen 2.3.0](https://github.com/fcambus/spleen/tree/2.3.0) |
| 大号英文和数字 | `ter-u20b.bdf` | `vga_font_aa_lg.mem` | SIL OFL 1.1 · [Terminus Font](https://terminus-font.sourceforge.net/) |
| 中文菜单 | `unifont-16x16.hex.gz` | `vga_font_zh.mem` | SIL OFL 1.1 · [GNU Unifont 16.0.02](https://unifoundry.com/pub/unifont/unifont-16.0.02/) |

Spleen 的作者是 Frederic Cambus。版权声明、再分发条款与免责声明见 [Spleen BSD-2-Clause 全文](licenses/Spleen-BSD-2-Clause.txt)。

Terminus Font 的作者是 Dimitar Toshkov Zhekov，保留字体名称为 “Terminus Font”。GNU Unifont 上游提供双重许可，本仓库按 SIL Open Font License 1.1 分发所用字库。这两套字体的版权声明和适用条款见 [SIL OFL 1.1 全文](licenses/OFL-1.1.txt)。

单独分发字库、生成的字模或带字模的比特流时，请一并附上本说明和 [licenses](licenses/) 目录中的相应许可文本。
