#!/usr/bin/env python3
"""Validate OmegaMorph iOS metadata, asset catalogs, bundles, and IPA archives.

`--metadata-only` performs host-independent structure validation. Native signing,
provisioning, platform architecture, compiled assets, and signature checks require
macOS and reject this Linux host; they are never claimed as verified results.
"""

from __future__ import annotations

import argparse
import atexit
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile
from urllib.parse import urlsplit

SCRIPT_DIR = Path(__file__).resolve().parent
APP_ROOT = SCRIPT_DIR.parents[1]
sys.path.insert(0, str(SCRIPT_DIR))

import icons as icon_tools
import prepare as plist_prepare

BUNDLE_IDENTIFIER = "org.omegamorph.app"
APPLICATION_SCHEME = "omegamorph"
VERSION_RE = re.compile(r"[A-Za-z0-9._-]+\Z")
PLACEHOLDER_RE = re.compile(r"[$]\([^)]+\)|[{]OMEGAMORPH|@OMEGAMORPH|[$][{][^}]*}")
SCHEME_RE = plist_prepare.SCHEME_RE
MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
}
IOS_VERSIONS = ("iOS", "iPhoneOS")
ORIENTATIONS = {
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
}
DEVICE_CAPABILITY_VALUES = {
    "arm64", "arm64e", "metal", "opengles-1", "opengles-2", "opengles-3"
}
BASELINE_ENTITLEMENTS = {
    "application-identifier",
    "com.apple.developer.team-identifier",
    "keychain-access-groups",
    "com.apple.developer.default-data-protection",
    "get-task-allow",
    "beta-reports-active",
}
UNSUPPORTED_ENTITLEMENTS = (
    "com.apple.developer.associated-domains",
    "aps-environment",
    "com.apple.developer.in-app-payments",
    "com.apple.developer.passkit",
    "com.apple.developer.voip",
    "com.apple.security.application-groups",
    "com.apple.developer.icloud-container-identifiers",
    "com.apple.developer.ubiquity-kv-store-identifier",
    "com.apple.developer.healthkit",
    "com.apple.developer.homekit",
    "com.apple.developer.networking.vpn.allow",
    "com.apple.developer.device-information.userassigned-device-name",
    "com.apple.developer.usernotifications.filter",
)
MAX_IPA_UNCOMPRESSED = 2 * 1024 * 1024 * 1024
MAX_IPA_FILES = 10000
MAX_IPA_INFO_BYTES = 1024 * 1024


class ValidationError(ValueError):
    pass


def load_plist(path: Path) -> dict:
    if not path.is_file():
        raise ValidationError(f"missing property list {path}")
    try:
        with path.open("rb") as stream:
            data = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        raise ValidationError(f"{path}: invalid property list: {error}") from error
    if not isinstance(data, dict):
        raise ValidationError(f"{path}: root must be a dictionary")
    return data


def required_string(info: dict, key: str, violations: list[str], source: bool,
                    allow_executable_placeholder: bool = False) -> str | None:
    value = info.get(key)
    if not isinstance(value, str) or not value.strip():
        violations.append(f"{key} must be a non-empty string")
        return None
    if not source and PLACEHOLDER_RE.search(value):
        violations.append(f"{key} contains an unexpanded signing/build placeholder: {value!r}")
        return value
    if source and allow_executable_placeholder:
        if value not in {"OmegaMorph", "$(EXECUTABLE_NAME)"}:
            violations.append(f"{key} must be OmegaMorph or $(EXECUTABLE_NAME)")
    return value


def url_types(info: dict) -> tuple[list[dict], list[str]]:
    raw = info.get("CFBundleURLTypes")
    if not isinstance(raw, list):
        raise ValidationError("CFBundleURLTypes must be an array of dictionaries")
    schemes: list[str] = []
    entries: list[dict] = []
    for entry in raw:
        if not isinstance(entry, dict):
            raise ValidationError("CFBundleURLTypes must contain only dictionaries")
        entry_schemes = entry.get("CFBundleURLSchemes")
        if not isinstance(entry_schemes, list) or not entry_schemes:
            raise ValidationError("every CFBundleURLTypes entry needs CFBundleURLSchemes")
        if any(not isinstance(scheme, str) for scheme in entry_schemes):
            raise ValidationError("CFBundleURLSchemes must be an array of strings")
        schemes.extend(entry_schemes)
        entries.append(entry)
    return entries, schemes


def payment_return_forms(scheme: str) -> list[str]:
    return [f"{scheme}://payment/ORDER-1", f"{scheme}://payments/return?reference=ref-1&order_id=order-1"]


def validate_payment_forms(scheme: str) -> list[str]:
    violations = []
    for link in payment_return_forms(scheme):
        parsed = urlsplit(link)
        if parsed.scheme != scheme or parsed.username or parsed.password or parsed.port:
            violations.append(f"payment return form is not a clean origin-based URL: {link}")
        if parsed.hostname not in {"payment", "payments"}:
            violations.append(f"payment return form lacks payment/payments host: {link}")
        if link.endswith("/ORDER-1") and parsed.path != "/ORDER-1":
            violations.append(f"legacy payment return path is invalid: {link}")
        if "/payments/return" in link and parsed.path != "/return":
            violations.append(f"backend payment return path is invalid: {link}")
    return violations


def expected_url_handlers(configured_product: str, canonical_product: str) -> list[str]:
    """Mirror the uniform URI policy: valid product schemes join omegaMorph."""
    handlers = [APPLICATION_SCHEME]
    product_scheme = plist_prepare.product_uri_scheme(configured_product)
    canonical_scheme = plist_prepare.product_uri_scheme(canonical_product)
    if product_scheme and product_scheme not in handlers:
        handlers.append(product_scheme)
    if canonical_scheme and canonical_scheme not in handlers:
        handlers.append(canonical_scheme)
    return handlers


def product_identity_violations(value: str, label: str) -> list[str]:
    if not value:
        return []
    if not isinstance(value, str) or not plist_prepare.PRODUCT_RE.fullmatch(value):
        return [f"{label} must match the packaged product identity pattern"]
    if value.lower() in plist_prepare.PRIMARY_SCHEMES:
        return [f"{label} must identify the OmegaMorph secondary product slot"]
    return []


