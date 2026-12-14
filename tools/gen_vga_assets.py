#!/usr/bin/env python3
"""
tools/gen_vga_assets.py
Generate dual-scene 4-bit semantic-indexed Tile ROM (288x144 x 2 scenes)
for Page 0 (01 HOME) BOX-01 Island and BOX-02 Cyber Botanical Bio-Dome.

Outputs:
  - modules/m_disp_vga/rtl/data/vga_scene_rom.mem (10368 lines x 32-bit hex)
  - work/asset_preview_box01.png (4x scaled preview)
  - work/asset_preview_box02.png (4x scaled preview)
"""
import math
import os
import struct
import zlib

W_PAD = 288   # 36 words x 8 pixels/word (active viewport = 282 = 1128 / 4)
H_PAD = 144   # active viewport = 142 = 568 / 4
W_ACT = 282
H_ACT = 142


class Canvas:
    def __init__(self, w, h):
        self.w = w
        self.h = h
        self.buf = [[0] * w for _ in range(h)]

    def pset(self, x, y, c):
        ix, iy = int(round(x)), int(round(y))
        if 0 <= ix < W_ACT and 0 <= iy < H_ACT:
            self.buf[iy][ix] = c & 0xF

    def rect(self, x, y, w, h, c):
        x0 = max(0, int(round(x)))
        y0 = max(0, int(round(y)))
        x1 = min(W_ACT, int(round(x + w)))
        y1 = min(H_ACT, int(round(y + h)))
        c &= 0xF
        for py in range(y0, y1):
            row = self.buf[py]
            for px in range(x0, x1):
                row[px] = c

    def disc(self, cx, cy, rx, ry, c):
        if rx <= 0 or ry <= 0:
            return
        x0 = max(0, int(math.floor(cx - rx)))
        x1 = min(W_ACT - 1, int(math.ceil(cx + rx)))
        y0 = max(0, int(math.floor(cy - ry)))
        y1 = min(H_ACT - 1, int(math.ceil(cy + ry)))
        c &= 0xF
        rx2 = float(rx * rx)
        ry2 = float(ry * ry)
        for py in range(y0, y1 + 1):
            dy = (py - cy)
            dy2 = (dy * dy) / ry2
            row = self.buf[py]
            for px in range(x0, x1 + 1):
                dx = (px - cx)
                if (dx * dx) / rx2 + dy2 <= 1.0:
                    row[px] = c

    def line(self, x0, y0, x1, y1, c, thickness=1):
        steps = max(1, int(max(abs(x1 - x0), abs(y1 - y0)) * 2))
        r = max(0.5, thickness / 2.0)
        for i in range(steps + 1):
            t = i / float(steps)
            px = x0 + (x1 - x0) * t
            py = y0 + (y1 - y0) * t
            if thickness <= 1:
                self.pset(px, py, c)
            else:
                self.disc(px, py, r, r, c)

    def qbez(self, p0, p1, p2, t):
        u = 1.0 - t
        return (
            u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0],
            u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1],
        )

    def bark_curve(self, p0, p1, p2, w0, w1, c_dark, c_light, steps=36):
        for i in range(steps + 1):
            t = i / float(steps)
            x, y = self.qbez(p0, p1, p2, t)
            w = max(1.0, (w0 + (w1 - w0) * t) * 0.5)
            self.disc(x, y, w, max(1.0, w * 0.85), c_dark)
            if w >= 1.5:
                self.disc(x - w * 0.25, y - 0.3, max(0.8, w * 0.5), max(0.8, w * 0.5), c_light)


