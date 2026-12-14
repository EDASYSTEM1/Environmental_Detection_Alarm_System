#!/usr/bin/env python3
"""
tools/gen_hd_fonts.py
使用开源手工点阵字库 BDF 生成全界面共享零模糊像素对齐字库：
  - 小号正文 8x12 : Spleen 6x12 (BSD-2-Clause, 居中 1px 字距) -> vga_font_aa_sm.mem (2048 x 16-bit)
  - 大号数值 12x20: Terminus Bold 10x20 (SIL OFL, 居中 1px 字距) -> vga_font_aa_lg.mem (2560 x 24-bit)
  - 7 枚像素对齐自定义 UI 图标 (0x01..0x03, 0x10..0x13)
  - 兼容原 vga_font_aa.v 2-bit 接口（前景=2'b11 满亮度，背景=2'b00，零灰边发虚）
  - 生成深浅双底 1:1 预览图 -> work/font_aa_preview.png
"""
from __future__ import annotations

import struct
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FONT_DIR = ROOT / "tools" / "fonts"
SPLEEN_BDF = FONT_DIR / "spleen-6x12.bdf"
TERMINUS_BDF = FONT_DIR / "ter-u20b.bdf"

DATA_DIR = ROOT / "modules" / "m_disp_vga" / "rtl" / "data"
SM_MEM_PATH = DATA_DIR / "vga_font_aa_sm.mem"
LG_MEM_PATH = DATA_DIR / "vga_font_aa_lg.mem"
RTL_PATH = DATA_DIR / "vga_font_aa.v"
PREVIEW_PATH = ROOT / "work" / "font_aa_preview.png"


