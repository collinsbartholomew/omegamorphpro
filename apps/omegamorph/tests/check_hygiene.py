#!/usr/bin/env python3
"""OmegaMorph localization / reference hygiene checker.

Deterministic, stdlib-only gate for the OmegaMorph production tree
(``apps/omegamorph``).  It fails (exit code 1) when production files contain:

* browser / HTML / Next.js artifacts (web bundle files, DOM/React/Next tokens,
  browser-engine imports, browser storage/DOM APIs),
* remote original-site hosts or third-party web/analytics hosts (including
  CDN hosts such as ``cdn.<vendor>``),
* analytics / telemetry SDK or endpoint references,
* source deployment identifiers (Vercel ``dpl_`` ids, Typekit kit/account ids,
  captured build chunk hashes),
* forbidden QML animation elements (``Behavior``, ``Animation``,
  ``*Animation``, ``Transition``, ``*Animator``, ``PropertyAction``,
  ``ScriptAction``),
* QML files that are not registered in the source ``qml/qmldir`` and the
  ``qt_add_qml_module(QML_FILES ...)`` coverage, and ``qmldir`` entries that
  point at files that do not exist,
* QML singleton files missing any of the three required metadata pieces
  (``pragma Singleton``, ``QT_QML_SINGLETON_TYPE TRUE``, ``singleton`` qmldir
  entry) in either direction,
* accidental secrets (PEM blocks, known token formats, JWTs, literal bearer
  tokens, credentials embedded in URLs, secret-shaped assignments),
* images outside the curated resource roots, including packaging images that
  are not covered by the committed packaging image exceptions (the iOS icon
  set must match its ``Contents.json`` catalog),
* an unstable translation catalog (``i18n/*.ts``): malformed XML, missing
  source/translation elements, duplicated sources inside one context, stale
  ``vanished`` entries, or source locations that no longer exist.

Scope: only production files under the OmegaMorph app root.  The recovered
capture (``@OMEGA_MORPH``), build directories (``build``, ``build-*``) and
other scratch directories are never scanned.  Binary media (video/audio/
images/fonts) is skipped for content rules but their *file names* are still
checked, so a capture-named asset cannot hide.

The checker is deterministic: fixed rule tables, sorted directory walks,
sorted, stable output.  Same tree in, same bytes out.

Rule catalog and stage verification commands: ``docs/VERIFICATION.md``.

Usage:
    python3 tests/check_hygiene.py [--root DIR] [--json] [--selftest]

Exit codes: 0 = clean, 1 = violations found, 2 = usage/environment error.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

TOOL_NAME = "omegamorph-hygiene"
RULE_CATALOG_DOC = "docs/VERIFICATION.md"

# --------------------------------------------------------------------------
# Scope control
# --------------------------------------------------------------------------

# Directory names never scanned (any depth).  "build-*" covers the CMake preset
# binary dirs (build, build-release, build-asan, ... are pruned by prefix too).
EXCLUDED_DIR_NAMES = {
    "@OMEGA_MORPH",  # recovered read-only capture (analysis only)
    "CMakeFiles",
    "__pycache__",
    ".git",
    ".github",
    ".ruff_cache",
    ".cache",
    ".ccache",
    ".crush",
    ".idea",
    ".vscode",
    ".venv",
    "venv",
    "node_modules",
}


def is_excluded_dir(name: str) -> bool:
    return name in EXCLUDED_DIR_NAMES or name == "build" or name.startswith("build-")


# Text tiers.
#   code  : native/QML/build sources -> full strictness (web tokens, remote
#           URLs, captured chunk hashes, animation elements, secrets).
#   doc   : human documentation -> hosts/analytics/deployment ids/secrets are
#           still forbidden, but prose describing the recovered capture (web
#           technology names, captured chunk hashes) is allowed.
#   other : any remaining textual file -> universal rules only.
CODE_EXT = {
    ".qml", ".cpp", ".cc", ".cxx", ".c", ".h", ".hh", ".hpp",
    ".py", ".sh", ".bash", ".cmake", ".qrc", ".in", ".json", ".yaml", ".yml",
    ".toml", ".xml", ".plist", ".desktop", ".service", ".conf", ".ini",
}
CODE_FILE_NAMES = {"CMakeLists.txt"}
DOC_EXT = {".md", ".rst", ".txt"}
REMOTE_URL_EXT = {".qml", ".cpp", ".cc", ".cxx", ".c", ".h", ".hh", ".hpp"}
ANIMATION_EXT = {".qml", ".cpp", ".cc", ".cxx", ".c", ".h", ".hh", ".hpp"}

# Web-bundle file artifacts that must never exist in the production tree.
# (Qt 6.12 embeds WOFF/WOFF2 through QFontDatabase, so fonts are NOT banned;
# the ban list targets executable/markup web artifacts.)
BANNED_FILE_EXT = {
    ".html", ".htm", ".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx",
    ".css", ".scss", ".sass", ".less", ".webmanifest", ".eot",
    ".php", ".asp", ".aspx", ".jsp", ".wasm",
}
BANNED_FILE_NAMES = {
    "package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml",
    ".babelrc", "sw.js", "service-worker.js",
}
BANNED_FILE_PREFIXES = (
    "next.config.", "tsconfig.", "babel.config.", "webpack.config.",
    "vite.config.", "tailwind.config.", "postcss.config.",
)
BANNED_PATH_SEGMENTS = {"_next", ".next", "node_modules"}

# Images belong in the curated resource bundle or visual-test fixtures. This
# also catches extension-only dotfiles such as the accidental root ".webp".
IMAGE_FILE_EXT = {".avif", ".bmp", ".gif", ".ico", ".jpeg", ".jpg",
                  ".png", ".svg", ".tif", ".tiff", ".webp"}
ALLOWED_IMAGE_ROOTS = ("resources/", "tests/visual/")
# Packaging images are build inputs, not ordinary application resources.
# Every exception is explicit: a single file, or a directory whose *direct*
# children are the generated platform icon bitmaps.
PACKAGING_IMAGE_FILES = {
    "packaging/linux/omegamorph.svg",
    "packaging/openbsd/omegamorph.svg",
}
PACKAGING_IMAGE_DIRS = {
    "packaging/ios/Assets.xcassets/AppIcon.appiconset/",
    "packaging/android/res/mipmap-mdpi/",
    "packaging/android/res/mipmap-hdpi/",
    "packaging/android/res/mipmap-xhdpi/",
    "packaging/android/res/mipmap-xxhdpi/",
    "packaging/android/res/mipmap-xxxhdpi/",
}
# Platform icon directories whose contents are declared by a committed
# catalog file.  Declared files must exist and no undeclared image may be
# added to the directory.
PACKAGING_IMAGE_CATALOGS = {
    "packaging/ios/Assets.xcassets/AppIcon.appiconset/": "Contents.json",
}
WEBENGINE_REJECTION_BLOCKS = {
    "packaging/linux/package.sh": (
        'if compgen -G "$PACKAGE_ROOT/lib/libQt6WebEngine*.so*" >/dev/null || [[ -d "$PACKAGE_ROOT/qml/QtWebEngine" ]]; then',
        'fail "Qt WebEngine must not be included in OmegaMorph packages"',
        'fi',
    ),
    "packaging/linux/validate-runtime.sh": (
        'if compgen -G "$ROOT/lib/libQt6WebEngine*.so*" >/dev/null || [[ -d "$ROOT/qml/QtWebEngine" ]]; then',
        'fail "Qt WebEngine is not an OmegaMorph runtime dependency and must not be packaged"',
        'fi',
    ),
}
APPLE_PLIST_DTD = "http://www.apple.com/DTDs/PropertyList-1.0.dtd"
ANDROID_XML_NAMESPACE = "http://schemas.android.com/apk/res/android"

# --------------------------------------------------------------------------
# Translation-catalog sync (the "two lupdate runs, zero new source texts"
# workflow).  The committed catalog is never modified by the checker: it is
# copied into a scratch tree, the production source directories are linked
# into the scratch tree and lupdate is run against the *copy* only.
# --------------------------------------------------------------------------
LUPDATE_CANDIDATES = ("/usr/lib/qt6/bin/lupdate", "lupdate-qt6", "lupdate")
LUPDATE_SOURCE_DIRS = ("qml", "src")
# Qt 6.12 prints "Found N source text(s) (M new and K already existing)".
# Older/newer wording prints "M new source texts" on its own line.
LUPDATE_FOUND_RE = re.compile(
    r"Found\s+(\d+)\s+source text\(s\)\s+\((\d+)\s+new and\s+(\d+)\s+already existing\)")
LUPDATE_NEW_RE = re.compile(r"(\d+)\s+new source texts?")
ENV_TEMPLATE_API = re.compile(
    r"^\s*(?:export\s+)?OMEGAMORPH_API_URL\s*=\s*([^#]*)")
DECART_FETCH = re.compile(
    r"FetchContent_Declare\s*\(\s*decart\b(.*?)\)", re.IGNORECASE | re.DOTALL)

# --------------------------------------------------------------------------
# Content rule tables
# --------------------------------------------------------------------------

# Original-site and third-party web hosts.  Bare "decart" also catches
# company branding in keys, settings namespaces and comments.
NET_FORBIDDEN_HOST = [
    ("decart.ai", "original-site host/brand"),
    ("platform.decart", "original-site host/brand"),
    ("typekit", "original-site remote font host"),
    ("vercel", "original-site deployment platform"),
    ("netlify", "deployment platform"),
    ("firebaseio", "hosting/CDN platform"),
    ("amazonaws", "cloud storage/CDN host"),
    ("cloudfront", "CDN host"),
    ("akamai", "CDN host"),
    ("unsplash", "stock image CDN"),
    ("gstatic", "Google CDN"),
    ("doubleclick", "ad-tracking endpoint"),
    ("facebook.net", "ad-tracking CDN"),
    ("unpkg.com", "third-party web CDN"),
    ("jsdelivr", "third-party web CDN"),
    ("cdnjs.cloudflare.com", "third-party web CDN"),
    ("webrtc-experiment", "third-party web script host"),
    ("bit.ly", "original-site link shortener"),
]

# Analytics / telemetry SDKs and endpoints (bare product names on purpose:
# production source must not reference them at all).
NET_ANALYTICS = [
    ("posthog", "analytics SDK/endpoint"),
    ("googletagmanager", "analytics tag loader"),
    ("google-analytics", "analytics endpoint"),
    ("analytics.google.com", "analytics endpoint"),
    ("cookieyes", "cookie-consent tracker"),
    ("sentry", "telemetry/error-reporting SDK"),
    ("amplitude", "analytics SDK"),
    ("mixpanel", "analytics SDK"),
    ("hotjar", "session-replay tracker"),
    ("clarity.ms", "session-replay tracker"),
    ("plausible", "analytics endpoint"),
    ("matomo", "analytics endpoint"),
    ("segment.io", "analytics SDK"),
    ("segment.com", "analytics SDK"),
]

# Source deployment identifiers, checked against file names AND content of
# every tier (docs included: an opaque id in a document is still a leak).
ID_DEPLOYMENT_UNIVERSAL = [
    (r"dpl_[A-Za-z0-9]{6,}", "Vercel deployment id"),
    ("ppu4dvr", "Typekit kit id"),
    ("351371089", "Typekit account id"),
    ("dvxladfkw2vncz5p", "Vercel blob store id"),
]

# Captured Next.js build chunk hashes: forbidden in code and file names.
# (docs/ANALYSIS.md legitimately names two of them when describing the
# recovered capture, so docs prose is exempt for this group only.)
ID_DEPLOYMENT_CAPTURED_CHUNKS = [
    "1ap79k2b2upt6",
    "2agojhguycwgh",
    "227crndnefdwk",
    "1nr_siwt23i2x",
]

# Browser / HTML / Next.js artifacts inside code files.
WEB_BROWSER_RUNTIME = [
    (r"\bqtwebengine", "QtWebEngine browser runtime"),
    (r"\bwebengine\b", "WebEngine browser runtime"),
    (r"qtwebview", "QtWebView browser runtime"),
    (r"\bwebview\b", "WebView browser element"),
    (r"\bwebkit\b", "WebKit browser engine"),
    (r"\bcef\b", "Chromium Embedded Framework"),
    (r"qwebchannel", "WebChannel web transport"),
    (r"\belectron\b", "Electron browser runtime"),
    (r"\bchromium\b", "Chromium browser runtime"),
]
# The packaged shared-library file name may only appear in rejection guards
# (package verifiers look for it to prove it is absent).  Copying or
# installing it into a package is a violation.
WEBENGINE_LIBRARY_RE = re.compile(r"libQt6WebEngine", re.IGNORECASE)
WEBENGINE_COPY_VERB_RE = re.compile(
    r"\b(?:cp|install|rsync|ln|copy|copyFile|installFile)\b")
WEB_HTML_ARTIFACT = [
    (r"__NEXT_DATA__", "Next.js SSR payload"),
    (r"__next", "Next.js global"),
    (r"_next/", "Next.js asset path"),
    (r"data-next-", "Next.js DOM marker"),
    (r"next/dist", "Next.js internals"),
    (r"next/head|next/image|next/link|next/script", "Next.js module"),
    (r'"use client"|\'use client\'', "React client directive"),
    (r"ReactDOM", "React DOM runtime"),
    (r"createRoot\(", "React DOM root"),
    (r"useState\(|useEffect\(", "React hook"),
    (r"<!doctype\s+html\b|<html\b|<script\b|</script", "HTML markup"),
    (r"document\.write|window\.location", "browser DOM API"),
    (r"innerHTML|outerHTML", "browser DOM API"),
    (r"querySelector(?:All)?\(", "browser DOM API"),
    (r"localStorage|sessionStorage", "browser storage API"),
    (r"XMLHttpRequest|importScripts\(", "browser network API"),
    (r"addEventListener\(|requestAnimationFrame\(", "browser event API"),
    (r"navigator\.serviceWorker|serviceWorker\.register|caches\.open",
     "service-worker API"),
]

# Any literal remote URL in native source is a runtime link risk; only the
# configured API origin (settings/env, never hardcoded) is allowed, and
# loopback URLs in tests stay legal.
NET_REMOTE_URL = re.compile(r"\b(?:https?|wss?)://[^\s\"'<>)]+")
NATIVE_BUILD_URLS = {"https://github.com/DecartAI/decart-cpp.git"}
# Loopback spellings that are never a remote origin.  The whole 127.0.0.0/8
# block is loopback as well (RFC 1122) and is handled in is_loopback_url().
LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "::1", "[::1]", "0.0.0.0", "local"}

# Project motion directive (ARCHITECTURE.md "Performance rules"): no Behavior,
# Animation, *Animation, Transition, *Animator elements; state changes are
# instant bindings.  The single regex also covers C++ animation classes such
# as QPropertyAnimation / QAbstractAnimation / QVariantAnimation.
QML_ANIMATION_TOKENS = re.compile(
    r"\b[A-Z][A-Za-z0-9_]*(?:Animation|Animator)\b"
    r"|\bAnimation\b|\bAnimator\b"
    r"|\bBehavior\b|\bTransition\b|\bPropertyAction\b|\bScriptAction\b"
)

# --------------------------------------------------------------------------
# Secret rules
# --------------------------------------------------------------------------

SECRET_PEM = re.compile(
    r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----")

SECRET_TOKEN_FORMATS = [
    (re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"), "AWS access key id"),
    (re.compile(r"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\b"), "API key literal"),
    (re.compile(r"\b(?:sk|rk|pk)_live_[A-Za-z0-9]{16,}\b"), "Stripe live key"),
    (re.compile(r"\bgh[pousr]_[A-Za-z0-9]{30,}\b"), "GitHub token"),
    (re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b"), "GitHub fine-grained token"),
    (re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"), "Slack token"),
    (re.compile(r"\bglpat-[A-Za-z0-9_-]{15,}\b"), "GitLab token"),
    (re.compile(r"\bnpm_[A-Za-z0-9]{30,}\b"), "npm token"),
    (re.compile(r"\bAIza[0-9A-Za-z_\-]{35}\b"), "Google API key"),
    (re.compile(r"\bSG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}\b"),
     "SendGrid API key"),
    (re.compile(r"\bdop_v1_[A-Za-z0-9]{32,}\b"), "DigitalOcean token"),
]

SECRET_JWT = re.compile(r"\beyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\b")
SECRET_BEARER = re.compile(r"\bBearer\s+\"?([A-Za-z0-9._+/=-]{20,})")
# Credentials embedded in a URL (https://user:secret@host/...).
SECRET_URL_CREDENTIALS = re.compile(
    r"\b[a-z][a-z0-9+.\-]*://[^\s/:@\"']+:[^\s/@\"']+@[^\s/?#\"']+",
    re.IGNORECASE)

SECRET_KEY_NAMES = (
    r"api[_-]?key|apikey|secret|token|password|passwd|license[_-]?key"
    r"|admin[_-]?secret|access[_-]?key|client[_-]?secret|auth[_-]?token"
)
SECRET_ASSIGN_KEY = re.compile(r"\b(" + SECRET_KEY_NAMES + r")\b\s*[=:]\s*")
SECRET_ASSIGN_QUOTED = re.compile(r"[\"']([^\"'\n]{16,})[\"']")
SECRET_ASSIGN_BARE = re.compile(r"[A-Za-z0-9_+/=.\-]{16,}")

# Values that only ever appear in templates are not secrets.
PLACEHOLDER_SUBSTRINGS = (
    "<", ">", "{", "}", "example", "sample", "placeholder", "changeme",
    "change-me", "your", "xxx", "insert", "todo", "tbd", "dummy", "fake",
    "redact", "***", "...",
)
# Lines that read a value from the environment instead of embedding it.
ENV_LOOKUP_MARKERS = (
    "os.environ", "getenv", "process.env", "qEnvironmentVariable",
    "QProcessEnvironment", "SecureStore", "${",
)


def looks_like_placeholder(value: str) -> bool:
    lowered = value.lower()
    return any(marker in lowered for marker in PLACEHOLDER_SUBSTRINGS)


# --------------------------------------------------------------------------
# Translation-catalog sync helpers
# --------------------------------------------------------------------------


def lupdate_is_qt6(path: str) -> bool:
    """True only for a Qt 6 ``lupdate`` binary.

    A Qt 5 lupdate (common as /usr/bin/lupdate on Qt 6 hosts) cannot parse
    ``pragma ComponentBehavior`` and would misreport the catalog as drifted.
    Candidates that fail this check are skipped so the sync verdict is always
    produced by the Qt 6 toolchain the application is built with.
    """
    try:
        result = subprocess.run([path, "-version"], capture_output=True,
                                text=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        return False
    output = (result.stdout + result.stderr).strip()
    return output.startswith("lupdate version 6.")


def find_lupdate() -> str | None:
    """Locate a Qt 6 ``lupdate`` binary, or None when it is unavailable."""
    for candidate in LUPDATE_CANDIDATES:
        if os.path.isabs(candidate):
            if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
                path = candidate
            else:
                continue
        else:
            found = shutil.which(candidate)
            if not found:
                continue
            path = found
        if lupdate_is_qt6(path):
            return path
    return None


def parse_lupdate_new_count(output: str) -> int | None:
    """Extract the number of *new* source texts from an lupdate run."""
    found = LUPDATE_FOUND_RE.search(output)
    if found:
        return int(found.group(2))
    match = LUPDATE_NEW_RE.search(output)
    if match:
        return int(match.group(1))
    return None


def catalog_source_pairs(catalog: Path) -> set[tuple[str, str]]:
    """The (context, source) pairs a catalog declares."""
    try:
        root = ET.parse(catalog).getroot()
    except (ET.ParseError, OSError):
        return set()
    pairs: set[tuple[str, str]] = set()
    for context in root.findall("context"):
        name = (context.findtext("name") or "").strip()
        for message in context.findall("message"):
            source = message.find("source")
            text = (source.text or "") if source is not None else ""
            pairs.add((name, text))
    return pairs


def catalog_locations(catalog: Path) -> set[tuple[str, str, str]]:
    """The (context, source, location) triples a catalog records."""
    try:
        root = ET.parse(catalog).getroot()
    except (ET.ParseError, OSError):
        return set()
    triples: set[tuple[str, str, str]] = set()
    for context in root.findall("context"):
        name = (context.findtext("name") or "").strip()
        for message in context.findall("message"):
            source = message.find("source")
            text = (source.text or "") if source is not None else ""
            for location in message.findall("location"):
                triples.add((name, text, location.get("filename") or ""))
    return triples


# --------------------------------------------------------------------------
# Violations
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Violation:
    path: str   # app-root relative, forward slashes
    line: int   # 1-based; 0 = file-level (name/path) finding
    rule: str
    message: str

    @property
    def sort_key(self):
        return (self.path, self.line, self.rule, self.message)


class Checker:
    def __init__(self, root: Path, self_path: Path | None = None,
                 lupdate_check: bool = True):
        self.root = root.resolve()
        self.self_path = self_path.resolve() if self_path else None
        self.violations: list[Violation] = []
        self.notes: list[str] = []
        self.files_scanned = 0
        self.files_skipped_binary = 0
        # populated during run()
        self.qml_files: list[str] = []
        self.pragma_singletons: dict[str, int] = {}
        # The lupdate workflow shells out to a Qt tool; the synthetic
        # selftest fixture drives it explicitly instead.
        self.lupdate_check = lupdate_check

    # -- reporting ---------------------------------------------------------

    def add(self, rel: str, line: int, rule: str, message: str) -> None:
        self.violations.append(Violation(rel, line, rule, message))

    # -- walking -----------------------------------------------------------

    def walk(self) -> list[tuple[str, Path]]:
        found: list[tuple[str, Path]] = []
        for dirpath, dirnames, filenames in os.walk(self.root):
            dirnames[:] = sorted(d for d in dirnames if not is_excluded_dir(d))
            for name in sorted(filenames):
                abs_path = Path(dirpath) / name
                if self.self_path is not None:
                    try:
                        if abs_path.resolve() == self.self_path:
                            continue  # the checker itself embeds the patterns
                    except OSError:
                        pass
                rel = abs_path.relative_to(self.root).as_posix()
                found.append((rel, abs_path))
        return found

    # -- tier classification -------------------------------------------------

    @staticmethod
    def tier(rel: str) -> str:
        ext = Path(rel).suffix.lower()
        name = Path(rel).name
        if ext in CODE_EXT or name in CODE_FILE_NAMES or name.startswith(".env"):
            return "code"
        if ext in DOC_EXT:
            return "doc"
        return "other"

    # -- main entry ----------------------------------------------------------

    def run(self) -> list[Violation]:
        self.violations = []
        self.files_scanned = 0
        self.files_skipped_binary = 0
        self.qml_files = []
        self.pragma_singletons = {}

        entries = self.walk()
        for rel, abs_path in entries:
            self.check_file_name(rel)
            text = self.read_text(abs_path)
            if text is None:
                self.files_skipped_binary += 1
                continue
            self.files_scanned += 1
            tier = self.tier(rel)
            self.check_content(rel, tier, text)
            if rel.endswith(".qml") and rel.startswith("qml/"):
                self.qml_files.append(rel)
                if re.search(r"^\s*pragma\s+Singleton\b", text, re.MULTILINE):
                    self.pragma_singletons[rel] = 1

        self.check_qml_registration(entries)
        self.check_packaging_images(entries)
        self.check_i18n_catalog(entries)
        if self.lupdate_check:
            self.check_lupdate_sync()
        self.violations.sort(key=lambda v: v.sort_key)
        return self.violations

    # -- helpers --------------------------------------------------------------

    @staticmethod
    def webengine_rejection_lines(rel: str, lines: list[str]) -> set[int]:
        block = WEBENGINE_REJECTION_BLOCKS.get(rel)
        if block is None:
            return set()
        accepted: set[int] = set()
        for index in range(len(lines) - len(block) + 1):
            candidate = tuple(line.strip() for line in lines[index:index + len(block)])
            if candidate == block:
                accepted.update(range(index + 1, index + len(block) + 1))
        return accepted

    @staticmethod
    def read_text(abs_path: Path) -> str | None:
        try:
            data = abs_path.read_bytes()
        except OSError:
            return None
        try:
            return data.decode("utf-8")
        except UnicodeDecodeError:
            return None  # binary media (video/images/fonts) - name rules only

    # -- file-name / path rules ----------------------------------------------

    @staticmethod
    def is_packaging_image(rel: str) -> bool:
        """True for the explicitly allowed packaging image exceptions.

        A packaging exception is either one named file or a *direct* child
        of a declared icon directory; nested paths are never covered.
        """
        if rel in PACKAGING_IMAGE_FILES:
            return True
        for directory in PACKAGING_IMAGE_DIRS:
            if rel.startswith(directory):
                return "/" not in rel[len(directory):]
        return False

    def check_file_name(self, rel: str) -> None:
        name = Path(rel).name
        ext = Path(rel).suffix.lower()

        if (any(name.lower().endswith(image_ext) for image_ext in IMAGE_FILE_EXT)
                and not rel.startswith(ALLOWED_IMAGE_ROOTS)
                and not self.is_packaging_image(rel)):
            self.add(
                rel, 0, "ASSET-STRAY-IMAGE",
                f"image '{name}' is outside the curated resources/ or "
                f"tests/visual/ roots",
            )
        if ext in BANNED_FILE_EXT:
            if not (ext == ".ts" and rel.startswith("i18n/")):
                self.add(
                    rel, 0, "WEB-ARTIFACT-FILE",
                    f"web bundle file '{name}' must not exist in the production "
                    f"tree (Qt Linguist catalogs under i18n/ are exempt)",
                )
        if name in BANNED_FILE_NAMES or name.startswith(BANNED_FILE_PREFIXES):
            self.add(
                rel, 0, "WEB-ARTIFACT-FILE",
                f"web tooling artifact '{name}' must not exist in the "
                f"production tree",
            )
        parts = rel.split("/")
        hit_segment = BANNED_PATH_SEGMENTS.intersection(parts)
        if hit_segment:
            self.add(
                rel, 0, "WEB-ARTIFACT-FILE",
                "path contains web bundle directory "
                f"'{sorted(hit_segment)[0]}'",
            )

        for token, kind in NET_FORBIDDEN_HOST:
            if token.lower() in rel.lower():
                self.add(rel, 0, "NET-FORBIDDEN-HOST",
                         f"file name carries {kind} reference '{token}'")
        for token, kind in NET_ANALYTICS:
            if token.lower() in rel.lower():
                self.add(rel, 0, "NET-ANALYTICS",
                         f"file name carries {kind} reference '{token}'")
        for pattern, kind in ID_DEPLOYMENT_UNIVERSAL:
            if re.search(pattern, rel, re.IGNORECASE if pattern == r"dpl_[A-Za-z0-9]{6,}" else 0):
                self.add(rel, 0, "ID-DEPLOYMENT",
                         f"file name carries source deployment id ({kind})")
        for chunk in ID_DEPLOYMENT_CAPTURED_CHUNKS:
            if chunk in rel:
                self.add(rel, 0, "ID-DEPLOYMENT",
                         f"file name carries captured Next.js build chunk hash "
                         f"'{chunk}'")

    # -- content rules ---------------------------------------------------------

    @staticmethod
    def strip_comments_for_animation(text: str) -> list[tuple[int, str]]:
        """Remove comments and string contents while preserving line numbers."""
        out: list[tuple[int, str]] = []
        in_block = False
        quote: str | None = None
        escaped = False
        for lineno, raw in enumerate(text.splitlines(), start=1):
            line = raw
            cleaned: list[str] = []
            i = 0
            n = len(line)
            while i < n:
                if in_block:
                    end = line.find("*/", i)
                    if end < 0:
                        i = n
                    else:
                        in_block = False
                        i = end + 2
                    continue
                if quote is not None:
                    char = line[i]
                    if escaped:
                        escaped = False
                    elif char == "\\":
                        escaped = True
                    elif char == quote:
                        quote = None
                    i += 1
                    continue
                if line.startswith("//", i):
                    break
                if line.startswith("/*", i):
                    in_block = True
                    i += 2
                    continue
                char = line[i]
                if char in ("\"", "'", "`"):
                    quote = char
                    i += 1
                    continue
                cleaned.append(char)
                i += 1
            if quote != "`":
                quote = None
                escaped = False
            out.append((lineno, "".join(cleaned)))
        return out

    @staticmethod
    def span_dedupe(matches: list[tuple[str, int, int, str]]) -> list[tuple[str, str]]:
        """One violation per token, skipping spans already covered."""
        chosen: list[tuple[str, str]] = []
        spans: list[tuple[int, int]] = []
        for rule, start, end, kind in sorted(
            matches, key=lambda m: (m[1], -(m[2] - m[1]), m[0], m[3])
        ):
            if any(start < e and end > s for s, e in spans):
                continue
            spans.append((start, end))
            chosen.append((rule, kind))
        return sorted(set(chosen))

    def check_content(self, rel: str, tier: str, text: str) -> None:
        if Path(rel).name == "CMakeLists.txt":
            for match in DECART_FETCH.finditer(text):
                body = match.group(1)
                tag = re.search(r"\bGIT_TAG\s+([^\s\)]+)", body)
                revision = tag.group(1).strip("\"'") if tag else ""
                if re.fullmatch(r"[0-9a-fA-F]{40}", revision) is None:
                    self.add(
                        rel, text.count("\n", 0, match.start()) + 1,
                        "DEPENDENCY-UNPINNED",
                        "Decart FetchContent must use an immutable full 40-character commit",
                    )

        lines = text.splitlines()
        webengine_rejection_lines = self.webengine_rejection_lines(rel, lines)
        for lineno, line in enumerate(lines, start=1):
            if not line.strip():
                continue

            if rel == ".env.example":
                template = ENV_TEMPLATE_API.match(line)
                if template:
                    value = template.group(1).strip().strip("\"'").strip()
                    if value:
                        self.add(
                            rel, lineno, "ENV-TEMPLATE-ORIGIN",
                            "OMEGAMORPH_API_URL must be blank in .env.example; "
                            "configure development or production origins in .env",
                        )

            # Universal rules: every tier.
            for token, kind in NET_FORBIDDEN_HOST:
                if token.lower() in line.lower():
                    self.add(
                        rel, lineno, "NET-FORBIDDEN-HOST",
                        f"{kind} reference '{token}' - production source must "
                        f"not reference the captured site or web CDNs "
                        f"(docs/ARCHITECTURE.md, target and constraints)",
                    )
            for token, kind in NET_ANALYTICS:
                if token.lower() in line.lower():
                    self.add(
                        rel, lineno, "NET-ANALYTICS",
                        f"{kind} reference '{token}' - analytics/telemetry is "
                        f"forbidden in the native target "
                        f"(docs/ARCHITECTURE.md, target and constraints)",
                    )
            for pattern, kind in ID_DEPLOYMENT_UNIVERSAL:
                flags = re.IGNORECASE if pattern == r"dpl_[A-Za-z0-9]{6,}" else 0
                m = re.search(pattern, line, flags)
                if m:
                    self.add(
                        rel, lineno, "ID-DEPLOYMENT",
                        f"source deployment id ({kind}) '{m.group(0)}' - "
                        f"captured-build identifiers must be removed",
                    )
            if tier == "code":
                for chunk in ID_DEPLOYMENT_CAPTURED_CHUNKS:
                    if chunk in line:
                        self.add(
                            rel, lineno, "ID-DEPLOYMENT",
                            f"captured Next.js build chunk hash '{chunk}' - "
                            f"captured-build identifiers must be removed",
                        )

            # Code-only rules.
            if tier == "code":
                matches = []
                for pattern, kind in WEB_BROWSER_RUNTIME:
                    for m in re.finditer(pattern, line, re.IGNORECASE):
                        if lineno not in webengine_rejection_lines:
                            matches.append(("WEB-BROWSER-RUNTIME", m.start(),
                                            m.end(), kind))
                if (WEBENGINE_LIBRARY_RE.search(line)
                        and WEBENGINE_COPY_VERB_RE.search(line)):
                    matches.append(("WEBENGINE-PACKAGED", 0, len(line),
                                    "Qt WebEngine library copied into a package"))
                for pattern, kind in WEB_HTML_ARTIFACT:
                    for m in re.finditer(pattern, line, re.IGNORECASE):
                        matches.append(("WEB-HTML-ARTIFACT", m.start(),
                                        m.end(), kind))
                for rule, kind in self.span_dedupe(matches):
                    self.add(
                        rel, lineno, rule,
                        f"browser/HTML/Next.js artifact: {kind} - the native "
                        f"target must not embed web runtime content",
                    )
                for m in NET_REMOTE_URL.finditer(line):
                    allowed_build_url = (
                        Path(rel).name == "CMakeLists.txt"
                        and m.group(0) in NATIVE_BUILD_URLS
                    )
                    reserved_test_url = (
                        rel.startswith("tests/")
                        and self.is_reserved_test_url(m.group(0))
                    )
                    allowed_metadata_url = (
                        (rel.endswith(".plist") and m.group(0) == APPLE_PLIST_DTD)
                        or (rel.endswith("AndroidManifest.xml")
                            and m.group(0) == ANDROID_XML_NAMESPACE)
                    )
                    if (not self.is_loopback_url(m.group(0))
                            and not allowed_build_url and not reserved_test_url
                            and not allowed_metadata_url):
                        self.add(
                            rel, lineno, "NET-REMOTE-URL",
                            f"remote URL '{m.group(0)}' hardcoded in native source "
                            f"- only the configured API origin may be remote "
                            f"(loopback test URLs are exempt)",
                        )
                    host = self.url_host(m.group(0))
                    if (host.startswith("cdn.") and not reserved_test_url
                            and not self.is_loopback_url(m.group(0))):
                        self.add(
                            rel, lineno, "NET-CDN-HOST",
                            f"web CDN host '{host}' - the native target must "
                            "not load assets from a CDN",
                        )

            # Secret rules (comments included: a secret in a comment leaks).
            self.check_secrets(rel, tier, lineno, line)

        # Motion directive on comment-stripped QML/C++.
        if Path(rel).suffix.lower() in ANIMATION_EXT:
            for lineno, cleaned in self.strip_comments_for_animation(text):
                for m in QML_ANIMATION_TOKENS.finditer(cleaned):
                    self.add(
                        rel, lineno, "QML-ANIMATION",
                        f"forbidden motion element '{m.group(0)}' - the project "
                        f"directive bans Behavior/*Animation/Transition/"
                        f"*Animator; state changes are instant bindings "
                        f"(docs/ARCHITECTURE.md, performance rules)",
                    )

    @staticmethod
    def is_loopback_url(url: str) -> bool:
        """True for a URL that points at the loopback interface.

        RFC 1122 reserves the whole 127.0.0.0/8 block for loopback, and the
        IPv6 loopback (::1) is the equivalent of 127.0.0.1.
        """
        rest = re.sub(r"^[a-z]+://", "", url, flags=re.IGNORECASE)
        authority = re.split(r"[/?#]", rest, maxsplit=1)[0]
        authority = authority.rsplit("@", 1)[-1].lower()
        if authority.startswith("["):
            end = authority.find("]")
            host = authority[1:end] if end > 0 else authority[1:]
        else:
            host = authority.split(":", 1)[0]
        if host in {"localhost", "::1", "0.0.0.0", "local", ""}:
            return True
        if host in LOOPBACK_HOSTS:
            return True
        match = re.fullmatch(r"127(?:\.\d{1,3}){3}", host)
        if match and all(int(part) <= 255 for part in host.split(".")[1:]):
            return True
        return False

    @staticmethod
    def url_host(url: str) -> str:
        rest = re.sub(r"^[a-z]+://", "", url, flags=re.IGNORECASE)
        authority = re.split(r"[/?#]", rest, maxsplit=1)[0]
        return authority.rsplit("@", 1)[-1].split(":", 1)[0].lower()

    @staticmethod
    def is_reserved_test_url(url: str) -> bool:
        """True for a host in a TLD reserved for documentation and testing.

        RFC 6761/2606 reserve ``.test``, ``.example``, ``.invalid`` and
        ``.localhost`` for testing: such a host can never resolve to a real
        service.  The trailing-dot (DNS root) spelling of such a host is
        reserved as well.
        """
        host = Checker.url_host(url)
        normalized = host.rstrip(".")
        return (host in {"example.com", "example.net", "example.org"}
                or normalized.endswith((".test", ".invalid", ".example",
                                        ".localhost")))

    # -- secrets ----------------------------------------------------------------

    def check_secrets(self, rel: str, tier: str, lineno: int, line: str) -> None:
        if SECRET_PEM.search(line):
            self.add(rel, lineno, "SECRET-PEM",
                     "private key block embedded in a production file")
        for pattern, kind in SECRET_TOKEN_FORMATS:
            m = pattern.search(line)
            if m:
                self.add(rel, lineno, "SECRET-TOKEN-FORMAT",
                         f"{kind} '{m.group(0)[:12]}...' - never commit "
                         f"credential literals")
        if SECRET_JWT.search(line):
            self.add(rel, lineno, "SECRET-JWT",
                     "JWT literal (three dot-separated base64url segments)")
        m = SECRET_BEARER.search(line)
        if m and not looks_like_placeholder(m.group(1)):
            self.add(rel, lineno, "SECRET-BEARER",
                     "literal bearer token in source")
        for m in SECRET_URL_CREDENTIALS.finditer(line):
            url = m.group(0)
            # A reserved documentation host is only a fixture in a test file;
            # in production even a reserved host must not carry credentials.
            reserved_host = rel.startswith("tests/") \
                and self.is_reserved_test_url(url)
            if reserved_host or self.is_loopback_url(url):
                continue
            self.add(rel, lineno, "SECRET-IN-URL",
                     "credentials embedded in a URL literal - never commit "
                     "user/password pairs")
        key = SECRET_ASSIGN_KEY.search(line)
        if key and not any(marker in line for marker in ENV_LOOKUP_MARKERS):
            rest = line[key.end():]
            if tier == "code":
                vm = SECRET_ASSIGN_QUOTED.search(rest)
            else:
                vm = SECRET_ASSIGN_QUOTED.search(rest) or \
                    SECRET_ASSIGN_BARE.match(rest.lstrip("\"'"))
            if vm:
                value = vm.group(1) if vm.lastindex else vm.group(0).strip("\"'")
                synthetic_fixture = rel.startswith("tests/") and any(
                    marker in value.lower() for marker in
                    ("synthetic", "test", "fake", "dummy", "sample",
                     "example", "placeholder"))
                # A symbolic constant (UPPER_SNAKE_CASE) in a test file is a
                # fixture label, not a credential: real keys are mixed case or
                # random.  Only the separated spelling qualifies, so a random
                # uppercase token without separators is still reported.
                symbolic_fixture = rel.startswith("tests/") and bool(
                    re.fullmatch(r"[A-Z][A-Z0-9]*(?:[-_][A-Z0-9]+)+", value))
                if (len(value) >= 16 and not looks_like_placeholder(value)
                        and not synthetic_fixture
                        and not symbolic_fixture):
                    self.add(
                        rel, lineno, "SECRET-ASSIGNMENT",
                        f"secret-shaped assignment '{key.group(1)}' with a "
                        f"literal value - load from settings/SecureStore "
                        f"instead",
                    )

    # -- QML registration and singleton metadata --------------------------------

    def check_qml_registration(self, entries: list[tuple[str, Path]]) -> None:
        cmake_rel = "CMakeLists.txt"
        cmake_text = None
        for rel, abs_path in entries:
            if rel == cmake_rel:
                cmake_text = self.read_text(abs_path)
                break

        if self.qml_files and cmake_text is None:
            self.add(
                cmake_rel, 0, "QML-UNREGISTERED",
                "qml/ contains QML files but CMakeLists.txt is missing - "
                "cannot verify qt_add_qml_module registration",
            )
            cmake = CmakeQmlInfo()
        else:
            cmake = parse_cmake_qml(cmake_text or "")
            resolve_singleton_regexes(cmake, self.qml_files)
            if self.qml_files and cmake.module_uri is None:
                self.add(
                    cmake_rel, 0, "QML-MODULE-URI",
                    "no qt_add_qml_module with URI OmegaMorph found in "
                    "CMakeLists.txt",
                )
            elif cmake.module_uri is not None and cmake.module_uri != "OmegaMorph":
                self.add(
                    cmake_rel, cmake.uri_line, "QML-MODULE-URI",
                    f"qt_add_qml_module URI is '{cmake.module_uri}', must be "
                    f"'OmegaMorph'",
                )

        qmldir_infos = self.parse_qmldirs(entries)
        if self.qml_files and not qmldir_infos:
            self.add(
                "qml/qmldir", 0, "QML-UNREGISTERED",
                "qml/ contains QML files but no source qmldir exists - create "
                "qml/qmldir and register every type",
            )
        else:
            for info in qmldir_infos:
                if info.module is not None and info.module != "OmegaMorph":
                    self.add(
                        info.rel, info.module_line, "QML-MODULE-URI",
                        f"qmldir declares module '{info.module}', must be "
                        f"'OmegaMorph'",
                    )

        # qmldir path -> entry (first one wins, deterministic parse order).
        qmldir_entry: dict[str, tuple[str, bool, str, int]] = {}
        for info in qmldir_infos:
            for entry in info.entries:
                qmldir_entry.setdefault(
                    entry.qml_rel, (entry.type_name, entry.is_singleton,
                                    info.rel, entry.line)
                )

        for rel in self.qml_files:
            base = Path(rel).stem
            registered_in_qmldir = rel in qmldir_entry
            if not registered_in_qmldir and rel != "qml/main.qml":
                hint = (f"add '{base} 1.0 {rel[len('qml/'):]}' to qml/qmldir"
                        if qmldir_infos
                        else "create qml/qmldir and add "
                             f"'{base} 1.0 {rel[len('qml/'):]}'")
                self.add(rel, 1, "QML-UNREGISTERED",
                         f"QML file not registered in any source qmldir - "
                         f"{hint}")
            if not cmake.covers(rel):
                self.add(
                    rel, 1, "QML-UNREGISTERED",
                    f"QML file not covered by qt_add_qml_module(QML_FILES) in "
                    f"CMakeLists.txt - list '{rel}' explicitly (or through the "
                    f"populated list variable)",
                )

        # Singleton metadata, forward direction (file -> metadata).
        cmake_singletons = cmake.singleton_files  # rel -> cmake line
        for rel in self.qml_files:
            if rel not in self.pragma_singletons:
                continue
            entry = qmldir_entry.get(rel)
            if entry is None or not entry[1]:
                self.add(
                    rel, 1, "QML-SINGLETON",
                    "file has 'pragma Singleton' but no 'singleton' qmldir "
                    f"entry - add 'singleton {Path(rel).stem} 1.0 "
                    f"{rel[len('qml/'):]}' to qml/qmldir",
                )
            if rel not in cmake_singletons:
                self.add(
                    rel, 1, "QML-SINGLETON",
                    "file has 'pragma Singleton' but CMakeLists.txt never sets "
                    f"QT_QML_SINGLETON_TYPE TRUE for it - add "
                    f"'set_source_files_properties({rel} PROPERTIES "
                    f"QT_QML_SINGLETON_TYPE TRUE)'",
                )
        # Reverse direction (metadata -> file).
        for rel, (type_name, is_singleton, qmldir_rel, line) in sorted(
            qmldir_entry.items()
        ):
            if ".." in Path(rel).parts:
                self.add(
                    qmldir_rel, line, "QML-QMLDIR-PATH",
                    f"qmldir entry '{type_name}' points outside the qml/ tree "
                    f"('{rel}')",
                )
                continue
            if rel not in self.qml_files:
                self.add(
                    qmldir_rel, line, "QML-QMLDIR-MISSING",
                    f"qmldir entry '{type_name}' points at '{rel}' which does "
                    "not exist under qml/",
                )
                continue
            if is_singleton and rel not in self.pragma_singletons:
                target = rel if rel in self.qml_files else f"'{rel}' (missing)"
                self.add(
                    qmldir_rel, line, "QML-SINGLETON",
                    f"qmldir declares singleton '{type_name}' for {target} "
                    f"which has no 'pragma Singleton'",
                )
        for rel, line in sorted(cmake_singletons.items()):
            if rel not in self.pragma_singletons:
                if rel in self.qml_files:
                    self.add(
                        "CMakeLists.txt", line, "QML-SINGLETON",
                        f"QT_QML_SINGLETON_TYPE TRUE is set for '{rel}' but the "
                        f"file has no 'pragma Singleton'",
                    )
                else:
                    self.add(
                        "CMakeLists.txt", line, "QML-SINGLETON",
                        f"QT_QML_SINGLETON_TYPE TRUE is set for '{rel}' which "
                        f"does not exist under qml/",
                    )

    # -- packaging image exceptions --------------------------------------------

    def check_packaging_images(self, entries: list[tuple[str, Path]]) -> None:
        """Packaging image exceptions must stay explicit and honest.

        * a declared exception must still match a file (no stale allowlist);
        * a platform icon directory must match its committed catalog: every
          declared file exists and no undeclared image is committed.
        """
        present = {rel for rel, _ in entries}
        for rel in sorted(PACKAGING_IMAGE_FILES):
            if rel not in present:
                self.add(rel, 0, "ASSET-EXCEPTION-STALE",
                         "packaging image exception no longer matches a file; "
                         "remove the stale exception")
        for directory in sorted(PACKAGING_IMAGE_DIRS):
            prefix = directory
            catalog_name = PACKAGING_IMAGE_CATALOGS.get(directory)
            if catalog_name is None:
                continue
            catalog_rel = prefix + catalog_name
            catalog_path = self.root / catalog_rel
            if not catalog_path.is_file():
                self.add(catalog_rel, 0, "ASSET-PACKAGING-CATALOG",
                         "packaging icon catalog is missing")
                continue
            try:
                catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError) as error:
                self.add(catalog_rel, 0, "ASSET-PACKAGING-CATALOG",
                         f"packaging icon catalog is unreadable: {error}")
                continue
            declared: set[str] = set()
            entries_json = catalog.get("images") if isinstance(catalog, dict) \
                else None
            for item in entries_json or []:
                if not isinstance(item, dict):
                    continue
                filename = item.get("filename")
                if isinstance(filename, str) and filename:
                    declared.add(prefix + filename)
            for rel in sorted(declared):
                if rel not in present:
                    self.add(rel, 0, "ASSET-PACKAGING-CATALOG",
                             "packaging icon declared by the catalog is "
                             "missing")
            committed = sorted(
                rel for rel in present
                if rel.startswith(prefix)
                and "/" not in rel[len(prefix):]
                and Path(rel).suffix.lower() in IMAGE_FILE_EXT)
            for rel in committed:
                if rel not in declared:
                    self.add(rel, 0, "ASSET-PACKAGING-CATALOG",
                             "packaging image is not declared by the icon "
                             "catalog")

    # -- translation catalog stability -----------------------------------------

    def check_i18n_catalog(self, entries: list[tuple[str, Path]]) -> None:
        """Translation catalogs must stay stable and in sync with the tree."""
        line_counts: dict[Path, int] = {}
        for rel, abs_path in entries:
            if not rel.startswith("i18n/") or not rel.endswith(".ts"):
                continue
            try:
                tree = ET.parse(abs_path)
            except ET.ParseError as error:
                self.add(rel, 0, "I18N-CATALOG",
                         f"translation catalog is not well-formed XML: {error}")
                continue
            except OSError as error:
                self.add(rel, 0, "I18N-CATALOG",
                         f"translation catalog is unreadable: {error}")
                continue
            root = tree.getroot()
            if root.tag != "TS":
                self.add(rel, 0, "I18N-CATALOG",
                         f"translation catalog root must be <TS>, found "
                         f"<{root.tag}>")
                continue
            for attribute in ("version", "language"):
                if not root.get(attribute):
                    self.add(rel, 0, "I18N-CATALOG",
                             f"translation catalog is missing the "
                             f"'{attribute}' attribute")
            contexts = root.findall("context")
            if not contexts:
                self.add(rel, 0, "I18N-CATALOG",
                         "translation catalog declares no context")
            messages_total = 0
            for context in contexts:
                context_name = (context.findtext("name") or "").strip()
                if not context_name:
                    self.add(rel, 0, "I18N-CATALOG",
                             "translation catalog context has no name")
                seen: dict[str, int] = {}
                for message in context.findall("message"):
                    messages_total += 1
                    source = message.find("source")
                    source_text = (source.text or "") if source is not None \
                        else ""
                    if not source_text.strip():
                        self.add(rel, 0, "I18N-CATALOG",
                                 f"translation catalog message in context "
                                 f"'{context_name}' has no source text")
                    else:
                        seen[source_text] = seen.get(source_text, 0) + 1
                    translations = message.findall("translation")
                    if not translations:
                        self.add(rel, 0, "I18N-CATALOG",
                                 f"translation catalog message "
                                 f"'{source_text[:40]}' has no translation "
                                 "element")
                    for translation in translations:
                        if translation.get("type") == "vanished":
                            self.add(rel, 0, "I18N-CATALOG",
                                     f"translation catalog message "
                                     f"'{source_text[:40]}' is marked vanished "
                                     "(stale source text)")
                    for location in message.findall("location"):
                        filename = location.get("filename")
                        line = location.get("line")
                        if not filename:
                            continue
                        try:
                            resolved = (abs_path.parent / filename).resolve()
                        except OSError:
                            continue
                        if not str(resolved).startswith(str(self.root)):
                            self.add(rel, 0, "I18N-CATALOG",
                                     f"translation catalog location "
                                     f"'{filename}' escapes the app tree")
                            continue
                        if not resolved.is_file():
                            self.add(rel, 0, "I18N-CATALOG",
                                     f"translation catalog location "
                                     f"'{filename}' no longer exists")
                            continue
                        if not line or not line.isdigit():
                            continue
                        if resolved not in line_counts:
                            try:
                                with resolved.open("rb") as handle:
                                    line_counts[resolved] = sum(
                                        1 for _ in handle)
                            except OSError:
                                line_counts[resolved] = 0
                        if int(line) > line_counts[resolved]:
                            self.add(rel, 0, "I18N-CATALOG",
                                     f"translation catalog location "
                                     f"'{filename}:{line}' is past the end of "
                                     "the file")
                for source_text, count in sorted(seen.items()):
                    if count > 1:
                        self.add(rel, 0, "I18N-CATALOG",
                                 f"translation catalog context "
                                 f"'{context_name}' declares source "
                                 f"'{source_text[:40]}' {count} times")
            if messages_total == 0:
                self.add(rel, 0, "I18N-CATALOG",
                         "translation catalog declares no message")

    # -- translation catalog sync (lupdate) ------------------------------------

    def check_lupdate_sync(self) -> None:
        """The catalog must be in sync with the translatable sources.

        This reproduces the project workflow "run lupdate twice; the second
        run must report zero new source texts" *without* touching the
        committed catalog: the catalog is copied into a scratch tree, the
        production ``qml``/``src`` directories are linked into it and lupdate
        runs against the copy only.

        The committed catalog has to report zero new source texts already on
        the first run (otherwise it is out of sync with the tree) and the
        second run must stay at zero, which proves the workflow converges.
        """
        catalog_dir = self.root / "i18n"
        if not catalog_dir.is_dir():
            return
        catalogs = sorted(catalog_dir.glob("*.ts"))
        if not catalogs:
            return
        lupdate = find_lupdate()
        if lupdate is None:
            self.notes.append(
                "no Qt 6 lupdate was found: the translation catalog sync "
                "(zero new source texts) could not be verified")
            return
        for catalog in catalogs:
            rel = catalog.relative_to(self.root).as_posix()
            scratch = Path(tempfile.mkdtemp(prefix="omegamorph-lupdate-"))
            try:
                (scratch / "i18n").mkdir()
                shutil.copyfile(catalog, scratch / "i18n" / catalog.name)
                for directory in LUPDATE_SOURCE_DIRS:
                    source = self.root / directory
                    if not source.is_dir():
                        continue
                    try:
                        os.symlink(source, scratch / directory)
                    except OSError as error:
                        self.add(rel, 0, "I18N-LUPDATE-FAILED",
                                 f"cannot link the {directory}/ sources into "
                                 f"the scratch tree: {error}")
                        break
                else:
                    self._run_lupdate_pair(rel, catalog, scratch, lupdate)
            finally:
                shutil.rmtree(scratch, ignore_errors=True)

    def _run_lupdate_pair(self, rel: str, catalog: Path, scratch: Path,
                          lupdate: str) -> None:
        command = [lupdate, *LUPDATE_SOURCE_DIRS, "-ts",
                   f"i18n/{catalog.name}", "-no-obsolete"]
        outputs: list[str] = []
        for attempt in (1, 2):
            try:
                result = subprocess.run(command, cwd=str(scratch),
                                        capture_output=True, text=True,
                                        timeout=900)
            except (OSError, subprocess.SubprocessError) as error:
                self.add(rel, 0, "I18N-LUPDATE-FAILED",
                         f"lupdate run {attempt} failed: {error}")
                return
            if result.returncode != 0:
                self.add(rel, 0, "I18N-LUPDATE-FAILED",
                         f"lupdate run {attempt} exited with "
                         f"{result.returncode}: "
                         f"{result.stderr.strip()[:200]}")
                return
            output = result.stdout + result.stderr
            outputs.append(output)
            new_count = parse_lupdate_new_count(output)
            if new_count is None:
                self.add(rel, 0, "I18N-LUPDATE-FAILED",
                         f"lupdate run {attempt} output could not be parsed: "
                         f"{output.strip()[:200]}")
                return
            if new_count > 0:
                self.add(rel, 0, "I18N-LUPDATE-NEW",
                         f"lupdate run {attempt} reports {new_count} new "
                         "source text(s): the committed translation catalog "
                         "is out of sync with the sources")
        updated = scratch / "i18n" / catalog.name
        original_pairs = catalog_source_pairs(catalog)
        updated_pairs = catalog_source_pairs(updated)
        added = sorted(updated_pairs - original_pairs)
        removed = sorted(original_pairs - updated_pairs)
        if added:
            self.add(rel, 0, "I18N-LUPDATE-NEW",
                     "lupdate found source text(s) that the committed catalog "
                     f"does not contain: {', '.join(repr(p) for p in added[:3])}"
                     + (" ..." if len(added) > 3 else ""))
        if removed:
            self.add(rel, 0, "I18N-LUPDATE-REMOVED",
                     "lupdate dropped source text(s) that the committed "
                     "catalog still contains: "
                     f"{', '.join(repr(p) for p in removed[:3])}"
                     + (" ..." if len(removed) > 3 else ""))
        if catalog_locations(catalog) != catalog_locations(updated):
            self.notes.append(
                f"{rel}: lupdate reports the source texts of the committed "
                "catalog, but the recorded source locations differ from the "
                "current sources (the central catalog sync refreshes the line "
                "numbers)")

    # -- qmldir parsing -----------------------------------------------------------

    def parse_qmldirs(self, entries: list[tuple[str, Path]]) -> list["QmldirInfo"]:
        infos: list[QmldirInfo] = []
        for rel, abs_path in entries:
            if Path(rel).name != "qmldir" or not rel.startswith("qml/"):
                continue
            text = self.read_text(abs_path)
            if text is None:
                continue
            info = QmldirInfo(rel=rel)
            base_dir = Path(rel).parent  # 'qml' or 'qml/...'
            for lineno, raw in enumerate(text.splitlines(), start=1):
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                tokens = line.split()
                if tokens[0] == "module" and len(tokens) >= 2:
                    info.module = tokens[1]
                    info.module_line = lineno
                    continue
                is_singleton = tokens[0] == "singleton"
                if is_singleton:
                    tokens = tokens[1:]
                if len(tokens) < 2:
                    continue
                type_name = tokens[0]
                # optional version between name and path
                path_tok = tokens[-1]
                if re.fullmatch(r"\d+\.\d+", tokens[1]) and len(tokens) >= 3:
                    path_tok = tokens[-1]
                qml_rel = (base_dir / path_tok).as_posix()
                info.entries.append(
                    QmldirEntry(type_name=type_name, is_singleton=is_singleton,
                                qml_rel=qml_rel, line=lineno)
                )
            infos.append(info)
        return infos


@dataclass
class QmldirEntry:
    type_name: str
    is_singleton: bool
    qml_rel: str
    line: int


@dataclass
class QmldirInfo:
    rel: str
    module: str | None = None
    module_line: int = 0
    entries: list[QmldirEntry] = None  # type: ignore[assignment]

    def __post_init__(self) -> None:
        if self.entries is None:
            self.entries = []


# --------------------------------------------------------------------------
# CMake parsing (qt_add_qml_module coverage + singleton properties)
# --------------------------------------------------------------------------


def strip_cmake_comments(text: str) -> str:
    """Blank out # comments (outside quoted strings) preserving line layout."""
    out: list[str] = []
    for line in text.splitlines(keepends=True):
        chars: list[str] = []
        in_string = False
        i = 0
        while i < len(line):
            ch = line[i]
            if in_string:
                if ch == "\\" and i + 1 < len(line):
                    chars.append(line[i:i + 2])
                    i += 2
                    continue
                if ch == '"':
                    in_string = False
            elif ch == '"':
                in_string = True
            elif ch == "#":
                chars.append("\n" if ch == "\n" else " ")
                i += 1
                while i < len(line) and line[i] != "\n":
                    chars.append(" ")
                    i += 1
                continue
            chars.append(ch)
            i += 1
        out.append("".join(chars))
    return "".join(out)


