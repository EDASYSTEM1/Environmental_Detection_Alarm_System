#!/usr/bin/env python3
"""
tools/gen_voice_pack.py
Generate bilingual (ZH/EN) 16 kHz 8-bit unsigned PCM voice pack `tf_card/AUDIO/VOICE.BIN`
and synchronized Verilog clip ID header `modules/m_alarm/rtl/voice_clip_ids.vh`.

Backends:
  --backend auto (default): try edge-tts (zh-CN-XiaoxiaoNeural / en-US-JennyNeural),
                            fall back automatically to Windows SAPI (Huihui / Zira)
                            if offline or unavailable.
  --backend edge          : force edge-tts neural voices.
  --backend sapi          : force local Windows System.Speech offline voices.

Binary format (VPK1):
  Bytes 0..3     : Magic "VPK1"
  Bytes 4..5     : Version 0x0001 (little-endian)
  Bytes 6..7     : Clip count N (little-endian, <= 120)
  Bytes 8..15    : Reserved (0)
  Bytes 16..1023 : Up to 126 index entries, 8 bytes each:
                   {offset_burst: uint32 LE, len_bytes: uint32 LE}
                   where offset_burst is in 16-byte DDR2 bursts from byte 0 of VOICE.BIN.
  Bytes 1024..EOF: 16-byte aligned 16 kHz mono 8-bit unsigned PCM audio bodies.
"""

import argparse
import asyncio
import math
import pathlib
import struct
import subprocess
import sys
import tempfile
import wave

PROJECT = pathlib.Path(__file__).resolve().parents[1]
OUT_BIN = PROJECT / "tf_card" / "AUDIO" / "VOICE.BIN"
OUT_VH = PROJECT / "modules" / "m_alarm" / "rtl" / "voice_clip_ids.vh"

SAMPLE_RATE = 16000
HEADER_BYTES = 1024
BURST_BYTES = 16

ZH_VOICE_EDGE = "zh-CN-XiaoxiaoNeural"
EN_VOICE_EDGE = "en-US-JennyNeural"
ZH_VOICE_SAPI = "Microsoft Huihui Desktop"
EN_VOICE_SAPI = "Microsoft Zira Desktop"

