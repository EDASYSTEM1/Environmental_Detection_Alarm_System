#!/usr/bin/env python3
"""
tools/gen_tf_scenes.py
Generate 12 native 1128x568 24-bit uncompressed Windows BMP static master
backgrounds for the Nexys A7-100T DDR2 + microSD (TF) card
(`tf_card/IMAGES/B{1,2}_{DAY,NGT,HOT,CLD,WET,DRY}.BMP`), or convert any custom
PNG/BMP image into exact 1128x568 24-bit BMP format.

Scheme A (12 slots x 1.25 MiB = 15 MiB / 128 MiB DDR2):
  All dynamic elements (clouds, wind turbine blades, chimney smoke, lighthouse
  beam, seagulls, sailboat, underwater fish, ocean waves/ripples, fireflies,
  bio-spores, rain/lightning, snow/frost, mist, fan airflow, Doom fire, hazard
  bar, top LED cone) are stripped cleanly from the static master BMPs and
  rendered at true 60 fps by the FPGA hardware 2D PPU & scanline ripple engine.
"""

import argparse
import base64
import json
import math
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

IMG_W = 1128
IMG_H = 568

DEFAULT_HTML = pathlib.Path(
    r"c:\Users\15008\.gemini\antigravity\brain\c1cf6e0d-1793-498f-b7e3-a43c60cc9fe5\vga_ui_3page_720p.html"
)
DEFAULT_EDGE = pathlib.Path(r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe")
PROJECT_ROOT = pathlib.Path(__file__).resolve().parents[1]
DEFAULT_OUT_DIR = PROJECT_ROOT / "tf_card" / "IMAGES"

SCENE_NAMES = [
    "B1_DAY", "B1_NGT", "B1_HOT", "B1_CLD", "B1_WET", "B1_DRY", "B1_CDR", "B1_HDR",
    "B2_DAY", "B2_NGT", "B2_HOT", "B2_CLD", "B2_WET", "B2_DRY", "B2_CDR", "B2_HDR",
]


def _paeth(a, b, c):
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def read_png_rgb(data: bytes):
    """Decode an 8-bit RGB or RGBA PNG into (w, h, bytearray_rgb)."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Not a PNG file")
    pos = 8
    w = h = bit_depth = color_type = 0
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack_from(">I", data, pos)[0]
        ctype = data[pos + 4:pos + 8]
        chunk = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            w, h, bit_depth, color_type, comp, filt, interlace = struct.unpack(">IIBBBBB", chunk)
            if bit_depth != 8 or color_type not in (2, 6) or interlace != 0:
                raise ValueError(f"Unsupported PNG format: depth={bit_depth} type={color_type} interlace={interlace}")
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break

    bpp = 4 if color_type == 6 else 3
    stride = w * bpp
    raw = zlib.decompress(bytes(idat))
    out = bytearray(w * h * 3)
    prev = bytearray(stride)
    idx = 0
    for y in range(h):
        ftype = raw[idx]
        idx += 1
        cur = bytearray(raw[idx:idx + stride])
        idx += stride
        if ftype == 1:
            for i in range(bpp, stride):
                cur[i] = (cur[i] + cur[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(stride):
                cur[i] = (cur[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                cur[i] = (cur[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                cur[i] = (cur[i] + _paeth(a, b, c)) & 0xFF
        elif ftype != 0:
            raise ValueError(f"Unsupported PNG filter {ftype}")
        prev = cur
        base = y * w * 3
        if bpp == 3:
            out[base:base + w * 3] = cur
        else:
            for x in range(w):
                si = x * 4
                di = base + x * 3
                out[di] = cur[si]
                out[di + 1] = cur[si + 1]
                out[di + 2] = cur[si + 2]
    return w, h, out


def read_bmp_rgb(path: pathlib.Path):
    data = path.read_bytes()
    if len(data) < 54 or data[:2] != b"BM":
        raise ValueError("Not a Windows BMP file")
    offset, dib, w, h_raw, planes, bpp, comp = struct.unpack_from("<IIiiHHI", data, 10)
    if planes != 1 or bpp != 24 or comp != 0:
        raise ValueError("Only 24-bit uncompressed BI_RGB BMP is supported")
    top_down = h_raw < 0
    h = abs(h_raw)
    row_stride = ((w * 3 + 3) // 4) * 4
    out = bytearray(w * h * 3)
    for y in range(h):
        src_y = y if top_down else (h - 1 - y)
        sbase = offset + src_y * row_stride
        dbase = y * w * 3
        for x in range(w):
            out[dbase + x * 3] = data[sbase + x * 3 + 2]
            out[dbase + x * 3 + 1] = data[sbase + x * 3 + 1]
            out[dbase + x * 3 + 2] = data[sbase + x * 3]
    return w, h, out


def write_bmp24(path: pathlib.Path, w: int, h: int, rgb: bytearray, top_down: bool = False):
    """Write standard 24-bit uncompressed Windows BMP (bottom-up by default)."""
    row_stride = ((w * 3 + 3) // 4) * 4
    pad = b"\x00" * (row_stride - w * 3)
    pix_bytes = row_stride * h
    file_size = 54 + pix_bytes
    header = struct.pack(
        "<2sIHHI IIIHHIIIIII",
        b"BM", file_size, 0, 0, 54,
        40, w, (-h if top_down else h), 1, 24, 0, pix_bytes, 2835, 2835, 0, 0,
    )
    body = bytearray(pix_bytes)
    pos = 0
    y_iter = range(h) if top_down else range(h - 1, -1, -1)
    for y in y_iter:
        base = y * w * 3
        row_out = bytearray(w * 3)
        row_out[0::3] = rgb[base + 2:base + w * 3:3]
        row_out[1::3] = rgb[base + 1:base + w * 3:3]
        row_out[2::3] = rgb[base:base + w * 3:3]
        body[pos:pos + w * 3] = row_out
        pos += w * 3
        if pad:
            body[pos:pos + len(pad)] = pad
            pos += len(pad)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(header + bytes(body))


def resize_to_1128x568(w: int, h: int, rgb: bytearray) -> bytearray:
    if w == IMG_W and h == IMG_H:
        return rgb
    target_ar = IMG_W / float(IMG_H)
    src_ar = w / float(h)
    if src_ar > target_ar:
        cw = int(round(h * target_ar))
        ch = h
        cx0 = (w - cw) // 2
        cy0 = 0
    else:
        cw = w
        ch = int(round(w / target_ar))
        cx0 = 0
        cy0 = (h - ch) // 2

    out = bytearray(IMG_W * IMG_H * 3)
    for y in range(IMG_H):
        fy = cy0 + (y + 0.5) * ch / IMG_H - 0.5
        y0 = max(0, min(h - 1, int(math.floor(fy))))
        y1 = max(0, min(h - 1, y0 + 1))
        wy = max(0.0, min(1.0, fy - y0))
        dbase = y * IMG_W * 3
        for x in range(IMG_W):
            fx = cx0 + (x + 0.5) * cw / IMG_W - 0.5
            x0 = max(0, min(w - 1, int(math.floor(fx))))
            x1 = max(0, min(w - 1, x0 + 1))
            wx = max(0.0, min(1.0, fx - x0))
            i00 = (y0 * w + x0) * 3
            i10 = (y0 * w + x1) * 3
            i01 = (y1 * w + x0) * 3
            i11 = (y1 * w + x1) * 3
            for c in range(3):
                top = rgb[i00 + c] * (1.0 - wx) + rgb[i10 + c] * wx
                bot = rgb[i01 + c] * (1.0 - wx) + rgb[i11 + c] * wx
                val = int(round(top * (1.0 - wy) + bot * wy))
                out[dbase + x * 3 + c] = 0 if val < 0 else (255 if val > 255 else val)
    return out


EXPORT_JS_TEMPLATE = r"""
    // === Automated 1128x568 Static Master Exporter for FPGA Scheme A (DDR2 + 60fps PPU) ===
    (function exportStaticMasters() {
      const off = document.createElement('canvas');
      off.width = 1128;
      off.height = 568;
      const octx = off.getContext('2d');

      const allPresets = {
        B1_DAY: { theme: 'island',  t: 253, h: 550, l: 420, p: { waterLevel: 0.55, dryness: 0.0, heat: 0.0,  frost: 0.0,  mist: 0.0, wind: 0.25, luxSmooth: 420 } },
        B1_NGT: { theme: 'island',  t: 220, h: 580, l: 25,  p: { waterLevel: 0.55, dryness: 0.0, heat: 0.0,  frost: 0.0,  mist: 0.0, wind: 0.20, luxSmooth: 20  } },
        B1_HOT: { theme: 'island',  t: 385, h: 450, l: 460, p: { waterLevel: 0.42, dryness: 0.3, heat: 0.95, frost: 0.0,  mist: 0.0, wind: 0.60, luxSmooth: 460 } },
        B1_CLD: { theme: 'island',  t: 80,  h: 550, l: 260, p: { waterLevel: 0.55, dryness: 0.0, heat: 0.0,  frost: 0.95, mist: 0.0, wind: 0.25, luxSmooth: 260 } },
        B1_WET: { theme: 'island',  t: 220, h: 900, l: 220, p: { waterLevel: 0.88, dryness: 0.0, heat: 0.0,  frost: 0.0,  mist: 0.0, wind: 0.75, luxSmooth: 220 } },
        B1_DRY: { theme: 'island',  t: 290, h: 150, l: 480, p: { waterLevel: 0.00, dryness: 0.95,heat: 0.10, frost: 0.0,  mist: 0.0, wind: 0.25, luxSmooth: 480 } },
        B1_CDR: { theme: 'island',  t: 50,  h: 120, l: 260, p: { waterLevel: 0.00, dryness: 0.95,heat: 0.0,  frost: 0.95, mist: 0.0, wind: 0.25, luxSmooth: 260 } },
        B1_HDR: { theme: 'island',  t: 400, h: 120, l: 480, p: { waterLevel: 0.00, dryness: 0.95,heat: 0.95, frost: 0.0,  mist: 0.0, wind: 0.60, luxSmooth: 480 } },
        B2_DAY: { theme: 'biodome', t: 253, h: 550, l: 420, p: { waterLevel: 0.55, dryness: 0.0, heat: 0.0,  frost: 0.0,  mist: 0.0, wind: 0.20, luxSmooth: 420 } },
        B2_NGT: { theme: 'biodome', t: 220, h: 580, l: 25,  p: { waterLevel: 0.55, dryness: 0.0, heat: 0.0,  frost: 0.0,  mist: 0.0, wind: 0.15, luxSmooth: 20  } },
        B2_HOT: { theme: 'biodome', t: 385, h: 450, l: 460, p: { waterLevel: 0.42, dryness: 0.3, heat: 0.95, frost: 0.0,  mist: 0.0, wind: 0.60, luxSmooth: 460 } },
        B2_CLD: { theme: 'biodome', t: 80,  h: 550, l: 260, p: { waterLevel: 0.55, dryness: 0.0, heat: 0.0,  frost: 0.95, mist: 0.0, wind: 0.20, luxSmooth: 260 } },
        B2_WET: { theme: 'biodome', t: 220, h: 900, l: 220, p: { waterLevel: 0.92, dryness: 0.0, heat: 0.0,  frost: 0.0,  mist: 0.0, wind: 0.75, luxSmooth: 220 } },
        B2_DRY: { theme: 'biodome', t: 290, h: 150, l: 480, p: { waterLevel: 0.00, dryness: 0.95,heat: 0.10, frost: 0.0,  mist: 0.0, wind: 0.25, luxSmooth: 480 } },
        B2_CDR: { theme: 'biodome', t: 50,  h: 120, l: 260, p: { waterLevel: 0.00, dryness: 0.95,heat: 0.0,  frost: 0.95, mist: 0.0, wind: 0.20, luxSmooth: 260 } },
        B2_HDR: { theme: 'biodome', t: 400, h: 120, l: 480, p: { waterLevel: 0.00, dryness: 0.95,heat: 0.95, frost: 0.0,  mist: 0.0, wind: 0.60, luxSmooth: 480 } },
      };

      const batchNames = __BATCH_JSON__;
      state.page = 0;
      state.homeHudCompact = true;
      state.sensorFault = false;
      state.waveOn = false;
      state.crtOn = false;
      state.ledMode = 'OFF';
      state.fanMode = 'OFF';
      state.humidMode = 'OFF';
      state.frame = 10;

      const out = {};
      for (const name of batchNames) {
        const pr = allPresets[name];
        state.homeTheme = pr.theme;
        state.baseTempX10 = state.tempX10 = pr.t;
        state.baseHumiX10 = state.humiX10 = pr.h;
        state.baseLux = state.lux = pr.l;
        Object.assign(phys, pr.p);
        const sys = evaluateSystem();
        sys.ledOn = false; sys.fanOn = false; sys.humidOn = false;
        ctx.clearRect(0, 0, W, H);
        if (pr.theme === 'island') renderBoxIsland(ctx, sys);
        else renderBoxBioDome(ctx, sys);
        octx.clearRect(0, 0, 1128, 568);
        octx.drawImage(vga, 76, 104, 1128, 568, 0, 0, 1128, 568);
        out[name] = off.toDataURL('image/png').split(',')[1];
      }
      const pre = document.createElement('pre');
      pre.id = 'fpga-export-json';
      pre.textContent = JSON.stringify(out);
      document.body.appendChild(pre);
    })();
"""


def _must_replace(html: str, old: str, new: str, label: str) -> str:
    if old not in html:
        raise RuntimeError(f"Static-master patch failed (pattern not found): {label}")
    return html.replace(old, new, 1)


def patch_html_for_static_masters(html: str, batch_names: list[str]) -> str:
    """Strip ALL dynamic sprites & weather overlays so FPGA 60fps PPU draws them cleanly."""
    html = re.sub(r'<script[^>]*tailwindcss[^>]*></script>', '', html)

    # --- BOX-01 (renderBoxIsland) dynamic elements ---
    # 1) Shooting star
    html = _must_replace(
        html,
        "if (mp < 26 && nightFactor > 0.5) {",
        "if (false && mp < 26 && nightFactor > 0.5) {",
        "BOX-01 shooting star",
    )
    # 1b) Strip BOTH static moon and static sun so FPGA PPU renders decoupled moon & HTML rotating sun
    html = _must_replace(
        html,
        "      if (nightFactor > 0.6 && phys.heat < 0.5) {\n",
        "      if (false && nightFactor > 0.6 && phys.heat < 0.5) {\n",
        "BOX-01 static moon",
    )
    html = _must_replace(
        html,
        "      } else if (!sys.hHigh) {\n        const r = Math.round(28 + phys.heat * 12",
        "      } else if (false && !sys.hHigh) {\n        const r = Math.round(28 + phys.heat * 12",
        "BOX-01 static sun",
    )
    # 1c) Cold+Dry snow-covered seabed & zero water when waterLevel <= 0.02
    html = _must_replace(
        html,
        "      const sandDryC = mixRGB([176, 152, 104], [148, 114, 68], phys.dryness);\n"
        "      const sandDeep = mixRGB([124, 104, 68], [104, 78, 46], phys.dryness);",
        "      const sandDryC = phys.frost > 0.4 ? '#d4e8f4' : mixRGB([176, 152, 104], [148, 114, 68], phys.dryness);\n"
        "      const sandDeep = phys.frost > 0.4 ? '#9ab6cc' : mixRGB([124, 104, 68], [104, 78, 46], phys.dryness);",
        "BOX-01 snow-dusted dry seabed",
    )
    html = _must_replace(
        html,
        "      const waterDepth = Math.max(0, gBot - seaSurfaceY);",
        "      const waterDepth = (phys.waterLevel <= 0.02) ? 0 : Math.max(0, gBot - seaSurfaceY);",
        "BOX-01 zero water on dry",
    )
    # 2) Seagulls
    html = _must_replace(
        html,
        "if (!sys.hHigh && phys.heat < 0.4 && phys.frost < 0.4 && nightFactor < 0.45) {",
        "if (false && !sys.hHigh && phys.heat < 0.4 && phys.frost < 0.4 && nightFactor < 0.45) {",
        "BOX-01 seagulls",
    )
    # 3) Clouds
    html = _must_replace(
        html,
        "for (let i = 0; i < cloudN; i++) {",
        "for (let i = 0; false && i < cloudN; i++) {",
        "BOX-01 clouds",
    )
    # 4) Wind turbine blades & hub (keep tower pole!)
    html = _must_replace(
        html,
        "      const wtAng = f * (0.04 + phys.wind * 0.14);\n"
        "      c.strokeStyle = '#ffffff'; c.lineWidth = 4;\n"
        "      for (let b = 0; b < 3; b++) {\n"
        "        const a = wtAng + b * (Math.PI * 2 / 3);\n"
        "        c.beginPath(); c.moveTo(wtx, wty); c.lineTo(wtx + Math.cos(a) * 44, wty + Math.sin(a) * 44); c.stroke();\n"
        "      }\n"
        "      c.fillStyle = sys.fanOn ? '#38bdf8' : '#34d399'; c.fillRect(wtx - 5, wty - 5, 10, 10);",
        "      if (false) { /* FPGA 16-phase HD wind turbine rotor + hub */ }",
        "BOX-01 wind turbine blades",
    )
    # 5) Chimney smoke puffs
    html = _must_replace(
        html,
        "      c.fillStyle = '#8b4534'; c.fillRect(hx + 22, hy - 22, 14, 24);\n"
        "      if (phys.heat < 0.5) {",
        "      c.fillStyle = '#8b4534'; c.fillRect(hx + 22, hy - 22, 14, 24);\n"
        "      if (false && phys.heat < 0.5) {",
        "BOX-01 chimney smoke",
    )
    # 6) Lighthouse rotating searchlight beam
    html = _must_replace(
        html,
        "      if (wLit || sys.lLow) {\n"
        "        const dir = Math.sin(f * 0.035) >= 0 ? 1 : -1;",
        "      if (false && (wLit || sys.lLow)) {\n"
        "        const dir = Math.sin(f * 0.035) >= 0 ? 1 : -1;",
        "BOX-01 lighthouse beam",
    )
    # 7) Wooden sailboat
    html = _must_replace(
        html,
        "      c.save();\n"
        "      c.translate(boatX, boatY);\n"
        "      c.rotate(grounded ? 0.22 : Math.sin(f * 0.05) * 0.06);\n"
        "      c.fillStyle = '#7c4422'; c.fillRect(-26, 0, 52, 10); c.fillRect(-20, 10, 40, 6);\n"
        "      c.fillStyle = '#a46034'; c.fillRect(-24, 2, 48, 3);\n"
        "      c.fillStyle = '#d4dde8'; c.fillRect(-2, -26, 3, 26);\n"
        "      c.fillStyle = '#f8fafc'; c.fillRect(1, -24, 18, 16);\n"
        "      c.restore();",
        "      if (false) { /* FPGA PPU wooden sailboat */ }",
        "BOX-01 sailboat",
    )
    # 8) 3 underwater fish
    html = _must_replace(
        html,
        "        if (waterDepth > 28) {\n"
        "          const fTail = ((f >> 3) & 1) === 0;",
        "        if (false && waterDepth > 28) {\n"
        "          const fTail = ((f >> 3) & 1) === 0;",
        "BOX-01 underwater fish",
    )
    # 9) Reflections dx=0 + strip BOTH static sun & static moon reflections (FPGA PPU renders live reflection)
    html = _must_replace(
        html,
        "const dx = phys.frost > 0.4 ? 0 : Math.round(Math.sin(ry * 0.25 + f * 0.12) * (3 + dep * 7));",
        "const dx = 0;",
        "BOX-01 static water reflection",
    )
    html = _must_replace(
        html,
        "          if (!sys.hHigh && ry < seaSurfaceY + 70) {\n"
        "            c.fillStyle = 'rgba(255,240,140,0.34)';\n"
        "            c.fillRect(refX - 24 + dx, ry, 48, 3);\n"
        "          }",
        "          if (false && !sys.hHigh && ry < seaSurfaceY + 70) {\n"
        "            c.fillStyle = 'rgba(255,240,140,0.34)';\n"
        "            c.fillRect(refX - 24 + dx, ry, 48, 3);\n"
        "          }",
        "BOX-01 static celestial reflection",
    )
    # 10) Non-frost sea surface wave crest (keep frost ice cap for B1_CLD)
    html = _must_replace(
        html,
        "        } else {\n"
        "          c.fillStyle = 'rgba(180, 242, 255, 0.78)';",
        "        } else if (false) {\n"
        "          c.fillStyle = 'rgba(180, 242, 255, 0.78)';",
        "BOX-01 sea surface wave line",
    )
    # 11) Heat steam + Doom fire + hazard bar
    html = _must_replace(
        html,
        "      if (phys.heat > 0.15) {\n        // 海面蒸腾白热蒸汽",
        "      if (false && phys.heat > 0.15) {\n        // FPGA renders live Doom fire & hazard bar",
        "BOX-01 heat/doom fire",
    )
    # 12) Storm rain + lightning + ripples
    html = _must_replace(
        html,
        "      if (sys.hHigh) {\n        if (f % 86 < 4) {",
        "      if (false && sys.hHigh) {\n        if (f % 86 < 4) {",
        "BOX-01 storm rain/lightning",
    )
    # 13) Snowfall + corner frost
    html = _must_replace(
        html,
        "      if (phys.frost > 0.2 && !sys.hHigh) {",
        "      if (false && phys.frost > 0.2 && !sys.hHigh) {",
        "BOX-01 snow/frost",
    )
    # 14) Night fireflies
    html = _must_replace(
        html,
        "      if (nightFactor > 0.45 && phys.heat < 0.4) {",
        "      if (false && nightFactor > 0.45 && phys.heat < 0.4) {",
        "BOX-01 night fireflies",
    )

    # --- BOX-02 (renderBoxBioDome) dynamic elements ---
    # 14b) Strip static striped daylight cone so FPGA PPU renders smooth lux-reactive beam & dust
    html = _must_replace(
        html,
        "      if (sys.ledOn || (!bioGlow && !sys.lLow)) {\n"
        "        const alpha = sys.ledOn ? (0.11 + (sys.ledPct / 100) * 0.16)",
        "      if (false && (sys.ledOn || (!bioGlow && !sys.lLow))) {\n"
        "        const alpha = sys.ledOn ? (0.11 + (sys.ledPct / 100) * 0.16)",
        "BOX-02 static daylight cone",
    )
    # 15) Floating dust motes in daylight cone
    html = _must_replace(
        html,
        "        for (let i = 0; i < 20; i++) {\n"
        "          const dx = gx + 200 + ((i * 83 + Math.round(Math.sin(f * 0.03 + i) * 26)) % 720);",
        "        for (let i = 0; false && i < 20; i++) {\n"
        "          const dx = gx + 200 + ((i * 83 + Math.round(Math.sin(f * 0.03 + i) * 26)) % 720);",
        "BOX-02 dust motes",
    )
    # 16) Zero static sway
    html = _must_replace(
        html,
        "const sway = Math.sin(f * (0.036 + phys.wind * 0.065)) * (3 + phys.wind * 8) + phys.wind * 8;",
        "const sway = 0;",
        "BOX-02 canopy sway",
    )
    html = _must_replace(
        html,
        "const fernSway = Math.sin(f * 0.045) * (2 + phys.wind * 6);",
        "const fernSway = 0;",
        "BOX-02 fern sway",
    )
    # 17) Falling leaves
    html = _must_replace(
        html,
        "        for (let p = 0; p < 7; p++) {\n"
        "          const age = (f + p * 36) % 250;",
        "        for (let p = 0; false && p < 7; p++) {\n"
        "          const age = (f + p * 36) % 250;",
        "BOX-02 falling leaves",
    )
    # 18) High-humidity canopy drips
    html = _must_replace(
        html,
        "      if (sys.hHigh) {\n        c.fillStyle = '#99f6ff';",
        "      if (false && sys.hHigh) {\n        c.fillStyle = '#99f6ff';",
        "BOX-02 canopy drips",
    )
    # 19) Bio-spores / fireflies
    html = _must_replace(
        html,
        "      if (phys.heat < 0.5) {\n        const cnt = bioGlow ? 18 : 3;",
        "      if (false && phys.heat < 0.5) {\n        const cnt = bioGlow ? 18 : 3;",
        "BOX-02 fireflies/spores",
    )
    # 20) High-humidity glass drops
    html = _must_replace(
        html,
        "      if (sys.hHigh) {\n        c.fillStyle = '#88f2ff';",
        "      if (false && sys.hHigh) {\n        c.fillStyle = '#88f2ff';",
        "BOX-02 glass drops",
    )
    # 21) Snow + corner frost
    html = _must_replace(
        html,
        "      if (phys.frost > 0.2) {\n        c.fillStyle = '#ddf7ff';",
        "      if (false && phys.frost > 0.2) {\n        c.fillStyle = '#ddf7ff';",
        "BOX-02 snow/frost",
    )
    # 22) Doom fire + hazard bar + BOX-02 flooded high waterline overlay when sys.hHigh
    html = _must_replace(
        html,
        "      if (phys.heat > 0.15) {\n        drawDoomFire(c, gx, gBot, gw, 3);",
        "      if (sys.hHigh) {\n"
        "        const floodY = soilTopY - 34;\n"
        "        const fg = c.createLinearGradient(0, floodY, 0, gBot);\n"
        "        fg.addColorStop(0, 'rgba(32, 178, 232, 0.46)');\n"
        "        fg.addColorStop(0.5, 'rgba(18, 120, 186, 0.62)');\n"
        "        fg.addColorStop(1, 'rgba(10, 68, 128, 0.78)');\n"
        "        c.fillStyle = fg; c.fillRect(gx, floodY, gw, gBot - floodY);\n"
        "        c.fillStyle = 'rgba(190, 248, 255, 0.85)'; c.fillRect(gx, floodY, gw, 3);\n"
        "      }\n"
        "      if (false && phys.heat > 0.15) {\n        drawDoomFire(c, gx, gBot, gw, 3);",
        "BOX-02 doom fire + flood waterline",
    )

    anchor = "  })();\n  </script>"
    if anchor not in html:
        raise RuntimeError("Could not find script IIFE anchor in HTML")
    js = EXPORT_JS_TEMPLATE.replace("__BATCH_JSON__", json.dumps(batch_names))
    return html.replace(anchor, js + "\n" + anchor, 1)


def generate_from_html(html_path: pathlib.Path, out_dir: pathlib.Path, edge_path: pathlib.Path,
                       top_down: bool = False):
    if not html_path.is_file():
        raise FileNotFoundError(f"Reference HTML not found: {html_path}")
    if not edge_path.is_file():
        raise FileNotFoundError(f"Microsoft Edge not found: {edge_path}")

    raw_html = html_path.read_text(encoding="utf-8")
    out_dir.mkdir(parents=True, exist_ok=True)

    # Clean up obsolete 92-frame subdirectories (IMAGES/B1_DAY/, ..., IMAGES/B2_DRY/)
    for name in SCENE_NAMES:
        old_sub = out_dir / name
        if old_sub.is_dir():
            shutil.rmtree(old_sub)
            print(f"  [CLEAN] Removed obsolete multi-frame dir: {old_sub}")

    batches = [
        ["B1_DAY", "B1_NGT", "B1_HOT", "B1_CLD", "B1_WET", "B1_DRY", "B1_CDR", "B1_HDR"],
        ["B2_DAY", "B2_NGT", "B2_HOT", "B2_CLD", "B2_WET", "B2_DRY", "B2_CDR", "B2_HDR"],
    ]

    total_written = 0
    with tempfile.TemporaryDirectory(prefix="tf_static_exp_") as tmp:
        for bi, batch in enumerate(batches):
            patched = patch_html_for_static_masters(raw_html, batch)
            tmp_html = pathlib.Path(tmp) / f"export_static_{bi}.html"
            tmp_html.write_text(patched, encoding="utf-8")
            cmd = [
                str(edge_path),
                "--headless=new",
                "--disable-gpu",
                "--no-sandbox",
                "--allow-file-access-from-files",
                "--dump-dom",
                tmp_html.as_uri(),
            ]
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=90, encoding="utf-8", errors="replace")
            if res.returncode != 0:
                raise RuntimeError(f"Edge headless failed on batch {batch} (rc={res.returncode}): {res.stderr[:400]}")
            m = re.search(r'<pre id="fpga-export-json">(.*?)</pre>', res.stdout, re.S)
            if not m:
                raise RuntimeError(f"Edge dump-dom missing #fpga-export-json on batch {batch}")
            payload = json.loads(m.group(1))
            for name in batch:
                b64 = payload[name]
                w, h, rgb = read_png_rgb(base64.b64decode(b64))
                rgb_1128 = resize_to_1128x568(w, h, rgb)
                bmp_path = out_dir / f"{name}.BMP"
                write_bmp24(bmp_path, IMG_W, IMG_H, rgb_1128, top_down=top_down)
                total_written += 1
                print(f"  [OK] {bmp_path.name:10s} ({IMG_W}x{IMG_H} 24-bit BMP, {bmp_path.stat().st_size:,} bytes)")

    print(f"Done: generated {total_written}/16 native {IMG_W}x{IMG_H} static master BMPs in {out_dir}")


def convert_single_image(src: pathlib.Path, dst: pathlib.Path, top_down: bool = False):
    ext = src.suffix.lower()
    if ext == ".png":
        w, h, rgb = read_png_rgb(src.read_bytes())
    elif ext == ".bmp":
        w, h, rgb = read_bmp_rgb(src)
    else:
        raise ValueError("Only .png and .bmp are supported in stdlib mode.")
    rgb_1128 = resize_to_1128x568(w, h, rgb)
    write_bmp24(dst, IMG_W, IMG_H, rgb_1128, top_down=top_down)
    print(f"  [OK] Converted {src} ({w}x{h}) -> {dst} ({IMG_W}x{IMG_H}, {dst.stat().st_size:,} bytes)")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--html", type=pathlib.Path, default=DEFAULT_HTML, help="Reference 720p HTML file")
    ap.add_argument("--edge", type=pathlib.Path, default=DEFAULT_EDGE, help="Path to msedge.exe")
    ap.add_argument("--out-dir", type=pathlib.Path, default=DEFAULT_OUT_DIR, help="Output directory for IMAGES/*.BMP")
    ap.add_argument("--convert", type=pathlib.Path, default=None, help="Convert a single custom PNG/BMP image to 1128x568 BMP")
    ap.add_argument("--out", type=pathlib.Path, default=None, help="Output BMP path for --convert")
    ap.add_argument("--top-down", action="store_true", help="Write negative-height top-down BMP")
    args = ap.parse_args()

    if args.convert is not None:
        if args.out is None:
            ap.error("--convert requires --out <output.bmp>")
        convert_single_image(args.convert, args.out, top_down=args.top_down)
    else:
        print(f"Exporting 12 static master BMPs ({IMG_W}x{IMG_H} 24-bit) from {args.html} -> {args.out_dir}")
        generate_from_html(args.html, args.out_dir, args.edge, top_down=args.top_down)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        sys.exit(f"ERROR: {exc}")