def write_png_rgb(path: Path, w: int, h: int, rgb: bytearray) -> None:
    def chunk(ctype: bytes, payload: bytes) -> bytes:
        c = ctype + payload
        return struct.pack(">I", len(payload)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    raw = bytearray()
    stride = w * 3
    for y in range(h):
        raw.append(0)
        raw.extend(rgb[y * stride:(y + 1) * stride])
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(png)


def parse_bdf(path: Path, cell_w: int, cell_h: int) -> dict[int, list[int]]:
    """Parse a BDF bitmap font and center each glyph into (cell_w x cell_h) as 2-bit-per-pixel rows (0 or 3)."""
    text = path.read_text(encoding="utf-8", errors="ignore").splitlines()
    fbx, fby, fbxoff, fbyoff = cell_w, cell_h, 0, 0
    font_ascent = None

    for line in text[:60]:
        if line.startswith("FONTBOUNDINGBOX "):
            parts = line.split()
            fbx, fby, fbxoff, fbyoff = int(parts[1]), int(parts[2]), int(parts[3]), int(parts[4])
        elif line.startswith("FONT_ASCENT "):
            font_ascent = int(line.split()[1])

    if font_ascent is None:
        font_ascent = fby + fbyoff

    x_pad = (cell_w - fbx) // 2
    y_pad = (cell_h - fby) // 2

    glyphs: dict[int, list[int]] = {}
    i = 0
    n = len(text)
    while i < n:
        line = text[i]
        if line.startswith("STARTCHAR"):
            enc = None
            bbw = bbh = bbx = bby = 0
            bitmap_rows: list[str] = []
            in_bm = False
            i += 1
            while i < n and not text[i].startswith("ENDCHAR"):
                cur = text[i].strip()
                if cur.startswith("ENCODING "):
                    enc = int(cur.split()[1])
                elif cur.startswith("BBX "):
                    p = cur.split()
                    bbw, bbh, bbx, bby = int(p[1]), int(p[2]), int(p[3]), int(p[4])
                elif cur == "BITMAP":
                    in_bm = True
                elif in_bm and cur:
                    bitmap_rows.append(cur)
                i += 1

            if enc is not None and 0x20 <= enc <= 0x7E:
                grid = [[0] * cell_w for _ in range(cell_h)]
                # Baseline sits at y = y_pad + font_ascent - 1 (0-indexed from top)
                top_y = y_pad + font_ascent - (bby + bbh)
                left_x = x_pad + (bbx - fbxoff)
                for r_idx, hex_row in enumerate(bitmap_rows):
                    dst_y = top_y + r_idx
                    if not (0 <= dst_y < cell_h):
                        continue
                    row_bits = int(hex_row, 16)
                    total_bits = len(hex_row) * 4
                    for c_idx in range(bbw):
                        bit = (row_bits >> (total_bits - 1 - c_idx)) & 1
                        if bit:
                            dst_x = left_x + c_idx
                            if 0 <= dst_x < cell_w:
                                grid[dst_y][dst_x] = 3

                packed_rows: list[int] = []
                for y in range(cell_h):
                    word = 0
                    for x in range(cell_w):
                        word = (word << 2) | grid[y][x]
                    packed_rows.append(word)
                glyphs[enc] = packed_rows
        i += 1

    return glyphs


def pack_ascii_art(art: list[str], cell_w: int, cell_h: int) -> list[int]:
    assert len(art) == cell_h, f"Expected {cell_h} rows, got {len(art)}"
    rows: list[int] = []
    for line in art:
        assert len(line) == cell_w, f"Expected {cell_w} cols, got {len(line)}"
        word = 0
        for ch in line:
            word = (word << 2) | (3 if ch == "#" else 0)
        rows.append(word)
    return rows


# Crisp 1-bit pixel-aligned UI icons (8x12 small, 12x20 large)
ICONS_SM: dict[int, list[str]] = {
    0x01: [  # Thermometer
        "........",
        "...##...",
        "..#..#..",
        "..#.##..",
        "..#.##..",
        "..#.##..",
        "..#.##..",
        ".######.",
        ".######.",
        "..####..",
        "........",
        "........",
    ],
    0x02: [  # Water droplet
        "........",
        "...##...",
        "...##...",
        "..####..",
        "..####..",
        ".######.",
        ".##.###.",
        ".#.####.",
        ".######.",
        "..####..",
        "........",
        "........",
    ],
    0x03: [  # Sun / Lux
        "........",
        "...##...",
        ".#....#.",
        "...##...",
        ".#.###..",
        "##.####.",
        ".#.###..",
        "...##...",
        ".#....#.",
        "...##...",
        "........",
        "........",
    ],
    0x10: [  # Left arrow
        "........",
        "....#...",
        "...##...",
        "..###...",
        ".####...",
        "#####...",
        ".####...",
        "..###...",
        "...##...",
        "....#...",
        "........",
        "........",
    ],
    0x11: [  # Right arrow
        "........",
        "...#....",
        "...##...",
        "...###..",
        "...####.",
        "...#####",
        "...####.",
        "...###..",
        "...##...",
        "...#....",
        "........",
        "........",
    ],
    0x12: [  # Cursor triangle
        "........",
        "..#.....",
        "..##....",
        "..###...",
        "..####..",
        "..#####.",
        "..####..",
        "..###...",
        "..##....",
        "..#.....",
        "........",
        "........",
    ],
    0x13: [  # Bullet
        "........",
        "........",
        "........",
        "..####..",
        ".######.",
        ".######.",
        ".######.",
        "..####..",
        "........",
        "........",
        "........",
        "........",
    ],
}

ICONS_LG: dict[int, list[str]] = {
    0x01: [  # Thermometer (12x20)
        "............",
        "............",
        "....####....",
        "...##..##...",
        "...#.##.#...",
        "...#.##.#...",
        "...#.##.#...",
        "...#.##.#...",
        "...#.##.#...",
        "...#.##.#...",
        "...#.##.#...",
        "..##.##.##..",
        ".##########.",
        ".##########.",
        ".##########.",
        "..########..",
        "...######...",
        "............",
        "............",
        "............",
    ],
    0x02: [  # Water droplet (12x20)
        "............",
        "............",
        ".....##.....",
        ".....##.....",
        "....####....",
        "....####....",
        "...######...",
        "...######...",
        "..########..",
        "..###.####..",
        ".###..#####.",
        ".###..#####.",
        ".##########.",
        ".##########.",
        "..########..",
        "...######...",
        "............",
        "............",
        "............",
        "............",
    ],
    0x03: [  # Sun / Lux (12x20)
        "............",
        "............",
        ".....##.....",
        ".....##.....",
        ".#........#.",
        "..#..##..#..",
        "....####....",
        "...######...",
        "##.######.##",
        "##.######.##",
        "...######...",
        "....####....",
        "..#..##..#..",
        ".#........#.",
        ".....##.....",
        ".....##.....",
        "............",
        "............",
        "............",
        "............",
    ],
    0x10: [  # Left arrow
        "............",
        "............",
        "......##....",
        ".....###....",
        "....####....",
        "...#####....",
        "..######....",
        ".#######....",
        "########....",
        "########....",
        ".#######....",
        "..######....",
        "...#####....",
        "....####....",
        ".....###....",
        "......##....",
        "............",
        "............",
        "............",
        "............",
    ],
    0x11: [  # Right arrow
        "............",
        "............",
        "....##......",
        "....###.....",
        "....####....",
        "....#####...",
        "....######..",
        "....#######.",
        "....########",
        "....########",
        "....#######.",
        "....######..",
        "....#####...",
        "....####....",
        "....###.....",
        "....##......",
        "............",
        "............",
        "............",
        "............",
    ],
    0x12: [  # Cursor triangle
        "............",
        "............",
        "...##.......",
        "...###......",
        "...####.....",
        "...#####....",
        "...######...",
        "...#######..",
        "...########.",
        "...########.",
        "...#######..",
        "...######...",
        "...#####....",
        "...####.....",
        "...###......",
        "...##.......",
        "............",
        "............",
        "............",
        "............",
    ],
    0x13: [  # Bullet
        "............",
        "............",
        "............",
        "............",
        "....####....",
        "...######...",
        "..########..",
        "..########..",
        "..########..",
        "..########..",
        "...######...",
        "....####....",
        "............",
        "............",
        "............",
        "............",
        "............",
        "............",
        "............",
        "............",
    ],
}


def blend_aa(bg: tuple[int, int, int], fg: tuple[int, int, int], aa: int) -> tuple[int, int, int]:
    if aa == 0:
        return bg
    if aa == 3:
        return fg
    if aa == 1:
        return ((3 * bg[0] + fg[0]) >> 2, (3 * bg[1] + fg[1]) >> 2, (3 * bg[2] + fg[2]) >> 2)
    return ((bg[0] + 3 * fg[0]) >> 2, (bg[1] + 3 * fg[1]) >> 2, (bg[2] + 3 * fg[2]) >> 2)


def render_preview(sm_map: dict[int, list[int]], lg_map: dict[int, list[int]], out_png: Path) -> None:
    pw, ph = 640, 320
    buf = bytearray(pw * ph * 3)

    def fill_rect(x0: int, y0: int, w: int, h: int, col: tuple[int, int, int]) -> None:
        for y in range(y0, y0 + h):
            for x in range(x0, x0 + w):
                di = (y * pw + x) * 3
                buf[di], buf[di + 1], buf[di + 2] = col

    def draw_str(x0: int, y0: int, text: str, table: dict[int, list[int]], cw: int, ch: int,
                 bg: tuple[int, int, int], fg: tuple[int, int, int]) -> None:
        for ci, c in enumerate(text):
            rows = table.get(ord(c), [0] * ch)
            for ry in range(ch):
                wbits = rows[ry]
                for rx in range(cw):
                    aa = (wbits >> ((cw - 1 - rx) * 2)) & 0x3
                    if aa == 0:
                        continue
                    px = x0 + ci * cw + rx
                    py = y0 + ry
                    if 0 <= px < pw and 0 <= py < ph:
                        di = (py * pw + px) * 3
                        r, g, b = blend_aa(bg, fg, aa)
                        buf[di], buf[di + 1], buf[di + 2] = r, g, b

    dark_bg = (8, 16, 30)
    light_bg = (242, 247, 252)
    fill_rect(0, 0, pw, 176, dark_bg)
    fill_rect(0, 176, pw, ph - 176, light_bg)

    draw_str(16, 14, "ECO-BOX OS   +25.3 C   55.0 %   0380 LX", lg_map, 12, 20, dark_bg, (255, 255, 255))
    draw_str(16, 44, "\x01 TEMP  \x02 HUMI  \x03 LUX  \x10\x11\x12\x13  2510 RPM", lg_map, 12, 20, dark_bg, (56, 189, 248))
    draw_str(16, 76, "01 HOME: ECO-BOX  |  02 DATA: LIMITS  |  03 CONFIG: CTRL", sm_map, 8, 12, dark_bg, (220, 238, 255))
    draw_str(16, 98, "BOX-01 // ISLAND MICRO-BIOME TANK  [18.0-30.0C]  OPTIMAL - STABLE", sm_map, 8, 12, dark_bg, (143, 178, 212))
    draw_str(16, 118, "0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz", sm_map, 8, 12, dark_bg, (52, 211, 153))
    draw_str(16, 142, "0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ !%-+.:[]~", lg_map, 12, 20, dark_bg, (255, 221, 51))

    draw_str(16, 192, "ECO-BOX OS   +25.3 C   55.0 %   0380 LX", lg_map, 12, 20, light_bg, (15, 23, 42))
    draw_str(16, 224, "\x01 +38.5 C   \x02 22.0 %   \x03 0085 LX   MIST 99%", lg_map, 12, 20, light_bg, (194, 65, 12))
    draw_str(16, 256, "01 HOME: ECO-BOX  |  NAV MODE  |  ALL IN RANGE  |  LIGHT", sm_map, 8, 12, light_bg, (15, 23, 42))
    draw_str(16, 278, "UPPER MAX 30.0C  LOWER MIN 18.0C  AUTO LOW LUX  COOLING FAN", sm_map, 8, 12, light_bg, (51, 78, 104))

    write_png_rgb(out_png, pw, ph, buf)


RTL_TEMPLATE = """// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_font_aa.v
//  全界面共享锐利像素对齐双字号字库 BRAM（由 tools/gen_hd_fonts.py 生成）
//
//  字库来源（纯手工点阵 BDF，零模糊灰边）：
//    - 小号正文 8x12 : Spleen 6x12 (BSD-2-Clause, 居中 1px 字距) -> 2048 x 16-bit
//    - 大号数值 12x20: Terminus Bold 10x20 (SIL OFL, 居中 1px 字距) -> 2560 x 24-bit
//    - 编码兼容原 2-bit 接口（2'b00=背景, 2'b11=100%前景），1 拍同步读
// ============================================================================
`default_nettype none

module vga_font_aa (
    input  wire        clk,
    input  wire [7:0]  ch,
    input  wire [4:0]  row,
    output reg  [15:0] row_bits_sm,
    output reg  [23:0] row_bits_lg
);

    (* rom_style = "block" *) reg [15:0] mem_sm [0:2047];
    (* rom_style = "block" *) reg [23:0] mem_lg [0:2559];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_font_aa_sm.mem", mem_sm);
        $readmemh("modules/m_disp_vga/rtl/data/vga_font_aa_lg.mem", mem_lg);
`else
        $readmemh("vga_font_aa_sm.mem", mem_sm);
        $readmemh("vga_font_aa_lg.mem", mem_lg);
`endif
    end

    wire [3:0]  row_sm_c = (row < 5'd12) ? row[3:0] : 4'd15;
    wire [4:0]  row_lg_c = (row < 5'd20) ? row      : 5'd0;
    wire [10:0] addr_sm  = {ch[6:0], row_sm_c};
    // ch[6:0] * 20 + row_lg_c = (ch << 4) + (ch << 2) + row
    wire [11:0] addr_lg  = {1'b0, ch[6:0], 4'd0} + {3'd0, ch[6:0], 2'd0} + {7'd0, row_lg_c};

    always @(posedge clk) begin
        row_bits_sm <= mem_sm[addr_sm];
        row_bits_lg <= mem_lg[addr_lg];
    end

endmodule

`default_nettype wire
"""


def main() -> None:
    if not SPLEEN_BDF.is_file():
        raise FileNotFoundError(f"Missing BDF font: {SPLEEN_BDF}")
    if not TERMINUS_BDF.is_file():
        raise FileNotFoundError(f"Missing BDF font: {TERMINUS_BDF}")

    sm_map = parse_bdf(SPLEEN_BDF, 8, 12)
    lg_map = parse_bdf(TERMINUS_BDF, 12, 20)

    for code, art in ICONS_SM.items():
        sm_map[code] = pack_ascii_art(art, 8, 12)
    for code, art in ICONS_LG.items():
        lg_map[code] = pack_ascii_art(art, 12, 20)

    sm_lines: list[str] = []
    for code in range(128):
        rows = sm_map.get(code, [0] * 12)
        for r in range(16):
            val = rows[r] if r < 12 else 0
            sm_lines.append(f"{val:04x}")
    assert len(sm_lines) == 2048

    lg_lines: list[str] = []
    for code in range(128):
        rows = lg_map.get(code, [0] * 20)
        for r in range(20):
            lg_lines.append(f"{rows[r]:06x}")
    assert len(lg_lines) == 2560

    SM_MEM_PATH.write_text("\n".join(sm_lines) + "\n", encoding="utf-8")
    LG_MEM_PATH.write_text("\n".join(lg_lines) + "\n", encoding="utf-8")
    RTL_PATH.write_text(RTL_TEMPLATE, encoding="utf-8")

    render_preview(sm_map, lg_map, PREVIEW_PATH)

    print(f"OK: {SM_MEM_PATH.name} ({len(sm_lines)} x 16b, Spleen 6x12)")
    print(f"OK: {LG_MEM_PATH.name} ({len(lg_lines)} x 24b, Terminus Bold 10x20)")
    print(f"OK: {RTL_PATH.name}")
    print(f"OK: {PREVIEW_PATH}")


if __name__ == "__main__":
    main()