# (const_name, lang, text)
# ZH: 0..34 (35 clips), EN: 35..86 (52 clips), CHIME: 87 (1 clip) => 88 clips total
CLIPS = [
    # ---- Chinese (0..34) ----
    ("CLIP_ZH_WARN",       "zh", "警告"),
    ("CLIP_ZH_MULTI",      "zh", "多重警告"),
    ("CLIP_ZH_FAULT",      "zh", "系统故障"),
    ("CLIP_ZH_NEAR",       "zh", "注意，指标接近阈值"),
    ("CLIP_ZH_CLEAR",      "zh", "环境已恢复正常"),
    ("CLIP_ZH_TEMP_OFF",   "zh", "温度传感器离线"),
    ("CLIP_ZH_HUMI_OFF",   "zh", "湿度传感器离线"),
    ("CLIP_ZH_LUX_OFF",    "zh", "光照传感器离线"),
    ("CLIP_ZH_TEMP_HI",    "zh", "温度过高"),
    ("CLIP_ZH_TEMP_LO",    "zh", "温度过低"),
    ("CLIP_ZH_HUMI_HI",    "zh", "湿度过高"),
    ("CLIP_ZH_HUMI_LO",    "zh", "湿度过低"),
    ("CLIP_ZH_LUX_HI",     "zh", "光照过强"),
    ("CLIP_ZH_LUX_LO",     "zh", "光照不足"),
    ("CLIP_ZH_CUR_TEMP",   "zh", "当前温度"),
    ("CLIP_ZH_CUR_HUMI",   "zh", "当前湿度"),
    ("CLIP_ZH_CUR_LUX",    "zh", "当前光照"),
    ("CLIP_ZH_UNIT_C",     "zh", "摄氏度"),
    ("CLIP_ZH_UNIT_PCT",   "zh", "百分之"),
    ("CLIP_ZH_UNIT_LUX",   "zh", "勒克斯"),
    ("CLIP_ZH_MINUS",      "zh", "零下"),
    ("CLIP_ZH_POINT",      "zh", "点"),
    ("CLIP_ZH_D0",         "zh", "零"),
    ("CLIP_ZH_D1",         "zh", "一"),
    ("CLIP_ZH_D2",         "zh", "二"),
    ("CLIP_ZH_D3",         "zh", "三"),
    ("CLIP_ZH_D4",         "zh", "四"),
    ("CLIP_ZH_D5",         "zh", "五"),
    ("CLIP_ZH_D6",         "zh", "六"),
    ("CLIP_ZH_D7",         "zh", "七"),
    ("CLIP_ZH_D8",         "zh", "八"),
    ("CLIP_ZH_D9",         "zh", "九"),
    ("CLIP_ZH_TEN",        "zh", "十"),
    ("CLIP_ZH_HUNDRED",    "zh", "百"),
    ("CLIP_ZH_THOUSAND",   "zh", "千"),

    # ---- English (35..86) ----
    ("CLIP_EN_WARN",       "en", "Warning"),
    ("CLIP_EN_MULTI",      "en", "Multiple alerts"),
    ("CLIP_EN_FAULT",      "en", "System fault"),
    ("CLIP_EN_NEAR",       "en", "Notice, approaching limit"),
    ("CLIP_EN_CLEAR",      "en", "Environment normal"),
    ("CLIP_EN_TEMP_OFF",   "en", "Temperature sensor offline"),
    ("CLIP_EN_HUMI_OFF",   "en", "Humidity sensor offline"),
    ("CLIP_EN_LUX_OFF",    "en", "Light sensor offline"),
    ("CLIP_EN_TEMP_HI",    "en", "High temperature"),
    ("CLIP_EN_TEMP_LO",    "en", "Low temperature"),
    ("CLIP_EN_HUMI_HI",    "en", "High humidity"),
    ("CLIP_EN_HUMI_LO",    "en", "Low humidity"),
    ("CLIP_EN_LUX_HI",     "en", "High light"),
    ("CLIP_EN_LUX_LO",     "en", "Low light"),
    ("CLIP_EN_CUR_TEMP",   "en", "Temperature"),
    ("CLIP_EN_CUR_HUMI",   "en", "Humidity"),
    ("CLIP_EN_CUR_LUX",    "en", "Light"),
    ("CLIP_EN_UNIT_C",     "en", "degrees Celsius"),
    ("CLIP_EN_UNIT_PCT",   "en", "percent"),
    ("CLIP_EN_UNIT_LUX",   "en", "lux"),
    ("CLIP_EN_MINUS",      "en", "minus"),
    ("CLIP_EN_POINT",      "en", "point"),
    ("CLIP_EN_D0",         "en", "zero"),
    ("CLIP_EN_D1",         "en", "one"),
    ("CLIP_EN_D2",         "en", "two"),
    ("CLIP_EN_D3",         "en", "three"),
    ("CLIP_EN_D4",         "en", "four"),
    ("CLIP_EN_D5",         "en", "five"),
    ("CLIP_EN_D6",         "en", "six"),
    ("CLIP_EN_D7",         "en", "seven"),
    ("CLIP_EN_D8",         "en", "eight"),
    ("CLIP_EN_D9",         "en", "nine"),
    ("CLIP_EN_N10",        "en", "ten"),
    ("CLIP_EN_N11",        "en", "eleven"),
    ("CLIP_EN_N12",        "en", "twelve"),
    ("CLIP_EN_N13",        "en", "thirteen"),
    ("CLIP_EN_N14",        "en", "fourteen"),
    ("CLIP_EN_N15",        "en", "fifteen"),
    ("CLIP_EN_N16",        "en", "sixteen"),
    ("CLIP_EN_N17",        "en", "seventeen"),
    ("CLIP_EN_N18",        "en", "eighteen"),
    ("CLIP_EN_N19",        "en", "nineteen"),
    ("CLIP_EN_N20",        "en", "twenty"),
    ("CLIP_EN_N30",        "en", "thirty"),
    ("CLIP_EN_N40",        "en", "forty"),
    ("CLIP_EN_N50",        "en", "fifty"),
    ("CLIP_EN_N60",        "en", "sixty"),
    ("CLIP_EN_N70",        "en", "seventy"),
    ("CLIP_EN_N80",        "en", "eighty"),
    ("CLIP_EN_N90",        "en", "ninety"),
    ("CLIP_EN_HUNDRED",    "en", "hundred"),
    ("CLIP_EN_THOUSAND",   "en", "thousand"),

    # ---- Synthetic prompt chime for VOICE ONLY mode (87) ----
    ("CLIP_CHIME",         "synth", ""),
]


def synth_chime() -> bytes:
    """Synthesize a clean 0.30 s dual-tone electronic chime (880 Hz -> 1320 Hz)."""
    n_total = int(SAMPLE_RATE * 0.30)
    half = n_total // 2
    out = bytearray(n_total)
    for i in range(n_total):
        freq = 880.0 if i < half else 1320.0
        local_i = i if i < half else (i - half)
        env = 1.0
        fade = 160  # 10 ms fade
        if local_i < fade:
            env = local_i / fade
        elif local_i > (half - fade):
            env = max(0.0, (half - local_i) / fade)
        val = math.sin(2.0 * math.pi * freq * (i / SAMPLE_RATE)) * env * 0.80
        out[i] = max(0, min(255, int(round(128.0 + val * 115.0))))
    return bytes(out)