def validate_info(info: dict, *, source: bool, configured_product: str | None,
                  expected_canonical: str | None, local_networking: bool | None,
                  label: str = "Info.plist") -> list[str]:
    violations: list[str] = []
    expected_identifier = BUNDLE_IDENTIFIER
    identifier = required_string(info, "CFBundleIdentifier", violations, source)
    if identifier != expected_identifier:
        violations.append(f"CFBundleIdentifier must be {expected_identifier!r}, got {identifier!r}")
    for key in ("CFBundleDisplayName", "CFBundleName"):
        if info.get(key) != "OmegaMorph":
            violations.append(f"{key} must be OmegaMorph")
    for key in ("CFBundlePackageType", "CFBundleShortVersionString", "CFBundleVersion"):
        required_string(info, key, violations, source)
    if info.get("CFBundlePackageType") != "APPL":
        violations.append("CFBundlePackageType must be APPL")
    required_string(info, "CFBundleExecutable", violations, source, True)
    if info.get("CFBundleExecutable") != "OmegaMorph" and not source:
        violations.append("CFBundleExecutable must be the built OmegaMorph executable")
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        value = info.get(key)
        if isinstance(value, str) and not VERSION_RE.fullmatch(value):
            violations.append(f"{key} contains invalid version characters")
    if info.get("CFBundleIconName") != "AppIcon":
        violations.append("CFBundleIconName must be AppIcon")
    if info.get("LSRequiresIPhoneOS") is not True:
        violations.append("LSRequiresIPhoneOS must be true")

    for key in ("NSCameraUsageDescription", "NSMicrophoneUsageDescription"):
        value = required_string(info, key, violations, source)
        if value is not None and len(value.strip()) < 30:
            violations.append(f"{key} must be a substantive user-facing permission description")
    if not source:
        for key in ("MinimumOSVersion", "DTPlatformName"):
            if not isinstance(info.get(key), str) or not info[key].strip():
                violations.append(f"{key} is required in a built iOS bundle")
        if info.get("DTPlatformName") != "iphoneos":
            violations.append("DTPlatformName must be iphoneos; simulator artifacts are not distribution packages")
        if not re.fullmatch(r"\d+\.\d+(\.\d+)*", info.get("MinimumOSVersion", "")):
            violations.append("MinimumOSVersion must be a dotted iOS version")
        platforms = info.get("CFBundleSupportedPlatforms")
        if not isinstance(platforms, list) or "iPhoneOS" not in platforms:
            violations.append("CFBundleSupportedPlatforms must include iPhoneOS")

    permissions = info.get("NSCameraUsageDescription")
    microphone = info.get("NSMicrophoneUsageDescription")
    if isinstance(permissions, str) and permissions == microphone:
        violations.append("camera and microphone descriptions must describe their own purpose")

    ats = info.get("NSAppTransportSecurity")
    if not isinstance(ats, dict):
        violations.append("NSAppTransportSecurity must be an explicit dictionary")
    else:
        allowed_keys = {"NSAllowsArbitraryLoads", "NSAllowsLocalNetworking"}
        unsupported = set(ats) - allowed_keys
        if unsupported:
            violations.append(f"unsupported ATS key(s) {sorted(unsupported)}; declare no insecure exception domains")
        if ats.get("NSAllowsArbitraryLoads") is not False:
            violations.append("NSAllowsArbitraryLoads must be explicitly false")
        for insecure_key in ("NSAllowsArbitraryLoadsInWebContent", "NSAllowsArbitraryLoadsForMedia"):
            if ats.get(insecure_key) is not None:
                violations.append(f"{insecure_key} is not permitted")
        if "NSExceptionDomains" in ats:
            violations.append("NSExceptionDomains is not permitted; the API origin is HTTPS or loopback-only")
        local = ats.get("NSAllowsLocalNetworking")
        if not isinstance(local, bool):
            violations.append("NSAllowsLocalNetworking must be a boolean")
        elif local_networking is not None and local is not local_networking:
            expected = "true" if local_networking else "false"
            violations.append(f"NSAllowsLocalNetworking must be {expected} for the configured API origin")

    configured_actual = info.get("OMEGAMORPHConfiguredProductID")
    if not isinstance(configured_actual, str) or not configured_actual.strip():
        violations.append("OMEGAMORPHConfiguredProductID is missing")
    elif configured_product is not None and configured_actual != configured_product:
        violations.append(f"configured product is {configured_product!r}, plist declares {configured_actual!r}")
    violations.extend(product_identity_violations(
        configured_actual if isinstance(configured_actual, str) else "",
        "OMEGAMORPHConfiguredProductID",
    ))
    configured_scheme = plist_prepare.product_uri_scheme(
        configured_actual if isinstance(configured_actual, str) else ""
    )

    canonical_actual = info.get("OMEGAMORPHCanonicalProductID")
    if canonical_actual is None or (isinstance(canonical_actual, str) and not canonical_actual.strip()):
        canonical_actual = ""
    if not isinstance(canonical_actual, str):
        violations.append("OMEGAMORPHCanonicalProductID must be a string")
        canonical_actual = ""
    violations.extend(product_identity_violations(
        canonical_actual, "OMEGAMORPHCanonicalProductID"
    ))
    if expected_canonical is not None and canonical_actual != expected_canonical:
        violations.append(
            f"canonical product is {expected_canonical!r}, plist declares {canonical_actual!r}"
        )
    canonical_scheme = plist_prepare.product_uri_scheme(canonical_actual)

    product_uri_actual = info.get("OMEGAMORPHProductURIScheme")
    if not isinstance(product_uri_actual, str):
        violations.append("OMEGAMORPHProductURIScheme must be an explicit string")
    elif product_uri_actual != configured_scheme:
        violations.append(
            f"OMEGAMORPHProductURIScheme must be {configured_scheme!r} "
            "or an empty string when the product id is URI-invalid"
        )

    canonical_uri_actual = info.get("OMEGAMORPHCanonicalProductURIScheme")
    if not isinstance(canonical_uri_actual, str):
        violations.append("OMEGAMORPHCanonicalProductURIScheme must be an explicit string")
    elif canonical_uri_actual != canonical_scheme:
        violations.append(
            f"OMEGAMORPHCanonicalProductURIScheme must be {canonical_scheme!r} "
            "or an empty string when the canonical product id is URI-invalid"
        )

    try:
        entries, declared = url_types(info)
    except ValidationError as error:
        violations.append(str(error))
        entries, declared = [], []
    duplicate_schemes = sorted({scheme for scheme in declared if declared.count(scheme) > 1})
    if duplicate_schemes:
        violations.append(f"duplicate URL scheme(s): {duplicate_schemes}")
    invalid_schemes = [scheme for scheme in declared if not SCHEME_RE.fullmatch(scheme)]
    if invalid_schemes:
        violations.append(f"invalid URL scheme(s): {invalid_schemes}")

    expected_handlers = expected_url_handlers(configured_actual, canonical_actual)
    expected_schemes = set(expected_handlers)
    declared_handlers = info.get("OMEGAMORPHURLHandlers")
    if declared_handlers is None:
        # Support existing bundles before this metadata marker existed.
        declared_handlers = list(declared)
    if not isinstance(declared_handlers, list) or any(
            not isinstance(item, str) for item in declared_handlers):
        violations.append("OMEGAMORPHURLHandlers must be an array of strings")
    elif declared_handlers != expected_handlers:
        violations.append(
            f"OMEGAMORPHURLHandlers must be exactly {expected_handlers!r}, "
            f"got {declared_handlers!r}"
        )
    if set(declared) != expected_schemes:
        violations.append(
            f"declared URL schemes {sorted(set(declared))} must be exactly {sorted(expected_schemes)}"
        )
    for entry in entries:
        role = entry.get("CFBundleTypeRole")
        name = entry.get("CFBundleURLName")
        if role != "Viewer":
            violations.append("URL type role must be Viewer")
        if not isinstance(name, str) or not name.lower().startswith(BUNDLE_IDENTIFIER):
            violations.append(f"URL type name must be reverse-DNS under {BUNDLE_IDENTIFIER}")

    if declared:
        for scheme in sorted(set(expected_schemes)):
            if scheme in plist_prepare.PRIMARY_SCHEMES:
                violations.append(f"URL scheme {scheme!r} belongs to the primary product")
            violations.extend(validate_payment_forms(scheme))

    orientations_value = info.get("UISupportedInterfaceOrientations")
    if not isinstance(orientations_value, list) or not orientations_value:
        violations.append("UISupportedInterfaceOrientations must be a non-empty array")
    elif set(orientations_value) - ORIENTATIONS or "UIInterfaceOrientationPortrait" not in orientations_value:
        violations.append("UISupportedInterfaceOrientations contains unsupported iPhone orientations")
    ipad_value = info.get("UISupportedInterfaceOrientations~ipad")
    if not isinstance(ipad_value, list) or len(set(ipad_value) & ORIENTATIONS) != 4:
        violations.append("UISupportedInterfaceOrientations~ipad must declare all four iPad orientations")

    if info.get("UIBackgroundModes"):
        violations.append("UIBackgroundModes must not claim unsupported background execution")
    capabilities = info.get("UIRequiredDeviceCapabilities")
    if capabilities is not None:
        if not isinstance(capabilities, list) or any(item not in DEVICE_CAPABILITY_VALUES for item in capabilities):
            violations.append(f"UIRequiredDeviceCapabilities may only declare {sorted(DEVICE_CAPABILITY_VALUES)}")
    if "CFBundleIcons" in info and not isinstance(info.get("CFBundleIcons"), (dict, list)):
        violations.append("CFBundleIcons has an unsupported type")
    return violations


