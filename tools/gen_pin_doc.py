# -*- coding: utf-8 -*-
"""
gen_pin_doc.py —— 从 xdc/sys_pins.xdc 自动生成 docs/引脚分配.md

用法（仓库根目录）：
    python tools/gen_pin_doc.py
"""
import os
import re
from collections import OrderedDict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
XDC = os.path.join(ROOT, "xdc", "sys_pins.xdc")
OUT = os.path.join(ROOT, "docs", "引脚分配.md")

# 端口前缀 → (小节标题, 说明)
GROUPS = OrderedDict([
    ("系统", ("一、系统（时钟 / 复位）", "板载 100 MHz 时钟，CPU_RESETN 低有效。")),
    ("拨码开关", ("二、拨码开关 `SW[15:0]`", "配置蜂鸣、显示和真实/测试模式，并在 TEST 下注入数据。各位含义见[板级操作](接口协议.md)。")),
    ("按键", ("三、按键 `BTN[4:0]`", "已过 `common/debounce.v` 的 10 ms 消抖。")),
    ("LED", ("四、LED `LED[15:0]`", "`LED[3:0]`=报警等级，`LED[7:4]`=报警来源，`LED[8]`=持续报警灯（等级 ≥2、蜂鸣允许且未全局静音时常亮），`LED[15:9]` 显示存储状态。")),
    ("数码管", ("五、8 位数码管（段选 `SEG` / 位选 `AN`）", "共阳极，段选与位选都是**低有效**，AN0 = 最右一位。")),
    ("JA (OLED)", ("六、Pmod JA —— Pmod OLED（SPI）", "128×32 单色 OLED（SSD1306）。")),
    ("JB (HYGRO)", ("七、Pmod JB —— Pmod HYGRO 温湿度（6 针 I2C）", "HDC1080 的 I2C 7 位地址为 0x40。")),
    ("JC (ALS)", ("八、Pmod JC —— Pmod ALS 光照（6 针 SPI）", "板载 ADC081S021（8 位），SCLK 上限 4 MHz。")),
    ("JD", ("九、Pmod JD（WS2812B、风扇 H 桥、继电器与蜂鸣器）", "按板上 JD 的 1 脚和 7 脚标记定位。")),
    ("VGA", ("十、VGA（板载接口，12 位色）", "720p，R/G/B 各 4 位，行同步和场同步均为正极性。")),
    ("串口", ("十一、板载 USB-UART（串口上报）", "和 JTAG 共用一根 USB 线，115200 8N1。")),
    ("音频", ("十二、板载音频", "AUD_PWM 是音频输出，AUD_SD 控制板载音频放大器。")),
    ("microSD", ("十三、板载 microSD", "卡槽使用 SPI 模式，SD_CD 低电平表示已插卡。")),
])


