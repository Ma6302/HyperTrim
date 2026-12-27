#!/usr/bin/env python3
"""Build a KernelSU / Magisk flashable zip for HyperTrim with clean LF endings & Unix perms."""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MOD_DIR = ROOT / "module"
DIST_DIR = ROOT / "dist"

TEXT_EXTS = {".sh", ".prop", ".conf", ".html", ".css", ".js", ".json", ".md", ".txt"}
TEXT_NAMES = {"update-binary", "updater-script"}
EXEC_EXTS = {".sh"}
EXEC_NAMES = {"update-binary"}


def read_module_prop() -> dict[str, str]:
    props: dict[str, str] = {}
    for line in (MOD_DIR / "module.prop").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        props[k.strip()] = v.strip()
    return props


def is_text_file(path: Path) -> bool:
    return path.suffix.lower() in TEXT_EXTS or path.name in TEXT_NAMES


def is_exec_file(path: Path) -> bool:
    return path.suffix.lower() in EXEC_EXTS or path.name in EXEC_NAMES


def verify_metadata(props: dict[str, str]) -> None:
    update_path = ROOT / "update.json"
    if not update_path.is_file():
        return
    data = json.loads(update_path.read_text(encoding="utf-8"))
    ver = props.get("version", "")
    vcode = props.get("versionCode", "")
    if data.get("version") != ver:
        raise RuntimeError(f"update.json version ({data.get('version')}) != module.prop version ({ver})")
    if str(data.get("versionCode")) != str(vcode):
        raise RuntimeError(f"update.json versionCode ({data.get('versionCode')}) != module.prop versionCode ({vcode})")
    expected_zip = f"HyperTrim-{ver}.zip"
    if not str(data.get("zipUrl", "")).endswith(expected_zip):
        raise RuntimeError(f"update.json zipUrl ({data.get('zipUrl')}) does not end with {expected_zip}")


def build_zip(out_path: Path | None = None, skip_checks: bool = False) -> Path:
    props = read_module_prop()
    if not skip_checks:
        verify_metadata(props)
    ver = props.get("version", "v0.0.0")
    if out_path is None:
        DIST_DIR.mkdir(parents=True, exist_ok=True)
        out_path = DIST_DIR / f"HyperTrim-{ver}.zip"
    else:
        out_path.parent.mkdir(parents=True, exist_ok=True)

    files = sorted(p for p in MOD_DIR.rglob("*") if p.is_file())
    if not files:
        raise RuntimeError(f"No files found under {MOD_DIR}")

    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for file_path in files:
            rel = file_path.relative_to(MOD_DIR).as_posix()
            raw = file_path.read_bytes()
            if is_text_file(file_path):
                normalized = raw.replace(b"\r\n", b"\n").replace(b"\r", b"\n")
                if normalized != raw:
                    file_path.write_bytes(normalized)
                    raw = normalized
            mode = 0o755 if is_exec_file(file_path) else 0o644
            zi = zipfile.ZipInfo(filename=rel, date_time=(2026, 12, 27, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.create_system = 3  # Unix
            zi.external_attr = (0o100000 | mode) << 16
            zf.writestr(zi, raw)

    print(f"Built {out_path} ({out_path.stat().st_size} bytes, {len(files)} files)")
    return out_path


def main() -> int:
    parser = argparse.ArgumentParser(description="Build HyperTrim KSU flashable zip")
    parser.add_argument("-o", "--output", type=Path, default=None, help="Output zip path")
    parser.add_argument("--skip-checks", action="store_true", help="Skip module.prop/update.json consistency check")
    args = parser.parse_args()
    build_zip(args.output, skip_checks=args.skip_checks)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
