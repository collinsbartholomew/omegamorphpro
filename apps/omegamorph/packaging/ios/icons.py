#!/usr/bin/env python3
"""Generate or statically validate the opaque OmegaMorph iOS application icons."""

from __future__ import annotations

import argparse
import binascii
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys

ICON_SPECS = (
    ("iphone", "20", "2x", 40, "AppIcon-iphone-20@2x.png"),
    ("iphone", "20", "3x", 60, "AppIcon-iphone-20@3x.png"),
    ("iphone", "29", "2x", 58, "AppIcon-iphone-29@2x.png"),
    ("iphone", "29", "3x", 87, "AppIcon-iphone-29@3x.png"),
    ("iphone", "40", "2x", 80, "AppIcon-iphone-40@2x.png"),
    ("iphone", "40", "3x", 120, "AppIcon-iphone-40@3x.png"),
    ("iphone", "60", "2x", 120, "AppIcon-iphone-60@2x.png"),
    ("iphone", "60", "3x", 180, "AppIcon-iphone-60@3x.png"),
    ("ipad", "20", "1x", 20, "AppIcon-ipad-20.png"),
    ("ipad", "20", "2x", 40, "AppIcon-ipad-20@2x.png"),
    ("ipad", "29", "1x", 29, "AppIcon-ipad-29.png"),
    ("ipad", "29", "2x", 58, "AppIcon-ipad-29@2x.png"),
    ("ipad", "40", "1x", 40, "AppIcon-ipad-40.png"),
    ("ipad", "40", "2x", 80, "AppIcon-ipad-40@2x.png"),
    ("ipad", "76", "1x", 76, "AppIcon-ipad-76.png"),
    ("ipad", "76", "2x", 152, "AppIcon-ipad-76@2x.png"),
    ("ipad", "83.5", "2x", 167, "AppIcon-ipad-83.5@2x.png"),
    ("ios-marketing", "1024", "1x", 1024, "AppIcon-ios-marketing-1024.png"),
)


def catalog_entry(spec: tuple[str, str, str, int, str]) -> dict[str, str]:
    idiom, size, scale, _pixels, filename = spec
    return {"idiom": idiom, "size": f"{size}x{size}", "scale": scale, "filename": filename}


def expected_catalog() -> dict:
    return {
        "images": [catalog_entry(spec) for spec in ICON_SPECS],
        "info": {"author": "xcode", "version": 1},
    }


def png_facts(path: Path) -> tuple[int, int, int, int]:
    """Return width, height, bit depth and color type; verify every chunk CRC."""
    data = path.read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("not a PNG")
    offset = 8
    ihdr = None
    saw_end = False
    while offset < len(data):
        if offset + 12 > len(data):
            raise ValueError("truncated PNG chunk")
        length = struct.unpack_from(">I", data, offset)[0]
        end = offset + 12 + length
        if end > len(data):
            raise ValueError("truncated PNG payload")
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + length]
        expected_crc = struct.unpack_from(">I", data, offset + 8 + length)[0]
        actual_crc = binascii.crc32(kind)
        actual_crc = binascii.crc32(payload, actual_crc) & 0xFFFFFFFF
        if actual_crc != expected_crc:
            raise ValueError(f"bad {kind.decode('ascii', 'replace')} chunk CRC")
        if kind == b"IHDR":
            if ihdr is not None or length != 13:
                raise ValueError("invalid IHDR")
            ihdr = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IEND":
            saw_end = True
            if end != len(data):
                raise ValueError("trailing data after IEND")
        offset = end
    if ihdr is None or not saw_end:
        raise ValueError("missing IHDR or IEND")
    width, height, depth, color, compression, filtering, interlace = ihdr
    if compression != 0 or filtering != 0 or interlace not in {0, 1}:
        raise ValueError("unsupported PNG encoding")
    return width, height, depth, color