def pcm16_to_u8_trimmed(samples, sr: int) -> bytes:
    """Resample (if needed), trim leading/trailing silence, normalize, and convert to 8-bit unsigned PCM."""
    if sr != SAMPLE_RATE and len(samples) > 1:
        ratio = sr / SAMPLE_RATE
        out_len = max(1, int(round(len(samples) / ratio)))
        resampled = []
        max_idx = len(samples) - 1
        for i in range(out_len):
            pos = i * ratio
            idx = int(pos)
            frac = pos - idx
            if idx >= max_idx:
                resampled.append(float(samples[max_idx]))
            else:
                resampled.append(samples[idx] * (1.0 - frac) + samples[idx + 1] * frac)
        samples = resampled
    else:
        samples = [float(s) for s in samples]

    if not samples:
        return bytes([128] * 64)

    peak = max(abs(s) for s in samples)
    if peak < 1e-6:
        return bytes([128] * 64)

    # Trim silence below 2.5% of peak, keeping 18 ms padding for natural transitions
    thresh = peak * 0.025
    start = 0
    end = len(samples) - 1
    while start < end and abs(samples[start]) < thresh:
        start += 1
    while end > start and abs(samples[end]) < thresh:
        end -= 1
    pad = int(SAMPLE_RATE * 0.018)
    start = max(0, start - pad)
    end = min(len(samples) - 1, end + pad)
    trimmed = samples[start : end + 1]

    # Peak normalize to 92% of +/-127
    scale = (127.0 * 0.92) / peak
    out = bytearray(len(trimmed))
    for i, s in enumerate(trimmed):
        v = int(round(128.0 + s * scale))
        out[i] = 0 if v < 0 else (255 if v > 255 else v)
    return bytes(out)


def decode_mp3_bytes(mp3_data: bytes) -> bytes:
    """Decode MP3 bytes to 16 kHz mono 8-bit unsigned PCM using miniaudio."""
    import miniaudio

    decoded = miniaudio.decode(
        mp3_data,
        output_format=miniaudio.SampleFormat.SIGNED16,
        nchannels=1,
        sample_rate=SAMPLE_RATE,
    )
    return pcm16_to_u8_trimmed(decoded.samples, decoded.sample_rate)


def decode_wav_file(wav_path: pathlib.Path) -> bytes:
    """Read a mono/stereo 16-bit WAV file and convert to 16 kHz 8-bit unsigned PCM."""
    with wave.open(str(wav_path), "rb") as wf:
        ch = wf.getnchannels()
        sw = wf.getsampwidth()
        sr = wf.getframerate()
        raw = wf.readframes(wf.getnframes())
    if sw != 2:
        raise RuntimeError(f"Expected 16-bit WAV, got {sw * 8}-bit")
    count = len(raw) // 2
    vals = struct.unpack(f"<{count}h", raw)
    if ch > 1:
        vals = [sum(vals[i : i + ch]) / ch for i in range(0, len(vals), ch)]
    return pcm16_to_u8_trimmed(vals, sr)


async def synth_edge_all(clips):
    import edge_tts

    sem = asyncio.Semaphore(6)
    results = {}

    async def gen_one(idx, name, lang, text):
        if lang == "synth":
            results[idx] = synth_chime()
            return
        voice = ZH_VOICE_EDGE if lang == "zh" else EN_VOICE_EDGE
        rate = "+10%" if lang == "zh" else "+5%"
        async with sem:
            last_err = None
            for attempt in range(3):
                try:
                    comm = edge_tts.Communicate(text, voice=voice, rate=rate)
                    chunks = bytearray()
                    async for msg in comm.stream():
                        if msg["type"] == "audio":
                            chunks.extend(msg["data"])
                    if not chunks:
                        raise RuntimeError("Empty audio stream")
                    results[idx] = decode_mp3_bytes(bytes(chunks))
                    return
                except Exception as exc:
                    last_err = exc
                    await asyncio.sleep(0.5 * (attempt + 1))
            raise RuntimeError(f"edge-tts failed for {name} ({text}): {last_err}")

    await asyncio.gather(*(gen_one(i, n, l, t) for i, (n, l, t) in enumerate(clips)))
    return [results[i] for i in range(len(clips))]