def validate_source(root: Path, env_file: Path, canonical: str | None) -> list[str]:
    root = root.resolve()
    try:
        rendered, facts = plist_prepare.render(SCRIPT_DIR / "Info.plist.in", env_file, canonical)
        output = root / "packaging" / "Info.plist"
        current = output.read_text(encoding="utf-8")
    except (OSError, plist_prepare.ConfigurationError) as error:
        return [f"packaging/Info.plist: {error}"]
    violations = []
    if current != rendered:
        violations.append("packaging/Info.plist is stale relative to the shared product template/.env")
    try:
        info = load_plist(output)
    except ValidationError as error:
        return violations + [str(error)]
    local = facts["local_networking"] == "true"
    expected_canonical = facts["canonical_product_id"] or None
    violations.extend(validate_info(
        info,
        source=True,
        configured_product=facts["product_id"],
        expected_canonical=expected_canonical,
        local_networking=local,
        label="packaging/Info.plist",
    ))
    violations.extend(icon_tools.validate_assets(root / "packaging" / "ios" / "Assets.xcassets"))
    if output.read_text(encoding="utf-8").count("<key>CFBundleURLTypes</key>") != 1:
        violations.append("packaging/Info.plist: duplicate CFBundleURLTypes key")
    return [violation for violation in violations if violation]


def is_macho(path: Path) -> bool:
    try:
        with path.open("rb") as stream:
            return stream.read(4) in MACHO_MAGICS
    except OSError:
        return False


def resolve_inside(path: Path, root: Path, violations: list[str]) -> None:
    try:
        resolved = path.resolve(strict=True)
    except OSError as error:
        violations.append(f"{path}: unresolved symlink or path: {error}")
        return
    try:
        resolved.relative_to(root.resolve(strict=True))
    except (OSError, ValueError):
        violations.append(f"{path}: escapes the application bundle")


def validate_static_bundle(app: Path, info: dict, violations: list[str]) -> None:
    for relative in ("Info.plist", "OmegaMorph", "Assets.car", "embedded.mobileprovision",
                     "_CodeSignature/CodeResources"):
        path = app / relative
        if not path.is_file() or path.stat().st_size <= 0:
            violations.append(f"bundle is missing non-empty {relative}")
    expected_binary = app / "OmegaMorph"
    if expected_binary.is_file():
        if not is_macho(expected_binary):
            violations.append("OmegaMorph is not a Mach-O executable")
        if not (expected_binary.stat().st_mode & stat.S_IXUSR):
            violations.append("OmegaMorph executable bit is missing")
    for path in app.rglob("*"):
        if path.is_symlink():
            resolve_inside(path, app, violations)
        if path.is_file() and path.suffix == ".appex":
            violations.append(f"app extension bundles are unsupported: {path}")