# 需要额外解释的组（模块引脚号 ↔ FPGA 引脚，这部分 xdc 里没有，手写）
EXTRA = {
    "数码管": [
        "> 段选位序：`SEG[7:0] = {DP, CG, CF, CE, CD, CC, CB, CA}`（bit7 = 小数点）。",
        "> 位选：`AN[0]` = 最右一位，`AN[7]` = 最左一位。",
        "",
    ],
    "JA (OLED)": [
        "**模块引脚 ↔ 信号**（12 针 Pmod，模块只用了 1、2、4、7、8 脚）：",
        "",
        "| 模块脚 | 信号 | FPGA 引脚 |",
        "|---|---|---|",
        "| 1 | CS | C17 |",
        "| 2 | SDIN | D18 |",
        "| 4 | SCLK | G17 |",
        "| 7 | D/C | D17 |",
        "| 8 | RES | E17 |",
        "| 5 / 11 | GND | — |",
        "| 6 / 12 | VCC 3.3 V | — |",
        "",
    ],
    "JB (HYGRO)": [
        "**模块引脚 ↔ 信号**（官方手册 J1：`1=NC 2=NC 3=SCL 4=SDA 5=GND 6=VCC`）：",
        "",
        "| 模块脚 | 信号 | FPGA 引脚 |",
        "|---|---|---|",
        "| 1 / 2 | NC（空脚） | D14 / F16（本工程不接） |",
        "| **3** | **SCL** | **G16** |",
        "| **4** | **SDA** | **H14** |",
        "| 5 | GND | — |",
        "| 6 | VCC 3.3 V | — |",
        "",
        "> ⚠️ SCL/SDA **不在 1、2 脚**，这是最容易接错的地方。",
        "",
    ],
    "JC (ALS)": [
        "**模块引脚 ↔ 信号**（官方手册：`1=~CS 2=NC 3=MISO 4=SCLK 5=GND 6=VCC`）：",
        "",
        "| 模块脚 | 信号 | FPGA 引脚 |",
        "|---|---|---|",
        "| **1** | **~CS** | **K1** |",
        "| 2 | NC（空脚） | F6（本工程不接） |",
        "| **3** | **MISO** | **J2** |",
        "| **4** | **SCLK** | **G6** |",
        "| 5 | GND | — |",
        "| 6 | VCC 3.3 V | — |",
        "",
    ],
    "JD": [
        "按此处的实物观察方向，右端标有 1 的一排从左到右为 JD6（3.3 V）、JD5（GND）、JD4（WS2812B DIN）、JD3（H 桥 IN1）、JD2（H 桥 IN2）、JD1（继电器 IN）。下排最右侧 JD7（H2）接有源蜂鸣器的控制信号，与上排继电器同列。",
        "",
        "| JD 物理脚号 | FPGA 引脚或用途 | JD 物理脚号 | FPGA 引脚或用途 |",
        "|---|---|---|---|",
        "| 1 | H4 | 7 | H2 |",
        "| 2 | H1 | 8 | G4 |",
        "| 3 | G1 | 9 | G2 |",
        "| 4 | G3 | 10 | F3 |",
        "| 5 | GND | 11 | GND |",
        "| 6 | 3.3 V | 12 | 3.3 V |",
        "",
        "JD4（G3）接灯带第一颗的 DIN。外部 5 V 电源与开发板共地。开启总自动联动后，AUTO 在弱光时显示全亮白光，正常光照时显示半亮白光，强光时熄灭。温湿度越限时优先显示报警颜色。两者同时越限时从温度色开始，每秒切换一次。手动 ON 显示全亮白光，OFF 熄灯。[颜色对照与测试](ws2812_dimmer.md)",
        "",
        "JD1（H4）接加湿器继电器 IN。`HUMID_RELAY_N` 低电平吸合，高电平释放，复位时输出高电平。在 CONFIG 页选择加湿器，用中央键切换 `AUTO → ON → OFF`。自动联动开启时，湿度低于下限触发加湿。",
        "",
        "在 VGA 的 CONFIG 页选中风扇，用中央键依次切换 `AUTO → FWD → OFF → REV`。自动联动触发时正转。H 桥输入按 `FAN_IN1/FAN_IN2` 排列，正转为 `10`、反转为 `01`、停止为 `00`。控制器在换向前保持 `00` 至少 250 ms。TEST 模式注入的光照和温湿度也会驱动实际补光灯、风扇和加湿器继电器。",
        "",
    ],
}

def classify(port):
    if port in ("CLK100MHZ", "CPU_RESETN"):
        return "系统"
    if port.startswith("SW["):
        return "拨码开关"
    if port.startswith("BTN["):
        return "按键"
    if port.startswith("LED["):
        return "LED"
    if port.startswith("SEG[") or port.startswith("AN["):
        return "数码管"
    if port.startswith("OLED_"):
        return "JA (OLED)"
    if port.startswith("HYGRO_"):
        return "JB (HYGRO)"
    if port.startswith("ALS_"):
        return "JC (ALS)"
    if port in ("BUZZ", "WS2812_DIN", "FAN_IN1", "FAN_IN2", "HUMID_RELAY_N"):
        return "JD"
    if port.startswith("VGA_"):
        return "VGA"
    if port.startswith("AUD_"):
        return "音频"
    if port.startswith("SD_"):
        return "microSD"
    if port.startswith("UART_"):
        return "串口"
    return None


def parse_xdc(path):
    pat = re.compile(r"PACKAGE_PIN\s+(\S+)\s+IOSTANDARD\s+(\S+)\s*\}\s*\[get_ports\s*\{\s*([^}]+?)\s*\}\]")
    rows = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if line.lstrip().startswith("#"):
                continue
            m = pat.search(line)
            if m:
                rows.append((m.group(3).strip(), m.group(1), m.group(2)))
    return rows


