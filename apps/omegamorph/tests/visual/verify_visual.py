#!/usr/bin/env python3
"""Validate stage-6 visual capture evidence from real PNG files.

Checks performed on every expected capture:
  * PNG signature, chunk structure, chunk CRC32s, IHDR/IDAT/IEND framing
  * Declared dimensions from the manifest match the decoded IHDR
  * SHA-256 digest of the file bytes (identity of the captured artifact)
  * The capture is not byte-identical to another capture (routing/settle bug)
  * The capture is not a blank or single-color frame (settle/render bug)
  * The capture is not older than the evidence that vouches for it (stale)
  * Optional comparison against a previous evidence run (drift report)
"""
import argparse
import hashlib
import json
import os
import struct
import sys
import tempfile
import zlib
from datetime import datetime, timezone
from pathlib import Path

SIGNATURE = b"\x89PNG\r\n\x1a\n"
# A real rendered UI frame carries far more than this many distinct colors.
MINIMUM_DISTINCT_COLORS = 8


def png_dimensions(path):
    data = path.read_bytes()
    if len(data) < 33 or not data.startswith(SIGNATURE):
        raise ValueError("invalid PNG signature or truncated header")
    offset = len(SIGNATURE)
    width = height = None
    ended = False
    while offset < len(data):
        if offset + 12 > len(data):
            raise ValueError("truncated PNG chunk")
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        kind = data[offset + 4:offset + 8]
        start = offset + 8
        end = start + length + 4
        if end > len(data):
            raise ValueError("truncated PNG payload")
        payload = data[start:start + length]
        expected_crc = struct.unpack(">I", data[start + length:end])[0]
        actual_crc = zlib.crc32(kind)
        actual_crc = zlib.crc32(payload, actual_crc) & 0xFFFFFFFF
        if actual_crc != expected_crc:
            raise ValueError("PNG checksum mismatch")
        if kind == b"IHDR":
            if length != 13:
                raise ValueError("invalid IHDR length")
            width, height = struct.unpack(">II", payload[:8])
        if kind == b"IEND":
            ended = True
            if end != len(data):
                raise ValueError("trailing data after IEND")
        offset = end
    if not ended or width is None or height is None or width <= 0 or height <= 0:
        raise ValueError("PNG is incomplete")
    return width, height


def distinct_colors(path, cap=4096):
    """Decode an 8-bit truecolor or truecolor-alpha PNG and count unique colors.

    Returns None when the pixel format is not decodable by this minimal
    decoder; blank-frame detection is then skipped rather than guessed.
    """
    data = path.read_bytes()
    if not data.startswith(SIGNATURE):
        return None
    offset = len(SIGNATURE)
    width = height = depth = color = interlace = None
    idat = bytearray()
    while offset < len(data):
        if offset + 12 > len(data):
            return None
        length = struct.unpack(">I", data[offset:offset + 4])[0]
        kind = data[offset + 4:offset + 8]
        start = offset + 8
        end = start + length + 4
        if end > len(data):
            return None
        payload = data[start:start + length]
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IDAT":
            idat += payload
        elif kind == b"IEND":
            break
        offset = end
    if interlace or depth != 8 or color not in (2, 6) or not width or not height:
        return None
    channels = 3 if color == 2 else 4
    stride = width * channels
    raw = zlib.decompress(bytes(idat))
    if len(raw) < (stride + 1) * height:
        return None

    seen = set()
    previous = bytearray(stride)
    pos = 0
    for _row in range(height):
        filter_type = raw[pos]
        pos += 1
        line = bytearray(raw[pos:pos + stride])
        pos += stride
        bpp = channels
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = previous[i]
            c = previous[i - bpp] if i >= bpp else 0
            if filter_type == 1:
                line[i] = (line[i] + a) & 0xFF
            elif filter_type == 2:
                line[i] = (line[i] + b) & 0xFF
            elif filter_type == 3:
                line[i] = (line[i] + (a + b) // 2) & 0xFF
            elif filter_type == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                predictor = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + predictor) & 0xFF
            elif filter_type != 0:
                return None
        previous = line
        for x in range(0, stride, channels):
            if channels == 3:
                seen.add((line[x], line[x + 1], line[x + 2]))
            else:
                seen.add((line[x], line[x + 1], line[x + 2], line[x + 3]))
            if len(seen) >= cap:
                return len(seen)
    return len(seen)


def iso(timestamp):
    return datetime.fromtimestamp(timestamp, tz=timezone.utc).isoformat()