def cmake_call_span(text: str, keyword: str, start: int = 0) -> tuple[int, int] | None:
    """Return (open_paren_index, close_paren_index) of a balanced call."""
    m = re.compile(keyword + r"\s*\(").search(text, start)
    if not m:
        return None
    depth = 0
    in_string = False
    i = m.end() - 1
    while i < len(text):
        ch = text[i]
        if in_string:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_string = False
        elif ch == '"':
            in_string = True
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return m.end() - 1, i
        i += 1
    return m.end() - 1, len(text) - 1


def cmake_tokens(args_text: str) -> list[str]:
    return re.findall(r'"[^"]*"|\S+', args_text)


def unquote(tok: str) -> str:
    return tok[1:-1] if len(tok) >= 2 and tok.startswith('"') and tok.endswith('"') else tok


def normalize_cmake_path(tok: str) -> str:
    p = unquote(tok).strip()
    for var in ("${CMAKE_CURRENT_SOURCE_DIR}", "${CMAKE_CURRENT_LIST_DIR}",
                "${PROJECT_SOURCE_DIR}", "${CMAKE_SOURCE_DIR}"):
        p = p.replace(var + "/", "").replace(var, "")
    return p.lstrip("./").rstrip()


class CmakeQmlInfo:
    def __init__(self) -> None:
        self.module_uri: str | None = None
        self.uri_line: int = 0
        self._literals: set[str] = set()
        self._globs: list[tuple[bool, list[str]]] = []
        self.singleton_files: dict[str, int] = {}

    def covers(self, rel: str) -> bool:
        if rel in self._literals:
            return True
        for recurse, patterns in self._globs:
            for pattern in patterns:
                if cmake_glob_matches(pattern, rel, recurse):
                    return True
        return False


