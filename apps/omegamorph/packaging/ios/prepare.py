#!/usr/bin/env python3
"""Render the iOS Info.plist from the same product configuration used by CMake.

URL schemes are bundle metadata.  This tool never claims to register a scheme in
an already installed application; changed output requires a rebuild/reinstall.
"""

from __future__ import annotations

import argparse
import ipaddress
import os
from pathlib import Path
import plistlib
import re
import sys
import tempfile
from urllib.parse import urlsplit

PRODUCT_RE = re.compile(r"[A-Za-z][A-Za-z0-9_-]{0,63}\Z")
SCHEME_RE = re.compile(r"[a-z][a-z0-9+.-]{0,62}\Z")
PRIMARY_SCHEMES = frozenset({"livemorph", "lm", "morph", "live-morph"})
APPLICATION_SCHEME = "omegamorph"
TOKEN_RE = re.compile(r"@[A-Z][A-Z0-9_]*@")


class ConfigurationError(ValueError):
    pass


def validate_product_id(value: str, label: str) -> str:
    """Validate the packaged product identity and return its normalized form.

    CMake accepts 1-64 identifiers with letters/digits/underscores/dashes.
    URI-invalid characters are not fatal here; the caller omits the product URL
    scheme and still renders explicit omegaMorph-only handler metadata.
    """
    if not PRODUCT_RE.fullmatch(value):
        raise ConfigurationError(
            f"{label} must be a 1-64 character identifier beginning with a letter "
            "and containing only letters, digits, underscores, or dashes"
        )
    if value.lower() in PRIMARY_SCHEMES:
        raise ConfigurationError(f"{label} must identify the OmegaMorph secondary product slot")
    return value.lower()


def product_uri_scheme(value: str) -> str:
    """Return a valid lowercase URI scheme, or an empty string when unsupported."""
    scheme = value.strip().lower()
    return scheme if SCHEME_RE.fullmatch(scheme) else ""


def parse_env(path: Path) -> dict[str, str]:
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError as error:
        raise ConfigurationError(f"cannot read environment file {path}: {error}") from error
    values: dict[str, str] = {}
    for line_number, original in enumerate(lines, 1):
        match = re.match(r"^[ \t]*(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=(.*)$", original)
        if not match:
            continue
        name, value = match.groups()
        if name in values:
            raise ConfigurationError(f"{path}:{line_number}: duplicate {name}")
        value = re.sub(r"[ \t]+#.*$", "", value).strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        elif value.startswith(("\"", "'")) or value.endswith(("\"", "'")):
            raise ConfigurationError(f"{path}:{line_number}: unmatched quote in {name}")
        values[name] = value
    return values


def validate_api_url(value: str) -> bool:
    """Validate like CMake and return whether local networking is needed."""
    try:
        parsed = urlsplit(value)
        port = parsed.port
    except ValueError as error:
        raise ConfigurationError(f"OMEGAMORPH_API_URL is invalid: {error}") from error
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        raise ConfigurationError("OMEGAMORPH_API_URL must be an absolute HTTP(S) origin")
    if parsed.username is not None or parsed.password is not None:
        raise ConfigurationError("OMEGAMORPH_API_URL must not contain credentials")
    if parsed.path not in {"", "/"} or parsed.query or parsed.fragment:
        raise ConfigurationError("OMEGAMORPH_API_URL must be an origin without path, query, or fragment")
    if port is not None and not 1 <= port <= 65535:
        raise ConfigurationError("OMEGAMORPH_API_URL port must be between 1 and 65535")
    host = parsed.hostname.rstrip(".").lower()
    try:
        loopback = ipaddress.ip_address(host).is_loopback
    except ValueError:
        loopback = host == "localhost"
    if parsed.scheme == "http" and not loopback:
        raise ConfigurationError("OMEGAMORPH_API_URL requires HTTPS except for loopback development origins")
    return parsed.scheme == "http"


def url_type(role: str, name: str, scheme: str) -> str:
    return (
        "        <dict>\n"
        "            <key>CFBundleTypeRole</key>\n"
        f"            <string>{role}</string>\n"
        "            <key>CFBundleURLName</key>\n"
        f"            <string>{name}</string>\n"
        "            <key>CFBundleURLSchemes</key>\n"
        "            <array>\n"
        f"                <string>{scheme}</string>\n"
        "            </array>\n"
        "        </dict>\n"
    )


