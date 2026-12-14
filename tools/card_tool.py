#!/usr/bin/env python3
"""
tools/card_tool.py
Prepare a FAT32 microSD (TF) card with validated 1128x568 24-bit BMP static
master scenes from `tf_card/IMAGES/B{1,2}_{DAY,NGT,HOT,CLD,WET,DRY,CDR,HDR}.BMP`,
validate user-edited BMPs on PC, or export optional `LOGS/ENVLOG.BIN` to CSV.
"""

import argparse
import binascii
import csv
import pathlib
import shutil
import struct
import sys

SECTOR = 512
EMPTY = bytes(SECTOR)
FIELDS = struct.Struct("<IhHHBBBBH")
IMG_W = 1128
IMG_H = 568
PIXEL_BYTES = IMG_W * IMG_H * 3  # 1,922,112 bytes
PROJECT = pathlib.Path(__file__).resolve().parents[1]
DEFAULT_SRC_IMAGES = PROJECT / "tf_card" / "IMAGES"
DEFAULT_SRC_AUDIO  = PROJECT / "tf_card" / "AUDIO" / "VOICE.BIN"

SCENE_FILES = [
    "B1_DAY.BMP", "B1_NGT.BMP", "B1_HOT.BMP", "B1_CLD.BMP", "B1_WET.BMP", "B1_DRY.BMP", "B1_CDR.BMP", "B1_HDR.BMP",
    "B2_DAY.BMP", "B2_NGT.BMP", "B2_HOT.BMP", "B2_CLD.BMP", "B2_WET.BMP", "B2_DRY.BMP", "B2_CDR.BMP", "B2_HDR.BMP",
]


def check_bmp(path: pathlib.Path):
    """Validate that a BMP matches the FPGA bmp_loader 1128x568 24-bit BI_RGB contract."""
    if not path.is_file():
        raise ValueError(f"File not found: {path}")
    size = path.stat().st_size
    with path.open("rb") as f:
        head = f.read(54)
    if len(head) < 54 or head[:2] != b"BM":
        raise ValueError(f"{path}: Not a Windows BMP file.")
    file_size = struct.unpack_from("<I", head, 2)[0]
    offset, dib, width, height, planes, bpp, compression = struct.unpack_from("<IIiiHHI", head, 10)
    if (width, abs(height), planes, bpp, compression) != (IMG_W, IMG_H, 1, 24, 0) or dib < 40:
        raise ValueError(
            f"{path}: Expected {IMG_W}x{IMG_H} 24-bit uncompressed Windows BMP "
            f"(got {width}x{height}, {bpp}-bit, comp={compression}, dib={dib})."
        )
    if offset < 14 + dib or not (offset + PIXEL_BYTES <= file_size <= size):
        raise ValueError(
            f"{path}: Inconsistent BMP header size/offset "
            f"(offset={offset}, file_size={file_size}, actual={size})."
        )
    return width, height, dib, size


def check_voice_bin(path: pathlib.Path):
    """Validate that AUDIO/VOICE.BIN matches the VPK1 16 kHz 8-bit PCM contract."""
    if not path.is_file():
        raise ValueError(f"Voice pack not found: {path}")
    size = path.stat().st_size
    if size < 1024:
        raise ValueError(f"{path}: Too small ({size} bytes < 1024 header).")
    head = path.read_bytes()[:16]
    magic, ver, count = struct.unpack_from("<4sHH", head, 0)
    if magic != b"VPK1" or ver != 0x0001 or not (1 <= count <= 120):
        raise ValueError(f"{path}: Invalid VPK1 header (magic={magic!r}, ver=0x{ver:04x}, count={count}).")
    return count, size