def cmake_glob_matches(pattern: str, rel: str, recurse: bool) -> bool:
    pattern = pattern.lstrip("/")
    if recurse:
        star = pattern.find("*")
        if star < 0:
            return pattern == rel
        prefix, suffix = pattern[:star], pattern[star + 1:]
        if "*" in suffix:
            rx = re.escape(pattern).replace(r"\*", ".*")
            return re.fullmatch(rx, rel) is not None
        return (rel.startswith(prefix) and rel.endswith(suffix)
                and len(rel) >= len(prefix) + len(suffix))
    rx = re.escape(pattern).replace(r"\*", "[^/]*").replace(r"\?", "[^/]")
    return re.fullmatch(rx, rel) is not None


def parse_cmake_qml(text: str) -> CmakeQmlInfo:
    info = CmakeQmlInfo()
    if not text:
        return info
    pending: list[tuple[int, list[str]]] = []
    clean = strip_cmake_comments(text)
    line_starts = [0]
    for line in clean.splitlines(keepends=True):
        line_starts.append(line_starts[-1] + len(line))

    def line_of(index: int) -> int:
        lo, hi = 0, len(line_starts) - 1
        while lo < hi:
            mid = (lo + hi) // 2
            if line_starts[mid + 1] <= index:
                lo = mid + 1
            else:
                hi = mid
        return lo + 1

    # Variables: set(VAR ...), list(APPEND VAR ...), file(GLOB[_RECURSE] VAR ...).
    set_vars: dict[str, list[str]] = {}
    list_appends: dict[str, list[str]] = {}
    glob_defs: dict[str, tuple[bool, list[str]]] = {}
    for m in re.finditer(r"\bset\s*\(", clean):
        span = cmake_call_span(clean, r"set", m.start())
        if not span:
            continue
        args = cmake_tokens(clean[span[0] + 1:span[1]])
        if args and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", args[0]):
            set_vars.setdefault(args[0], []).extend(unquote(a) for a in args[1:])
    for m in re.finditer(r"\blist\s*\(\s*APPEND\s+([A-Za-z_][A-Za-z0-9_]*)", clean):
        span = cmake_call_span(clean, r"list", m.start())
        if not span:
            continue
        args = cmake_tokens(clean[span[0] + 1:span[1]])
        if len(args) >= 2 and args[0] == "APPEND":
            list_appends.setdefault(args[1], []).extend(
                unquote(a) for a in args[2:]
            )
    for m in re.finditer(r"\bfile\s*\(\s*GLOB(_RECURSE)?", clean):
        recurse = m.group(1) is not None
        span = cmake_call_span(clean, r"file", m.start())
        if not span:
            continue
        args = cmake_tokens(clean[span[0] + 1:span[1]])
        # skip GLOB keyword and option keywords, first non-keyword is the var
        opts = {"RELATIVE", "CONFIGURE_DEPENDS", "FOLLOW_SYMLINKS", "LIST_DIRECTORIES"}
        rest = [a for a in args[1:] if unquote(a) not in opts]
        if rest:
            var = unquote(rest[0])
            patterns = [normalize_cmake_path(a) for a in rest[1:]]
            glob_defs[var] = (recurse, patterns)
        # RELATIVE base is the source dir in this project; patterns were
        # normalized against it, so the relative base needs no extra handling.

    # qt_add_qml_module
    pos = 0
    while True:
        span = cmake_call_span(clean, r"qt_add_qml_module", pos)
        if not span:
            break
        pos = span[1]
        args = cmake_tokens(clean[span[0] + 1:span[1]])
        for idx, tok in enumerate(args):
            name = unquote(tok)
            if name == "URI" and idx + 1 < len(args):
                info.module_uri = unquote(args[idx + 1])
                info.uri_line = line_of(span[0])
            if name == "QML_FILES":
                for entry in args[idx + 1:]:
                    entry_name = unquote(entry)
                    if re.fullmatch(r"[A-Z][A-Z0-9_]*", entry_name):
                        break  # next keyword: QML_FILES section ended
                    if entry_name.startswith("${") and entry_name.endswith("}"):
                        var = entry_name[2:-1]
                        for item in set_vars.get(var, []) + \
                                list_appends.get(var, []):
                            item_name = normalize_cmake_path(item)
                            if item_name.endswith(".qml"):
                                info._literals.add(item_name)
                        if var in glob_defs:
                            recurse, patterns = glob_defs[var]
                            info._globs.append((recurse, patterns))
                    else:
                        norm = normalize_cmake_path(entry)
                        if norm.endswith(".qml"):
                            info._literals.add(norm)

    # set_source_files_properties(... PROPERTIES ... QT_QML_SINGLETON_TYPE TRUE)
    clean_lines = clean.splitlines()
    for m in re.finditer(r"\bset_source_files_properties\s*\(", clean):
        span = cmake_call_span(clean, r"set_source_files_properties", m.start())
        if not span:
            continue
        call_text = clean[span[0] + 1:span[1]]
        line_no = line_of(span[0])
        args = cmake_tokens(call_text)
        try:
            prop_idx = args.index("PROPERTIES")
        except ValueError:
            continue
        props = [unquote(a) for a in args[prop_idx + 1:]]
        sets_singleton = False
        for pidx, pname in enumerate(props):
            if pname == "QT_QML_SINGLETON_TYPE" and \
                    pidx + 1 < len(props) and props[pidx + 1].upper() == "TRUE":
                sets_singleton = True
        if not sets_singleton:
            continue
        file_args = [normalize_cmake_path(a) for a in args[:prop_idx]]
        literal_hit = False
        for f in file_args:
            if f.endswith(".qml"):
                info.singleton_files[f] = line_no
                literal_hit = True
        if literal_hit and not any("${" in a for a in args[:prop_idx]):
            continue
        # Variable file arguments: look back for foreach(MATCHES "regex")
        # guards that enumerate the files (glob+foreach style registration).
        window = "\n".join(clean_lines[max(0, line_no - 41):line_no - 1])
        regexes = [
            unescape_cmake_string(rm.group(1))
            for rm in re.finditer(r'MATCHES\s+"((?:[^"\\]|\\.)*)"', window)
        ]
        if regexes:
            pending.append((line_no, regexes))
    info._pending_singleton_regexes = pending
    return info


