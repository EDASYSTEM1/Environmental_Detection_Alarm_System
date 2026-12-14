#!/usr/bin/env python3
"""
tools/gen_zh_font.py
Extract a compact 16x16 crisp bitmap Chinese font from GNU Unifont (tools/fonts/unifont-16x16.hex.gz)
covering all bilingual UI strings for Stage 9C, and generate:
  - modules/m_disp_vga/rtl/data/vga_font_zh.v
  - modules/m_disp_vga/rtl/data/vga_font_zh.mem
  - modules/m_disp_vga/rtl/data/vga_zh_ids.vh
"""

import gzip
import pathlib
import sys

PROJECT = pathlib.Path(__file__).resolve().parents[1]
FONT_GZ = PROJECT / "tools" / "fonts" / "unifont-16x16.hex.gz"
OUT_DIR = PROJECT / "modules" / "m_disp_vga" / "rtl" / "data"
OUT_V = OUT_DIR / "vga_font_zh.v"
OUT_MEM = OUT_DIR / "vga_font_zh.mem"
OUT_VH = OUT_DIR / "vga_zh_ids.vh"

# Central UI Chinese vocabulary (each unique char gets a 9-bit ID 1..511; 0 = blank space)
# Map: (macro_suffix, chinese_char)
ZH_CHARS = [
    # Topbar & Navigation
    ("SHENG", "生"), ("TAI", "态"), ("SHOU", "首"), ("YE", "页"),
    ("SHU", "数"), ("JU", "据"), ("QU", "曲"), ("XIAN", "线"),
    ("XI", "系"), ("TONG", "统"), ("PEI", "配"), ("ZHI", "置"),
    ("YING", "硬"), ("JIAN", "件"), ("CE", "测"), ("SHI", "试"),
    ("DAO", "导"), ("HANG", "航"), ("MO", "模"), ("SHI2", "式"),
    ("BIAN", "编"), ("JI", "辑"), ("SUO", "锁"), ("DING", "定"),
    ("ZHONG", "中"), ("WEN", "文"), ("YING2", "英"), ("SHEN", "深"),
    ("QIAN", "浅"), ("SE", "色"), ("JING", "静"), ("YIN", "音"),
    ("BI", "闭"), ("FA", "发"), ("SHENG2", "声"), ("QUAN", "全"),
    ("LU", "路"), ("ZHENG", "正"), ("CHANG", "常"), ("HUAN", "环"),
    ("JING2", "境"), ("GAO", "告"), ("JING3", "警"), ("CHUAN", "传"),
    ("GAN", "感"), ("GU", "故"), ("ZHANG", "障"),
    # Sensors & Actuators & HOME/DATA
    ("WEN2", "温"), ("DU", "度"), ("SHI3", "湿"), ("GUANG", "光"),
    ("ZHAO", "照"), ("BU", "补"), ("FENG", "风"), ("SHAN", "扇"),
    ("JIA", "加"), ("ZI", "自"), ("DONG", "动"), ("SHOU2", "手"),
    ("KAI", "开"), ("QI", "启"), ("GUAN", "关"), ("HAI", "海"),
    ("DAO2", "岛"), ("XIANG", "箱"), ("ZHI2", "植"), ("WU", "物"),
    ("PIAN", "偏"), ("GAO2", "高"), ("DI", "低"), ("ZONG", "总"),
    ("LAN", "览"), ("BU2", "步"), ("JIN", "进"), ("SHANG", "上"),
    ("XIA", "下"), ("XIAN2", "限"), ("SHI4", "实"), ("SHI5", "时"),
    ("ZUI", "最"), ("XIAO", "小"), ("DA", "大"), ("AN", "安"),
    ("JIAN2", "键"), ("TIAO", "调"), ("JIE", "节"), ("QUE", "确"),
    ("REN", "认"),
    # CONFIG 11 items
    ("LIAN", "联"), ("KONG", "控"), ("DENG", "灯"), ("SAN", "散"),
    ("RE", "热"), ("QI2", "器"), ("BAO", "报"), ("SHI6", "使"),
    ("NENG", "能"), ("YUN", "允"), ("XU", "许"), ("JIN2", "禁"),
    ("ZHI3", "止"), ("SHUN", "瞬"), ("JIE2", "界"), ("MIAN", "面"),
    ("ZHU", "主"), ("TI", "题"), ("XUE", "学"), ("BO", "播"),
    ("SHUANG", "双"), ("XIE", "协"), ("TONG2", "同"), ("JIN3", "仅"),
    ("FENG2", "蜂"), ("MING", "鸣"), ("YU", "语"), ("YAN", "言"),
    ("YU2", "与"), ("ZHI4", "执"), ("XING", "行"), ("ZHUANG", "状"),
    ("YU3", "阈"), ("ZHI5", "值"), ("GAI", "概"), ("JIU", "就"),
    ("XU2", "绪"), ("LI", "离"),
    # 04 TEST page & Conflict Banner & Acoustic Monitor
    ("SHU2", "输"), ("RU", "入"), ("CHONG", "冲"), ("TU", "突"),
    ("TAN", "！"), ("YUN2", "运"), ("DIAN", "·"), ("BO2", "拨"),
    ("BAN", "板"), ("ZAI", "载"), ("CHANG2", "场"), ("JING4", "景"),
    ("ZUO_K", "（"), ("BEN", "本"), ("ZHI6", "只"), ("DU2", "读"),
    ("YOU_K", "）"), ("MA", "码"), ("JU2", "矩"), ("ZHEN", "阵"),
    ("ZHA", "闸"), ("PING", "屏"), ("BI2", "蔽"), ("QIANG", "强"),
    ("ZHI7", "制"), ("GUO", "过"), ("AN2", "暗"), ("ZAI2", "在"),
    ("MAN", "慢"), ("SU", "速"), ("HE", "合"), ("CHENG", "成"),
    ("DUO", "多"), ("BING", "并"), ("JIAN3", "监"), ("SHI7", "视"),
    ("DENG2", "等"), ("JI2", "级"), ("PIN", "频"), ("JIE3", "阶"),
    ("DUAN", "段"), ("KONG2", "空"), ("XIAN3", "闲"), ("QIAN2", "前"),
    ("ZOU", "奏"), ("LENG", "冷"), ("QUE2", "却"), ("DENG3", "待"),
    ("DANG", "当"), ("JIE4", "节"), ("PAI", "拍"), ("LAI", "来"),
    ("YUAN", "源"), ("NV", "女"), ("DI2", "笛"), ("DOU", "兜"),
    ("DI3", "底"), ("SAN2", "三"), ("LIAN2", "连"), ("XIN", "心"),
    ("TIAO2", "跳"), ("TA", "塔"), ("SI", "四"), ("JI3", "急"),
    ("LIU", "六"), ("QIU", "求"), ("JIU2", "救"), ("CHU", "除"),
    ("QING", "轻"), ("TI2", "提"), ("SHI8", "示"), ("WU2", "无"),
    ("ZHU2", "注"), ("YI", "意"), ("JING4_2", "精"), ("JIAN4", "简"),
    # Stage 10 full 4-page localization additions (9-bit font expansion)
    ("YI2", "已"), ("JI4", "机"), ("LIANG", "亮"), ("GONG", "功"),
    ("YONG", "用"), ("TING", "停"), ("ZHUAN", "转"), ("PAI2", "排"),
    ("GAN2", "干"), ("ZAO", "燥"), ("FANG", "防"), ("WU3", "雾"),
    ("BU3", "布"), ("CUN", "存"), ("DOU_H", "，"), ("QING2", "请"),
    ("JIAN5", "检"), ("CHA", "查"), ("JIE5", "接"), ("CAN", "参"),
    ("YUE", "越"), ("MAO_H", "："), ("JI5", "激"), ("HUO", "活"),
    ("BU4", "部"), ("CHU2", "处"), ("YU4", "于"), ("QU2", "区"),
    ("JIAN6", "间"), ("HAO", "号"), ("WEI", "微"), ("SUO2", "缩"),
    ("SAI", "赛"), ("BO3", "博"), ("FEN", "分"), ("QI3", "气"),
    ("SHUANG2", "霜"), ("DONG2", "冻"), ("YE2", "夜"), ("WEN3", "稳"),
    ("YOU", "优"), ("LIANG2", "良"), ("DING2", "顶"), ("SHUI", "水"),
    ("AN3", "按"), ("DANG2", "档"), ("ZUO", "左"), ("YOU2", "右"),
    ("QIE", "切"), ("CHAO", "超"), ("TAI2", "台"), ("JIE6", "解"),
]