def validate_assets(asset_catalog: Path) -> list[str]:
    violations: list[str] = []
    icon_dir = asset_catalog / "AppIcon.appiconset"
    root_manifest = asset_catalog / "Contents.json"
    manifest_path = icon_dir / "Contents.json"
    try:
        root = json.loads(root_manifest.read_text(encoding="utf-8"))
        if root != {"info": {"author": "xcode", "version": 1}}:
            violations.append(f"{root_manifest}: unexpected root asset-catalog contents")
    except (OSError, ValueError) as error:
        violations.append(f"{root_manifest}: invalid JSON: {error}")
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        return violations + [f"{manifest_path}: invalid JSON: {error}"]
    expected = expected_catalog()
    if manifest.get("info") != expected["info"]:
        violations.append(f"{manifest_path}: info must be Xcode author/version 1")
    images = manifest.get("images")
    if not isinstance(images, list):
        return violations + [f"{manifest_path}: images must be an array"]
    expected_by_key = {
        (entry["idiom"], entry["size"], entry["scale"]): entry
        for entry in expected["images"]
    }
    actual_by_key: dict[tuple[str, str, str], dict] = {}
    for entry in images:
        if not isinstance(entry, dict):
            violations.append(f"{manifest_path}: every image entry must be an object")
            continue
        key = (entry.get("idiom"), entry.get("size"), entry.get("scale"))
        if key not in expected_by_key:
            violations.append(f"{manifest_path}: unexpected or incomplete image entry {key!r}")
            continue
        if key in actual_by_key:
            violations.append(f"{manifest_path}: duplicate image entry {key!r}")
            continue
        actual_by_key[key] = entry
        if entry != expected_by_key[key]:
            violations.append(
                f"{manifest_path}: {key!r} must reference {expected_by_key[key]['filename']!r} "
                "and contain no unsupported appearance overrides"
            )
    for key in expected_by_key.keys() - actual_by_key.keys():
        violations.append(f"{manifest_path}: missing image entry {key!r}")

    referenced = {spec[4] for spec in ICON_SPECS}
    try:
        actual_pngs = {path.name for path in icon_dir.glob("*.png")}
    except OSError as error:
        actual_pngs = set()
        violations.append(f"{icon_dir}: cannot enumerate icons: {error}")
    for name in sorted(referenced - actual_pngs):
        violations.append(f"{icon_dir / name}: missing icon")
    for name in sorted(actual_pngs - referenced):
        violations.append(f"{icon_dir / name}: unassigned PNG")
    for spec in ICON_SPECS:
        filename = spec[4]
        path = icon_dir / filename
        if not path.is_file():
            continue
        try:
            width, height, depth, color = png_facts(path)
            if (width, height) != (spec[3], spec[3]):
                violations.append(
                    f"{path}: expected {spec[3]}x{spec[3]} pixels, got {width}x{height}"
                )
            if depth != 8 or color != 2:
                violations.append(f"{path}: expected opaque 8-bit RGB PNG (IHDR depth=8, color=2)")
        except (OSError, ValueError, struct.error) as error:
            violations.append(f"{path}: invalid PNG: {error}")
    return violations


def generate(asset_catalog: Path, source: Path, magick: str) -> None:
    icon_dir = asset_catalog / "AppIcon.appiconset"
    icon_dir.mkdir(parents=True, exist_ok=True)
    asset_catalog.mkdir(parents=True, exist_ok=True)
    (asset_catalog / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n", encoding="utf-8"
    )
    (icon_dir / "Contents.json").write_text(
        json.dumps(expected_catalog(), indent=2) + "\n", encoding="utf-8"
    )
    marketing = icon_dir / ICON_SPECS[-1][4]
    subprocess.run(
        [magick, "-background", "#171719", "-density", "1024", str(source),
         "-resize", "1024x1024!", "-alpha", "remove", "-alpha", "off", "-depth", "8",
         f"PNG24:{marketing}"],
        check=True,
    )
    for spec in ICON_SPECS[:-1]:
        output = icon_dir / spec[4]
        subprocess.run(
            [magick, str(marketing), "-resize", f"{spec[3]}x{spec[3]}!",
             "-alpha", "remove", "-alpha", "off", "-depth", "8", f"PNG24:{output}"],
            check=True,
        )


def main() -> int:
    script_dir = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--assets", type=Path, default=script_dir / "Assets.xcassets")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--generate", action="store_true")
    parser.add_argument("--source", type=Path, default=script_dir.parent / "linux" / "omegamorph.svg")
    parser.add_argument("--magick", default=shutil.which("magick") or shutil.which("convert") or "magick")
    arguments = parser.parse_args()
    if arguments.check == arguments.generate:
        parser.error("choose exactly one of --check or --generate")
    if arguments.generate:
        try:
            generate(arguments.assets, arguments.source, arguments.magick)
        except (OSError, subprocess.CalledProcessError) as error:
            print(f"error: icon generation failed: {error}", file=sys.stderr)
            return 1
    violations = validate_assets(arguments.assets)
    for violation in violations:
        print(f"VIOLATION: {violation}")
    if violations:
        print(f"FAIL: {len(violations)} iOS icon violation(s)")
        return 1
    print(f"PASS: {len(ICON_SPECS)} opaque iOS icon images match the asset manifest")
    return 0


if __name__ == "__main__":
    sys.exit(main())