def build_box01():
    """BOX-01 Island Micro-Biome Tank (282x142, 4x scaled to 1128x568)."""
    cv = Canvas(W_PAD, H_PAD)
    seabed_y = 136    # (672-22-104)/4 = 136.5
    island_y = 103    # (672-154-104)/4 = 103.5

    # 1) Far mountain range (idx 1 = mountain, idx 12 = snow cap)
    for mx in range(0, W_ACT):
        px = mx * 4.0
        h1 = (62 + math.sin(px * 0.008) * 42 + math.cos(px * 0.02) * 18) / 4.0
        top1 = int(round(island_y + 3 - h1))
        cv.rect(mx, top1, 1, island_y + 8 - top1, 1)
        if h1 > 23.0:
            cv.rect(mx, top1, 1, 3, 12)
        h2 = (34 + math.sin(px * 0.015 + 2.0) * 20 + math.cos(px * 0.032) * 10) / 4.0
        top2 = int(round(island_y + 5 - h2))
        cv.rect(mx, top2, 1, island_y + 9 - top2, 15)

    # 2) Undulating seabed sand (idx 2 = sand top, idx 3 = sand deep)
    for sx in range(0, W_ACT):
        px = sx * 4.0
        bed = seabed_y - int(round((math.sin(px * 0.009) * 10 + math.cos(px * 0.024) * 5) / 4.0))
        cv.rect(sx, bed, 1, H_ACT - bed, 2)
        cv.rect(sx, bed + 3, 1, H_ACT - (bed + 3), 3)

    # Seabed reef rocks, starfish (idx 14), shell (idx 12)
    for rx, ry, rw, rh in [(28, seabed_y - 4, 12, 5), (230, seabed_y - 5, 16, 6), (260, seabed_y - 3, 10, 4)]:
        cv.rect(rx, ry, rw, rh, 4)
        cv.rect(rx + 1, ry, rw - 3, 1, 5)
    cv.rect(42, seabed_y - 2, 2, 1, 14)
    cv.rect(42, seabed_y - 3, 1, 3, 14)
    cv.rect(221, seabed_y - 2, 2, 2, 12)

    # 3) Central island cliff & sandy beach slopes (islL=58, islR=208, islW=150)
    isl_l, isl_r = 58, 208
    isl_w = isl_r - isl_l
    cv.rect(isl_l + 6, island_y + 6, isl_w - 12, H_ACT - (island_y + 6), 4)
    cv.rect(isl_l + 9, island_y + 6, isl_w - 24, 11, 5)
    # Beach slopes
    for k in range(0, 12):
        y_off = island_y + 10 + int(round(k * 2.1))
        cv.rect(isl_l - k, y_off, 8 + k, 2, 2)
        cv.rect(isl_r - 8, y_off, 8 + k, 2, 2)

    # Island grass top (idx 7 = bright top, idx 6 = mid grass)
    cv.rect(isl_l + 3, island_y, isl_w - 6, 5, 7)
    cv.rect(isl_l + 5, island_y + 4, isl_w - 10, 4, 6)
    # Wildflowers (idx 14)
    for fx in range(isl_l + 9, isl_r - 9, 7):
        cv.pset(fx, island_y - 1, 14)

    # 4) Four detailed pine trees
    def draw_pine(tx, base_y, tall):
        th = 16 if tall else 12
        cv.rect(tx - 1, base_y - 4, 2, 5, 10)
        for tier in range(4):
            ty = base_y - 4 - tier * (3 if tall else 2)
            hw = (6 if tall else 5) - tier
            cv.rect(tx - hw, ty - 2, hw * 2 + 1, 3, 6)
            cv.rect(tx - hw + 1, ty - 3, max(1, hw * 2 - 1), 1, 7)
        cv.pset(tx, base_y - th, 7)

    draw_pine(isl_l + 15, island_y + 1, True)
    draw_pine(isl_l + 26, island_y + 1, False)
    draw_pine(isl_l + 105, island_y + 1, True)
    draw_pine(isl_l + 117, island_y + 1, False)

    # 5) Wind turbine tower mast (hub at x = isl_l + 89 = 147, y = island_y - 24 = 79)
    wtx, wty = isl_l + 89, island_y - 24
    cv.rect(wtx - 1, wty, 2, 25, 12)
    cv.rect(wtx, wty, 1, 25, 5)

    # 6) Red-tiled weather cottage (hx = isl_l + 37 = 95, hy = island_y - 17 = 86)
    hx, hy = isl_l + 37, island_y - 17
    # Chimney
    cv.rect(hx + 5, hy - 6, 4, 6, 10)
    # Wall & stone foundation
    cv.rect(hx, hy + 4, 31, 14, 8)
    cv.rect(hx + 26, hy + 4, 5, 14, 5)
    cv.rect(hx - 1, hy + 16, 33, 2, 4)
    # Stepped red tile roof (idx 9, tile shadow idx 10)
    cv.rect(hx - 3, hy + 2, 37, 3, 9)
    cv.rect(hx - 1, hy - 1, 33, 3, 9)
    cv.rect(hx + 2, hy - 4, 27, 3, 9)
    for tx in range(hx - 2, hx + 32, 4):
        cv.rect(tx, hy + 3, 2, 1, 10)
        cv.rect(tx + 1, hy, 2, 1, 10)
    # Wooden door
    cv.rect(hx + 4, hy + 9, 5, 8, 10)
    # Twin windows (idx 11 = glowing glass, idx 15 = cross muntin)
    for wx in (hx + 12, hx + 20):
        cv.rect(wx, hy + 8, 6, 5, 11)
        cv.rect(wx + 3, hy + 8, 1, 5, 15)
        cv.rect(wx, hy + 10, 6, 1, 15)
    # Stevenson screen louver box
    cv.rect(hx + 33, hy + 12, 5, 4, 8)
    cv.rect(hx + 34, hy + 13, 3, 1, 5)
    cv.rect(hx + 35, hy + 16, 1, 2, 4)

    # 7) Coastal red/white lighthouse (ltx = isl_r - 22 = 186, lty = island_y - 21 = 82)
    ltx, lty = isl_r - 22, island_y - 21
    cv.rect(ltx, lty, 6, 22, 8)
    cv.rect(ltx, lty + 4, 6, 4, 9)
    cv.rect(ltx, lty + 12, 6, 4, 9)
    cv.rect(ltx - 1, lty - 2, 8, 2, 4)
    cv.rect(ltx + 1, lty - 5, 4, 3, 11)
    cv.rect(ltx, lty - 6, 6, 1, 9)

    # 8) Wooden pier + lantern post
    pier_x, pier_y = isl_r - 3, island_y + 3
    cv.rect(pier_x, pier_y, 27, 3, 10)
    for lx in (pier_x + 4, pier_x + 14, pier_x + 23):
        cv.rect(lx, pier_y + 3, 2, seabed_y - pier_y - 3, 15)
    cv.rect(pier_x + 23, pier_y - 9, 1, 9, 4)
    cv.rect(pier_x + 22, pier_y - 11, 3, 3, 11)

    return cv.buf


