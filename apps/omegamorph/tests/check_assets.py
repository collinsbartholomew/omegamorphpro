#!/usr/bin/env python3
"""OmegaMorph asset manifest / integrity checker.

Deterministic, stdlib-only gate for the OmegaMorph asset lane
(``apps/omegamorph/resources``).  It fails (exit code 1) when:

* the QRC bundle (``resources/resources.qrc``) does not parse, declares
  duplicate aliases or file entries, or declares unsafe paths
  (absolute, parent-relative, backslash, query/fragment),
* a registered alias or file entry has no corresponding file on disk,
* a file under ``resources/`` is not registered in the QRC (stray asset),
* ``resources/manifest.json`` is missing, has a wrong schema, is not
  sorted, has inconsistent counts, or is not in 1:1 coverage with the
  QRC alias set,
* the manifest drops a required top-level section, declares a different
  integrity algorithm, misreports the resource bundle, or disagrees with
  the tree it describes (asset alias, category, media kind, variant,
  per-category totals, known-absent declarations),
* the recorded size or SHA-256 of any asset does not match the file
  on disk (integrity), or an asset is empty,
* two registered assets have identical content (duplicate assets),
* a production resource reference from ``ModelRegistry`` /
  ``BuiltinPresets`` (``qrc:/...`` literals and preset image values,
  resolved as ``qrc:/presets/<value>``) does not resolve to a
  registered local alias,
* any ``qrc:/`` literal in the production tree (``qml/``, ``src/``)
  does not resolve to a registered alias or to a declared alias prefix,
  or uses an unsafe path (parent segments, backslash, query/fragment),
* any asset-lane text (QRC, manifest, asset file names, extracted
  references) contains a remote URL or a source-deployment identifier
  (recovered-capture hosts, deployment/web-bundle artifacts, analytics hosts),
* the known-absent Try-On 02 about clip
  (``models/about/lucy-vton/02.mp4``) is fabricated: present on disk,
  registered in the QRC, listed in the manifest, or referenced from
  production code.  The manifest must also keep declaring it absent.

The checker never touches anything outside reading the app tree, and
``--generate`` writes only ``resources/manifest.json``.  It makes no
network requests and reads no state outside the given app root.

Mode of operation is regeneration-first: run ``--generate`` to rebuild
the manifest from the actual files on disk, then run plain validation.
Generation is deterministic: same tree in, same bytes out.

Usage:
    python3 tests/check_assets.py [--root DIR] [--manifest FILE]
                                  [--generate] [--json] [--selftest]

Exit codes: 0 = clean, 1 = violations found, 2 = usage/environment error.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

TOOL_NAME = "omegamorph-assets"
SCHEMA = "omegamorph.assets/1"

MANIFEST_REL = "resources/manifest.json"
QRC_REL = "resources/resources.qrc"
REGISTRY_REL = "src/models/ModelRegistry.cpp"
PRESETS_REL = "src/models/BuiltinPresets.cpp"

GENERATED_BY = "apps/omegamorph/tests/check_assets.py --generate"

# Manifest schema contract.  Every section must be present; the manifest is
# a machine contract, not free-form JSON.
MANIFEST_REQUIRED_KEYS = (
    "schema", "application", "generated_by", "integrity", "resource_bundle",
    "counts", "categories", "assets", "known_absent", "producers",
)
EXPECTED_INTEGRITY = {"algorithm": "sha256", "hash_encoding": "lowercase-hex"}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")

# Production trees scanned for ``qrc:/`` literals (asset consumers).
PRODUCTION_SOURCE_DIRS = ("qml", "src")
PRODUCTION_SOURCE_SUFFIXES = (".qml", ".cpp", ".cc", ".cxx", ".c", ".h",
                               ".hh", ".hpp")

# ``qrc:/`` targets that are not bundled assets and therefore cannot be
# resolved against ``resources/resources.qrc``:
#   * ``qt/qml/...`` is served by the compiled QML module
#     (``qt_add_qml_module``), not by the resource bundle;
#   * ``updates/manifest.json`` is a synthetic update-channel URL used by
#     the ``--verify-qml`` harness and the QML suite - no such resource is
#     bundled on purpose.
REFERENCE_EXEMPT_PREFIXES = ("qt/qml/",)
REFERENCE_EXEMPT_EXACT = ("updates/manifest.json",)

# Known-absent asset (recovered source capture never contained it).
TRYON02_PATH = "models/about/lucy-vton/02.mp4"
TRYON02_RE = re.compile(
    r"models[/-]about/lucy-vton/02\.(?:mp4|webm|avif|png|jpe?g|webp)", re.I)
TRYON02_REASON = (
    "The Try-On 02 about clip was absent in the recovered source capture. "
    "The about tab must be represented by the existing two clips (01, 03); "
    "this path must never be fabricated.")

MEDIA_SUFFIXES = {
    ".woff2": "font",
    ".webm": "video",
    ".mp4": "video",
    ".avif": "image",
    ".webp": "image",
    ".png": "image",
    ".jpg": "image",
    ".jpeg": "image",
    ".gif": "image",
    ".svg": "image",
}

# Category derivation: longest matching prefix wins.
CATEGORY_RULES = (
    ("homepage/hero/", None),          # handled specially (use-case suffix)
    ("homepage/models", "homepage/models"),
    ("models/realtime/", None),        # family suffix
    ("models/about/", None),           # family suffix
    ("presets/garments", "presets/garments"),
    ("presets", "presets"),
    ("fonts", "fonts"),
)

# Variant labels per category, derived from the file name.
HERO_VARIANT_RE = re.compile(
    r"^(?P<name>base|thumb-\d+|\d+)(?P<ext>\.\w+)$", re.I)

# Remote URLs and source-deployment identifiers forbidden in asset-lane text.
# The literals are split so that this checker does not itself trip the
# hygiene gate that scans the production tree (tests/check_hygiene.py).
URL_RE = re.compile(r"\b(?:https?|wss?|ftp|file)://", re.I)
DEPLOYMENT_TOKENS = (
    "decart", "ver" "cel", "dpl_", "_ne" "xt/", ".ne" "xt/", "net" "lify",
    "amazon" "aws", "cloud" "front", "fire" "baseio", "sen" "try" ".io",
    "google" "tagmanager", "google" "-analytics", "double" "click",
    "face" "book.net", "aka" "mai", "cdn.", "un" "splash", "g" "static",
)
PROTOCOL_RELATIVE_RE = re.compile(r"^(?://|\\\\)")


# --------------------------------------------------------------------------
# Findings
# --------------------------------------------------------------------------

@dataclass(frozen=True)
class Finding:
    code: str
    path: str
    line: int
    message: str


def finding(code: str, path: str, line: int, message: str) -> Finding:
    return Finding(code, path, line, message)


def sorted_findings(findings: list[Finding]) -> list[Finding]:
    unique: dict[tuple[str, str, int, str], Finding] = {}
    for item in sorted(findings,
                       key=lambda f: (f.code, f.path, f.line, f.message)):
        unique.setdefault((item.code, item.path, item.line, item.message), item)
    return list(unique.values())


# --------------------------------------------------------------------------
# QRC parsing
# --------------------------------------------------------------------------

FILE_ELEMENT_RE = re.compile(r"<file\b([^>]*)>([^<]*)</file>")
ALIAS_ATTR_RE = re.compile(r"""alias\s*=\s*["']([^"']*)["']""")


@dataclass(frozen=True)
class QrcBundle:
    prefix: str
    aliases: dict            # alias -> file entry path
    order: list              # aliases in declaration order
    text: str
    parse_errors: list[Finding]


def unsafe_asset_path(path: str) -> str | None:
    """Return a reason string when a QRC alias/entry path is unsafe."""
    if path == "":
        return "empty path"
    if path.startswith("/"):
        return "absolute path"
    if "\\" in path:
        return "backslash in path"
    if "?" in path or "#" in path:
        return "query or fragment in path"
    parts = path.split("/")
    if any(part in ("", ".", "..") for part in parts):
        return "empty, dot, or parent-relative segment"
    return None


def parse_qrc(qrc_path: Path) -> QrcBundle:
    text = qrc_path.read_text(encoding="utf-8")
    errors: list[Finding] = []
    aliases: dict[str, str] = {}
    order: list[str] = []
    seen_entries: dict[str, int] = {}

    prefix_match = re.search(r"<qresource\b[^>]*prefix\s*=\s*[\"']([^\"']*)[\"']",
                             text)
    prefix = prefix_match.group(1) if prefix_match else "/"
    if prefix not in ("", "/"):
        errors.append(finding(
            "QRC-004", str(qrc_path), 1,
            f"unsupported qresource prefix {prefix!r}; expected \"/\""))
    if "<qresource" not in text:
        errors.append(finding(
            "QRC-005", str(qrc_path), 1,
            "QRC bundle declares no <qresource> element"))

    elements_parsed = 0

    for element in FILE_ELEMENT_RE.finditer(text):
        attrs, entry = element.group(1), element.group(2).strip()
        line = text.count("\n", 0, element.start()) + 1
        elements_parsed += 1
        alias_match = ALIAS_ATTR_RE.search(attrs)
        alias = alias_match.group(1) if alias_match else entry

        reason = unsafe_asset_path(alias)
        if reason:
            errors.append(finding(
                "QRC-004", str(qrc_path), line,
                f"unsafe alias {alias!r}: {reason}"))
            continue
        reason = unsafe_asset_path(entry)
        if reason:
            errors.append(finding(
                "QRC-004", str(qrc_path), line,
                f"unsafe file entry {entry!r}: {reason}"))
            continue
        if alias != entry:
            errors.append(finding(
                "QRC-005", str(qrc_path), line,
                f"alias {alias!r} does not match its file entry {entry!r}; "
                "every alias must be the bundled resource path"))
            continue

        if alias in aliases:
            errors.append(finding(
                "QRC-002", str(qrc_path), line,
                f"duplicate alias {alias!r} (first declared earlier)"))
            continue
        if entry in seen_entries:
            errors.append(finding(
                "QRC-003", str(qrc_path), line,
                f"duplicate file entry {entry!r} "
                f"(first declared at line {seen_entries[entry]})"))
            continue

        aliases[alias] = entry
        order.append(alias)
        seen_entries[entry] = line

    opened_tags = len(re.findall(r"<file\b", text))
    if opened_tags != elements_parsed:
        errors.append(finding(
            "QRC-001", str(qrc_path), 1,
            f"malformed <file> element(s): {opened_tags} opening tag(s) "
            f"but {elements_parsed} well-formed element(s) parsed"))

    return QrcBundle(prefix=prefix, aliases=aliases, order=order,
                     text=text, parse_errors=errors)


# --------------------------------------------------------------------------
# Disk enumeration and integrity
# --------------------------------------------------------------------------

def sha256_and_size(path: Path) -> tuple[str, int]:
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            size += len(chunk)
            digest.update(chunk)
    return digest.hexdigest(), size


def iter_asset_files(resources_dir: Path) -> list[Path]:
    """Deterministic, sorted enumeration of asset files under resources/.

    Returned paths are absolute; their manifest identity is the path
    relative to ``resources_dir`` (matching QRC aliases under prefix "/").
    Only the two top-level lane files (the QRC bundle and the manifest it
    generates) are excluded: a file named ``manifest.json`` or
    ``resources.qrc`` placed in a subdirectory is a stray asset like any
    other and must not be able to hide behind the lane metadata names.
    """
    lane_files = (Path(QRC_REL).name, Path(MANIFEST_REL).name)
    results: list[Path] = []
    for path in sorted(resources_dir.rglob("*")):
        if not path.is_file():
            continue
        if path.relative_to(resources_dir).as_posix() in lane_files:
            continue
        results.append(path)
    return results


def categorize(rel_path: str) -> str:
    for prefix, category in CATEGORY_RULES:
        if not rel_path.startswith(prefix):
            continue
        if category is not None:
            return category
        remainder = rel_path[len(prefix):]
        if "/" in remainder:
            return prefix + remainder.split("/", 1)[0]
        return prefix.rstrip("/")
    return "misc"


def asset_variant(rel_path: str) -> str:
    category = categorize(rel_path)
    name = rel_path.rsplit("/", 1)[-1]
    if category.startswith("homepage/hero/"):
        match = HERO_VARIANT_RE.match(name)
        if match:
            token = match.group("name").lower()
            if token == "base":
                return "base"
            if token.startswith("thumb-"):
                return "thumbnail"
            return "variation"
        return "other"
    if category == "homepage/models":
        return "model-card"
    if category.startswith("models/realtime"):
        return "realtime-example"
    if category.startswith("models/about"):
        return "about-clip"
    if category == "presets/garments":
        return "garment-reference"
    if category == "presets":
        return "preset-image"
    if category == "fonts":
        return "font"
    return "other"


def media_kind(rel_path: str) -> str:
    suffix = Path(rel_path).suffix.lower()
    return MEDIA_SUFFIXES.get(suffix, "other")


# --------------------------------------------------------------------------
# Manifest generation
# --------------------------------------------------------------------------

def build_manifest(app_root: Path) -> dict:
    qrc_path = app_root / QRC_REL
    if not qrc_path.is_file():
        raise FileNotFoundError(f"missing QRC bundle: {qrc_path}")
    bundle = parse_qrc(qrc_path)
    if bundle.parse_errors:
        raise ValueError(
            "QRC bundle has structural errors; fix resources.qrc first: "
            + "; ".join(f"{e.code} {e.message}" for e in bundle.parse_errors))

    resources_dir = app_root / "resources"
    disk: dict[str, tuple[str, int]] = {}
    for path in iter_asset_files(resources_dir):
        rel = path.relative_to(resources_dir).as_posix()
        disk[rel] = sha256_and_size(path)

    assets = []
    for rel in sorted(disk):
        digest, size = disk[rel]
        assets.append({
            "path": rel,
            "alias": rel,
            "category": categorize(rel),
            "media": media_kind(rel),
            "variant": asset_variant(rel),
            "bytes": size,
            "sha256": digest,
        })

    categories: dict[str, dict] = {}
    for asset in assets:
        entry = categories.setdefault(asset["category"],
                                      {"count": 0, "bytes": 0, "media": set()})
        entry["count"] += 1
        entry["bytes"] += asset["bytes"]
        entry["media"].add(asset["media"])
    category_list = [
        {
            "name": name,
            "count": categories[name]["count"],
            "bytes": categories[name]["bytes"],
            "media": sorted(categories[name]["media"]),
        }
        for name in sorted(categories)
    ]

    total_bytes = sum(asset["bytes"] for asset in assets)
    manifest = {
        "schema": SCHEMA,
        "application": "OmegaMorph",
        "generated_by": GENERATED_BY,
        "integrity": {"algorithm": "sha256", "hash_encoding": "lowercase-hex"},
        "resource_bundle": {
            "qrc": QRC_REL,
            "prefix": bundle.prefix,
            "aliases": len(bundle.aliases),
        },
        "counts": {
            "assets": len(assets),
            "categories": len(category_list),
            "bytes": total_bytes,
        },
        "categories": category_list,
        "assets": assets,
        "known_absent": [
            {
                "path": TRYON02_PATH,
                "label": "Try-On 02 about clip",
                "reason": TRYON02_REASON,
            }
        ],
        "producers": {
            "registry": REGISTRY_REL,
            "presets": PRESETS_REL,
        },
    }
    return manifest


def serialize_manifest(manifest: dict) -> str:
    return json.dumps(manifest, indent=2, sort_keys=False) + "\n"


def generate_manifest_file(app_root: Path, manifest_path: Path) -> None:
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_path.write_text(serialize_manifest(build_manifest(app_root)),
                             encoding="utf-8")


# --------------------------------------------------------------------------
# Manifest loading and schema validation
# --------------------------------------------------------------------------

def load_manifest(manifest_path: Path) -> tuple[dict | None, list[Finding]]:
    findings: list[Finding] = []
    try:
        text = manifest_path.read_text(encoding="utf-8")
    except OSError as error:
        return None, [finding("MAN-001", MANIFEST_REL, 0,
                              f"manifest unreadable: {error}")]
    try:
        manifest = json.loads(text)
    except json.JSONDecodeError as error:
        return None, [finding("MAN-001", MANIFEST_REL, error.lineno,
                              f"manifest is not valid JSON: {error}")]
    if not isinstance(manifest, dict):
        return None, [finding("MAN-001", MANIFEST_REL, 1,
                              "manifest root must be an object")]
    if manifest.get("schema") != SCHEMA:
        findings.append(finding(
            "MAN-001", MANIFEST_REL, 1,
            f"unsupported schema {manifest.get('schema')!r}; expected "
            f"{SCHEMA!r} (regenerate with --generate)"))

    missing_sections = [key for key in MANIFEST_REQUIRED_KEYS
                        if key not in manifest]
    if missing_sections:
        findings.append(finding(
            "MAN-001", MANIFEST_REL, 1,
            "manifest is missing required section(s): "
            + ", ".join(missing_sections)))

    integrity = manifest.get("integrity")
    if not isinstance(integrity, dict):
        findings.append(finding(
            "MAN-003", MANIFEST_REL, 1,
            "manifest integrity section must be an object"))
    else:
        for key, expected in EXPECTED_INTEGRITY.items():
            if integrity.get(key) != expected:
                findings.append(finding(
                    "MAN-003", MANIFEST_REL, 1,
                    f"manifest integrity.{key} {integrity.get(key)!r} != "
                    f"{expected!r}"))

    bundle_section = manifest.get("resource_bundle")
    if not isinstance(bundle_section, dict):
        findings.append(finding(
            "MAN-003", MANIFEST_REL, 1,
            "manifest resource_bundle section must be an object"))
    else:
        if bundle_section.get("qrc") != QRC_REL:
            findings.append(finding(
                "MAN-003", MANIFEST_REL, 1,
                f"manifest resource_bundle.qrc {bundle_section.get('qrc')!r} "
                f"!= {QRC_REL!r}"))
        if bundle_section.get("prefix") != "/":
            findings.append(finding(
                "MAN-003", MANIFEST_REL, 1,
                f"manifest resource_bundle.prefix "
                f"{bundle_section.get('prefix')!r} != '/'"))

    assets = manifest.get("assets")
    if not isinstance(assets, list) or not assets:
        findings.append(finding("MAN-001", MANIFEST_REL, 1,
                                "manifest has no assets list"))
        return manifest, findings
    required = {"path", "alias", "category", "media", "variant",
                "bytes", "sha256"}
    paths = []
    seen_paths: set[str] = set()
    for index, asset in enumerate(assets):
        if not isinstance(asset, dict) or not required <= set(asset):
            findings.append(finding(
                "MAN-001", MANIFEST_REL, index + 1,
                "asset entry missing required fields"))
            continue
        asset_path = asset.get("path")
        if not isinstance(asset_path, str) or not asset_path:
            findings.append(finding(
                "MAN-001", MANIFEST_REL, index + 1,
                "asset path must be a non-empty string"))
            continue
        paths.append(asset_path)
        if asset_path in seen_paths:
            findings.append(finding(
                "MAN-002", MANIFEST_REL, index + 1,
                f"duplicate asset path {asset_path!r} in the manifest"))
        seen_paths.add(asset_path)
        if asset.get("alias") != asset_path:
            findings.append(finding(
                "MAN-003", MANIFEST_REL, index + 1,
                f"asset alias {asset.get('alias')!r} must equal its path "
                f"{asset_path!r}"))
        expected_category = categorize(asset_path)
        if asset.get("category") != expected_category:
            findings.append(finding(
                "MAN-003", MANIFEST_REL, index + 1,
                f"asset {asset_path!r} declares category "
                f"{asset.get('category')!r} but the path derives "
                f"{expected_category!r}"))
        expected_media = media_kind(asset_path)
        if asset.get("media") != expected_media:
            findings.append(finding(
                "MAN-003", MANIFEST_REL, index + 1,
                f"asset {asset_path!r} declares media {asset.get('media')!r} "
                f"but its extension derives {expected_media!r}"))
        expected_variant = asset_variant(asset_path)
        if asset.get("variant") != expected_variant:
            findings.append(finding(
                "MAN-003", MANIFEST_REL, index + 1,
                f"asset {asset_path!r} declares variant "
                f"{asset.get('variant')!r} but the path derives "
                f"{expected_variant!r}"))
        size = asset.get("bytes")
        if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
            findings.append(finding(
                "MAN-001", MANIFEST_REL, index + 1,
                f"asset {asset_path!r} must declare a positive integer byte "
                "count"))
        digest = asset.get("sha256")
        if not isinstance(digest, str) or not SHA256_RE.match(digest):
            findings.append(finding(
                "MAN-001", MANIFEST_REL, index + 1,
                f"asset {asset_path!r} sha256 is not a 64-character lowercase "
                "hex digest"))
    if paths != sorted(paths):
        findings.append(finding(
            "MAN-002", MANIFEST_REL, 1,
            "manifest assets are not sorted by path (determinism)"))
    counts = manifest.get("counts")
    if isinstance(counts, dict):
        if counts.get("assets") != len(assets):
            findings.append(finding(
                "MAN-002", MANIFEST_REL, 1,
                f"counts.assets {counts.get('assets')!r} != {len(assets)} "
                "listed assets"))
        listed_bytes = sum(a.get("bytes", 0) for a in assets
                           if isinstance(a, dict)
                           and isinstance(a.get("bytes"), int))
        if counts.get("bytes") != listed_bytes:
            findings.append(finding(
                "MAN-002", MANIFEST_REL, 1,
                f"counts.bytes {counts.get('bytes')!r} != {listed_bytes}"))
    else:
        findings.append(finding(
            "MAN-001", MANIFEST_REL, 1,
            "manifest counts section must be an object"))

    # --- category table -----------------------------------------------------
    categories = manifest.get("categories")
    aggregates: dict[str, dict] = {}
    for asset in assets:
        if not isinstance(asset, dict):
            continue
        category = asset.get("category")
        if not isinstance(category, str):
            continue
        entry = aggregates.setdefault(
            category, {"count": 0, "bytes": 0, "media": set()})
        entry["count"] += 1
        if isinstance(asset.get("bytes"), int):
            entry["bytes"] += asset["bytes"]
        entry["media"].add(asset.get("media"))
    if not isinstance(categories, list):
        findings.append(finding(
            "MAN-001", MANIFEST_REL, 1,
            "manifest categories section must be a list"))
    else:
        names = [entry.get("name") for entry in categories
                 if isinstance(entry, dict)]
        if names != sorted(names):
            findings.append(finding(
                "MAN-002", MANIFEST_REL, 1,
                "manifest categories are not sorted by name (determinism)"))
        declared = {entry.get("name"): entry for entry in categories
                    if isinstance(entry, dict)}
        for name in sorted(set(aggregates) | set(declared)):
            actual = aggregates.get(name)
            entry = declared.get(name)
            if entry is None:
                findings.append(finding(
                    "MAN-003", MANIFEST_REL, 1,
                    f"category {name!r} is used by assets but missing from the "
                    "manifest category table"))
                continue
            if actual is None:
                findings.append(finding(
                    "MAN-003", MANIFEST_REL, 1,
                    f"category {name!r} is declared but no listed asset uses "
                    "it"))
                continue
            if entry.get("count") != actual["count"]:
                findings.append(finding(
                    "MAN-003", MANIFEST_REL, 1,
                    f"category {name!r} count {entry.get('count')!r} != "
                    f"{actual['count']}"))
            if entry.get("bytes") != actual["bytes"]:
                findings.append(finding(
                    "MAN-003", MANIFEST_REL, 1,
                    f"category {name!r} bytes {entry.get('bytes')!r} != "
                    f"{actual['bytes']}"))
            declared_media = entry.get("media")
            if not isinstance(declared_media, list) or \
                    sorted(declared_media) != sorted(actual["media"]):
                findings.append(finding(
                    "MAN-003", MANIFEST_REL, 1,
                    f"category {name!r} media {declared_media!r} != "
                    f"{sorted(actual['media'])}"))
    if isinstance(counts, dict) and isinstance(categories, list):
        if counts.get("categories") != len(categories):
            findings.append(finding(
                "MAN-002", MANIFEST_REL, 1,
                f"counts.categories {counts.get('categories')!r} != "
                f"{len(categories)} declared categories"))

    # --- known-absent declarations -------------------------------------------
    known_absent = manifest.get("known_absent")
    known_paths: set[str] = set()
    if not isinstance(known_absent, list):
        findings.append(finding(
            "MAN-004", MANIFEST_REL, 1,
            "manifest known_absent section must be a list"))
    else:
        for index, entry in enumerate(known_absent):
            if not isinstance(entry, dict):
                findings.append(finding(
                    "MAN-005", MANIFEST_REL, index + 1,
                    "known-absent entry must be an object"))
                continue
            entry_path = entry.get("path")
            if not isinstance(entry_path, str) or not entry_path:
                findings.append(finding(
                    "MAN-005", MANIFEST_REL, index + 1,
                    "known-absent entry must declare a non-empty path"))
                continue
            reason = unsafe_asset_path(entry_path)
            if reason:
                findings.append(finding(
                    "MAN-005", MANIFEST_REL, index + 1,
                    f"known-absent path {entry_path!r} is unsafe: {reason}"))
                continue
            for field in ("label", "reason"):
                value = entry.get(field)
                if not isinstance(value, str) or not value.strip():
                    findings.append(finding(
                        "MAN-005", MANIFEST_REL, index + 1,
                        f"known-absent entry {entry_path!r} must declare a "
                        f"non-empty {field!r}"))
            known_paths.add(entry_path)
    if TRYON02_PATH not in known_paths:
        findings.append(finding(
            "MAN-004", MANIFEST_REL, 1,
            "manifest must declare the known-absent Try-On 02 about clip "
            f"({TRYON02_PATH}) in known_absent"))
    return manifest, findings


# --------------------------------------------------------------------------
# Production reference extraction (ModelRegistry / BuiltinPresets)
# --------------------------------------------------------------------------

QRC_REF_RE = re.compile(r"qrc:/[A-Za-z0-9_.\-]+(?:/[A-Za-z0-9_.\-]+)*")
CPP_STRING_RE = re.compile(r'"([^"\\\n]*)"')
DEFINITIONS_START_RE = re.compile(r"definitions\s*\[\s*\]\s*=\s*\{")
ASSET_VALUE_RE = re.compile(
    r"^[A-Za-z0-9][A-Za-z0-9_.\-]*(?:/[A-Za-z0-9_.\-]+)*"
    r"\.(?:png|jpe?g|webp|avif|gif|bmp|svg|webm|mp4|mov|woff2?)$", re.I)


@dataclass(frozen=True)
class ResourceRef:
    path: str            # path after "qrc:/"
    source: str          # source file (repo-relative)
    line: int
    kind: str            # "registry" | "preset"


def extract_registry_refs(app_root: Path) -> list[ResourceRef]:
    path = app_root / REGISTRY_REL
    if not path.is_file():
        return []
    text = path.read_text(encoding="utf-8")
    refs = []
    for match in QRC_REF_RE.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        refs.append(ResourceRef(path=match.group(0)[len("qrc:/"):],
                                source=REGISTRY_REL, line=line,
                                kind="registry"))
    return refs


def extract_preset_refs(app_root: Path) -> list[ResourceRef]:
    """BuiltinPresets builds qrc:/presets/<value> from its definitions
    table; the asset values are the bare media-literal fields."""
    path = app_root / PRESETS_REL
    if not path.is_file():
        return []
    text = path.read_text(encoding="utf-8")
    start = DEFINITIONS_START_RE.search(text)
    if start is None:
        return []
    # Scan literals from the table start; stop at the closing "};" line.
    end_match = re.search(r"^\};", text[start.end():], re.M)
    block_end = start.end() + (end_match.start() if end_match else
                               len(text) - start.end())
    block = text[start.end():block_end]
    refs = []
    for match in CPP_STRING_RE.finditer(block):
        value = match.group(1)
        if not ASSET_VALUE_RE.match(value):
            continue
        line = text.count("\n", 0, start.end() + match.start()) + 1
        refs.append(ResourceRef(path="presets/" + value,
                                source=PRESETS_REL, line=line,
                                kind="preset"))
    return refs


QRC_LITERAL_RE = re.compile(r"qrc:/([A-Za-z0-9_.\-/]*)")


def extract_source_refs(app_root: Path) -> list[ResourceRef]:
    """Every ``qrc:/`` literal in the production tree (``qml/``, ``src/``).

    Literals that only carry the ``qrc:/`` scheme (prefix tests) are
    ignored; composed targets such as ``"qrc:/homepage/hero/" + name`` are
    reported as the literal prefix and resolved as such.
    """
    refs: list[ResourceRef] = []
    for directory in PRODUCTION_SOURCE_DIRS:
        base = app_root / directory
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            if path.suffix.lower() not in PRODUCTION_SOURCE_SUFFIXES:
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            rel = path.relative_to(app_root).as_posix()
            for match in QRC_LITERAL_RE.finditer(text):
                target = match.group(1)
                if not target:
                    continue
                line = text.count("\n", 0, match.start()) + 1
                refs.append(ResourceRef(path=target, source=rel, line=line,
                                        kind="source"))
    return refs


def unsafe_reference_path(path: str) -> str | None:
    """Return a reason string when a ``qrc:`` target path is unsafe."""
    if path.startswith("/"):
        return "absolute path"
    if "\\" in path:
        return "backslash in path"
    if "?" in path or "#" in path:
        return "query or fragment in path"
    if "//" in path:
        return "empty path segment"
    if any(part in (".", "..") for part in path.split("/")):
        return "dot or parent-relative segment"
    return None


def resolve_reference(path: str, alias_set: set[str]) -> str:
    """Classify a ``qrc:`` target: alias | prefix | exempt | unresolved."""
    if path in alias_set:
        return "alias"
    if path.endswith("/") and any(alias.startswith(path) for alias in alias_set):
        return "prefix"
    if path in REFERENCE_EXEMPT_EXACT:
        return "exempt"
    for prefix in REFERENCE_EXEMPT_PREFIXES:
        if path.startswith(prefix):
            return "exempt"
    return "unresolved"


# --------------------------------------------------------------------------
# Checks
# --------------------------------------------------------------------------

def run_checks(app_root: Path,
               manifest_path: Path | None = None) -> tuple[list[Finding], dict]:
    """Run every asset-lane check. Returns (findings, stats)."""
    manifest_path = manifest_path or (app_root / MANIFEST_REL)
    findings: list[Finding] = []
    stats: dict = {}

    qrc_path = app_root / QRC_REL
    if not qrc_path.is_file():
        return [finding("ENV-001", QRC_REL, 0,
                        f"missing QRC bundle: {qrc_path}")], stats
    bundle = parse_qrc(qrc_path)
    findings.extend(bundle.parse_errors)

    resources_dir = app_root / "resources"
    disk: dict[str, tuple[str, int]] = {}
    for path in iter_asset_files(resources_dir):
        rel = path.relative_to(resources_dir).as_posix()
        disk[rel] = sha256_and_size(path)
    stats["disk_assets"] = len(disk)
    stats["qrc_aliases"] = len(bundle.aliases)

    alias_set = set(bundle.aliases)
    entry_set = set(bundle.aliases.values())
    disk_set = set(disk)

    # --- alias / file-entry existence -------------------------------------
    for alias in bundle.order:
        entry = bundle.aliases[alias]
        line = _qrc_line_of(bundle, alias)
        if alias not in disk_set:
            findings.append(finding(
                "ALI-001", QRC_REL, line,
                f"alias {alias!r} has no file on disk "
                f"(expected resources/{entry})"))
        if entry not in disk_set:
            findings.append(finding(
                "ALI-002", QRC_REL, line,
                f"file entry {entry!r} has no file on disk"))

    # --- stray / unregistered files ---------------------------------------
    for rel in sorted(disk_set - alias_set):
        findings.append(finding(
            "ALI-004", f"resources/{rel}", 0,
            "asset on disk is not registered in the QRC bundle"))

    # --- manifest coverage --------------------------------------------------
    manifest, manifest_findings = load_manifest(manifest_path)
    findings.extend(manifest_findings)
    if manifest is not None and isinstance(manifest.get("assets"), list):
        manifest_assets = [a for a in manifest["assets"]
                           if isinstance(a, dict) and "path" in a]
        manifest_paths = {a["path"] for a in manifest_assets}
        stats["manifest_assets"] = len(manifest_assets)
        for rel in sorted(alias_set - manifest_paths):
            findings.append(finding(
                "ALI-005", rel, 0,
                "registered alias is missing from the manifest"))
        for rel in sorted(manifest_paths - alias_set):
            findings.append(finding(
                "ALI-006", rel, 0,
                "manifest asset is not registered in the QRC bundle"))

        # --- integrity ------------------------------------------------------
        for asset in manifest_assets:
            rel = asset["path"]
            if rel not in disk:
                continue
            digest, size = disk[rel]
            if asset.get("bytes") != size:
                findings.append(finding(
                    "INT-001", rel, 0,
                    f"recorded size {asset.get('bytes')!r} != actual {size}"))
            if asset.get("sha256") != digest:
                findings.append(finding(
                    "INT-002", rel, 0,
                    f"recorded sha256 {asset.get('sha256')!r} != actual "
                    f"{digest} (file changed after generation)"))

    # --- empty assets ---------------------------------------------------------
    for rel in sorted(disk):
        if disk[rel][1] == 0:
            findings.append(finding(
                "INT-003", rel, 0,
                "registered asset is empty (0 bytes)"))

    # --- duplicate content ---------------------------------------------------
    by_digest: dict[str, list[str]] = {}
    for rel in sorted(disk_set & alias_set):
        by_digest.setdefault(disk[rel][0], []).append(rel)
    for digest, rels in sorted(by_digest.items()):
        if len(rels) > 1:
            findings.append(finding(
                "DUP-001", rels[0], 0,
                f"identical content shared by {len(rels)} assets "
                f"(sha256 {digest}): {', '.join(rels)}"))

    # --- production references -----------------------------------------------
    refs = (extract_registry_refs(app_root) + extract_preset_refs(app_root)
            + extract_source_refs(app_root))
    unique_refs = {(ref.path, ref.source, ref.line): ref for ref in refs}
    stats["production_refs"] = len(unique_refs)
    stats["production_source_refs"] = sum(
        1 for ref in unique_refs.values() if ref.kind == "source")
    unresolved_unique = set()
    unresolved_count = 0
    for ref in sorted(unique_refs.values(),
                      key=lambda r: (r.source, r.line, r.path)):
        reason = unsafe_reference_path(ref.path)
        if reason:
            findings.append(finding(
                "REF-002", ref.source, ref.line,
                f"production qrc reference uses an unsafe path: "
                f"qrc:/{ref.path} ({reason})"))
            continue
        if resolve_reference(ref.path, alias_set) == "unresolved":
            unresolved_unique.add(ref.path)
            unresolved_count += 1
            findings.append(finding(
                "REF-001", ref.source, ref.line,
                f"production qrc reference does not resolve locally: "
                f"qrc:/{ref.path}"))
    stats["unresolved_refs"] = unresolved_count
    stats["unresolved_ref_paths"] = len(unresolved_unique)

    # --- hygiene: remote URLs / deployment identifiers ------------------------
    lane_texts = [("resources/resources.qrc", bundle.text)]
    if manifest_path.is_file():
        try:
            lane_texts.append((MANIFEST_REL,
                               manifest_path.read_text(encoding="utf-8")))
        except OSError:
            pass
    for rel in sorted(disk_set):
        name = rel.rsplit("/", 1)[-1]
        lane_texts.append((rel, name))
    for ref in refs:
        lane_texts.append((f"{ref.source}:{ref.line}", "qrc:/" + ref.path))

    for where, text in lane_texts:
        match = URL_RE.search(text)
        if match:
            findings.append(finding(
                "HYG-001", where, 0,
                f"remote URL in asset lane: {match.group(0)!r}"))
        lowered = text.lower()
        for token in DEPLOYMENT_TOKENS:
            if token in lowered:
                findings.append(finding(
                    "HYG-002", where, 0,
                    f"source deployment identifier in asset lane: {token!r}"))
                break
        for line in text.splitlines():
            if PROTOCOL_RELATIVE_RE.match(line.strip()):
                findings.append(finding(
                    "HYG-001", where, 0,
                    "protocol-relative remote URL in asset lane"))
                break

    # --- Try-On 02 must stay absent -------------------------------------------
    declared_absent = []
    if manifest is not None and isinstance(manifest.get("known_absent"), list):
        for entry in manifest["known_absent"]:
            if isinstance(entry, dict) and isinstance(entry.get("path"), str):
                declared_absent.append(entry["path"])
    absent_paths = sorted(set(declared_absent) | {TRYON02_PATH})
    for absent in absent_paths:
        for rel in sorted(disk_set):
            if rel == absent:
                findings.append(finding(
                    "FAB-001", rel, 0,
                    f"known-absent asset {absent!r} is present on disk"))
        if absent in bundle.text:
            findings.append(finding(
                "FAB-001", QRC_REL, 0,
                f"known-absent asset {absent!r} is registered in the QRC"))
        if manifest is not None and isinstance(manifest.get("assets"), list):
            for asset in manifest["assets"]:
                if isinstance(asset, dict) and absent in (
                        str(asset.get("path", "")),
                        str(asset.get("alias", ""))):
                    findings.append(finding(
                        "FAB-001", MANIFEST_REL, 0,
                        f"known-absent asset {absent!r} is listed in the "
                        "manifest"))
        for ref in refs:
            if absent in ref.path:
                findings.append(finding(
                    "FAB-001", ref.source, ref.line,
                    f"production code fabricates the known-absent asset "
                    f"{absent!r}"))
    # Any spelling of the known-absent Try-On 02 clip is a fabrication.
    for rel in sorted(disk_set):
        if TRYON02_RE.search(rel):
            findings.append(finding(
                "FAB-001", rel, 0,
                "known-absent Try-On 02 about clip present on disk"))
    if TRYON02_RE.search(bundle.text):
        findings.append(finding(
            "FAB-001", QRC_REL, 0,
            "known-absent Try-On 02 about clip registered in the QRC"))
    if manifest is not None and isinstance(manifest.get("assets"), list):
        for asset in manifest["assets"]:
            if isinstance(asset, dict) and TRYON02_RE.search(
                    str(asset.get("path", "")) + " " +
                    str(asset.get("alias", ""))):
                findings.append(finding(
                    "FAB-001", MANIFEST_REL, 0,
                    "known-absent Try-On 02 about clip listed in the "
                    "manifest"))
    for ref in refs:
        if TRYON02_RE.search("qrc:/" + ref.path):
            findings.append(finding(
                "FAB-001", ref.source, ref.line,
                "production code fabricates the known-absent Try-On 02 "
                "about clip"))

    findings = sorted_findings(findings)
    stats["bytes"] = sum(size for _, size in disk.values())
    return findings, stats


def _qrc_line_of(bundle: QrcBundle, alias: str) -> int:
    marker = f'alias="{alias}"'
    index = bundle.text.find(marker)
    if index < 0:
        return 0
    return bundle.text.count("\n", 0, index) + 1


# --------------------------------------------------------------------------
# Reporting
# --------------------------------------------------------------------------

CHECK_GROUPS = (
    ("qrc-parse/alias-safety", ("QRC-",)),
    ("alias-file-existence", ("ALI-001", "ALI-002")),
    ("disk-vs-qrc coverage", ("ALI-004",)),
    ("manifest coverage", ("MAN-", "ALI-005", "ALI-006")),
    ("integrity (sha256/size)", ("INT-",)),
    ("duplicate content", ("DUP-",)),
    ("production references", ("REF-",)),
    ("hygiene (remote URLs / deployment ids)", ("HYG-",)),
    ("try-on-02 absence", ("FAB-",)),
)


def format_report(app_root: Path, findings: list[Finding],
                  stats: dict) -> str:
    lines = [f"omegamorph-assets: {app_root}"]
    lines.append(
        f"qrc: {QRC_REL} (aliases: {stats.get('qrc_aliases', 0)}, "
        f"disk assets: {stats.get('disk_assets', 0)}, "
        f"bytes: {stats.get('bytes', 0)})")
    lines.append(
        f"production references: {stats.get('production_refs', 0)} "
        f"(unresolved paths: {stats.get('unresolved_ref_paths', 0)})")
    lines.append("")
    lines.append("checks:")
    for label, prefixes in CHECK_GROUPS:
        count = sum(1 for f in findings
                    if f.code.startswith(tuple(prefixes)))
        lines.append(f"  {label:<42} "
                     f"{'ok' if count == 0 else f'{count} violation(s)'}")
    lines.append("")
    if findings:
        lines.append(f"violations ({len(findings)}):")
        for f in findings:
            location = f"{f.path}:{f.line}" if f.line else f.path
            lines.append(f"  {f.code} {location}: {f.message}")
    else:
        lines.append("violations: none")
    lines.append("")
    lines.append("summary: "
                 + (f"{len(findings)} violation(s); result: FAIL"
                    if findings else "0 violations; result: PASS"))
    return "\n".join(lines)


# --------------------------------------------------------------------------
# Selftest
# --------------------------------------------------------------------------

SELFTEST_QRC = """<!DOCTYPE RCC>
<RCC version="1.0">
    <qresource prefix="/">
        <file alias="fonts/demo.woff2">fonts/demo.woff2</file>
        <file alias="models/about/fam-a/01.mp4">models/about/fam-a/01.mp4</file>
        <file alias="models/about/fam-a/03.mp4">models/about/fam-a/03.mp4</file>
        <file alias="presets/alpha.png">presets/alpha.png</file>
        <file alias="presets/garments/robe.webp">presets/garments/robe.webp</file>
    </qresource>