def unescape_cmake_string(s: str) -> str:
    out: list[str] = []
    i = 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            out.append(s[i + 1])
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def resolve_singleton_regexes(info: CmakeQmlInfo, qml_files: list[str]) -> None:
    """Evaluate foreach MATCHES regex windows against the actual qml files."""
    for line_no, regexes in getattr(info, "_pending_singleton_regexes", []):
        for qml_rel in qml_files:
            for rx in regexes:
                try:
                    if re.fullmatch(rx, qml_rel):
                        info.singleton_files.setdefault(qml_rel, line_no)
                        break
                except re.error:
                    continue


# --------------------------------------------------------------------------
# Selftest (synthetic fixtures; deterministic)
# --------------------------------------------------------------------------

SELFTEST_CMAKE = """\
cmake_minimum_required(VERSION 3.29)
project(OmegaMorph CXX)
set(CMAKE_CXX_STANDARD 23)
qt_add_executable(OmegaMorph src/main.cpp)
set(OMEGA_QML
    qml/main.qml
    qml/pages/HomePage.qml
    qml/theme/Colors.qml
    qml/theme/Ghost.qml
)
set_source_files_properties(qml/theme/Colors.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)
qt_add_qml_module(OmegaMorph
    URI OmegaMorph
    VERSION 1.0
    QML_FILES ${OMEGA_QML}
)
FetchContent_Declare(decart
    GIT_REPOSITORY https://github.com/DecartAI/decart-cpp.git
    GIT_TAG v0.3.3
)
"""

