"""Run the board-level and storage/display testbenches with Icarus Verilog."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
CASES = {
    "tb_env_top": "SYS TEST PASSED",
    "tb_sd_spi_block": "SD SPI TEST PASSED",
    "tb_fat32_store": "FAT32_STORE TEST PASSED",
    "tb_bmp_loader": "PASS bmp_loader",
    "tb_env_vga": "PASS env_vga",
    "tb_tf_integration": "TF INTEGRATION TEST PASSED",
    "tb_dashboard_pipeline": "DASHBOARD_PIPELINE TEST PASSED",
    "tb_four_page_vga": "PASS four_page_vga",
    "tb_seg7_display": "SEG7 TEST PASSED",
}

PAGES = ("overview", "trends", "alarms", "diagnostics")


def capture_page(cmd, index, work):
    """Capture the production DAC pins and expand RGB444 into a lossless PNG."""
    raw = Path(work) / (PAGES[index] + ".hex")
    result = subprocess.run([*cmd, f"+PAGE={index}", f"+OUT={raw}"], cwd=ROOT,
                            capture_output=True, text=True, errors="replace", timeout=1200)
    if result.returncode or "PASS four_page_vga" not in result.stdout:
        raise RuntimeError(f"Page {index} capture failed\n{result.stdout}\n{result.stderr}")
    rows = raw.read_bytes().splitlines()
    if len(rows) != 720 or any(len(row) != 1280 * 3 for row in rows):
        raise ValueError(f"Incorrect capture dimensions on page {index}")
    values = b"0123456789abcdef"
    expand = bytes.maketrans(values, bytes(i * 17 for i in range(16)))
    pixels = b"".join(b"\x00" + row.translate(expand) for row in rows)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    dims = struct.pack(">IIBBBBB", 1280, 720, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", dims) +
            chunk(b"IDAT", zlib.compress(pixels, 9)) + chunk(b"IEND", b""))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin", type=Path, help="Directory containing iverilog and vvp")
    parser.add_argument("--libdir", type=Path, help="Icarus backend/VPI directory for a portable install")
    parser.add_argument("--case", dest="cases", action="append", choices=CASES,
                        help="Run one named test (repeat to select multiple tests)")
    parser.add_argument("--previews", metavar="DIR", type=Path,
                        help="Also render four verified RGB444 video frames to PNG in DIR")
    args = parser.parse_args()
    suffix = ".exe" if os.name == "nt" else ""
    iv, vvp = ((str((args.bin / (s+suffix)).resolve()) if args.bin else shutil.which(s))
               for s in ("iverilog","vvp"))
    if not iv or not vvp:
        parser.error("Install Icarus Verilog or specify --bin.")
    extra_iv = ["-B", str(args.libdir.resolve())] if args.libdir else []
    extra_vvp = ["-M", str(args.libdir.resolve())] if args.libdir else []
    rtl = [str(p.relative_to(ROOT)) for p in sorted((ROOT/"rtl").rglob("*.v"))]
    with tempfile.TemporaryDirectory(prefix="vga-tf-") as work:
        selected = args.cases or list(CASES)
        if args.previews and "tb_four_page_vga" not in selected:
            selected.append("tb_four_page_vga")
        for top in selected:
            expected = CASES[top]
            out = Path(work) / (top+".vvp")
            sim = ["sim/"+top+".v"] + (["sim/hdc1080_model.v"] if top=="tb_env_top" else [])
            subprocess.run([iv, *extra_iv, "-g2012", "-DENV720_REPO_SIM",
                            "-s", top, "-o", str(out), *rtl, *sim],
                           cwd=ROOT, check=True)
            cmd = [vvp, *extra_vvp, str(out)]
            result = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    encoding="utf-8", errors="replace", timeout=180)
            if result.returncode or expected not in result.stdout or "[FAIL]" in result.stdout:
                raise SystemExit(f"{top} failed\n{result.stdout}")
            print(top, "PASS", flush=True)
            if top == "tb_four_page_vga" and args.previews:
                with ThreadPoolExecutor(max_workers=4) as pool:
                    jobs = [pool.submit(capture_page, cmd, i, work) for i in range(4)]
                    images = [job.result() for job in jobs]
                # Preserve the previous complete set when any capture fails.
                target = args.previews.resolve()
                target.mkdir(parents=True, exist_ok=True)
                for name, png in zip(PAGES, images):
                    output = target / (name + ".png")
                    output.write_bytes(png)
                    print(f"Captured 1280x720 {output}", flush=True)
    print(f"{len(selected)} / {len(selected)} passed")


if __name__=="__main__":
    main()
