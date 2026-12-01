import json
import os
import re
import sys

KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def parse_dotenv(path):
    values = {}
    with open(path, encoding="utf-8-sig") as handle:
        for number, original in enumerate(handle, 1):
            line = original.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[7:].lstrip()
            if "=" not in line:
                raise ValueError(f"{path}:{number}: expected KEY=VALUE")
            key, raw = line.split("=", 1)
            key = key.strip()
            if not KEY_RE.fullmatch(key):
                raise ValueError(f"{path}:{number}: invalid variable name")
            raw = raw.lstrip()
            if raw.startswith('"'):
                try:
                    value, end = json.JSONDecoder().raw_decode(raw)
                except (ValueError, json.JSONDecodeError) as exc:
                    raise ValueError(f"{path}:{number}: invalid double-quoted value: {exc}") from exc
                trailing = raw[end:].strip()
                if trailing and not trailing.startswith("#"):
                    raise ValueError(f"{path}:{number}: unexpected content after quoted value")
            elif raw.startswith("'"):
                end = raw.find("'", 1)
                if end < 0:
                    raise ValueError(f"{path}:{number}: unterminated single-quoted value")
                value = raw[1:end]
                trailing = raw[end + 1:].strip()
                if trailing and not trailing.startswith("#"):
                    raise ValueError(f"{path}:{number}: unexpected content after quoted value")
            else:
                value = re.sub(r"\s+#.*$", "", raw).strip()
            values[key] = value
    return values


def main():
    if len(sys.argv) < 3:
        raise SystemExit("usage: with_dotenv.py ENV_FILE COMMAND [ARG ...]")
    for key, value in parse_dotenv(sys.argv[1]).items():
        os.environ.setdefault(key, value)
    os.execvp(sys.argv[2], sys.argv[2:])


if __name__ == "__main__":
    main()
