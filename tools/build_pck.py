#!/usr/bin/env python3
"""Zero-dependency Godot 4.x PCK v2 packer for Touhou-Sandbox-PerfFix.

Packs everything inside `src/` into `dist/TouhouSandboxPerfFix_v<version>.pck` (ignored by git).
Compatible with Godot 4.7.2 and the game's built-in `mod_analyzer.gd`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import sys
from pathlib import Path

PCK_MAGIC = b"GDPC"
PCK_FORMAT_VERSION = 2
GODOT_VERSION = (4, 7, 2)
PACK_REL_FILEBASE = 2


def collect_source_files(src_dir: Path) -> list[tuple[str, bytes]]:
    files: list[tuple[str, bytes]] = []
    for root, dirs, filenames in os.walk(src_dir):
        dirs.sort()
        for fn in sorted(filenames):
            if fn.startswith("."):
                continue
            full = Path(root) / fn
            rel = full.relative_to(src_dir).as_posix()
            # Guard against accidental .remap files
            if rel.endswith(".remap"):
                raise RuntimeError(f"Refusing to pack forbidden .remap file: {rel}")
            data = full.read_bytes()
            # Normalize CRLF -> LF for .gd and .json files
            if rel.endswith((".gd", ".json")):
                data = data.replace(b"\r\n", b"\n")
            files.append((rel, data))
    return files


def build_pck_v2(out_path: Path, files: list[tuple[str, bytes]]) -> None:
    entries: list[tuple[bytes, bytes, bytes]] = []
    dir_size = 4  # uint32 file_count
    for rel_path, data in files:
        pbytes = rel_path.encode("utf-8")
        pad = (4 - (len(pbytes) % 4)) % 4
        pbytes_padded = pbytes + (b"\x00" * pad)
        md5 = hashlib.md5(data).digest()
        entries.append((pbytes_padded, data, md5))
        dir_size += 4 + len(pbytes_padded) + 8 + 8 + 16 + 4

    header_size = 96  # 4+4+4+4+4+4+8+64
    files_base = (header_size + dir_size + 15) & ~15

    cur_ofs = 0
    meta: list[tuple[bytes, int, int, bytes, bytes]] = []
    for pbytes_padded, data, md5 in entries:
        meta.append((pbytes_padded, cur_ofs, len(data), md5, data))
        cur_ofs += (len(data) + 15) & ~15

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("wb") as f:
        f.write(
            struct.pack(
                "<4sIIIIIQ",
                PCK_MAGIC,
                PCK_FORMAT_VERSION,
                GODOT_VERSION[0],
                GODOT_VERSION[1],
                GODOT_VERSION[2],
                PACK_REL_FILEBASE,
                files_base,
            )
        )
        f.write(b"\x00" * 64)
        f.write(struct.pack("<I", len(meta)))
        for pbytes_padded, ofs, sz, md5, _ in meta:
            f.write(struct.pack("<I", len(pbytes_padded)))
            f.write(pbytes_padded)
            f.write(struct.pack("<QQ", ofs, sz))
            f.write(md5)
            f.write(struct.pack("<I", 0))
        if f.tell() < files_base:
            f.write(b"\x00" * (files_base - f.tell()))
        for _, ofs, sz, _, data in meta:
            assert f.tell() == files_base + ofs
            f.write(data)
            rem = ((sz + 15) & ~15) - sz
            if rem:
                f.write(b"\x00" * rem)


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    src_dir = repo_root / "src"
    meta_path = src_dir / "mod_meta.json"
    ver = "1.0.0"
    if meta_path.exists():
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        ver = str(meta.get("version", ver)).strip()

    parser = argparse.ArgumentParser(description="Build Touhou-Sandbox-PerfFix .pck mod package.")
    parser.add_argument(
        "-o",
        "--output",
        default=str(repo_root / "dist" / f"TouhouSandboxPerfFix_v{ver}.pck"),
        help="Output .pck path (default: dist/TouhouSandboxPerfFix_v<version>.pck)",
    )
    args = parser.parse_args()

    files = collect_source_files(src_dir)
    if not files:
        print("ERROR: No source files found in src/", file=sys.stderr)
        return 1

    out_path = Path(args.output)
    build_pck_v2(out_path, files)
    sha256 = hashlib.sha256(out_path.read_bytes()).hexdigest()
    print(f"Built: {out_path} ({out_path.stat().st_size} bytes, {len(files)} files)")
    print(f"SHA256: {sha256}")
    for rel, data in files:
        print(f"  + {rel} ({len(data)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