def validate_bundle(app: Path, *, metadata_only: bool, configured_product: str | None,
                    canonical: str | None, local_networking: bool | None,
                    cmake_cache: Path | None, label: str | None = None) -> list[str]:
    violations: list[str] = []
    if not app.is_dir() or app.suffix != ".app":
        return [f"{app} must be an .app directory"]
    label = label or str(app)
    try:
        info = load_plist(app / "Info.plist")
    except ValidationError as error:
        return [str(error)]
    violations.extend(validate_info(
        info,
        source=False,
        configured_product=configured_product,
        expected_canonical=canonical,
        local_networking=local_networking,
        label=label,
    ))
    if cmake_cache is not None:
        violations.extend(validate_cmake_cache(cmake_cache))
    validate_static_bundle(app, info, violations)
    if metadata_only:
        print("PASS (metadata/structure only): signature, provisioning, Mach-O architecture, and compiled assets not verified")
    else:
        violations.extend(validate_native_bundle(app, info))
    if info.get("CFBundleExecutable") == "OmegaMorph" and cmake_cache is None:
        # Without build configuration, the product marker only proves the bundle's
        # metadata, not the compiled OMEGAMORPH_PRODUCT_ID definition.
        print("NOTE: product identifier compiled into the binary was not independently verified")
    return violations


def validate_cmake_cache(cache: Path) -> list[str]:
    violations = []
    try:
        text = cache.read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        return [f"{cache}: cannot read CMake cache: {error}"]
    match = re.search(r"^CMAKE_SYSTEM_NAME:STRING=(.+)$", text, re.MULTILINE)
    if not match or match.group(1) not in IOS_VERSIONS:
        return [f"{cache}: CMake target is not an iOS SDK target; refusing to claim native iOS packaging"]
    env_match = re.search(r"^OMEGAMORPH_ENV_FILE:FILEPATH=(.+)$", text, re.MULTILINE)
    if not env_match or not Path(env_match.group(1)).is_file():
        return [f"{cache}: does not record the OmegaMorph product env file"]
    return violations