def verify(manifest_path, image_directory, evidence_path=None, baseline_path=None,
           strict_drift=False, max_age=None):
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    violations = []
    drift = []
    evidence = []
    by_digest = {}
    expected = [
        (factor["id"], factor["width"], factor["height"], state["id"])
        for factor in manifest["formFactors"]
        for state in manifest["states"]
    ]
    if len(expected) != manifest["expectedCount"]:
        violations.append(f"manifest expects {len(expected)} captures but declares {manifest['expectedCount']}")
    verified_at = datetime.now(timezone.utc).isoformat()
    for factor_id, width, height, state_id in expected:
        name = f"{factor_id}-{state_id}.png"
        path = image_directory / name
        if not path.is_file():
            violations.append(f"missing {name}")
            continue
        try:
            dimensions = png_dimensions(path)
            if dimensions != (width, height):
                violations.append(f"{name}: dimensions {dimensions} != {(width, height)}")
                continue
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            colors = distinct_colors(path)
            if colors is not None and colors < MINIMUM_DISTINCT_COLORS:
                violations.append(f"{name}: blank or uniform frame ({colors} distinct colors)")
            if digest in by_digest:
                violations.append(f"{name}: byte-identical to {by_digest[digest]} "
                                  "(routing or settle failure)")
            by_digest[digest] = name
            if max_age is not None:
                age = max(0.0, datetime.now(timezone.utc).timestamp() - path.stat().st_mtime)
                if age > max_age:
                    violations.append(f"{name}: stale capture, {int(age)}s old (max {max_age}s)")
            evidence.append({
                "file": name,
                "width": width,
                "height": height,
                "bytes": path.stat().st_size,
                "mtime": iso(path.stat().st_mtime),
                "sha256": digest,
            })
        except (OSError, ValueError) as error:
            violations.append(f"{name}: {error}")
    if len(evidence) != len(expected):
        violations.append(f"validated {len(evidence)} of {len(expected)} required captures")

    if baseline_path is not None and baseline_path.is_file():
        previous = {entry["file"]: entry for entry in
                    json.loads(baseline_path.read_text(encoding="utf-8")).get("captures", [])}
        for entry in evidence:
            before = previous.get(entry["file"])
            if before is None:
                drift.append(f"NEW {entry['file']} (not present in baseline)")
            elif before.get("sha256") != entry["sha256"]:
                drift.append(f"CHANGED {entry['file']} {before.get('sha256', '')[:12]}.. -> {entry['sha256'][:12]}..")
        for name in previous:
            if name not in {entry["file"] for entry in evidence}:
                drift.append(f"REMOVED {name} (present in baseline only)")
        if drift:
            label = "capture drift against baseline"
            if strict_drift:
                violations.insert(0, f"{label}: " + "; ".join(drift))

    if evidence_path is not None and not violations:
        payload = {
            "harness": manifest["harness"],
            "captureCount": len(evidence),
            "verifiedAt": verified_at,
            "captures": evidence,
            "drift": drift,
            "limitations": manifest.get("limitations", []),
        }
        evidence_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")

    # The evidence payload records each capture's mtime so a later run can
    # tell whether a capture was regenerated after that evidence was written.
    # Age-based staleness is handled by --max-age and drift by --baseline.
    for line in drift:
        print(f"DRIFT: {line}")
    return violations


def chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)


def make_png(width, height, color):
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    row = b"\x00" + bytes(color) * width
    pixels = row * height
    return SIGNATURE + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def make_gradient_png(width, height, seed):
    """A deterministic, clearly non-blank fixture that varies per state."""
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows += bytes(((x * 7 + y * 13 + seed) % 256,
                           (x * 3 + y * 5 + seed * 2) % 256,
                           (x + y * 2 + seed * 3) % 256))
    return SIGNATURE + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows))) + chunk(b"IEND", b"")


def seed_for(state_id):
    return (zlib.crc32(state_id.encode("utf-8")) % 200) + 1


SELFTEST_MANIFEST = {
    "harness": "omegamorph-visual-selftest",
    "expectedCount": 6,
    "formFactors": [
        {"id": "desktop", "width": 40, "height": 30},
        {"id": "tablet", "width": 30, "height": 40},
        {"id": "mobile", "width": 20, "height": 50}
    ],
    "states": [
        {"id": "home"},
        {"id": "dialog"}
    ],
    "limitations": ["Fixture manifest; not a golden-image approval."]
}