SELFTEST_CASES = [
    # (relpath, content)
    (".env.example", "OMEGAMORPH_API_URL=http://127.0.0.1:3874\n"),
    (".webp", "synthetic stray image\n"),
    ("src/stray.png", "synthetic stray image\n"),
    ("resources/presets/allowed.webp", "synthetic curated image\n"),
    ("tests/visual/allowed.png", "synthetic visual fixture\n"),
    ("packaging/linux/omegamorph.svg", "synthetic packaging icon\n"),
    ("packaging/openbsd/omegamorph.svg", "synthetic packaging icon\n"),
    ("packaging/stray.png", "synthetic stray packaging image\n"),
    ("packaging/ios/Assets.xcassets/AppIcon.appiconset/Contents.json",
     '{"images": [{"filename": "AppIcon-demo.png"}]}\n'),
    ("packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-demo.png",
     "synthetic declared icon\n"),
    ("packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-extra.png",
     "synthetic undeclared icon\n"),
    ("packaging/Info.plist",
     "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
     "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\"> "
     "<!-- https://attacker.example.invalid/payload -->\n"),
    ("packaging/android/AndroidManifest.xml",
     "<manifest xmlns:android=\"http://schemas.android.com/apk/res/android\" />\n"),
    ("packaging/linux/package.sh",
     "if compgen -G \"$PACKAGE_ROOT/lib/libQt6WebEngine*.so*\" >/dev/null || "
     "[[ -d \"$PACKAGE_ROOT/qml/QtWebEngine\" ]]; then\n"
     "  cp evil \"$PACKAGE_ROOT/lib/libQt6WebEngine.so\"\n"
     "  fail \"Qt WebEngine must not be included in OmegaMorph packages\"\nfi\n"),
    ("packaging/linux/validate-runtime.sh",
     "if compgen -G \"$ROOT/lib/libQt6WebEngine*.so*\" >/dev/null || "
     "[[ -d \"$ROOT/qml/QtWebEngine\" ]]; then\n"
     "  fail \"Qt WebEngine is not an OmegaMorph runtime dependency and must not be packaged\"\nfi\n"),
    ("src/browser.cpp", "#include <QtWebEngine>\n"),
    ("src/webkit_runtime.cpp", "const char *engine = \"webkit\";\n"),
    ("src/dom_api.cpp",
     "const char *html = \"window.localStorage.getItem('token')\";\n"),
    ("src/motion.cpp", "Animation { NumberAnimation {} }\n"),
    ("src/netlify_host.cpp",
     "const char *host = \"https://my-app.netlify.app/index.html\";\n"),
    ("src/cdn_asset.cpp",
     "const char *asset = \"https://cdn.vendor.example/app.js\";\n"),
    ("src/credentials.cpp",
     "const char *url = \"https://admin:hunter2@app.internal.example/api\";\n"),
    ("src/keys.cpp",
     "const char *key = \"sk_" + "live_abcdefghijklmnopqrstuvwx\";\n"),
    ("src/pgp_key.cpp", "-----BEGIN PGP PRIVATE KEY BLOCK-----\n"),
    ("src/demo.cpp", "// demo source used by the translation catalog\n"),
    ("qml/main.qml",
     "import QtQuick\nimport OmegaMorph\nApplicationWindow {\n"
     "    visible: true\n"
     "    property string label: qsTr(\"Preferred Overage Behavior\")\n"
     "}\n"),
    ("qml/pages/HomePage.qml",
     "// SequentialAnimation is banned (comment must not flag)\n"
     "import QtQuick\nRectangle {\n"
     "    boundsBehavior: Flickable.StopAtBounds\n"
     "    Behavior on x { NumberAnimation {} }\n"
     "}\n"),
    ("qml/pages/Extra.qml", "import QtQuick\nRectangle {}\n"),
    ("qml/theme/Colors.qml",
     "pragma Singleton\nimport QtQuick\nQtObject { property color bg: \"#111111\" }\n"),
    ("qml/theme/Ghost.qml",
     "import QtQuick\nQtObject { property int ghost: 1 }\n"),
    ("qml/legacy.js", "export default 1;\n"),
    ("src/lib.cpp",
     "#include <QString>\n"
     "static const char* kHtml = \"<!DOCTYPE html>\";\n"
     "static const char* kUrl = \"https://platform.decart.ai/api\";\n"
     "static const char* kAuth = "
     "\"Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJlXw\";\n"),
    ("src/livekit_native.cpp",
     "#include <livekit/livekit.h>\nclass DecartLiveKitSession {};\n"),
    ("tests/reserved.cpp",
     "const char* url = \"https://user:pass@example.com/api\";\n"
     "const char* token = \"synthetic-access-token\";\n"),
    ("docs/note.md",
     "Historical note: the capture used dpl_2GBsLDQQT2tGCY2pgnEsx7zj6iLY and a\n"
     "posthog endpoint. Contact: platform.decart.ai. password: supersecretvalue123\n"
     "Next.js chunk 1ap79k2b2upt6.js is described in ANALYSIS.md (docs tier: ok).\n"),
    ("i18n/omegamorph_en.ts",
     "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
     "<!DOCTYPE TS>\n"
     "<TS version=\"2.1\" language=\"en_US\">\n"
     "<context>\n"
     "    <name>Demo</name>\n"
     "    <message>\n"
     "        <source>Hello</source>\n"
     "        <translation type=\"unfinished\"></translation>\n"
     "        <location filename=\"../src/demo.cpp\" line=\"1\"/>\n"
     "    </message>\n"
     "</context>\n"
     "</TS>\n"),
    ("i18n/omegamorph_broken.ts",
     "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
     "<TS version=\"2.1\" language=\"en_US\">\n"
     "<context>\n"
     "    <name>Broken</name>\n"
     "    <message>\n"
     "        <source>Vanished</source>\n"
     "        <translation type=\"vanished\"></translation>\n"
     "        <location filename=\"../src/missing.cpp\" line=\"3\"/>\n"
     "    </message>\n"
     "    <message>\n"
     "        <source>Duplicate</source>\n"
     "        <translation type=\"unfinished\"></translation>\n"
     "    </message>\n"
     "    <message>\n"
     "        <source>Duplicate</source>\n"
     "        <translation type=\"unfinished\"></translation>\n"
     "    </message>\n"
     "</context>\n"
     "</TS>\n"),
    ("resources/fonts/Neutral.woff2", "binary-goes-here"),
]

