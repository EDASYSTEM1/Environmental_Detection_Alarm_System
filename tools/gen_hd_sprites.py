#!/usr/bin/env python3
"""
tools/gen_hd_sprites.py
Rasterize 1:1 HD sprites from HTML Canvas2D (via headless Edge) into a single
unified dual-port Block ROM (`modules/m_disp_vga/rtl/data/vga_sprite_atlas.{v,mem}`).

Memory layout (12,192 x 32-bit words = 390,144 bits <= 12,288 = 12 RAMB36):
  [    0 ..   511] CLOUD_L      (128x32, 4-bit semantic: 0=trans, 1=50% edge, 2=shade, 3=hi)
  [  512 ..   895] CLOUD_S      ( 96x32, 4-bit semantic)
  [  896 ..  1279] BOAT_FLOAT   ( 64x48, 4-bit wooden sailboat palette)
  [ 1280 ..  1663] BOAT_GROUND  ( 64x48, 4-bit tilted +0.22 rad sailboat)
  [ 1664 ..  1791] FISH_0 x2    ( 32x16 x2, 4-bit clownfish, facing left)
  [ 1792 ..  1919] FISH_1 x2    ( 32x16 x2, 4-bit cyan/gold tang, facing left)
  [ 1920 ..  2047] FISH_2 x2    ( 32x16 x2, 4-bit coral butterflyfish, facing left)
  [ 2048 ..  2175] BIRD x2      ( 32x16 x2, 4-bit seagull wings up/down)
  [ 2176 ..  2303] MIST_0       ( 32x32,    4-bit Gaussian soft humidifier mist cloud)
  [ 2304 ..  2335] GLOW         ( 16x16,    4-bit radial halo 1=25%, 2=50%, 3=core, 4=white)
  [ 2336 .. 11551] TURBINE[0..15] (96x96 x16, 2-bit AA 3-blade rotor, 7.5 deg/step)
  [11552 .. 11679] MIST_1       ( 32x32,    4-bit wispy secondary humidifier mist cloud)
  [11680 .. 12191] SUN_HD       ( 64x64,    4-bit glowing round sun with soft radial corona)

Also exports `work/sprite_atlas_preview.png` for visual inspection.
"""

import argparse
import base64
import json
import math
import pathlib
import re
import struct
import subprocess
import sys
import tempfile
import zlib