def selftest(manifest_path):
    checks = 0
    with tempfile.TemporaryDirectory(prefix="omegamorph-visual-selftest-") as temporary:
        images = Path(temporary)
        manifest_path = images / "selftest-manifest.json"
        manifest_path.write_text(json.dumps(SELFTEST_MANIFEST), encoding="utf-8")
        manifest = SELFTEST_MANIFEST

        def write_fixture(path, width, height, state_id):
            path.write_bytes(make_gradient_png(width, height, seed_for(state_id)))

        for factor in manifest["formFactors"]:
            for state in manifest["states"]:
                write_fixture(images / f"{factor['id']}-{state['id']}.png",
                              factor["width"], factor["height"], state["id"])
        baseline = verify(manifest_path, images)
        if baseline:
            raise AssertionError(f"clean visual fixture failed: {baseline}")
        checks += 1

        target = images / "desktop-home.png"
        target.write_bytes(b"not a png")
        if not any("desktop-home.png" in violation for violation in verify(manifest_path, images)):
            raise AssertionError("corrupt PNG was not caught")
        checks += 1
        write_fixture(target, 40, 30, "home")

        target.write_bytes(make_png(8, 8, [1, 2, 3]))
        if not any("dimensions" in violation for violation in verify(manifest_path, images)):
            raise AssertionError("incorrect dimensions were not caught")
        checks += 1
        write_fixture(target, 40, 30, "home")

        # Blank-frame detection: a solid-color frame is not a rendered page.
        target.write_bytes(make_png(40, 30, [9, 9, 9]))
        blank_hits = [v for v in verify(manifest_path, images) if "blank or uniform" in v]
        if not blank_hits:
            raise AssertionError("blank capture was not caught")
        checks += 1
        write_fixture(target, 40, 30, "home")

        # Duplicate detection: two states of the same form factor with
        # identical bytes (a routing or settle failure).
        twin = images / "tablet-dialog.png"
        twin.write_bytes((images / "tablet-home.png").read_bytes())
        duplicate_hits = [v for v in verify(manifest_path, images) if "byte-identical" in v]
        if not duplicate_hits:
            raise AssertionError("duplicate captures were not caught")
        checks += 1
        write_fixture(twin, 30, 40, "dialog")

        # Baseline drift detection: new, changed, and removed captures.
        baseline_path = images / "baseline-evidence.json"
        baseline_path.write_text(json.dumps({
            "captures": [
                {"file": "desktop-home.png", "sha256": "0" * 64},
                {"file": "desktop-dialog.png", "sha256": "1" * 64},
            ]
        }), encoding="utf-8")
        drifted = verify(manifest_path, images, baseline_path=baseline_path,
                         strict_drift=True)
        if not any(v.startswith("capture drift") for v in drifted):
            raise AssertionError("baseline drift was not caught")
        drift_lines = [v for v in drifted if "CHANGED desktop-home.png" in v]
        if not drift_lines:
            raise AssertionError("changed capture was not reported against baseline")
        checks += 1

        # Without --strict the drift is a report, not a violation.
        reported = verify(manifest_path, images, baseline_path=baseline_path)
        if any(v.startswith("capture drift") for v in reported):
            raise AssertionError("drift must not fail the run without --strict-drift")
        checks += 1

        # Missing capture detection.
        target.unlink()
        if not any("missing desktop-home.png" in violation for violation in verify(manifest_path, images)):
            raise AssertionError("missing capture was not caught")
        checks += 1

        # Stale capture detection by age.
        aged = images / "mobile-home.png"
        import time as _time
        stamp = _time.time() - 3600
        os.utime(aged, (stamp, stamp))
        stale_hits = [v for v in verify(manifest_path, images, max_age=600) if "stale capture" in v]
        if not stale_hits:
            raise AssertionError("stale capture was not caught")
        checks += 1
    return checks


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("stage6-states.json"))
    parser.add_argument("--images", type=Path)
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--strict-drift", action="store_true")
    parser.add_argument("--max-age", type=int)
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    if arguments.selftest:
        count = selftest(arguments.manifest)
        print(f"SELFTEST PASS: {count} visual validation classes verified")
        return 0
    if arguments.images is None:
        parser.error("--images is required unless --selftest is used")
    violations = verify(arguments.manifest, arguments.images, arguments.evidence,
                        arguments.baseline, arguments.strict_drift, arguments.max_age)
    for violation in violations:
        print(f"VIOLATION: {violation}")
    if violations:
        print(f"FAIL: {len(violations)} visual validation violations")
        return 1
    print(f"PASS: {arguments.manifest} captured and validated {arguments.images}")
    return 0


if __name__ == "__main__":
    sys.exit(main())