SELFTEST_QMLDIR = """\
module OmegaMorph
singleton Colors 1.0 theme/Colors.qml
singleton Ghost 1.0 theme/Ghost.qml
Pages 1.0 pages/HomePage.qml
Missing 1.0 theme/Missing.qml
"""

SELFTEST_EXPECTED = {
    ("CMakeLists.txt", "DEPENDENCY-UNPINNED"),
    (".env.example", "ENV-TEMPLATE-ORIGIN"),
    (".webp", "ASSET-STRAY-IMAGE"),
    ("src/stray.png", "ASSET-STRAY-IMAGE"),
    ("packaging/stray.png", "ASSET-STRAY-IMAGE"),
    ("packaging/Info.plist", "NET-REMOTE-URL"),
    ("packaging/linux/package.sh", "WEB-BROWSER-RUNTIME"),
    ("packaging/linux/package.sh", "WEBENGINE-PACKAGED"),
    ("src/browser.cpp", "WEB-BROWSER-RUNTIME"),
    ("src/webkit_runtime.cpp", "WEB-BROWSER-RUNTIME"),
    ("src/dom_api.cpp", "WEB-HTML-ARTIFACT"),
    ("src/motion.cpp", "QML-ANIMATION"),
    ("src/netlify_host.cpp", "NET-FORBIDDEN-HOST"),
    ("src/netlify_host.cpp", "NET-REMOTE-URL"),
    ("src/cdn_asset.cpp", "NET-CDN-HOST"),
    ("src/cdn_asset.cpp", "NET-REMOTE-URL"),
    ("src/credentials.cpp", "SECRET-IN-URL"),
    ("src/credentials.cpp", "NET-REMOTE-URL"),
    ("src/keys.cpp", "SECRET-TOKEN-FORMAT"),
    ("src/pgp_key.cpp", "SECRET-PEM"),
    ("qml/pages/HomePage.qml", "QML-ANIMATION"),
    ("qml/pages/Extra.qml", "QML-UNREGISTERED"),
    ("qml/legacy.js", "WEB-ARTIFACT-FILE"),
    ("src/lib.cpp", "WEB-HTML-ARTIFACT"),
    ("src/lib.cpp", "NET-FORBIDDEN-HOST"),
    ("src/lib.cpp", "NET-REMOTE-URL"),
    ("src/lib.cpp", "SECRET-BEARER"),
    ("src/lib.cpp", "SECRET-JWT"),
    ("docs/note.md", "ID-DEPLOYMENT"),
    ("docs/note.md", "NET-ANALYTICS"),
    ("docs/note.md", "NET-FORBIDDEN-HOST"),
    ("docs/note.md", "SECRET-ASSIGNMENT"),
    ("qml/qmldir", "QML-SINGLETON"),
    ("qml/qmldir", "QML-QMLDIR-MISSING"),
    ("packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-extra.png",
     "ASSET-PACKAGING-CATALOG"),
    ("i18n/omegamorph_broken.ts", "I18N-CATALOG"),
}