def load_unifont(gz_path: pathlib.Path, needed_cps: set):
    glyphs = {}
    with gzip.open(gz_path, "rt", encoding="ascii") as f:
        for line in f:
            line = line.strip()
            if not line or ":" not in line:
                continue
            cp_hex, bmp_hex = line.split(":", 1)
            cp = int(cp_hex, 16)
            if cp not in needed_cps:
                continue
            if len(bmp_hex) == 64:
                # 16x16 glyph: 16 rows x 4 hex chars (16 bits/row)
                rows = [int(bmp_hex[r * 4 : (r + 1) * 4], 16) for r in range(16)]
            elif len(bmp_hex) == 32:
                # 8x16 glyph: center in 16px width
                rows = [int(bmp_hex[r * 2 : (r + 1) * 2], 16) << 4 for r in range(16)]
            else:
                continue
            glyphs[cp] = rows
    return glyphs


def main():
    if not FONT_GZ.is_file():
        sys.exit(f"ERROR: Font file not found: {FONT_GZ}")

    # Deduplicate while preserving order
    seen_ch = {}
    seen_name = set()
    entries = []  # (id, macro_name, ch)
    for suffix, ch in ZH_CHARS:
        if ch in seen_ch:
            continue
        mname = f"ZH_{suffix}"
        if mname in seen_name:
            sys.exit(f"ERROR: Duplicate macro name {mname}")
        seen_name.add(mname)
        cid = len(entries) + 1  # 0 is blank
        seen_ch[ch] = cid
        entries.append((cid, mname, ch))

    if len(entries) > 511:
        sys.exit(f"ERROR: Too many Chinese chars ({len(entries)} > 511)")

    needed_cps = {ord(ch) for _, _, ch in entries}
    glyphs = load_unifont(FONT_GZ, needed_cps)

    missing = [ch for _, _, ch in entries if ord(ch) not in glyphs]
    if missing:
        sys.exit(f"ERROR: Missing glyphs in Unifont: {missing}")

    # Build 8192 x 16-bit memory (512 chars * 16 rows)
    mem_lines = []
    # ID 0: blank
    for _ in range(16):
        mem_lines.append("0000")
    for cid, name, ch in entries:
        for row_val in glyphs[ord(ch)]:
            mem_lines.append(f"{row_val:04x}")
    # Pad to 8192 entries
    while len(mem_lines) < 8192:
        mem_lines.append("0000")

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    OUT_MEM.write_text("\n".join(mem_lines) + "\n", encoding="utf-8")

    # Write vga_zh_ids.vh
    vh_lines = [
        "// ============================================================================",
        "//  modules/m_disp_vga/rtl/data/vga_zh_ids.vh",
        f"//  Auto-generated by tools/gen_zh_font.py ({len(entries)} unique 16x16 glyphs, 9-bit ID)",
        "// ============================================================================",
        "localparam [8:0] ZH_NONE = 9'd0;",
    ]
    for cid, name, ch in entries:
        vh_lines.append(f"localparam [8:0] {name:<14s} = 9'd{cid:<3d}; // {ch} (U+{ord(ch):04X})")
    vh_lines.append("")
    OUT_VH.write_text("\n".join(vh_lines), encoding="utf-8")

    # Write vga_font_zh.v
    v_src = """// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_font_zh.v
//  全界面共享 16x16 开源点阵中文字库 BRAM（GNU Unifont 16.0.02，由 tools/gen_zh_font.py 生成）
//
//  规格：512 字 x 16 行 x 16-bit = 8192 x 16-bit（占 4 块 RAMB36）
//  时序：严格 1 拍同步读，与 vga_font_aa 的 Stage 1 -> Stage 2 流水完全对齐。
// ============================================================================
`default_nettype none

module vga_font_zh (
    input  wire        clk,
    input  wire [8:0]  zh_id,
    input  wire [3:0]  zh_row,
    output reg  [15:0] row_bits_zh
);

    (* rom_style = "block" *) reg [15:0] mem_zh [0:8191];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_font_zh.mem", mem_zh);
`else
        $readmemh("vga_font_zh.mem", mem_zh);
`endif
    end

    wire [12:0] addr_zh = {zh_id, zh_row};

    always @(posedge clk) begin
        row_bits_zh <= mem_zh[addr_zh];
    end

endmodule

`default_nettype wire
"""
    OUT_V.write_text(v_src, encoding="utf-8")
    print(f"[gen_zh_font] Generated {len(entries)} glyphs (4x RAMB36, 9-bit ID):")
    print(f"  {OUT_V}")
    print(f"  {OUT_MEM}")
    print(f"  {OUT_VH}")


if __name__ == "__main__":
    main()