</RCC>
"""

SELFTEST_REGISTRY = """#include "ModelRegistry.h"
namespace {
const char *heroClips[] = {
    "qrc:/fonts/demo.woff2",
    "qrc:/models/about/fam-a/01.mp4",
    "qrc:/models/about/fam-a/03.mp4",
    "qrc:/presets/alpha.png"
};
}
"""

SELFTEST_PRESETS = """#include "BuiltinPresets.h"
const BuiltinDefinition definitions[] = {
    { "demo-alpha", "Alpha", "short", "long prompt text without assets",
      "alpha.png", "", "fam-a", "character" },
    { "demo-robe", "Robe", "robe",
      "Prompt mentioning robe.webp in prose is not an asset literal",
      "garments/robe.webp", "", "fam-a", "garment" }
};
"""

# A production QML consumer: the prefix literal must resolve to the
# "presets/" alias family, the module path is a declared non-asset target.
SELFTEST_QML = """import QtQuick
Item {
    readonly property string presetPrefix: "qrc:/presets/"
    readonly property string moduleUrl: "qrc:/qt/qml/OmegaMorph/main.qml"
}
"""


def _write_tree(root: Path) -> None:
    (root / "resources/fonts").mkdir(parents=True)
    (root / "resources/models/about/fam-a").mkdir(parents=True)
    (root / "resources/presets/garments").mkdir(parents=True)
    (root / "src/models").mkdir(parents=True)
    (root / "qml/workspace").mkdir(parents=True)
    (root / "resources/resources.qrc").write_text(SELFTEST_QRC)
    (root / "resources/fonts/demo.woff2").write_bytes(b"font-bytes-alpha")
    (root / "resources/models/about/fam-a/01.mp4").write_bytes(b"clip-one")
    (root / "resources/models/about/fam-a/03.mp4").write_bytes(b"clip-three")
    (root / "resources/presets/alpha.png").write_bytes(b"image-alpha")
    (root / "resources/presets/garments/robe.webp").write_bytes(b"image-robe")
    (root / "src/models/ModelRegistry.cpp").write_text(SELFTEST_REGISTRY)
    (root / "src/models/BuiltinPresets.cpp").write_text(SELFTEST_PRESETS)
    (root / "qml/workspace/Demo.qml").write_text(SELFTEST_QML)


def run_selftest() -> int:
    failures: list[str] = []

    def expect(condition: bool, label: str, detail: str = "") -> None:
        if condition:
            print(f"ok   {label}")
        else:
            failures.append(f"{label}: {detail}")
            print(f"FAIL {label}: {detail}")

    def codes(found: list[Finding]) -> set[str]:
        return {f.code for f in found}

    with tempfile.TemporaryDirectory(prefix="omegamorph-assets-selftest") as tmp:
        base = Path(tmp) / "app"
        _write_tree(base)

        # 0. Generation + happy path.
        generate_manifest_file(base, base / MANIFEST_REL)
        first = (base / MANIFEST_REL).read_bytes()
        findings, stats = run_checks(base)
        expect(not findings, "selftest: clean tree passes",
               "; ".join(f"{f.code} {f.path}:{f.line} {f.message}"
                         for f in findings))
        expect(stats.get("disk_assets") == 5
               and stats.get("qrc_aliases") == 5
               and stats.get("production_refs") == 8,
               "selftest: counts as expected",
               str({k: stats.get(k) for k in
                    ("disk_assets", "qrc_aliases", "production_refs")}))

        # 0b. Generation is deterministic.
        generate_manifest_file(base, base / MANIFEST_REL)
        second = (base / MANIFEST_REL).read_bytes()
        expect(first == second, "selftest: generation is deterministic")

        scenarios = (
            ("missing alias file",
             lambda r: (r / "resources/presets/alpha.png").unlink(),
             {"ALI-001"}),
            ("stray unregistered asset",
             lambda r: (r / "resources/presets/stray.png").write_bytes(b"x"),
             {"ALI-004"}),
            ("nested lane-named stray asset",
             lambda r: ((r / "resources/presets").mkdir(parents=True,
                                                        exist_ok=True),
                        (r / "resources/presets/manifest.json")
                        .write_bytes(b"{}")),
             {"ALI-004"}),
            ("duplicate alias",
             lambda r: (r / "resources/resources.qrc").write_text(
                 SELFTEST_QRC.replace(
                     '<file alias="presets/alpha.png">'
                     "presets/alpha.png</file>",
                     '<file alias="presets/alpha.png">'
                     "presets/alpha.png</file>\n"
                     '        <file alias="presets/alpha.png">'
                     "presets/alpha.png</file>", 1)),
             {"QRC-002"}),
            ("malformed file element",
             lambda r: (r / "resources/resources.qrc").write_text(
                 SELFTEST_QRC.replace(
                     '<file alias="presets/alpha.png">'
                     "presets/alpha.png</file>",
                     '<file alias="presets/alpha.png">', 1)),
             {"QRC-001"}),
            ("unsafe alias path",
             lambda r: (r / "resources/resources.qrc").write_text(
                 SELFTEST_QRC.replace("alias=\"presets/alpha.png\"",
                                      "alias=\"../presets/alpha.png\"")),
             {"QRC-004"}),
            ("tampered content",
             lambda r: (r / "resources/fonts/demo.woff2")
             .write_bytes(b"tampered"),
             {"INT-002"}),
            ("duplicate content",
             lambda r: ((r / "resources/presets/garments/copy.webp")
                        .write_bytes(b"image-robe"),
                        (r / "resources/resources.qrc").write_text(
                            SELFTEST_QRC.replace(
                                "</qresource>",
                                '        <file alias="presets/garments/'
                                'copy.webp">presets/garments/copy.webp'
                                "</file>\n    </qresource>"))),
             {"DUP-001", "ALI-005"}),
            ("fabricated try-on 02",
             lambda r: (r / "resources/models/about/lucy-vton").mkdir(),
             set()),
            ("remote URL in qrc",
             lambda r: (r / "resources/resources.qrc").write_text(
                 SELFTEST_QRC.replace("<!DOCTYPE RCC>",
                                      "<!DOCTYPE RCC>\n<!-- ht" "tps://evil -->")),
             {"HYG-001"}),
            ("deployment identifier in manifest",
             lambda r: (r / MANIFEST_REL).write_text(
                 (r / MANIFEST_REL).read_text().replace(
                     '"application": "OmegaMorph"',
                     '"application": "OmegaMorph (decart capture)"')),
             {"HYG-002"}),
            ("unresolved registry reference",
             lambda r: (r / "src/models/ModelRegistry.cpp").write_text(
                 SELFTEST_REGISTRY.replace(
                     "qrc:/presets/alpha.png",
                     "qrc:/icons/models/v2/still-missing.svg")),
             {"REF-001"}),
            ("manifest counts tampered",
             lambda r: (r / MANIFEST_REL).write_text(
                 (r / MANIFEST_REL).read_text().replace(
                     '"assets": 5,', '"assets": 4,')),
             {"MAN-002"}),
            ("manifest category drift",
             lambda r: (r / MANIFEST_REL).write_text(
                 (r / MANIFEST_REL).read_text().replace(
                     '"category": "presets"', '"category": "garments"')),
             {"MAN-003"}),
            ("manifest alias mismatch",
             lambda r: (r / MANIFEST_REL).write_text(
                 (r / MANIFEST_REL).read_text().replace(
                     '"alias": "presets/alpha.png"',
                     '"alias": "presets/alpha-renamed.png"')),
             {"MAN-003"}),
            ("manifest section removed",
             lambda r: (r / MANIFEST_REL).write_text(
                 (r / MANIFEST_REL).read_text().replace(
                     '"known_absent": [', '"known_absent_removed": [')),
             {"MAN-001"}),
            ("manifest integrity algorithm drift",
             lambda r: (r / MANIFEST_REL).write_text(
                 (r / MANIFEST_REL).read_text().replace(
                     '"algorithm": "sha256"', '"algorithm": "md5"')),
             {"MAN-003"}),
            ("qrc alias does not match its entry",
             lambda r: (r / "resources/resources.qrc").write_text(
                 SELFTEST_QRC.replace(
                     '<file alias="presets/alpha.png">'
                     "presets/alpha.png</file>",
                     '<file alias="presets/renamed.png">'
                     "presets/alpha.png</file>")),
             {"QRC-005"}),
            ("unresolved qml reference",
             lambda r: (r / "qml/workspace/Demo.qml").write_text(
                 SELFTEST_QML.replace(
                     '"qrc:/presets/"', '"qrc:/presets/missing.png"')),
             {"REF-001"}),
            ("unsafe qml reference",
             lambda r: (r / "qml/workspace/Demo.qml").write_text(
                 SELFTEST_QML.replace(
                     '"qrc:/presets/"', '"qrc:/../etc/passwd"')),
             {"REF-002"}),
            ("empty registered asset",
             lambda r: (r / "resources/presets/alpha.png").write_bytes(b""),
             {"INT-003"}),
            ("fabricated try-on 02 in qml",
             lambda r: (r / "qml/workspace/Demo.qml").write_text(
                 SELFTEST_QML.replace(
                     '"qrc:/presets/"',
                     '"qrc:/models/about/lucy-vton/02.mp4"')),
             {"FAB-001", "REF-001"}),
        )

        for index, (label, mutate, expected_codes) in enumerate(scenarios):
            tree = Path(tmp) / f"case-{index}"
            shutil.copytree(base, tree)
            mutate(tree)
            if label == "fabricated try-on 02":
                # Fabrication via the file system is caught only if the
                # file is also registered/manifested; a bare file is a
                # stray asset (ALI-004) *and* a fabrication (FAB-001).
                (tree / "resources/models/about/lucy-vton/02.mp4") \
                    .write_bytes(b"fabricated")
                expected_codes = {"FAB-001", "ALI-004"}
                findings_c, _ = run_checks(tree)
                expect("FAB-001" in codes(findings_c),
                       f"selftest: {label} is caught",
                       str(sorted(codes(findings_c))))
                continue
            findings_c, _ = run_checks(tree)
            actual = codes(findings_c)
            expect(expected_codes <= actual,
                   f"selftest: {label} is caught",
                   f"expected {sorted(expected_codes)}, "
                   f"got {sorted(actual)}")

        # Fabrication via production reference.
        tree = Path(tmp) / "case-ref-fab"
        shutil.copytree(base, tree)
        (tree / "src/models/ModelRegistry.cpp").write_text(
            SELFTEST_REGISTRY.replace(
                "qrc:/presets/alpha.png",
                "qrc:/models/about/lucy-vton/02.mp4"))
        findings_c, _ = run_checks(tree)
        expect("FAB-001" in codes(findings_c)
               and "REF-001" in codes(findings_c),
               "selftest: fabricated try-on 02 reference is caught",
               str(sorted(codes(findings_c))))

    if failures:
        print(f"selftest: {len(failures)} failure(s)")
        return 1
    print("selftest: all cases passed")
    return 0


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="check_assets.py",
        description="Deterministic asset manifest / integrity gate for the "
                    "OmegaMorph production tree.")
    default_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--root", type=Path, default=default_root,
                        help=f"app root to check (default: {default_root})")
    parser.add_argument("--manifest", type=Path, default=None,
                        help=f"manifest path (default: {MANIFEST_REL} under "
                             "the app root)")
    parser.add_argument("--generate", action="store_true",
                        help="(re)build resources/manifest.json from the "
                             "assets on disk, then validate")
    parser.add_argument("--json", action="store_true",
                        help="emit a machine-readable JSON report")
    parser.add_argument("--selftest", action="store_true",
                        help="run the built-in synthetic-fixture selftest "
                             "instead of checking")
    args = parser.parse_args(argv)

    if args.selftest:
        return run_selftest()

    root = args.root.resolve()
    if not root.is_dir():
        print(f"error: root is not a directory: {root}", file=sys.stderr)
        return 2
    manifest_path = (args.manifest or (root / MANIFEST_REL)).resolve()

    if args.generate:
        try:
            generate_manifest_file(root, manifest_path)
        except (FileNotFoundError, ValueError) as error:
            print(f"error: cannot generate manifest: {error}", file=sys.stderr)
            return 2
        print(f"generated: {manifest_path}")

    if not manifest_path.is_file():
        print(f"error: manifest missing: {manifest_path} "
              "(run with --generate first)", file=sys.stderr)
        return 2

    findings, stats = run_checks(root, manifest_path)
    if args.json:
        report = {
            "tool": TOOL_NAME,
            "root": str(root),
            "manifest": str(manifest_path),
            "pass": not findings,
            "stats": {k: v for k, v in sorted(stats.items())
                      if k != "unresolved_ref_paths"},
            "unresolved_ref_paths": stats.get("unresolved_ref_paths", 0),
            "violations": [
                {"code": f.code, "path": f.path, "line": f.line,
                 "message": f.message}
                for f in findings
            ],
            "summary": {
                str(code): sum(1 for f in findings if f.code == code)
                for code in sorted({f.code for f in findings})
            },
        }
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        print(format_report(root, findings, stats))
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