def cmd_check(target: pathlib.Path):
    if target.is_file():
        if target.suffix.upper() == ".BIN":
            cnt, sz = check_voice_bin(target)
            print(f"  [OK] {target.name:10s} VPK1 {cnt} clips {sz:,} bytes")
            return
        w, h, dib, sz = check_bmp(target)
        order = "top-down" if h < 0 else "bottom-up"
        print(f"  [OK] {target.name:10s} {w}x{abs(h)} {order} dib={dib}B {sz:,} bytes")
        print("Validated 1 BMP file successfully.")
        return

    if not target.is_dir():
        raise ValueError(f"Path not found: {target}")

    total_ok = 0
    missing = []
    for fname in SCENE_FILES:
        p = target / fname
        if not p.is_file():
            missing.append(fname)
            print(f"  [MISS] {p}")
            continue
        w, h, dib, sz = check_bmp(p)
        order = "top-down" if h < 0 else "bottom-up"
        print(f"  [OK] {fname:10s} {w}x{abs(h)} {order} dib={dib}B {sz:,} bytes")
        total_ok += 1

    if total_ok == 0:
        raise ValueError(f"No valid IMAGES/B{{1,2}}_*.BMP files found in {target}")
    if missing:
        print(f"Validated {total_ok}/16 BMP file(s); missing {len(missing)}: {', '.join(missing)}")
    else:
        print(f"Validated 16/16 BMP static master files in {target} successfully.")

    voice_p = target.parent / "AUDIO" / "VOICE.BIN"
    if voice_p.is_file():
        cnt, sz = check_voice_bin(voice_p)
        print(f"  [OK] VOICE.BIN  VPK1 {cnt} clips {sz:,} bytes")
    else:
        print(f"  [INFO] Optional {voice_p} not found (FPGA will use on-chip siren fallback).")


def cmd_prepare(root: pathlib.Path, src_dir: pathlib.Path, mib: int, no_log: bool, overwrite: bool, voice_src: pathlib.Path):
    if not root.is_dir():
        raise ValueError("Destination must be an existing mounted FAT32 directory (e.g. E:\\).")
    if not src_dir.is_dir():
        raise ValueError(f"Source BMP directory not found: {src_dir}")
    if not no_log and not (1 <= mib <= 4095):
        raise ValueError("Choose --mib in 1..4095 (FAT32 file limit).")

    img_dst = root / "IMAGES"
    img_dst.mkdir(exist_ok=True)
    copied = 0
    total = 0

    for fname in SCENE_FILES:
        src = src_dir / fname
        if not src.is_file():
            continue
        check_bmp(src)
        total += 1
        dst = img_dst / fname
        if dst.exists() and not overwrite:
            if dst.stat().st_size == src.stat().st_size and dst.read_bytes() == src.read_bytes():
                continue
            raise ValueError(f"{dst} already exists with different content (pass --overwrite to replace).")
        shutil.copy2(src, dst)
        copied += 1

    if total == 0:
        raise ValueError(f"No valid scene BMPs found in {src_dir}")
    print(f"Copied {copied} BMP file(s) -> {img_dst} (total valid on card: {total}/16)")

    if voice_src and voice_src.is_file():
        cnt, sz = check_voice_bin(voice_src)
        aud_dst_dir = root / "AUDIO"
        aud_dst_dir.mkdir(exist_ok=True)
        aud_dst = aud_dst_dir / "VOICE.BIN"
        if aud_dst.exists() and not overwrite:
            if aud_dst.stat().st_size == sz and aud_dst.read_bytes() == voice_src.read_bytes():
                print(f"Up-to-date AUDIO/VOICE.BIN ({cnt} clips, {sz:,} bytes)")
            else:
                raise ValueError(f"{aud_dst} already exists with different content (pass --overwrite to replace).")
        else:
            shutil.copy2(voice_src, aud_dst)
            print(f"Copied AUDIO/VOICE.BIN -> {aud_dst} ({cnt} clips, {sz:,} bytes)")
    else:
        print(f"Skipped AUDIO/VOICE.BIN (not found at {voice_src}); run tools/gen_voice_pack.py to generate.")

    if not no_log:
        log_dir = root / "LOGS"
        logfile = log_dir / "ENVLOG.BIN"
        if logfile.exists():
            if logfile.stat().st_size < SECTOR or (logfile.stat().st_size % SECTOR):
                raise ValueError("Existing LOGS/ENVLOG.BIN has invalid size (must be multiple of 512B).")
            print(f"Preserved existing {logfile} ({logfile.stat().st_size // SECTOR} record slots)")
        else:
            log_dir.mkdir(exist_ok=True)
            zeros = bytes(1024 * 1024)
            with logfile.open("xb") as f:
                for _ in range(mib):
                    f.write(zeros)
            print(f"Created {logfile} ({mib} MiB = {logfile.stat().st_size // SECTOR} record slots)")
    else:
        print("Skipped LOGS/ENVLOG.BIN (--no-log); FPGA runs image-only mode cleanly.")