def read_profile(path: Path) -> dict:
    if sys.platform != "darwin":
        raise ValidationError("provisioning profile inspection requires macOS security(1)")
    result = subprocess.run(
        ["security", "cms", "-D", "-i", str(path)], check=False,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        raise ValidationError(f"security cms failed for {path}: {result.stderr.decode(errors='replace').strip()}")
    try:
        profile = plistlib.loads(result.stdout)
    except (plistlib.InvalidFileException, ValueError) as error:
        raise ValidationError(f"{path}: invalid provisioning profile: {error}") from error
    if not isinstance(profile, dict):
        raise ValidationError(f"{path}: provisioning profile root is not a dictionary")
    return profile


def command_output(command: list[str]) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(command, check=False, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode != 0:
        raise ValidationError(
            f"command failed ({result.returncode}): {' '.join(command)}\n"
            f"{result.stderr.decode(errors='replace').strip() or result.stdout.decode(errors='replace').strip()}"
        )
    return result


def validate_entitlements(actual: dict, profile: dict, declared: dict, bundle_id: str) -> list[str]:
    violations = []
    if not isinstance(actual, dict):
        return ["signed entitlements are not a dictionary"]
    if actual.get("com.apple.security.get-task-allow", False) or actual.get("get-task-allow", False):
        violations.append("get-task-allow must be false for this packaging tool")
    allowed = set(BASELINE_ENTITLEMENTS) | set(declared)
    for key in sorted(actual):
        if key not in allowed:
            violations.append(f"signed entitlement {key!r} is not declared for OmegaMorph iOS")
        if key in UNSUPPORTED_ENTITLEMENTS:
            violations.append(f"entitlement {key!r} claims an unsupported iOS capability")
    app_id = actual.get("application-identifier")
    profile_id = profile.get("Entitlements", {}).get("application-identifier")
    if not isinstance(app_id, str) or not isinstance(profile_id, str):
        violations.append("application-identifier is missing from signature or provisioning profile")
    else:
        expected_suffix = profile_id
        if not expected_suffix.split(".", 1)[-1] == bundle_id:
            if not (expected_suffix.endswith(".*") and expected_suffix[:-2] in app_id):
                violations.append(f"provisioning application id {profile_id!r} does not cover {bundle_id}")
        if app_id != profile_id:
            violations.append(f"signed application-identifier {app_id!r} does not match profile {profile_id!r}")
    team_actual = actual.get("com.apple.developer.team-identifier")
    team_profile = profile.get("Entitlements", {}).get("com.apple.developer.team-identifier")
    if team_actual != team_profile:
        violations.append("team identifier differs between signed entitlements and provisioning profile")
    return violations


def validate_profile(profile: dict, bundle_id: str, now: datetime | None = None) -> list[str]:
    """Classify a provisioning profile and enforce honest signing/device limits.

    Enterprise (in-house) profiles set ProvisionsAllDevices. App Store
    distribution profiles carry neither ProvisionsAllDevices nor
    ProvisionedDevices. Ad-hoc and development profiles enumerate
    ProvisionedDevices and are limited to exactly those devices; the audit
    records that limit instead of claiming unlimited distribution. A
    development profile additionally fails the separate get-task-allow
    entitlement check.
    """
    violations = []
    now = now or datetime.now(timezone.utc)
    expiration = profile.get("ExpirationDate")
    creation = profile.get("CreationDate")
    if expiration is None:
        violations.append("provisioning profile has no ExpirationDate")
    elif expiration < now:
        violations.append(f"provisioning profile expired on {expiration.isoformat()}")
    if creation is None or creation > now:
        violations.append("provisioning profile CreationDate is not a usable issuance time")
    team = profile.get("TeamIdentifier")
    if not isinstance(team, list) or not team or not all(isinstance(item, str) for item in team):
        violations.append("provisioning profile TeamIdentifier must be a non-empty string array")
    provisions_all = profile.get("ProvisionsAllDevices") is True
    devices = profile.get("ProvisionedDevices")
    if provisions_all:
        if devices:
            violations.append(
                "enterprise profile must not also enumerate provisioned devices"
            )
    elif isinstance(devices, list):
        if not devices:
            violations.append(
                "provisioning profile lists no provisioned devices; it cannot install on any device"
            )
        else:
            violations.append(
                f"ad-hoc provisioning profile limits installation to {len(devices)} "
                "registered devices; it is not an unlimited-distribution package"
            )
    return violations


def validate_native_bundle(app: Path, info: dict) -> list[str]:
    violations: list[str] = []
    if sys.platform != "darwin":
        return [f"native iOS validation requires macOS; this host is {sys.platform!r} and cannot verify codesign/profile/Mach-O"]
    try:
        command_output(["xcrun", "--find", "codesign"])
        command_output(["xcrun", "--find", "plutil"])
        command_output(["xcrun", "--find", "lipo"])
        command_output(["xcrun", "--find", "assetutil"])
        command_output(["xcrun", "--find", "security"])
    except ValidationError as error:
        return [f"missing native packaging tool: {error}"]
    try:
        command_output(["plutil", "-lint", str(app / "Info.plist")])
    except ValidationError as error:
        violations.append(str(error))
    try:
        command_output(["xcrun", "codesign", "--verify", "--deep", "--strict", "--verbose=4", str(app)])
    except ValidationError as error:
        violations.append(str(error))
    try:
        details = command_output(["xcrun", "codesign", "-d", "--entitlements", ":-", "--xml", str(app)])
        signed_entitlements = plistlib.loads(details.stdout.encode("utf-8"))
    except (ValidationError, plistlib.InvalidFileException, ValueError) as error:
        return violations + [f"cannot read signed entitlements: {error}"]
    profile = app / "embedded.mobileprovision"
    try:
        decoded_profile = read_profile(profile)
    except ValidationError as error:
        return violations + [str(error)]
    declared = load_plist(SCRIPT_DIR / "entitlements.plist")
    violations.extend(validate_entitlements(signed_entitlements, decoded_profile, declared, info["CFBundleIdentifier"]))
    violations.extend(validate_profile(decoded_profile, info["CFBundleIdentifier"]))
    executable = app / info.get("CFBundleExecutable", "OmegaMorph")
    try:
        architectures = command_output(["xcrun", "lipo", "-archs", str(executable)]).stdout.split()
    except ValidationError as error:
        return violations + [str(error)]
    if "arm64" not in architectures:
        violations.append("native executable lacks arm64")
    forbidden_architectures = set(architectures) - {"arm64", "arm64e"}
    if forbidden_architectures:
        violations.append(f"unsupported distribution architecture(s): {sorted(forbidden_architectures)}")
    try:
        asset_output = command_output(["xcrun", "assetutil", "--info", str(app / "Assets.car")]).stdout
        if '"AppIcon"' not in asset_output and "AppIcon" not in asset_output:
            violations.append("compiled Assets.car does not expose AppIcon")
    except ValidationError as error:
        violations.append(str(error))
    return violations


def safe_ipa_members(archive: zipfile.ZipFile) -> list[str]:
    members = archive.infolist()
    if len(members) > MAX_IPA_FILES:
        raise ValidationError(f"IPA contains more than {MAX_IPA_FILES} files")
    total = sum(info.file_size for info in members)
    if total > MAX_IPA_UNCOMPRESSED:
        raise ValidationError("IPA uncompressed content exceeds the 2 GiB audit limit")
    seen: set[str] = set()
    for member in members:
        name = member.filename
        if name.startswith("/") or "\\" in name or any(part == ".." for part in name.split("/")) or name in seen:
            raise ValidationError(f"unsafe or duplicate IPA member: {name!r}")
        seen.add(name)
        if stat.S_ISLNK(member.external_attr >> 16):
            raise ValidationError(f"IPA symlink cannot be statically preserved and audited: {name!r}")
        if member.flag_bits & 0x1:
            raise ValidationError(f"encrypted IPA member cannot be statically audited: {name!r}")
    return [info.filename for info in members]


def extract_ipa(archive_path: Path, destination: Path) -> Path:
    destination.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(archive_path) as archive:
        safe_ipa_members(archive)
        for member in archive.infolist():
            mode = (member.external_attr >> 16) & 0o7777
            mode |= stat.S_IRUSR | stat.S_IWUSR
            member.external_attr = (mode << 16)
            archive.extract(member, destination)
    apps = list((destination / "Payload").glob("OmegaMorph.app")) if (destination / "Payload").is_dir() else []
    if len(apps) != 1:
        raise ValidationError("IPA must contain exactly one Payload/OmegaMorph.app")
    executable = apps[0] / "OmegaMorph"
    if executable.is_file():
        executable.chmod(0o755)
    return apps[0]


def validate_ipa(archive_path: Path, *, metadata_only: bool, configured_product: str | None,
                 canonical: str | None, local_networking: bool | None, work_dir: Path | None,
                 cmake_cache: Path | None) -> list[str]:
    if not archive_path.is_file() or archive_path.suffix != ".ipa":
        return [f"{archive_path} must be an .ipa file"]
    if metadata_only:
        temporary = tempfile.TemporaryDirectory(prefix="omegamorph-ios-ipa-", dir=work_dir)
        try:
            app = extract_ipa(archive_path, Path(temporary.name))
            violations = validate_bundle(
                app, metadata_only=True, configured_product=configured_product,
                canonical=canonical, local_networking=local_networking,
                cmake_cache=cmake_cache, label=str(archive_path),
            )
        except ValidationError as error:
            violations = [str(error)]
        finally:
            temporary.cleanup()
        return violations
    if sys.platform != "darwin":
        return [f"native iOS IPA validation requires macOS; this host is {sys.platform!r} and cannot verify ditto/codesign/profile"]
    temporary = tempfile.TemporaryDirectory(prefix="omegamorph-ios-ipa-", dir=work_dir)
    try:
        command_output(["xcrun", "ditto", "-x", "-k", str(archive_path), temporary.name])
        apps = list((Path(temporary.name) / "Payload").glob("OmegaMorph.app"))
        if len(apps) != 1:
            raise ValidationError("IPA must contain exactly one Payload/OmegaMorph.app")
        return validate_bundle(
            apps[0], metadata_only=False, configured_product=configured_product,
            canonical=canonical, local_networking=local_networking,
            cmake_cache=cmake_cache, label=str(archive_path),
        )
    except ValidationError as error:
        return [str(error)]
    finally:
        temporary.cleanup()


def product_and_local_networking(env_file: Path) -> tuple[str, bool]:
    env = plist_prepare.parse_env(env_file)
    product = env.get("OMEGAMORPH_PRODUCT_ID", "secondary")
    plist_prepare.validate_product_id(product, "OMEGAMORPH_PRODUCT_ID")
    api_url = env.get("OMEGAMORPH_API_URL", "")
    if not api_url:
        raise plist_prepare.ConfigurationError(f"{env_file} must define OMEGAMORPH_API_URL")
    return product, plist_prepare.validate_api_url(api_url)


def selftest() -> int:
    import copy
    import zipfile
    with tempfile.TemporaryDirectory(
        prefix="omegamorph-ios-selftest-",
        dir=selftest_work_directory(),
    ) as temporary_name:
        temporary = Path(temporary_name)
        root = APP_ROOT.resolve()
        output = root / "packaging" / "Info.plist"
        original = output.read_text(encoding="utf-8")
        classes = 0
        baseline = validate_source(root, root / ".env", None)
        if baseline:
            raise AssertionError(f"clean source failed: {baseline}")
        classes += 1

        template = SCRIPT_DIR / "Info.plist.in"
        env = root / ".env"

        def require_condition(condition: bool, message: str) -> None:
            if not condition:
                raise AssertionError(message)

        def require_not(value: object, message: str) -> None:
            if value:
                raise AssertionError(message)

        policy_cases = (
            ("uppercase", "Renamed-Slot", ["omegamorph", "renamed-slot"], "renamed-slot", ""),
            ("63-character", "a" * 63, ["omegamorph", "a" * 63], "a" * 63, ""),
            ("underscore", "bad_slot", ["omegamorph"], "", ""),
            ("64-character", "a" * 64, ["omegamorph"], "", ""),
        )

        def policy_env(name: str, product: str) -> Path:
            fixture = temporary / f"policy-{name}.env"
            original_text = env.read_text(encoding="utf-8")
            replaced = re.sub(
                r"(?m)^[ \t]*(?:export[ \t]+)?OMEGAMORPH_PRODUCT_ID[ \t]*=.*$",
                f"OMEGAMORPH_PRODUCT_ID={product}",
                original_text,
            )
            require_condition(
                f"OMEGAMORPH_PRODUCT_ID={product}" in replaced.splitlines(),
                f"could not build {name} policy fixture",
            )
            fixture.write_text(replaced, encoding="utf-8")
            return fixture

        for name, product, expected_handlers, expected_product_uri, _ in policy_cases:
            rendered, facts = plist_prepare.render(
                template, policy_env(name, product), None
            )
            rendered_info = plistlib.loads(rendered.encode("utf-8"))
            policy_violations = validate_info(
                rendered_info,
                source=True,
                configured_product=facts["product_id"],
                expected_canonical=None,
                local_networking=facts["local_networking"] == "true",
                label=f"ios-uri-policy-{name}",
            )
            require_not(policy_violations, f"{name} product policy failed: {policy_violations}")
            require_condition(
                rendered_info["OMEGAMORPHURLHandlers"] == expected_handlers,
                f"{name} handlers must be {expected_handlers}",
            )
            require_condition(
                rendered_info["OMEGAMORPHProductURIScheme"] == expected_product_uri,
                f"{name} product URI marker must be {expected_product_uri!r}",
            )
            require_condition(
                rendered_info["OMEGAMORPHConfiguredProductID"] == product,
                f"{name} configured product marker must preserve {product!r}",
            )
            require_condition(
                facts["url_handlers"] == ",".join(expected_handlers),
                f"{name} handler facts do not match metadata",
            )
        classes += 1
        print(
            "PASS: uniform URI policy for valid, uppercase, 63/64-character, and "
            "URI-invalid product IDs"
        )

        canonical_cases = (
            ("invalid-canonical", "Bad_Slot", [], ""),
            ("valid-canonical", "Canonical-Slot", ["canonical-slot"], "canonical-slot"),
        )
        for name, canonical, expected_canonical_schemes, expected_canonical_uri in canonical_cases:
            rendered, facts = plist_prepare.render(
                template, policy_env("canonical", "Renamed-Slot"), canonical
            )
            rendered_info = plistlib.loads(rendered.encode("utf-8"))
            policy_violations = validate_info(
                rendered_info,
                source=True,
                configured_product=facts["product_id"],
                expected_canonical=canonical,
                local_networking=facts["local_networking"] == "true",
                label=f"ios-canonical-uri-policy-{name}",
            )
            require_not(policy_violations, f"{name} canonical policy failed: {policy_violations}")
            expected_handlers = ["omegamorph", "renamed-slot", *expected_canonical_schemes]
            require_condition(
                rendered_info["OMEGAMORPHURLHandlers"] == expected_handlers,
                f"{name} canonical handlers must be {expected_handlers}",
            )
            require_condition(
                rendered_info["OMEGAMORPHCanonicalProductURIScheme"] == expected_canonical_uri,
                f"{name} canonical URI marker must be {expected_canonical_uri!r}",
            )
        classes += 1
        print("PASS: canonical URI-invalid and URI-valid product policy metadata")

        for invalid_product in ("9lives", "a" * 65, "", "livemorph"):
            try:
                plist_prepare.render(template, policy_env("invalid", invalid_product), None)
            except plist_prepare.ConfigurationError:
                continue
            raise AssertionError(f"invalid/primary product id was accepted: {invalid_product!r}")
        for invalid_canonical in ("livemorph", "morph", "9lives", "a" * 65):
            try:
                plist_prepare.render(template, env, invalid_canonical)
            except plist_prepare.ConfigurationError:
                continue
            raise AssertionError(f"invalid/primary canonical id was accepted: {invalid_canonical!r}")
        classes += 1
        print("PASS: malformed and primary product identifiers fail closed")

        bogus_info = plistlib.loads((root / "packaging" / "Info.plist").read_bytes())
        bogus_info["OMEGAMORPHURLHandlers"] = ["omegamorph", "foreign-scheme"]
        bogus_violations = validate_info(
            bogus_info,
            source=True,
            configured_product="secondary",
            expected_canonical=None,
            local_networking=True,
            label="ios-foreign-handler-policy",
        )
        require_condition(
            any("OMEGAMORPHURLHandlers" in violation for violation in bogus_violations),
            "foreign URL handler metadata was not caught",
        )
        classes += 1
        print("PASS: foreign URL handler metadata is rejected")

        issued = datetime(2026, 1, 1, tzinfo=timezone.utc)
        expires = datetime(2030, 1, 1, tzinfo=timezone.utc)
        audited_now = datetime(2026, 6, 1, tzinfo=timezone.utc)
        profile_cases = (
            (
                "app-store",
                {"ExpirationDate": expires, "CreationDate": issued,
                 "TeamIdentifier": ["TEAM1234ABC"]},
                [],
            ),
            (
                "enterprise",
                {"ExpirationDate": expires, "CreationDate": issued,
                 "TeamIdentifier": ["TEAM1234ABC"], "ProvisionsAllDevices": True},
                [],
            ),
            (
                "ad-hoc",
                {"ExpirationDate": expires, "CreationDate": issued,
                 "TeamIdentifier": ["TEAM1234ABC"],
                 "ProvisionedDevices": ["device-uuid-1", "device-uuid-2"]},
                ["ad-hoc provisioning profile limits installation to 2 registered devices"],
            ),
            (
                "no-devices",
                {"ExpirationDate": expires, "CreationDate": issued,
                 "TeamIdentifier": ["TEAM1234ABC"], "ProvisionedDevices": []},
                ["lists no provisioned devices"],
            ),
            (
                "expired",
                {"ExpirationDate": issued, "CreationDate": issued,
                 "TeamIdentifier": ["TEAM1234ABC"], "ProvisionsAllDevices": True},
                ["expired"],
            ),
            (
                "no-team",
                {"ExpirationDate": expires, "CreationDate": issued},
                ["TeamIdentifier"],
            ),
        )
        for name, profile_fixture, expected_messages in profile_cases:
            profile_violations = validate_profile(profile_fixture, BUNDLE_IDENTIFIER, now=audited_now)
            for message in expected_messages:
                require_condition(
                    any(message in violation for violation in profile_violations),
                    f"profile case {name} did not report {message!r}: {profile_violations}",
                )
            if not expected_messages:
                require_not(profile_violations, f"profile case {name} failed: {profile_violations}")
        classes += 1
        print("PASS: provisioning profiles classify App Store/enterprise/ad-hoc with honest device limits")

        env = root / ".env"
        bad_api_url = "https" + "://" + "example.test/"
        bad_env = temporary / "bad.env"
        bad_env.write_text(
            env.read_text(encoding="utf-8").replace(
                "OMEGAMORPH_API_URL=", "OMEGAMORPH_API_URL=" + bad_api_url
            ),
            encoding="utf-8",
        )
        if not validate_source(root, bad_env, None):
            raise AssertionError("remote HTTP was not caught")
        classes += 1

        insecure = original.replace(
            '<key>NSAllowsArbitraryLoads</key>\n        <false/>',
            '<key>NSAllowsArbitraryLoads</key>\n        <true/>', 1,
        )
        if "<key>NSAllowsArbitraryLoads</key>\n        <true/>" not in insecure:
            raise AssertionError("could not build insecure plist fixture")
        output.write_text(insecure, encoding="utf-8")
        if not any("NSAllowsArbitraryLoads" in violation for violation in validate_source(root, env, None)):
            raise AssertionError("arbitrary ATS load was not caught")
        output.write_text(original, encoding="utf-8")
        classes += 1

        no_microphone = original.replace(
            '<key>NSMicrophoneUsageDescription</key>\n    <string>OmegaMorph uses the microphone to capture audio for the realtime transformation session you start.</string>\n',
            '',
        )
        if "NSMicrophoneUsageDescription" in no_microphone:
            raise AssertionError("could not build missing microphone fixture")
        output.write_text(no_microphone, encoding="utf-8")
        if not any("NSMicrophoneUsageDescription" in violation for violation in validate_source(root, env, None)):
            raise AssertionError("missing microphone usage description was not caught")
        output.write_text(original, encoding="utf-8")
        classes += 1

        stale_product = original.replace("<string>secondary</string>", "<string>livemorph</string>", 1)
        output.write_text(stale_product, encoding="utf-8")
        if not any("primary product" in violation or "declared URL schemes" in violation
                   for violation in validate_source(root, env, None)):
            raise AssertionError("primary product scheme was not caught")
        output.write_text(original, encoding="utf-8")
        classes += 1

        icon_manifest = root / "packaging/ios/Assets.xcassets/AppIcon.appiconset/Contents.json"
        original_manifest = icon_manifest.read_text(encoding="utf-8")
        atexit.register(lambda: output.write_text(original, encoding="utf-8"))
        atexit.register(lambda: icon_manifest.write_text(original_manifest, encoding="utf-8"))
        icon_manifest.write_text(original_manifest.replace('"AppIcon-iphone-20@2x.png"', '"missing.png"'), encoding="utf-8")
        if not any("missing icon" in violation or "must reference" in violation or "unexpected" in violation
                   for violation in validate_source(root, env, None)):
            raise AssertionError("wrong icon manifest was not caught")
        icon_manifest.write_text(original_manifest, encoding="utf-8")
        classes += 1

        info = plistlib.loads(original.encode("utf-8"))
        info["CFBundleExecutable"] = "OmegaMorph"
        info["MinimumOSVersion"] = "16.0"
        info["DTPlatformName"] = "iphoneos"
        info["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
        app = temporary / "OmegaMorph.app"
        app.mkdir()
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        (app / "OmegaMorph").write_bytes(b"\xcf\xfa\xed\xfe" + b"fake-arm64")
        (app / "OmegaMorph").chmod(0o755)
        (app / "Assets.car").write_bytes(b"fake-car")
        (app / "embedded.mobileprovision").write_bytes(b"fake-profile")
        (app / "_CodeSignature").mkdir()
        (app / "_CodeSignature" / "CodeResources").write_bytes(b"fake-resources")
        baseline_bundle = validate_bundle(
            app, metadata_only=True, configured_product="secondary", canonical=None,
            local_networking=True, cmake_cache=None, label=str(app)
        )
        if baseline_bundle:
            raise AssertionError(f"clean static bundle fixture failed: {baseline_bundle}")
        classes += 1

        broken = copy.deepcopy(info)
        broken["DTPlatformName"] = "iphonesimulator"
        (app / "Info.plist").write_bytes(plistlib.dumps(broken))
        if not any("DTPlatformName" in violation for violation in validate_bundle(
            app, metadata_only=True, configured_product="secondary", canonical=None,
            local_networking=True, cmake_cache=None, label=str(app)
        )):
            raise AssertionError("simulator platform was not caught")
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        (app / "OmegaMorph").write_bytes(b"\x7fELF")
        if not any("Mach-O" in violation for violation in validate_bundle(
            app, metadata_only=True, configured_product="secondary", canonical=None,
            local_networking=True, cmake_cache=None, label=str(app)
        )):
            raise AssertionError("non-Mach-O executable was not caught")
        (app / "OmegaMorph").write_bytes(b"\xcf\xfa\xed\xfe")
        (app / "Assets.car").unlink()
        if not any("Assets.car" in violation for violation in validate_bundle(
            app, metadata_only=True, configured_product="secondary", canonical=None,
            local_networking=True, cmake_cache=None, label=str(app)
        )):
            raise AssertionError("missing compiled asset catalog was not caught")
        classes += 1

        (app / "OmegaMorph").write_bytes(b"\xcf\xfa\xed\xfe" + b"arm64")
        (app / "Assets.car").write_bytes(b"car")

        zip_path = temporary / "OmegaMorph.ipa"
        with zipfile.ZipFile(zip_path, "w") as archive:
            archive.write(app / "Info.plist", "Payload/OmegaMorph.app/Info.plist")
            archive.write(app / "OmegaMorph", "Payload/OmegaMorph.app/OmegaMorph")
            archive.write(app / "Assets.car", "Payload/OmegaMorph.app/Assets.car")
            archive.write(
                app / "embedded.mobileprovision", "Payload/OmegaMorph.app/embedded.mobileprovision"
            )
            archive.write(
                app / "_CodeSignature/CodeResources", "Payload/OmegaMorph.app/_CodeSignature/CodeResources"
            )
        ipa_violations = validate_ipa(zip_path, metadata_only=True, configured_product="secondary", canonical=None,
                                  local_networking=True, work_dir=temporary, cmake_cache=None)
        if ipa_violations:
            raise AssertionError(f"clean IPA metadata archive failed: {ipa_violations}")
        classes += 1
        malicious = temporary / "Malicious.ipa"
        with zipfile.ZipFile(malicious, "w") as archive:
            archive.writestr("../evil", b"bad")
        if not validate_ipa(malicious, metadata_only=True, configured_product="secondary", canonical=None,
                           local_networking=True, work_dir=temporary, cmake_cache=None):
            raise AssertionError("IPA path traversal was not caught")
        classes += 1

        if not validate_ipa(zip_path, metadata_only=False, configured_product="secondary", canonical=None,
                           local_networking=True, work_dir=temporary, cmake_cache=None):
            raise AssertionError("native Apple gate is not enforced on this Linux host")
        classes += 1
        output.write_text(original, encoding="utf-8")
        icon_manifest.write_text(original_manifest, encoding="utf-8")
        return classes


def selftest_work_directory() -> str | None:
    work = os.environ.get("OMEGAMORPH_IOS_SELFTEST_WORK")
    if work:
        Path(work).mkdir(parents=True, exist_ok=True)
        return work
    return None


def validate_named_product(canonical: str | None) -> str | None:
    if not canonical:
        return None
    plist_prepare.validate_product_id(canonical, "canonical product id")
    return canonical


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="mode", required=True)

    source = subparsers.add_parser("source", help="validate packaging/Info.plist and Assets.xcassets")
    source.add_argument("--root", type=Path, default=APP_ROOT)
    source.add_argument("--env-file", type=Path)
    source.add_argument("--canonical-product-id")

    for mode, help_text in (
        ("bundle", "validate an .app"),
        ("ipa", "validate an .ipa"),
    ):
        parser_bundle = subparsers.add_parser(mode, help=help_text)
        parser_bundle.add_argument("path", type=Path)
        parser_bundle.add_argument("--env-file", type=Path, help="defaults to ROOT/.env")
        parser_bundle.add_argument("--canonical-product-id")
        parser_bundle.add_argument("--metadata-only", action="store_true")
        parser_bundle.add_argument("--cmake-cache", type=Path)
        parser_bundle.add_argument("--work-dir", type=Path)

    parser_selftest = subparsers.add_parser("selftest", help="run positive and negative validation classes")
    arguments = parser.parse_args()
    try:
        canonical = validate_named_product(getattr(arguments, "canonical_product_id", None))
        if arguments.mode in {"bundle", "ipa"}:
            configured_product, local_networking = product_and_local_networking(
                (arguments.env_file or (APP_ROOT / ".env")).resolve()
            )
    except (
        OSError,
        plist_prepare.ConfigurationError,
    ) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    violations: list[str] = []
    if arguments.mode == "source":
        env_file = arguments.env_file or arguments.root.resolve() / ".env"
        violations = validate_source(arguments.root, env_file, canonical)
        title = "iOS source metadata/icon validation"
    elif arguments.mode == "bundle":
        violations = validate_bundle(
            arguments.path, metadata_only=arguments.metadata_only,
            configured_product=configured_product,
            canonical=canonical, local_networking=local_networking,
            cmake_cache=arguments.cmake_cache, label=str(arguments.path),
        )
        title = f"iOS bundle validation ({arguments.path})"
    elif arguments.mode == "ipa":
        violations = validate_ipa(
            arguments.path, metadata_only=arguments.metadata_only,
            configured_product=configured_product,
            canonical=canonical, local_networking=local_networking,
            work_dir=arguments.work_dir, cmake_cache=arguments.cmake_cache,
        )
        title = f"iOS IPA validation ({arguments.path})"
    else:
        classes = selftest()
        print(f"SELFTEST PASS: {classes} iOS packaging validation classes verified")
        return 0

    for violation in violations:
        print(f"VIOLATION: {violation}")
    if violations:
        print(f"FAIL: {len(violations)} {title} violation(s)")
        return 1
    print(f"PASS: {title}")
    return 0


if __name__ == "__main__":
    sys.exit(main())