def split_index(port):
    m = re.match(r"^(.*)\[(\d+)\]$", port)
    if m:
        return m.group(1), int(m.group(2))
    return port, None


def add_table(lines, items, ncol=2):
    """items: [(label, pin)]，按 ncol 列并排排版。"""
    per = (len(items) + ncol - 1) // ncol
    header = []
    for _ in range(ncol):
        header += ["信号", "FPGA 引脚"]
    lines.append("| " + " | ".join(header) + " |")
    lines.append("|" + "---|" * len(header))
    for r in range(per):
        cells = []
        for c in range(ncol):
            k = c * per + r
            if k < len(items):
                cells += [items[k][0], items[k][1]]
            else:
                cells += ["", ""]
        lines.append("| " + " | ".join(cells) + " |")


def main():
    rows = parse_xdc(XDC)
    if not rows:
        raise SystemExit("xdc 里没解析到引脚，检查正则")

    buckets = OrderedDict((k, []) for k in GROUPS)
    unknown = []
    for port, pin, std in rows:
        g = classify(port)
        if g is None:
            unknown.append((port, pin, std))
            continue
        buckets[g].append((port, pin, std))

    L = []
    L.append("# 引脚分配表（Nexys A7-100T / XC7A100T-1CSG324C）")
    L.append("")
    L.append("下表由[引脚约束](../xdc/sys_pins.xdc)生成。修改约束后，可在工程根目录运行 `python tools/gen_pin_doc.py` 更新表格。")
    L.append("")

    for key, (title, note) in GROUPS.items():
        items = buckets.get(key, [])
        if not items:
            continue
        L.append(f"## {title}")
        L.append("")
        if note:
            L.append(note)
            L.append("")

        # 向量端口（如 LED[15:0]）按名称分表、按位排序；标量端口合并成一张表
        vec_names = OrderedDict()
        scalars = []
        for (port, pin, std) in items:
            name, idx = split_index(port)
            if idx is None:
                scalars.append((port, pin))
            else:
                vec_names.setdefault(name, []).append((idx, pin))

        lens = {len(v) for v in vec_names.values()}
        if 2 <= len(vec_names) <= 3 and len(lens) == 1 and list(lens)[0] <= 4:
            # 同位宽的 2~3 组向量（如 VGA 的 R/G/B 各 4 位）并排成一张表
            names = list(vec_names.keys())
            n = list(lens)[0]
            hdr = ["信号", "FPGA 引脚"] * len(names)
            L.append("| " + " | ".join(hdr) + " |")
            L.append("|" + "---|" * len(hdr))
            for i in range(n):
                cells = []
                for nm in names:
                    lst = sorted(vec_names[nm], key=lambda t: t[0])
                    cells += [f"`{nm}[{lst[i][0]}]`", f"**{lst[i][1]}**"]
                L.append("| " + " | ".join(cells) + " |")
            L.append("")
        else:
            for name, lst in vec_names.items():
                lst.sort(key=lambda t: t[0])
                cells = [(f"`{name}[{idx}]`", f"**{pin}**") for idx, pin in lst]
                add_table(L, cells, ncol=2 if len(cells) > 8 else 1)
                L.append("")
        if scalars:
            cells = [(f"`{port}`", f"**{pin}**") for port, pin in scalars]
            add_table(L, cells, ncol=2 if len(cells) > 6 else 1)
            L.append("")

        bad = [(port, std) for (port, _pin, std) in items if std != "LVCMOS33"]
        if bad:
            L.append("> 电平标准不是 3.3 V 的信号：" +
                     "、".join(f"`{port}` = {std}" for port, std in bad) +
                     "（在 1.8 V bank，写成 LVCMOS33 会报 DRC 错误）。")
            L.append("")
        if key in EXTRA:
            L.extend(EXTRA[key])

    if unknown:
        L.append("## 未归类的端口（脚本没认出来，检查 classify()）")
        L.append("")
        for p, pin, std in unknown:
            L.append(f"- `{p}` → {pin} ({std})")
        L.append("")

    L.append("## 十四、板载 DDR2")
    L.append("")
    L.append("DDR2 的引脚和存储器型号由 [MIG 配置](../scripts/mig_ddr2.prj)指定。")
    L.append("")

    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(L))
    print(f"生成 {OUT}，共 {len(rows)} 个引脚")


if __name__ == "__main__":
    main()