def cmd_export(source: pathlib.Path, target: pathlib.Path):
    size = source.stat().st_size
    if not size or (size % SECTOR):
        raise ValueError("Input size must be a nonzero multiple of 512 bytes.")
    valid = damaged = empty = 0
    with source.open("rb") as f, target.open("x", encoding="utf-8-sig", newline="") as dst:
        rows = csv.writer(dst)
        rows.writerow((
            "slot", "uptime_s", "temperature_C", "humidity_pct", "lux",
            "sensor_status", "alarm_level", "alarm_source", "data_ok", "light_adc",
        ))
        for slot in range(size // SECTOR):
            sec = f.read(SECTOR)
            if sec == EMPTY:
                empty += 1
                continue
            crc = binascii.crc_hqx(sec[:20], 0xFFFF)
            if sec[:4] != b"ENV1" or sec[510:] != b"\xa5\x5a" or crc != int.from_bytes(sec[508:510], "little"):
                damaged += 1
                continue
            s, t, h, lux, status, level, src_flags, ok, adc = FIELDS.unpack_from(sec, 4)
            rows.writerow((
                slot, s, f"{t / 10:.1f}", f"{h / 10:.1f}", lux,
                f"0x{status:02X}", level, f"0x{src_flags:02X}", ok, adc,
            ))
            valid += 1
    print(f"{target}: {valid} records, {empty} empty slots, {damaged} damaged slots skipped")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    cmds = parser.add_subparsers(dest="cmd", required=True)

    p_chk = cmds.add_parser("check", help="Validate 1128x568 24-bit BMP file(s) or IMAGES directory")
    p_chk.add_argument("target", type=pathlib.Path, nargs="?", default=DEFAULT_SRC_IMAGES)

    p_prep = cmds.add_parser("prepare", help="Copy 16 IMAGES/*.BMP + AUDIO/VOICE.BIN to a FAT32 TF card")
    p_prep.add_argument("root", type=pathlib.Path, help="Mounted FAT32 TF card root (e.g. E:\\)")
    p_prep.add_argument("--src", type=pathlib.Path, default=DEFAULT_SRC_IMAGES, help="Source IMAGES folder")
    p_prep.add_argument("--voice", type=pathlib.Path, default=DEFAULT_SRC_AUDIO, help="Source AUDIO/VOICE.BIN file")
    p_prep.add_argument("--mib", type=int, default=16, help="Preallocated ENVLOG.BIN size in MiB")
    p_prep.add_argument("--no-log", action="store_true", help="Do not create LOGS/ENVLOG.BIN")
    p_prep.add_argument("--overwrite", action="store_true", help="Overwrite existing files on TF card")

    p_exp = cmds.add_parser("export", help="Export LOGS/ENVLOG.BIN into a CSV file")
    p_exp.add_argument("input", type=pathlib.Path)
    p_exp.add_argument("output", type=pathlib.Path)

    args = parser.parse_args()
    if args.cmd == "check":
        cmd_check(args.target)
    elif args.cmd == "prepare":
        cmd_prepare(args.root, args.src, args.mib, args.no_log, args.overwrite, args.voice)
    else:
        cmd_export(args.input, args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as exc:
        sys.exit(f"ERROR: {exc}")