DEFAULT_EDGE = pathlib.Path(r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe")
PROJECT_ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT_V = PROJECT_ROOT / "modules" / "m_disp_vga" / "rtl" / "data" / "vga_sprite_atlas.v"
OUT_MEM = PROJECT_ROOT / "modules" / "m_disp_vga" / "rtl" / "data" / "vga_sprite_atlas.mem"
OUT_PREVIEW = PROJECT_ROOT / "work" / "sprite_atlas_preview.png"

# Fixed RGB444 palettes (index 0 = transparent) matching vga_ppu_sprites.v
BOAT_PAL = [
    None,
    (0x33, 0x22, 0x11),  # 1: dark outline / keel shadow
    (0x55, 0x33, 0x11),  # 2: deep wood lower hull
    (0x77, 0x44, 0x22),  # 3: mid wood hull (#7c4422)
    (0xAA, 0x66, 0x33),  # 4: warm plank highlight (#a46034)
    (0xCC, 0x88, 0x55),  # 5: gunwale trim
    (0x99, 0xAA, 0xBB),  # 6: mast shadow
    (0xDD, 0xDD, 0xEE),  # 7: mast body (#d4dde8)
    (0xBB, 0xCC, 0xDD),  # 8: sail shadow fold
    (0xDD, 0xEE, 0xFF),  # 9: sail mid-tone
    (0xFF, 0xFF, 0xFF),  # 10: bright white sail
    (0xEE, 0x33, 0x22),  # 11: red pennant
    (0xFF, 0xAA, 0x44),  # 12: warm brass prow accent
]

FISH0_PAL = [
    None,
    (0x00, 0x11, 0x22),  # 1: eye / dark stripe edge
    (0x99, 0x33, 0x00),  # 2: deep orange fin/outline
    (0xFF, 0x88, 0x22),  # 3: clownfish orange body
    (0xFF, 0xCC, 0x66),  # 4: bright orange highlight
    (0xFF, 0xFF, 0xFF),  # 5: crisp white stripe
    (0xCC, 0xEE, 0xFF),  # 6: soft white/fin highlight
]

FISH1_PAL = [
    None,
    (0x00, 0x11, 0x22),  # 1: eye / dark accent
    (0x11, 0x66, 0x99),  # 2: deep teal-blue shade
    (0x33, 0xCC, 0xEE),  # 3: cyan tang body
    (0x88, 0xFF, 0xFF),  # 4: bright cyan highlight
    (0xFF, 0xDD, 0x33),  # 5: gold tail / dorsal fin
    (0xFF, 0xFF, 0xAA),  # 6: bright gold tip
]

FISH2_PAL = [
    None,
    (0x00, 0x11, 0x22),  # 1: eye / dark accent
    (0xAA, 0x22, 0x55),  # 2: deep magenta shade
    (0xFF, 0x55, 0x99),  # 3: coral-pink body
    (0xFF, 0xBB, 0xDD),  # 4: soft pink highlight
    (0xFF, 0xEE, 0x55),  # 5: yellow fin / stripe
    (0xFF, 0xFF, 0xFF),  # 6: specular dot
]

BIRD_PAL = [
    None,
    (0x22, 0x33, 0x55),  # 1: 50% AA wingtip (handled by alpha in RTL)
    (0x11, 0x22, 0x44),  # 2: dark navy wing edge (#1c3048)
    (0x44, 0x66, 0x88),  # 3: slate mid wing
    (0xEE, 0xFF, 0xFF),  # 4: bright white belly / wing highlight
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


def read_png_rgba(data: bytes):
    """Decode an 8-bit RGBA PNG into (w, h, bytearray_rgba)."""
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
            if bit_depth != 8 or color_type != 6 or interlace != 0:
                raise ValueError(f"Expected 8-bit RGBA PNG, got depth={bit_depth} type={color_type}")
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
    bpp = 4
    stride = w * 4
    raw = zlib.decompress(bytes(idat))
    out = bytearray(w * h * 4)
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
        out[y * stride:(y + 1) * stride] = cur
    return w, h, out


def write_png_rgb(path: pathlib.Path, w: int, h: int, rgb: bytearray):
    def chunk(ctype, payload):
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


SPRITE_HTML = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"></head><body>
<script>
(function() {
  function mk(w, h) {
    const c = document.createElement('canvas');
    c.width = w; c.height = h;
    return [c, c.getContext('2d')];
  }
  function b64(c) { return c.toDataURL('image/png').split(',')[1]; }

  const out = {};

  // 1) CLOUD_L (128x32) — soft multi-lobe fluffy cloud (R=hi, G=shade, alpha=edge)
  {
    const [cv, c] = mk(128, 32);
    // Soft outer silhouette
    c.fillStyle = 'rgba(180,210,240,0.45)';
    [[26,20,18,10],[48,14,24,13],[76,12,26,14],[102,19,18,10],[64,22,52,9]].forEach(([x,y,rx,ry])=>{
      c.beginPath(); c.ellipse(x,y,rx,ry,0,0,Math.PI*2); c.fill();
    });
    // Mid shade base
    c.fillStyle = '#88bbee';
    [[26,21,16,8],[48,16,22,11],[76,14,24,12],[102,20,16,8],[64,23,48,7]].forEach(([x,y,rx,ry])=>{
      c.beginPath(); c.ellipse(x,y,rx,ry,0,0,Math.PI*2); c.fill();
    });
    // Bright top puffs
    c.fillStyle = '#ffffff';
    [[28,18,13,6],[49,13,19,9],[76,11,21,10],[100,17,13,6],[64,19,42,6]].forEach(([x,y,rx,ry])=>{
      c.beginPath(); c.ellipse(x,y,rx,ry,0,0,Math.PI*2); c.fill();
    });
    out.cloud_l = b64(cv);
  }

  // 2) CLOUD_S (96x32)
  {
    const [cv, c] = mk(96, 32);
    c.fillStyle = 'rgba(180,210,240,0.45)';
    [[22,20,15,9],[44,14,20,12],[68,16,18,11],[48,22,36,8]].forEach(([x,y,rx,ry])=>{
      c.beginPath(); c.ellipse(x,y,rx,ry,0,0,Math.PI*2); c.fill();
    });
    c.fillStyle = '#88bbee';
    [[22,21,13,7],[44,16,18,10],[68,18,16,9],[48,23,33,6]].forEach(([x,y,rx,ry])=>{
      c.beginPath(); c.ellipse(x,y,rx,ry,0,0,Math.PI*2); c.fill();
    });
    c.fillStyle = '#ffffff';
    [[24,18,11,5],[44,13,15,8],[67,15,13,7],[48,19,28,5]].forEach(([x,y,rx,ry])=>{
      c.beginPath(); c.ellipse(x,y,rx,ry,0,0,Math.PI*2); c.fill();
    });
    out.cloud_s = b64(cv);
  }

  // 3) BOAT_FLOAT & BOAT_GROUND (64x48, origin at (32, 30))
  function drawBoat(rot) {
    const [cv, c] = mk(64, 48);
    c.save();
    c.translate(32, 30);
    c.rotate(rot);
    // Mast + shadow
    c.fillStyle = '#99aabb'; c.fillRect(-3, -25, 2, 26);
    c.fillStyle = '#ddddee'; c.fillRect(-1, -25, 2, 26);
    // Red pennant at top
    c.fillStyle = '#ee3322';
    c.beginPath(); c.moveTo(1, -25); c.lineTo(10, -22); c.lineTo(1, -19); c.closePath(); c.fill();
    // Main curved sail (right)
    c.fillStyle = '#bbccdd';
    c.beginPath(); c.moveTo(1, -22); c.quadraticCurveTo(20, -14, 19, -3); c.lineTo(1, -3); c.closePath(); c.fill();
    c.fillStyle = '#ffffff';
    c.beginPath(); c.moveTo(2, -21); c.quadraticCurveTo(17, -14, 16, -5); c.lineTo(2, -5); c.closePath(); c.fill();
    // Small jib sail (left)
    c.fillStyle = '#ddeeff';
    c.beginPath(); c.moveTo(-3, -19); c.lineTo(-15, -4); c.lineTo(-3, -4); c.closePath(); c.fill();
    // Wooden hull outline
    c.fillStyle = '#332211';
    c.beginPath();
    c.moveTo(-27, -1); c.lineTo(27, -1); c.lineTo(21, 14); c.lineTo(-21, 14); c.closePath(); c.fill();
    // Lower hull
    c.fillStyle = '#553311';
    c.beginPath();
    c.moveTo(-25, 1); c.lineTo(25, 1); c.lineTo(19, 13); c.lineTo(-19, 13); c.closePath(); c.fill();
    // Mid hull
    c.fillStyle = '#774422';
    c.beginPath();
    c.moveTo(-25, 1); c.lineTo(25, 1); c.lineTo(22, 8); c.lineTo(-22, 8); c.closePath(); c.fill();
    // Plank highlight + gunwale
    c.fillStyle = '#aa6633'; c.fillRect(-23, 2, 46, 3);
    c.fillStyle = '#cc8855'; c.fillRect(-25, 0, 50, 2);
    // Warm brass prow lamp
    c.fillStyle = '#ffaa44'; c.fillRect(19, -4, 3, 3);
    c.restore();
    return b64(cv);
  }
  out.boat_float  = drawBoat(0.0);
  out.boat_ground = drawBoat(0.22);

  // 4) 3 Tropical Fish (32x16 x 2 tail-wag frames, facing LEFT)
  function drawFish(kind, wag) {
    const [cv, c] = mk(32, 16);
    const dy = wag ? 1 : -1;
    if (kind === 0) {
      // Clownfish (orange + white stripes)
      c.fillStyle = '#993300';
      c.beginPath(); c.moveTo(22, 8); c.lineTo(30, 3 + dy); c.lineTo(30, 13 + dy); c.closePath(); c.fill();
      c.fillStyle = '#ff8822';
      c.beginPath(); c.moveTo(23, 8); c.lineTo(29, 4 + dy); c.lineTo(29, 12 + dy); c.closePath(); c.fill();
      // Dorsal / ventral fins
      c.fillStyle = '#993300';
      c.beginPath(); c.ellipse(15, 3, 6, 3, 0, 0, Math.PI*2); c.fill();
      c.beginPath(); c.ellipse(16, 13, 5, 2.5, 0, 0, Math.PI*2); c.fill();
      // Body
      c.fillStyle = '#ff8822';
      c.beginPath(); c.ellipse(13, 8, 10, 5.5, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#ffcc66';
      c.beginPath(); c.ellipse(12, 6, 7, 2.5, 0, 0, Math.PI*2); c.fill();
      // Crisp white stripes
      c.fillStyle = '#ffffff';
      c.fillRect(11, 3, 3, 10);
      c.fillRect(18, 4, 2, 8);
      // Eye
      c.fillStyle = '#ffffff'; c.fillRect(6, 6, 3, 3);
      c.fillStyle = '#001122'; c.fillRect(6, 7, 2, 2);
    } else if (kind === 1) {
      // Cyan/Gold Tang
      c.fillStyle = '#ffdd33';
      c.beginPath(); c.moveTo(22, 8); c.lineTo(30, 2 + dy); c.lineTo(28, 8); c.lineTo(30, 14 + dy); c.closePath(); c.fill();
      c.fillStyle = '#ffdd33';
      c.beginPath(); c.ellipse(15, 3, 7, 2.5, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#116699';
      c.beginPath(); c.ellipse(13, 8, 10, 6, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#33ccee';
      c.beginPath(); c.ellipse(13, 7.5, 9, 4.8, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#88ffff';
      c.beginPath(); c.ellipse(11, 6, 6, 2.2, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#001122'; c.fillRect(6, 6, 2, 2);
      c.fillStyle = '#88ffff'; c.fillRect(7, 6, 1, 1);
    } else {
      // Coral-Pink Butterflyfish
      c.fillStyle = '#ffee55';
      c.beginPath(); c.moveTo(21, 8); c.lineTo(30, 3 + dy); c.lineTo(30, 13 + dy); c.closePath(); c.fill();
      c.fillStyle = '#aa2255';
      c.beginPath(); c.ellipse(14, 8, 9, 6.5, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#ff5599';
      c.beginPath(); c.ellipse(13.5, 8, 8, 5.5, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#ffbbdd';
      c.beginPath(); c.ellipse(12, 6, 5.5, 2.5, 0, 0, Math.PI*2); c.fill();
      c.fillStyle = '#ffee55';
      c.fillRect(14, 3, 2, 10);
      c.fillStyle = '#001122'; c.fillRect(7, 6, 2, 2);
      c.fillStyle = '#ffffff'; c.fillRect(8, 6, 1, 1);
    }
    return b64(cv);
  }
  out.fish0_0 = drawFish(0, 0); out.fish0_1 = drawFish(0, 1);
  out.fish1_0 = drawFish(1, 0); out.fish1_1 = drawFish(1, 1);
  out.fish2_0 = drawFish(2, 0); out.fish2_1 = drawFish(2, 1);

  // 5) Seagull (32x16 x 2 wing frames)
  function drawBird(up) {
    const [cv, c] = mk(32, 16);
    c.lineCap = 'round';
    c.lineJoin = 'round';
    c.strokeStyle = '#112244';
    c.lineWidth = 3.2;
    c.beginPath();
    if (up) {
      c.moveTo(3, 4); c.quadraticCurveTo(10, 2, 16, 10); c.quadraticCurveTo(22, 2, 29, 4);
    } else {
      c.moveTo(3, 12); c.quadraticCurveTo(10, 4, 16, 7); c.quadraticCurveTo(22, 4, 29, 12);
    }
    c.stroke();
    c.strokeStyle = '#eeffff';
    c.lineWidth = 1.6;
    c.beginPath();
    if (up) {
      c.moveTo(6, 5); c.quadraticCurveTo(11, 4, 16, 10); c.quadraticCurveTo(21, 4, 26, 5);
    } else {
      c.moveTo(6, 11); c.quadraticCurveTo(11, 6, 16, 8); c.quadraticCurveTo(21, 6, 26, 11);
    }
    c.stroke();
    return b64(cv);
  }
  out.bird_0 = drawBird(true);
  out.bird_1 = drawBird(false);

  // 6) Humidifier Gaussian Mist Clouds (32x32 x 2 organic vapor plumes, alpha encodes density)
  function drawMist(varIdx) {
    const [cv, c] = mk(32, 32);
    const puffs = varIdx === 0
      ? [[16,16,12,10,0.92],[10,18,8,7,0.72],[22,15,8,7,0.68],[15,11,9,6,0.62],[18,21,8,6,0.58]]
      : [[16,16,13,9,0.88],[9,14,8,7,0.70],[23,19,8,6,0.66],[13,21,8,6,0.62],[20,11,7,6,0.55]];
    puffs.forEach(([x,y,rx,ry,peak]) => {
      c.save();
      c.translate(x, y);
      c.scale(1, ry / rx);
      const g = c.createRadialGradient(0, 0, 0.5, 0, 0, rx);
      g.addColorStop(0.0,  `rgba(255,255,255,${peak})`);
      g.addColorStop(0.45, `rgba(255,255,255,${(peak * 0.62).toFixed(2)})`);
      g.addColorStop(0.78, `rgba(255,255,255,${(peak * 0.24).toFixed(2)})`);
      g.addColorStop(1.0,  'rgba(255,255,255,0.0)');
      c.fillStyle = g;
      c.beginPath(); c.arc(0, 0, rx, 0, Math.PI * 2); c.fill();
      c.restore();
    });
    return b64(cv);
  }
  out.mist_0 = drawMist(0);
  out.mist_1 = drawMist(1);

  // 6b) HD Glowing Round Sun (64x64, semantic intensity encoded in red+alpha)
  {
    const [cv, c] = mk(64, 64);
    // Soft outer corona rays (12 delicate radial beams)
    c.save();
    c.translate(32, 32);
    for (let i = 0; i < 12; i++) {
      c.save();
      c.rotate(i * Math.PI / 6);
      const rg = c.createLinearGradient(14, 0, 31, 0);
      rg.addColorStop(0, 'rgba(255, 220, 100, 0.55)');
      rg.addColorStop(0.55, 'rgba(255, 200, 80, 0.25)');
      rg.addColorStop(1, 'rgba(255, 180, 60, 0.0)');
      c.fillStyle = rg;
      c.beginPath();
      c.moveTo(14, -2.6);
      c.lineTo(31, 0);
      c.lineTo(14, 2.6);
      c.closePath();
      c.fill();
      c.restore();
    }
    // Broad warm radial halo
    const hg = c.createRadialGradient(0, 0, 12, 0, 0, 31.5);
    hg.addColorStop(0.0,  'rgba(255, 240, 150, 0.92)');
    hg.addColorStop(0.28, 'rgba(255, 210, 95, 0.65)');
    hg.addColorStop(0.58, 'rgba(255, 190, 60, 0.34)');
    hg.addColorStop(0.84, 'rgba(255, 170, 40, 0.14)');
    hg.addColorStop(1.0,  'rgba(255, 160, 30, 0.0)');
    c.fillStyle = hg;
    c.beginPath(); c.arc(0, 0, 31.5, 0, Math.PI * 2); c.fill();
    // Crisp luminous solar disc with radial warmth gradient
    const dg = c.createRadialGradient(-3, -3, 1, 0, 0, 16.5);
    dg.addColorStop(0.0,  'rgba(255, 255, 255, 1.0)');
    dg.addColorStop(0.42, 'rgba(255, 248, 180, 1.0)');
    dg.addColorStop(0.82, 'rgba(255, 210, 80, 1.0)');
    dg.addColorStop(1.0,  'rgba(255, 175, 45, 0.96)');
    c.fillStyle = dg;
    c.beginPath(); c.arc(0, 0, 16.2, 0, Math.PI * 2); c.fill();
    c.restore();
    out.sun_hd = b64(cv);
  }

  // 7) Radial Glow Halo (16x16, firefly / bio-spore)
  {
    const [cv, c] = mk(16, 16);
    const g = c.createRadialGradient(8, 8, 0.5, 8, 8, 7.5);
    g.addColorStop(0.0, 'rgba(255,255,255,1.0)');
    g.addColorStop(0.28, 'rgba(255,255,255,0.88)');
    g.addColorStop(0.55, 'rgba(255,255,255,0.52)');
    g.addColorStop(0.82, 'rgba(255,255,255,0.22)');
    g.addColorStop(1.0, 'rgba(255,255,255,0.0)');
    c.fillStyle = g;
    c.fillRect(0, 0, 16, 16);
    out.glow = b64(cv);
  }

  // 8) 16-phase Anti-Aliased Wind Turbine 3-Blade Rotor (96x96, 7.5 deg/step)
  out.turbine = [];
  for (let ph = 0; ph < 16; ph++) {
    const [cv, c] = mk(96, 96);
    const baseAng = ph * (Math.PI * 2 / 48); // 7.5 degrees per phase
    c.save();
    c.translate(48, 48);
    for (let b = 0; b < 3; b++) {
      c.save();
      c.rotate(baseAng + b * (Math.PI * 2 / 3));
      // Shaded trailing edge
      c.fillStyle = '#bbccdd';
      c.beginPath();
      c.moveTo(0, -1.5);
      c.lineTo(44, -0.6);
      c.lineTo(44, 1.4);
      c.lineTo(6, 3.2);
      c.lineTo(0, 2.2);
      c.closePath();
      c.fill();
      // Bright white aerodynamic leading edge
      c.fillStyle = '#ffffff';
      c.beginPath();
      c.moveTo(0, -2.2);
      c.lineTo(6, -2.8);
      c.lineTo(44, -1.2);
      c.lineTo(44, 0.4);
      c.lineTo(0, 0.8);
      c.closePath();
      c.fill();
      c.restore();
    }
    // Hub ring (center filled live in RTL)
    c.fillStyle = '#bbccdd';
    c.beginPath(); c.arc(0, 0, 6.2, 0, Math.PI * 2); c.fill();
    c.restore();
    out.turbine.push(b64(cv));
  }

  const pre = document.createElement('pre');
  pre.id = 'sprite-export-json';
  pre.textContent = JSON.stringify(out);
  document.body.appendChild(pre);
})();
</script>
</body></html>
"""


def nearest_pal(r, g, b, pal):
    best_i = 1
    best_d = 10**9
    for i in range(1, len(pal)):
        pr, pg, pb = pal[i]
        d = (r - pr) ** 2 + (g - pg) ** 2 + (b - pb) ** 2
        if d < best_d:
            best_d = d
            best_i = i
    return best_i


def quantize_cloud(w, h, rgba):
    pix = []
    for i in range(0, w * h * 4, 4):
        r, g, b, a = rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]
        if a < 40:
            pix.append(0)
        elif a < 170:
            pix.append(1)  # 50% translucent soft edge
        elif r >= 220:
            pix.append(3)  # highlight top
        else:
            pix.append(2)  # shaded bottom
    return pix


def quantize_palette(w, h, rgba, pal, alpha_thresh=110):
    pix = []
    for i in range(0, w * h * 4, 4):
        r, g, b, a = rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]
        if a < alpha_thresh:
            pix.append(0)
        else:
            pix.append(nearest_pal(r, g, b, pal))
    return pix


def quantize_bird(w, h, rgba):
    pix = []
    for i in range(0, w * h * 4, 4):
        r, g, b, a = rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]
        if a < 48:
            pix.append(0)
        elif a < 160:
            pix.append(1)  # 50% AA edge
        elif r >= 180:
            pix.append(4)  # white belly/wing highlight
        elif r >= 55:
            pix.append(3)  # slate mid
        else:
            pix.append(2)  # dark navy
    return pix


def quantize_mist(w, h, rgba):
    pix = []
    for i in range(0, w * h * 4, 4):
        a = rgba[i + 3]
        if a < 22:
            pix.append(0)
        elif a < 68:
            pix.append(1)  # ultra-soft feather (Bayer 12.5%)
        elif a < 126:
            pix.append(2)  # 25% mist
        elif a < 188:
            pix.append(3)  # 50% mist
        else:
            pix.append(4)  # 75% core mist
    return pix


def quantize_sun(w, h, rgba):
    """64x64 glowing round sun -> 4-bit semantic tiers (0=trans, 1..3=halo/corona, 4..6=solar disc)."""
    pix = []
    cx, cy = w * 0.5, h * 0.5
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 4
            r, g, b, a = rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]
            dist = math.hypot(x + 0.5 - cx, y + 0.5 - cy)
            if a < 24:
                pix.append(0)
            elif dist <= 15.8:
                if dist <= 7.2:
                    pix.append(6)  # radiant white-gold core
                elif dist <= 12.2:
                    pix.append(5)  # solar yellow mid disc
                else:
                    pix.append(4)  # golden outer disc
            elif dist <= 17.6:
                pix.append(3)      # 75% soft AA disc rim / inner corona
            elif a >= 120:
                pix.append(2)      # 50% mid halo / bright corona beam
            else:
                pix.append(1)      # 25% outer warm aura / ray tip
    return pix


def quantize_glow(w, h, rgba):
    pix = []
    for i in range(0, w * h * 4, 4):
        a = rgba[i + 3]
        if a < 28:
            pix.append(0)
        elif a < 92:
            pix.append(1)  # 25% outer halo
        elif a < 168:
            pix.append(2)  # 50% mid halo
        elif a < 236:
            pix.append(3)  # 100% core glow color
        else:
            pix.append(4)  # 100% white hot center
    return pix


def quantize_turbine_2bit(w, h, rgba):
    pix = []
    for i in range(0, w * h * 4, 4):
        r, g, b, a = rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]
        if a < 48:
            pix.append(0)
        elif a < 168:
            pix.append(1)  # 50% AA blend with sky
        elif r >= 232:
            pix.append(3)  # bright white leading/core
        else:
            pix.append(2)  # shaded trailing edge
    return pix


def pack_4bit(pix):
    assert len(pix) % 8 == 0
    words = []
    for i in range(0, len(pix), 8):
        w32 = 0
        for k in range(8):
            w32 |= (pix[i + k] & 0xF) << (k * 4)
        words.append(w32)
    return words


def pack_2bit(pix):
    assert len(pix) % 16 == 0
    words = []
    for i in range(0, len(pix), 16):
        w32 = 0
        for k in range(16):
            w32 |= (pix[i + k] & 0x3) << (k * 2)
        words.append(w32)
    return words


def render_preview(sprites_4b, turbine_2b, out_png: pathlib.Path):
    pw, ph = 512, 384
    bg = bytearray(pw * ph * 3)
    for y in range(ph):
        for x in range(pw):
            chk = ((x >> 3) ^ (y >> 3)) & 1
            c = (26, 48, 76) if chk else (20, 38, 62)
            idx = (y * pw + x) * 3
            bg[idx:idx + 3] = bytes(c)

    def blit_4b(ox, oy, w, h, pix, pal_fn):
        for y in range(h):
            for x in range(w):
                v = pix[y * w + x]
                if v == 0:
                    continue
                r, g, b = pal_fn(v)
                di = ((oy + y) * pw + (ox + x)) * 3
                bg[di] = r; bg[di + 1] = g; bg[di + 2] = b

    cloud_pal = {1: (120, 175, 220), 2: (195, 225, 250), 3: (255, 255, 255)}
    mist_pal = {1: (70, 115, 130), 2: (120, 180, 195), 3: (180, 235, 240), 4: (230, 255, 252)}
    glow_pal = {1: (60, 120, 80), 2: (120, 210, 100), 3: (220, 255, 85), 4: (255, 255, 255)}
    sun_pal = {
        1: (120, 115, 70), 2: (190, 165, 65), 3: (245, 195, 55),
        4: (255, 204, 48), 5: (255, 238, 102), 6: (255, 255, 220),
    }

    blit_4b(8, 8, 128, 32, sprites_4b["cloud_l"], lambda v: cloud_pal[v])
    blit_4b(148, 8, 96, 32, sprites_4b["cloud_s"], lambda v: cloud_pal[v])
    blit_4b(260, 8, 64, 48, sprites_4b["boat_float"], lambda v: BOAT_PAL[v])
    blit_4b(336, 8, 64, 48, sprites_4b["boat_ground"], lambda v: BOAT_PAL[v])
    blit_4b(412, 8, 64, 64, sprites_4b["sun_hd"], lambda v: sun_pal[v])
    blit_4b(8, 64, 32, 16, sprites_4b["fish0_0"], lambda v: FISH0_PAL[v])
    blit_4b(48, 64, 32, 16, sprites_4b["fish0_1"], lambda v: FISH0_PAL[v])
    blit_4b(96, 64, 32, 16, sprites_4b["fish1_0"], lambda v: FISH1_PAL[v])
    blit_4b(136, 64, 32, 16, sprites_4b["fish1_1"], lambda v: FISH1_PAL[v])
    blit_4b(184, 64, 32, 16, sprites_4b["fish2_0"], lambda v: FISH2_PAL[v])
    blit_4b(224, 64, 32, 16, sprites_4b["fish2_1"], lambda v: FISH2_PAL[v])
    blit_4b(272, 64, 32, 16, sprites_4b["bird_0"], lambda v: BIRD_PAL[v])
    blit_4b(312, 64, 32, 16, sprites_4b["bird_1"], lambda v: BIRD_PAL[v])
    blit_4b(352, 64, 32, 32, sprites_4b["mist_0"], lambda v: mist_pal[v])
    blit_4b(388, 64, 32, 32, sprites_4b["mist_1"], lambda v: mist_pal[v])
    blit_4b(484, 24, 16, 16, sprites_4b["glow"], lambda v: glow_pal[v])

    # Show 4 turbine phases (0, 4, 8, 12) + 4 more (2, 6, 10, 14)
    wt_pal = {1: (120, 165, 200), 2: (187, 204, 221), 3: (255, 255, 255)}
    for idx, phase in enumerate([0, 2, 4, 6, 8, 10, 12, 14]):
        ox = 16 + (idx % 4) * 120
        oy = 112 + (idx // 4) * 124
        tp = turbine_2b[phase]
        for y in range(96):
            for x in range(96):
                v = tp[y * 96 + x]
                if v == 0:
                    continue
                r, g, b = wt_pal[v]
                di = ((oy + y) * pw + (ox + x)) * 3
                bg[di] = r; bg[di + 1] = g; bg[di + 2] = b

    write_png_rgb(out_png, pw, ph, bg)


VERILOG_TEMPLATE = """// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_sprite_atlas.v
//  1:1 高清精灵图集双端口块 ROM（由 tools/gen_hd_sprites.py 自动生成）
//
//  容量：12,192 x 32-bit = 390,144 bit（<= 12,288 字，精确维持 12 块 RAMB36）
//  延迟：1 拍同步双端口读出（Stage 1 addr_a/addr_b -> Stage 2 data_a/data_b）
//
//  地址映射（Word 地址 0..12191）：
//      0 ..   511 : CLOUD_L      (128x32, 4-bit 语义, stride 16)
//    512 ..   895 : CLOUD_S      ( 96x32, 4-bit 语义, stride 12)
//    896 ..  1279 : BOAT_FLOAT   ( 64x48, 4-bit 调色板, stride 8)
//   1280 ..  1663 : BOAT_GROUND  ( 64x48, 4-bit 调色板, stride 8)
//   1664 ..  1791 : FISH_0 x2    ( 32x16 x2, 4-bit 小丑鱼, stride 4)
//   1792 ..  1919 : FISH_1 x2    ( 32x16 x2, 4-bit 青金鱼, stride 4)
//   1920 ..  2047 : FISH_2 x2    ( 32x16 x2, 4-bit 珊瑚鱼, stride 4)
//   2048 ..  2175 : BIRD x2      ( 32x16 x2, 4-bit 海鸥, stride 4)
//   2176 ..  2303 : MIST_0       ( 32x32,    4-bit 高斯柔边水雾团 0, stride 4)
//   2304 ..  2335 : GLOW         ( 16x16,    4-bit 荧光孢子光晕, stride 2)
//   2336 .. 11551 : TURBINE[0..15] (96x96 x16, 2-bit 抗锯齿三叶轮, stride 6)
//  11552 .. 11679 : MIST_1       ( 32x32,    4-bit 高斯柔边水雾团 1, stride 4)
//  11680 .. 12191 : SUN_HD       ( 64x64,    4-bit 高清柔光圆日, stride 8)
// ============================================================================
`default_nettype none

module vga_sprite_atlas (
    input  wire        pix_clk,
    input  wire [13:0] addr_a,
    input  wire [13:0] addr_b,
    output reg  [31:0] data_a,
    output reg  [31:0] data_b
);

    (* rom_style = "block" *) reg [31:0] rom [0:12191];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_sprite_atlas.mem", rom);
`else
        $readmemh("vga_sprite_atlas.mem", rom);
`endif
    end

    always @(posedge pix_clk) begin
        data_a <= rom[addr_a];
        data_b <= rom[addr_b];
    end

endmodule

`default_nettype wire
"""


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--edge", type=pathlib.Path, default=DEFAULT_EDGE)
    args = ap.parse_args()

    if not args.edge.is_file():
        raise FileNotFoundError(f"Microsoft Edge not found: {args.edge}")

    with tempfile.TemporaryDirectory(prefix="hd_sprites_") as tmp:
        html_file = pathlib.Path(tmp) / "sprites.html"
        html_file.write_text(SPRITE_HTML, encoding="utf-8")
        cmd = [
            str(args.edge),
            "--headless=new",
            "--disable-gpu",
            "--no-sandbox",
            "--allow-file-access-from-files",
            "--dump-dom",
            html_file.as_uri(),
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=60, encoding="utf-8", errors="replace")
        if res.returncode != 0:
            raise RuntimeError(f"Edge headless failed (rc={res.returncode}): {res.stderr[:400]}")
        m = re.search(r'<pre id="sprite-export-json">(.*?)</pre>', res.stdout, re.S)
        if not m:
            raise RuntimeError("Missing #sprite-export-json in Edge output")
        raw = json.loads(m.group(1))

    def dec(key):
        return read_png_rgba(base64.b64decode(raw[key]))

    sprites_4b = {}
    w, h, rgba = dec("cloud_l");     assert (w, h) == (128, 32); sprites_4b["cloud_l"]     = quantize_cloud(w, h, rgba)
    w, h, rgba = dec("cloud_s");     assert (w, h) == (96, 32);  sprites_4b["cloud_s"]     = quantize_cloud(w, h, rgba)
    w, h, rgba = dec("boat_float");  assert (w, h) == (64, 48);  sprites_4b["boat_float"]  = quantize_palette(w, h, rgba, BOAT_PAL)
    w, h, rgba = dec("boat_ground"); assert (w, h) == (64, 48);  sprites_4b["boat_ground"] = quantize_palette(w, h, rgba, BOAT_PAL)
    w, h, rgba = dec("fish0_0");     assert (w, h) == (32, 16);  sprites_4b["fish0_0"]     = quantize_palette(w, h, rgba, FISH0_PAL)
    w, h, rgba = dec("fish0_1");     assert (w, h) == (32, 16);  sprites_4b["fish0_1"]     = quantize_palette(w, h, rgba, FISH0_PAL)
    w, h, rgba = dec("fish1_0");     assert (w, h) == (32, 16);  sprites_4b["fish1_0"]     = quantize_palette(w, h, rgba, FISH1_PAL)
    w, h, rgba = dec("fish1_1");     assert (w, h) == (32, 16);  sprites_4b["fish1_1"]     = quantize_palette(w, h, rgba, FISH1_PAL)
    w, h, rgba = dec("fish2_0");     assert (w, h) == (32, 16);  sprites_4b["fish2_0"]     = quantize_palette(w, h, rgba, FISH2_PAL)
    w, h, rgba = dec("fish2_1");     assert (w, h) == (32, 16);  sprites_4b["fish2_1"]     = quantize_palette(w, h, rgba, FISH2_PAL)
    w, h, rgba = dec("bird_0");      assert (w, h) == (32, 16);  sprites_4b["bird_0"]      = quantize_bird(w, h, rgba)
    w, h, rgba = dec("bird_1");      assert (w, h) == (32, 16);  sprites_4b["bird_1"]      = quantize_bird(w, h, rgba)
    w, h, rgba = dec("mist_0");      assert (w, h) == (32, 32);  sprites_4b["mist_0"]      = quantize_mist(w, h, rgba)
    w, h, rgba = dec("mist_1");      assert (w, h) == (32, 32);  sprites_4b["mist_1"]      = quantize_mist(w, h, rgba)
    w, h, rgba = dec("glow");        assert (w, h) == (16, 16);  sprites_4b["glow"]        = quantize_glow(w, h, rgba)
    w, h, rgba = dec("sun_hd");      assert (w, h) == (64, 64);  sprites_4b["sun_hd"]      = quantize_sun(w, h, rgba)

    turbine_2b = []
    for ph in range(16):
        w, h, rgba = read_png_rgba(base64.b64decode(raw["turbine"][ph]))
        assert (w, h) == (96, 96)
        turbine_2b.append(quantize_turbine_2bit(w, h, rgba))

    words = []
    order_4b = [
        ("cloud_l", 512), ("cloud_s", 384),
        ("boat_float", 384), ("boat_ground", 384),
        ("fish0_0", 64), ("fish0_1", 64),
        ("fish1_0", 64), ("fish1_1", 64),
        ("fish2_0", 64), ("fish2_1", 64),
        ("bird_0", 64), ("bird_1", 64),
        ("mist_0", 128),
        ("glow", 32),
    ]
    for key, exp_w in order_4b:
        pw = pack_4bit(sprites_4b[key])
        assert len(pw) == exp_w, f"{key}: got {len(pw)} words, expected {exp_w}"
        words.extend(pw)
    assert len(words) == 2336

    for ph in range(16):
        pw = pack_2bit(turbine_2b[ph])
        assert len(pw) == 576
        words.extend(pw)
    assert len(words) == 11552

    for key, exp_w in [("mist_1", 128), ("sun_hd", 512)]:
        pw = pack_4bit(sprites_4b[key])
        assert len(pw) == exp_w, f"{key}: got {len(pw)} words, expected {exp_w}"
        words.extend(pw)
    assert len(words) == 12192

    OUT_MEM.parent.mkdir(parents=True, exist_ok=True)
    OUT_MEM.write_text("\n".join(f"{w32:08X}" for w32 in words) + "\n", encoding="utf-8")
    OUT_V.write_text(VERILOG_TEMPLATE, encoding="utf-8")
    render_preview(sprites_4b, turbine_2b, OUT_PREVIEW)

    print(f"[OK] Wrote {OUT_MEM} ({len(words)} x 32-bit words = {len(words)*32:,} bits, ~12 RAMB36)")
    print(f"[OK] Wrote {OUT_V}")
    print(f"[OK] Wrote {OUT_PREVIEW}")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        sys.exit(f"ERROR: {exc}")