def build_box02():
    """BOX-02 Cyber Botanical Bio-Dome (282x142, 4x scaled to 1128x568)."""
    cv = Canvas(W_PAD, H_PAD)
    soil_y = 106     # moss/soil boundary
    aq_y = 128       # clay pebble drainage layer

    def moss_y(x):
        px = x * 4.0
        return soil_y - int(round(math.sin(px * 0.008) * 1.5 + math.cos(px * 0.02) * 1.0))

    # 1) Far fern silhouettes (idx 1)
    def draw_fern(fx, fy, flip, c_stem, c_mid, c_hi, scale=1.0):
        for b in range(3):
            ang_x = flip * (8 + b * 4) * scale
            ang_y = -(12 + (2 - b) * 4) * scale
            p0 = (fx, fy)
            p1 = (fx + ang_x * 0.45, fy + ang_y * 0.85)
            p2 = (fx + ang_x, fy + ang_y)
            for s in range(1, 14):
                t = s / 13.0
                px, py = cv.qbez(p0, p1, p2, t)
                cv.pset(px, py, c_stem)
                if s >= 3:
                    lw = max(1, int(round((1.0 - t * 0.65) * 3.0 * scale)))
                    cv.line(px, py, px - flip * lw, py - 1, c_mid)
                    cv.line(px, py, px + flip * lw, py - 1, c_hi)

    draw_fern(44, soil_y + 1, 1, 1, 1, 1, 1.15)
    draw_fern(238, soil_y + 1, -1, 1, 1, 1, 1.15)

    # 2) 4-layer museum substrate
    # 2a) Black fertile humus soil (idx 8, texture idx 15)
    cv.rect(0, soil_y + 3, W_ACT, aq_y - (soil_y + 3), 8)
    for sx in range(4, W_ACT - 4, 6):
        cv.rect(sx, soil_y + 5 + ((sx * 7) % 10), 2, 1, 15)
    # 2b) Charcoal filter band (idx 10, mesh idx 11)
    cv.rect(0, aq_y - 3, W_ACT, 3, 10)
    for sx in range(2, W_ACT - 2, 3):
        cv.pset(sx, aq_y - 2, 11)
    # 2c) Clay pebble drainage layer (idx 15 bg, idx 11/12 pebbles)
    cv.rect(0, aq_y, W_ACT, H_ACT - aq_y, 15)
    for px in range(3, W_ACT - 4, 5):
        py = aq_y + 2 + (px % 4)
        cv.rect(px, py, 3, 2, 11)
        cv.pset(px, py, 12)
        if py + 6 < H_ACT - 1:
            cv.rect(px + 2, py + 5, 3, 2, 10)
            cv.pset(px + 2, py + 5, 11)

    # 2d) Cushion moss mounds (idx 1, 2, 3, 4)
    for sx in range(0, W_ACT, 7):
        mx = sx + 3
        my = moss_y(mx)
        cv.disc(mx, my + 2, 5.5, 3.0, 1)
        cv.disc(mx, my + 1, 5.0, 2.5, 2)
        cv.disc(mx - 0.5, my, 4.0, 1.8, 3)
        cv.disc(mx - 1.0, my - 0.5, 2.4, 1.0, 4)

    # 3) Corner hanging trailing vines (idx 2, 3, 4)
    for vx, vlen in [(11, 29), (19, 21), (270, 28), (261, 19)]:
        for s in range(0, vlen):
            ox = math.sin(s * 0.25 + vx) * 1.5
            cv.pset(vx + ox, s, 2)
            if s % 3 == 0:
                side = 1 if (s % 6 == 0) else -1
                cv.rect(vx + ox + side, s, 2, 2, 3)
                cv.pset(vx + ox + side, s, 4)

    # 4) Central lush S-curve bonsai (bx = 141, by = moss_y(141) + 1)
    bx = 141
    by = moss_y(bx) + 1

    # 4a) Refined roots (idx 9 = luminous root core, idx 6 = bark flare)
    for rx_end, ry_end in [
        (bx - 42, aq_y + 6), (bx - 16, aq_y + 10),
        (bx + 18, aq_y + 9), (bx + 44, aq_y + 5),
    ]:
        p0 = (bx - 1, by + 1)
        p1 = ((bx + rx_end) * 0.5, soil_y + 11)
        p2 = (rx_end, ry_end)
        for s in range(28):
            t = s / 27.0
            rx, ry = cv.qbez(p0, p1, p2, t)
            cv.pset(rx, ry, 9)
            if t < 0.35:
                cv.pset(rx + 1, ry, 6)
        # lateral rootlet
        mid = cv.qbez(p0, p1, p2, 0.55)
        lat_end = (mid[0] + (10 if rx_end > bx else -10), min(H_ACT - 2, mid[1] + 6))
        cv.line(mid[0], mid[1], lat_end[0], lat_end[1], 9, 1)

    # Trunk & 8 locked branches
    t_p0 = (bx - 2, by)
    t_p1 = (bx - 8, by - 28)
    t_p2 = (bx + 3, by - 54)

    j_l1 = cv.qbez(t_p0, t_p1, t_p2, 0.44)
    b_l1 = (j_l1, (bx - 23, by - 31), (bx - 42, by - 39), 2.5, 1.0)
    j_l1b = cv.qbez(b_l1[0], b_l1[1], b_l1[2], 0.52)
    b_l1b = (j_l1b, (bx - 26, by - 41), (bx - 27, by - 46), 1.6, 0.9)

    j_r1 = cv.qbez(t_p0, t_p1, t_p2, 0.54)
    b_r1 = (j_r1, (bx + 23, by - 35), (bx + 43, by - 43), 2.5, 1.0)
    j_r1b = cv.qbez(b_r1[0], b_r1[1], b_r1[2], 0.50)
    b_r1b = (j_r1b, (bx + 25, by - 44), (bx + 28, by - 50), 1.6, 0.9)

    j_l2 = cv.qbez(t_p0, t_p1, t_p2, 0.75)
    b_l2 = (j_l2, (bx - 16, by - 51), (bx - 30, by - 61), 2.0, 0.9)

    j_r2 = cv.qbez(t_p0, t_p1, t_p2, 0.80)
    b_r2 = (j_r2, (bx + 17, by - 54), (bx + 31, by - 62), 2.0, 0.9)

    j_ap = cv.qbez(t_p0, t_p1, t_p2, 0.96)
    b_a1 = (j_ap, (bx - 4, by - 62), (bx - 9, by - 69), 1.8, 0.9)
    b_a2 = (j_ap, (bx + 6, by - 62), (bx + 10, by - 70), 1.8, 0.9)

    def draw_canopy(cx, cy, rx, ry, is_back):
        if is_back:
            cv.disc(cx, cy, rx, ry, 1)
            cv.disc(cx, cy - 1, rx * 0.85, ry * 0.75, 2)
        else:
            cv.disc(cx, cy + 1, rx, ry, 1)
            cv.disc(cx - 1, cy, rx * 0.92, ry * 0.85, 2)
            cv.disc(cx - rx * 0.35, cy - 1, rx * 0.55, ry * 0.65, 3)
            cv.disc(cx + rx * 0.30, cy - 1, rx * 0.55, ry * 0.65, 3)
            cv.disc(cx, cy - ry * 0.25, rx * 0.72, ry * 0.62, 3)
            cv.disc(cx - rx * 0.22, cy - ry * 0.42, rx * 0.45, ry * 0.40, 4)
            cv.disc(cx + rx * 0.22, cy - ry * 0.38, rx * 0.38, ry * 0.36, 4)
            cv.disc(cx - rx * 0.12, cy - ry * 0.55, rx * 0.24, ry * 0.22, 5)

    # Back canopy depth shadows
    for cx, cy, rx, ry in [
        (b_l1[2][0] + 5, b_l1[2][1] + 3, 15, 6),
        (b_r1[2][0] - 5, b_r1[2][1] + 3, 15, 6),
        (t_p2[0] - 11, t_p2[1] + 2, 17, 7),
        (t_p2[0] + 11, t_p2[1] + 2, 17, 7),
    ]:
        draw_canopy(cx, cy, rx, ry, True)

    # Trunk & branches (drawn before foreground canopy so zero branch poke-through)
    cv.bark_curve(t_p0, t_p1, t_p2, 5.5, 1.8, 6, 7, 36)
    for br in (b_l1, b_l1b, b_r1, b_r1b, b_l2, b_r2, b_a1, b_a2):
        cv.bark_curve(br[0], br[1], br[2], br[3], br[4], 6, 7, 20)

    # 9 foreground lush emerald canopy clusters
    for pt, rx, ry in [
        (b_l1[2], 18, 7), (b_l1b[2], 14, 6),
        (b_r1[2], 18, 7), (b_r1b[2], 14, 6),
        (b_l2[2], 16, 7), (b_r2[2], 16, 7),
        (t_p2, 19, 8), (b_a1[2], 15, 7), (b_a2[2], 15, 7),
    ]:
        draw_canopy(pt[0], pt[1], rx, ry, False)

    # 5) Foreground botanicals & hardscape
    # 5a) Pebble pond (poolX = 108)
    px, py = 108, moss_y(108) + 1
    cv.rect(px - 12, py, 24, 3, 10)
    cv.rect(px - 10, py - 1, 20, 1, 12)
    cv.rect(px - 9, py + 1, 18, 2, 14)

    # 5b) Seiryu stones + Monstera
    for sx, sw, sh in [(80, 11, 6), (188, 13, 7)]:
        sy = moss_y(sx) + 1
        cv.rect(sx - sw // 2, sy - sh, sw, sh, 10)
        cv.rect(sx - sw // 2 + 1, sy - sh, sw - 4, sh - 2, 11)
        cv.rect(sx - sw // 2 + 2, sy - sh, sw - 7, 1, 12)

    # Monstera at x = 86
    mx, my = 86, moss_y(86)
    for lx, ly in [(-6, -12), (6, -11), (0, -16)]:
        cv.line(mx, my, mx + lx, my + ly, 2, 1)
        cv.disc(mx + lx, my + ly, 4.2, 3.2, 3)
        cv.disc(mx + lx - 1, my + ly - 1, 2.2, 1.5, 4)
        cv.pset(mx + lx + 2, my + ly, 0)  # leaf fenestration slit

    # 5c) Japanese moss stone lantern (stX = 54)
    stx, sty = 54, moss_y(54) + 1
    cv.rect(stx - 4, sty - 2, 8, 3, 10)
    cv.rect(stx - 2, sty - 9, 4, 7, 11)
    cv.rect(stx - 4, sty - 10, 8, 2, 12)
    cv.rect(stx - 5, sty - 15, 10, 2, 12)
    cv.rect(stx - 3, sty - 17, 6, 2, 11)
    cv.rect(stx - 4, sty - 16, 4, 1, 3)  # moss on lantern roof
    cv.rect(stx - 2, sty - 13, 4, 3, 13)  # glowing lantern core

    # 5d) Left & right Boston ferns
    draw_fern(26, moss_y(26) + 1, 1, 2, 3, 4, 1.0)
    draw_fern(36, moss_y(36) + 1, 1, 2, 3, 4, 0.8)
    draw_fern(255, moss_y(255) + 1, -1, 2, 3, 4, 1.0)
    draw_fern(242, moss_y(242) + 1, -1, 2, 3, 4, 0.8)

    # 5e) Succulent rosettes + glowing forest mushrooms
    for sx in (69, 200, 213):
        sy = moss_y(sx) + 1
        cv.disc(sx, sy - 2, 4.0, 2.2, 2)
        cv.disc(sx, sy - 3, 2.8, 1.8, 4)
        cv.pset(sx, sy - 3, 14)

    for mx, mh in [(224, 4), (232, 6)]:
        my = moss_y(mx) + 1
        cv.rect(mx, my - mh, 1, mh, 14)
        cv.rect(mx - 2, my - mh - 2, 5, 2, 13)
        cv.rect(mx - 1, my - mh - 3, 3, 1, 13)
        cv.pset(mx - 1, my - mh - 2, 5)

    return cv.buf


def rgb444_to_rgb888(c12):
    r = ((c12 >> 8) & 0xF) * 17
    g = ((c12 >> 4) & 0xF) * 17
    b = (c12 & 0xF) * 17
    return (r, g, b)


def save_preview_png(path, buf, pal12, scale=4):
    w = W_ACT * scale
    h = H_ACT * scale
    pal8 = [rgb444_to_rgb888(c) for c in pal12]
    rows = []
    for y in range(H_ACT):
        line = bytearray()
        for x in range(W_ACT):
            r, g, b = pal8[buf[y][x]]
            line.extend(bytes((r, g, b)) * scale)
        row_bytes = b"\x00" + bytes(line)
        for _ in range(scale):
            rows.append(row_bytes)
    raw = b"".join(rows)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def pack_scene_words(buf):
    words = []
    for y in range(H_PAD):
        row = buf[y]
        for w_idx in range(W_PAD // 8):
            base = w_idx * 8
            val = 0
            for k in range(8):
                val |= (row[base + k] & 0xF) << (k * 4)
            words.append(val)
    return words


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    b0 = build_box01()
    b1 = build_box02()

    words = pack_scene_words(b0) + pack_scene_words(b1)
    assert len(words) == 10368, f"Expected 10368 words, got {len(words)}"

    mem_path = os.path.join(root, "modules", "m_disp_vga", "rtl", "data", "vga_scene_rom.mem")
    os.makedirs(os.path.dirname(mem_path), exist_ok=True)
    with open(mem_path, "w", encoding="ascii", newline="\n") as f:
        for w in words:
            f.write(f"{w:08X}\n")

    pal_b0 = [
        0x39E, 0x368, 0xB96, 0x864, 0x456, 0x678, 0x263, 0x394,
        0xDEF, 0xD32, 0x742, 0xFE5, 0xEFF, 0x485, 0xF75, 0x234,
    ]
    pal_b1 = [
        0x144, 0x132, 0x173, 0x3B5, 0x7E6, 0xCF8, 0x321, 0x864,
        0x532, 0x975, 0x233, 0x654, 0x987, 0xFE8, 0xEDB, 0x223,
    ]
    save_preview_png(os.path.join(root, "work", "asset_preview_box01.png"), b0, pal_b0, 4)
    save_preview_png(os.path.join(root, "work", "asset_preview_box02.png"), b1, pal_b1, 4)
    print(f"Generated {mem_path} ({len(words)} words) and 2 preview PNGs.")


if __name__ == "__main__":
    main()