def render(template: Path, env_file: Path, canonical_product_id: str | None) -> tuple[str, dict[str, str]]:
    env = parse_env(env_file)
    product_id = env.get("OMEGAMORPH_PRODUCT_ID", "secondary")
    product_normalized = validate_product_id(product_id, "OMEGAMORPH_PRODUCT_ID")
    canonical_id = canonical_product_id or ""
    canonical_normalized = (
        validate_product_id(canonical_id, "canonical product id") if canonical_id else ""
    )

    api_url = env.get("OMEGAMORPH_API_URL", "")
    if not api_url:
        raise ConfigurationError(f"{env_file} must define OMEGAMORPH_API_URL")
    local_networking = validate_api_url(api_url)

    product_scheme = product_uri_scheme(product_id)
    canonical_scheme = product_uri_scheme(canonical_id)
    handler_schemes = [APPLICATION_SCHEME]
    if product_scheme and product_scheme != APPLICATION_SCHEME:
        handler_schemes.append(product_scheme)
    if canonical_scheme and canonical_scheme not in handler_schemes:
        handler_schemes.append(canonical_scheme)

    product_entry = "" if not product_scheme or product_scheme == APPLICATION_SCHEME else url_type(
        "Viewer", "org.omegamorph.app.payment.product", product_scheme
    )
    canonical_entry = "" if not canonical_scheme or canonical_scheme in {APPLICATION_SCHEME, product_scheme} else url_type(
        "Viewer", "org.omegamorph.app.payment.canonical", canonical_scheme
    )
    handler_list = "\n".join(f"        <string>{scheme}</string>" for scheme in handler_schemes)
    replacements = {
        "@OMEGAMORPH_PRODUCT_ID@": product_id,
        "@OMEGAMORPH_CANONICAL_PRODUCT_ID@": canonical_id,
        "@OMEGAMORPH_PRODUCT_SCHEME@": product_scheme,
        "@OMEGAMORPH_CANONICAL_SCHEME@": canonical_scheme,
        "@OMEGAMORPH_PRODUCT_URL_TYPE@": product_entry,
        "@OMEGAMORPH_CANONICAL_URL_TYPE@": canonical_entry,
        "@OMEGAMORPH_URL_HANDLER_LIST@": handler_list,
        "@OMEGAMORPH_LOCAL_NETWORKING@": "<true/>" if local_networking else "<false/>",
    }
    try:
        text = template.read_text(encoding="utf-8")
    except OSError as error:
        raise ConfigurationError(f"cannot read plist template {template}: {error}") from error
    for token, value in replacements.items():
        text = text.replace(token, value)
    unresolved = TOKEN_RE.findall(text)
    if unresolved:
        raise ConfigurationError(f"unresolved plist template token(s): {', '.join(unresolved)}")
    try:
        plist = plistlib.loads(text.encode("utf-8"))
    except (plistlib.InvalidFileException, ValueError) as error:
        raise ConfigurationError(f"rendered property list is invalid: {error}") from error
    if not isinstance(plist, dict):
        raise ConfigurationError("rendered property list root is not a dictionary")
    facts = {
        "product_id": product_id,
        "product_normalized": product_normalized,
        "product_uri_scheme": product_scheme,
        "canonical_product_id": canonical_id,
        "canonical_normalized": canonical_normalized,
        "canonical_uri_scheme": canonical_scheme,
        "url_handlers": ",".join(handler_schemes),
        "local_networking": str(local_networking).lower(),
    }
    return text, facts


def atomic_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary_name = None
    try:
        with tempfile.NamedTemporaryFile(
            "w", encoding="utf-8", dir=path.parent, prefix=f".{path.name}.", delete=False
        ) as stream:
            temporary_name = stream.name
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary_name, path)
    finally:
        if temporary_name and os.path.exists(temporary_name):
            os.unlink(temporary_name)


def main() -> int:
    script_dir = Path(__file__).resolve().parent
    default_root = script_dir.parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=default_root, help="OmegaMorph application source root")
    parser.add_argument("--env-file", type=Path, help="defaults to ROOT/.env")
    parser.add_argument("--template", type=Path, default=script_dir / "Info.plist.in")
    parser.add_argument("--output", type=Path, help="defaults to ROOT/packaging/Info.plist")
    parser.add_argument(
        "--canonical-product-id",
        help="backend-confirmed canonical slot identity; a distinct scheme must be declared in this build",
    )
    parser.add_argument("--check", action="store_true", help="fail if output differs; never modify it")
    arguments = parser.parse_args()
    root = arguments.root.resolve()
    env_file = (arguments.env_file or root / ".env").resolve()
    output = (arguments.output or root / "packaging" / "Info.plist").resolve()
    try:
        text, facts = render(arguments.template.resolve(), env_file, arguments.canonical_product_id)
        if arguments.check:
            try:
                current = output.read_text(encoding="utf-8")
            except OSError as error:
                raise ConfigurationError(f"cannot read expected output {output}: {error}") from error
            if current != text:
                raise ConfigurationError(
                    f"{output} is stale for {env_file}; regenerate it and rebuild/reinstall the app"
                )
        else:
            atomic_write(output, text)
    except ConfigurationError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    action = "validated" if arguments.check else "wrote"
    print(
        f"PASS: {action} {output}; configured product={facts['product_id']!r}, "
        f"normalized={facts['product_normalized']!r}, "
        f"uriScheme={facts['product_uri_scheme'] or 'omegamorph-only'!r}, "
        f"urlHandlers={facts['url_handlers']!r}, localNetworking={facts['local_networking']}"
    )
    if not facts["product_uri_scheme"]:
        print(
            f"NOTE: {facts['product_id']!r} is not a valid URI scheme; iOS metadata is omegamorph-only "
            "and adds no product handler"
        )
    if facts["canonical_product_id"]:
        print(
            f"Canonical product={facts['canonical_product_id']!r}, "
            f"scheme={facts['canonical_uri_scheme'] or 'omegamorph-only'!r}; rebuild and reinstall required"
        )
        if not facts["canonical_uri_scheme"]:
            print(
                f"NOTE: canonical product id {facts['canonical_product_id']!r} is not a valid URI scheme "
                "and its handler is omitted"
            )
    else:
        print("No distinct canonical product scheme declared; bootstrap cannot add one after installation")
    return 0


if __name__ == "__main__":
    sys.exit(main())