def run_selftest() -> int:
    failures: list[str] = []
    tmp = Path(tempfile.mkdtemp(prefix="omegamorph-hygiene-selftest-"))
    try:
        (tmp / "src").mkdir()
        (tmp / "qml" / "pages").mkdir(parents=True)
        (tmp / "qml" / "theme").mkdir()
        (tmp / "docs").mkdir()
        (tmp / "i18n").mkdir()
        (tmp / "resources" / "fonts").mkdir(parents=True)
        (tmp / "CMakeLists.txt").write_text(SELFTEST_CMAKE, encoding="utf-8")
        (tmp / "qml" / "qmldir").write_text(SELFTEST_QMLDIR, encoding="utf-8")
        for rel, content in SELFTEST_CASES:
            target = tmp / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")

        checker = Checker(root=tmp, self_path=Path(__file__), lupdate_check=False)
        violations = checker.run()
        got = {(v.path, v.rule) for v in violations}

        for expected in sorted(SELFTEST_EXPECTED):
            if expected not in got:
                failures.append(f"expected violation missing: {expected}")
        for unexpected in sorted(got - SELFTEST_EXPECTED):
            failures.append(f"unexpected violation: {unexpected}")

        # Negative controls that must never fire.
        for v in violations:
            if "SequentialAnimation" in v.message:
                failures.append("comment text was flagged (comment stripping broken)")
            if v.path == "i18n/omegamorph_en.ts":
                failures.append("i18n .ts catalog was flagged (exemption broken)")
            if v.path == "resources/fonts/Neutral.woff2":
                failures.append("embedded WOFF2 font was flagged (allowed)")
            if v.path == "qml/pages/HomePage.qml" and "boundsBehavior" in v.message:
                failures.append("boundsBehavior was flagged (allowed)")

        # Valid rejection guards and metadata must remain exempt, while the
        # malicious variants above prove that nearby injected lines are not.
        valid_controls = [
            ("packaging/linux/package.sh",
             "if compgen -G \"$PACKAGE_ROOT/lib/libQt6WebEngine*.so*\" >/dev/null || "
             "[[ -d \"$PACKAGE_ROOT/qml/QtWebEngine\" ]]; then\n"
             "  fail \"Qt WebEngine must not be included in OmegaMorph packages\"\nfi\n"),
            ("packaging/Info.plist",
             "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
             "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"),
            ("packaging/android/AndroidManifest.xml",
             "<manifest xmlns:android=\"http://schemas.android.com/apk/res/android\" />\n"),
            # The whole 127.0.0.0/8 block is loopback (RFC 1122).
            ("tests/update_url_remediation.cpp",
             "const char *url = \"http://127.9.9.9:3874/omegamorph\";\n"),
            # RFC 6761 reserves .test/.example/.invalid/.localhost, including
            # the trailing-dot spelling.
            ("tests/update_url_remediation.cpp",
             "const char *url = \"https://updates.example.test./releases\";\n"),
            # A symbolic constant in a test file is a fixture label.
            ("tests/frontend_integration.cpp",
             "const QString secret = QStringLiteral(\"SHUTDOWN-LICENSE-KEY\");\n"),
        ]
        for rel, content in valid_controls:
            control = Checker(root=tmp, self_path=Path(__file__),
                              lupdate_check=False)
            control.check_content(rel, "code", content)
            for violation in control.violations:
                if violation.rule in {"WEB-BROWSER-RUNTIME", "WEBENGINE-PACKAGED",
                                      "NET-REMOTE-URL", "SECRET-ASSIGNMENT"}:
                    failures.append(f"valid guard/metadata was flagged: {violation}")

        # The exemptions above must not hide a real remote origin or a real
        # credential in a test file.
        invalid_controls = [
            ("tests/update_url_remediation.cpp",
             "const char *url = \"https://live-vendor.com/releases\";\n",
             "NET-REMOTE-URL"),
            ("tests/update_url_remediation.cpp",
             "const char *url = \"http://93.184.216.34/releases\";\n",
             "NET-REMOTE-URL"),
            ("tests/frontend_integration.cpp",
             "const QString secret = QStringLiteral(\"AKIA1234567890ABCDEF\");\n",
             "SECRET-ASSIGNMENT"),
        ]
        for rel, content, rule in invalid_controls:
            control = Checker(root=tmp, self_path=Path(__file__),
                              lupdate_check=False)
            control.check_content(rel, "code", content)
            if not any(violation.rule == rule for violation in control.violations):
                failures.append(f"expected violation missing for {rel}: {rule}")

        # A packaging image exception that no longer matches a file is a
        # stale allowlist entry and must be reported.
        stale_root = tmp / "stale-exception"
        shutil.copytree(tmp, stale_root)
        (stale_root / "packaging" / "openbsd" / "omegamorph.svg").unlink()
        stale = Checker(root=stale_root, self_path=Path(__file__),
                        lupdate_check=False)
        stale_got = {(v.path, v.rule) for v in stale.run()}
        if ("packaging/openbsd/omegamorph.svg", "ASSET-EXCEPTION-STALE") \
                not in stale_got:
            failures.append("expected violation missing: "
                            "('packaging/openbsd/omegamorph.svg', "
                            "'ASSET-EXCEPTION-STALE')")

        # The lupdate workflow must stay silent for a catalog that is in sync
        # with the sources and must report a catalog that drifted.
        if find_lupdate() is not None:
            sync_root = tmp / "lupdate-case"
            (sync_root / "qml").mkdir(parents=True)
            (sync_root / "src").mkdir(parents=True)
            (sync_root / "i18n").mkdir(parents=True)
            (sync_root / "src" / "demo.cpp").write_text(
                "// synthetic source file\n", encoding="utf-8")
            (sync_root / "qml" / "main.qml").write_text(
                "import QtQuick\nItem { property string label: qsTr(\"Hello\") }\n",
                encoding="utf-8")
            (sync_root / "i18n" / "demo.ts").write_text(
                "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
                "<!DOCTYPE TS>\n"
                "<TS version=\"2.1\" language=\"en_US\">\n"
                "<context>\n"
                "    <name>main</name>\n"
                "    <message>\n"
                "        <location filename=\"../qml/main.qml\" line=\"2\"/>\n"
                "        <source>Hello</source>\n"
                "        <translation type=\"unfinished\"></translation>\n"
                "    </message>\n"
                "</context>\n"
                "</TS>\n", encoding="utf-8")
            synced = Checker(root=sync_root, self_path=Path(__file__),
                             lupdate_check=False)
            synced.check_lupdate_sync()
            if synced.violations:
                failures.append(
                    "lupdate workflow reported a synced catalog as broken: "
                    + "; ".join(f"{v.rule}: {v.message}" for v in synced.violations))
            (sync_root / "qml" / "main.qml").write_text(
                "import QtQuick\n"
                "Item { property string label: qsTr(\"Hello\")\n"
                "      property string extra: qsTr(\"Brand new text\") }\n",
                encoding="utf-8")
            drifted = Checker(root=sync_root, self_path=Path(__file__),
                              lupdate_check=False)
            drifted.check_lupdate_sync()
            drifted_got = {(v.path, v.rule) for v in drifted.violations}
            if ("i18n/demo.ts", "I18N-LUPDATE-NEW") not in drifted_got:
                failures.append("expected violation missing: "
                                "('i18n/demo.ts', 'I18N-LUPDATE-NEW')")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    if failures:
        print("SELFTEST FAIL:", file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    print(f"SELFTEST PASS: {len(SELFTEST_EXPECTED)} violation classes verified "
          f"in synthetic fixture")
    return 0


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------


def format_report(root: Path, violations: list[Violation], scanned: int,
                  skipped: int, notes: list[str] | None = None) -> str:
    lines = [
        f"{TOOL_NAME}: OmegaMorph localization/reference hygiene checker",
        f"root: {root}",
    ]
    if violations:
        lines.append(f"FAIL ({len(violations)} violation(s), scanned {scanned} "
                     f"text files, {skipped} binary skipped)")
        for v in violations:
            loc = f"{v.path}:{v.line}" if v.line else v.path
            lines.append(f"  {loc} [{v.rule}] {v.message}")
    else:
        lines.append(f"PASS (0 violations, scanned {scanned} text files, "
                     f"{skipped} binary skipped)")
    counts: dict[str, int] = {}
    for v in violations:
        counts[v.rule] = counts.get(v.rule, 0) + 1
    if counts:
        lines.append("summary: " + ", ".join(
            f"{rule}={counts[rule]}" for rule in sorted(counts)
        ))
    for note in notes or []:
        lines.append(f"note: {note}")
    lines.append(f"rule catalog and stage commands: {RULE_CATALOG_DOC}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="check_hygiene.py",
        description="Deterministic localization/reference hygiene gate for the "
                    "OmegaMorph production tree.",
    )
    default_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--root", type=Path, default=default_root,
                        help=f"app root to scan (default: {default_root})")
    parser.add_argument("--json", action="store_true",
                        help="emit a machine-readable JSON report")
    parser.add_argument("--selftest", action="store_true",
                        help="run the built-in synthetic-fixture selftest "
                             "instead of scanning")
    args = parser.parse_args(argv)

    if args.selftest:
        return run_selftest()

    root = args.root.resolve()
    if not root.is_dir():
        print(f"error: root is not a directory: {root}", file=sys.stderr)
        return 2

    checker = Checker(root=root, self_path=Path(__file__))
    violations = checker.run()

    if args.json:
        report = {
            "tool": TOOL_NAME,
            "root": str(root),
            "pass": not violations,
            "files_scanned": checker.files_scanned,
            "files_skipped_binary": checker.files_skipped_binary,
            "violations": [
                {"path": v.path, "line": v.line, "rule": v.rule,
                 "message": v.message}
                for v in violations
            ],
            "notes": list(checker.notes),
            "summary": _rule_counts(violations),
        }
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        print(format_report(root, violations, checker.files_scanned,
                            checker.files_skipped_binary, checker.notes))
    return 1 if violations else 0


def _rule_counts(violations: list[Violation]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for v in violations:
        counts[v.rule] = counts.get(v.rule, 0) + 1
    return counts


if __name__ == "__main__":
    sys.exit(main())