def synth_sapi_all(clips):
    """Offline fallback using Windows PowerShell System.Speech (Huihui / Zira)."""
    results = [None] * len(clips)
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = pathlib.Path(tmp)
        ps_lines = [
            "Add-Type -AssemblyName System.Speech",
            "$s = New-Object System.Speech.Synthesis.SpeechSynthesizer",
            "$s.Rate = 1",
        ]
        for idx, (name, lang, text) in enumerate(clips):
            if lang == "synth":
                results[idx] = synth_chime()
                continue
            voice = ZH_VOICE_SAPI if lang == "zh" else EN_VOICE_SAPI
            wav_p = tmp_dir / f"clip_{idx:03d}.wav"
            esc_text = text.replace("'", "''")
            ps_lines.append(f"try {{ $s.SelectVoice('{voice}') }} catch {{}}")
            ps_lines.append(f"$s.SetOutputToWaveFile('{wav_p}')")
            ps_lines.append(f"$s.Speak('{esc_text}')")
        ps_lines.append("$s.Dispose()")
        ps_file = tmp_dir / "gen.ps1"
        ps_file.write_text("\n".join(ps_lines), encoding="utf-8-sig")

        proc = subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ps_file)],
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"SAPI generation failed: {proc.stderr or proc.stdout}")

        for idx, (name, lang, text) in enumerate(clips):
            if lang == "synth":
                continue
            results[idx] = decode_wav_file(tmp_dir / f"clip_{idx:03d}.wav")
    return results


def write_voice_bin(pcm_list, out_path: pathlib.Path):
    n = len(pcm_list)
    if n > 120:
        raise ValueError(f"Too many clips ({n} > 120)")

    header = bytearray(HEADER_BYTES)
    struct.pack_into("<4sHH8s", header, 0, b"VPK1", 0x0001, n, b"\x00" * 8)

    body = bytearray()
    cur_burst = HEADER_BYTES // BURST_BYTES  # 64

    for idx, pcm in enumerate(pcm_list):
        length = len(pcm)
        struct.pack_into("<II", header, 16 + idx * 8, cur_burst, length)
        body.extend(pcm)
        rem = length % BURST_BYTES
        if rem:
            pad = BURST_BYTES - rem
            body.extend(bytes([128] * pad))
            cur_burst += (length + pad) // BURST_BYTES
        else:
            cur_burst += length // BURST_BYTES

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(bytes(header) + bytes(body))
    return HEADER_BYTES + len(body)


def write_verilog_header(clips, out_path: pathlib.Path):
    lines = [
        "// ============================================================================",
        "//  modules/m_alarm/rtl/voice_clip_ids.vh",
        "//  Auto-generated by tools/gen_voice_pack.py — DO NOT EDIT BY HAND",
        "// ============================================================================",
        f"localparam [6:0] VOICE_CLIP_COUNT = 7'd{len(clips)};",
        "localparam [6:0] VOICE_EN_OFFSET  = 7'd35;",
        "",
    ]
    for idx, (name, lang, text) in enumerate(clips):
        lines.append(f"localparam [6:0] {name:<18s} = 7'd{idx:<3d}; // [{lang}] {text}")
    lines.append("")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(lines), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description="Generate bilingual TF card voice pack VOICE.BIN")
    parser.add_argument("--backend", choices=("auto", "edge", "sapi"), default="auto")
    parser.add_argument("--out-bin", type=pathlib.Path, default=OUT_BIN)
    parser.add_argument("--out-vh", type=pathlib.Path, default=OUT_VH)
    args = parser.parse_args()

    pcm_list = None
    used_backend = None

    if args.backend in ("auto", "edge"):
        try:
            print(f"[gen_voice_pack] Synthesizing {len(CLIPS)} clips with edge-tts ({ZH_VOICE_EDGE} / {EN_VOICE_EDGE})...")
            pcm_list = asyncio.run(synth_edge_all(CLIPS))
            used_backend = "edge-tts"
        except Exception as exc:
            if args.backend == "edge":
                sys.exit(f"ERROR: edge-tts failed: {exc}")
            print(f"[gen_voice_pack] edge-tts unavailable ({exc}), falling back to Windows SAPI...")

    if pcm_list is None:
        print(f"[gen_voice_pack] Synthesizing {len(CLIPS)} clips with Windows SAPI ({ZH_VOICE_SAPI} / {EN_VOICE_SAPI})...")
        pcm_list = synth_sapi_all(CLIPS)
        used_backend = "Windows SAPI"

    total_bytes = write_voice_bin(pcm_list, args.out_bin)
    write_verilog_header(CLIPS, args.out_vh)

    total_sec = sum(len(p) for p in pcm_list) / SAMPLE_RATE
    print(f"[gen_voice_pack] Done via {used_backend}:")
    print(f"  VOICE.BIN : {args.out_bin} ({total_bytes:,} bytes, {len(CLIPS)} clips, {total_sec:.1f} s)")
    print(f"  Header    : {args.out_vh}")


if __name__ == "__main__":
    main()
