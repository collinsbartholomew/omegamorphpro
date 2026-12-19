#!/usr/bin/env python3
"""Generate the VM environment file for the LiveMorph backend.

Values come from the deployment values in the root ``deploy_kaggle.py``
script, with the production overrides applied on top:

* ``RUST_ENV=production`` and every fail-closed guard enabled
* loopback bind, ``PUBLIC_BASE_URL`` pointed at ``morph.omegarevelation.com``
* the OAuth / Paystack callbacks pointed at the same domain
* a TLS-enforced loopback MongoDB URI that pins the private CA
* fresh random ``JWT_SECRET`` / ``OTP_PEPPER`` / ``ADMIN_SECRET`` /
  ``MONGO_PASSWORD`` (``deploy_kaggle.py`` ships dev values that production
  refuses to boot with)

Usage::

    python3 deploy/make-env.py -o /tmp/vm-backend.env

The output is chmod 600 and must never be committed.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import secrets
import sys

DOMAIN = "morph.omegarevelation.com"
HERE = pathlib.Path(__file__).resolve().parent


def load_kaggle_env(repo_root: pathlib.Path) -> dict[str, str]:
    src = (repo_root / "deploy_kaggle.py").read_text()
    match = re.search(r"ENV_VARS = (\{.*?\n\})", src, re.S)
    if not match:
        sys.exit("ENV_VARS not found in deploy_kaggle.py")
    block = match.group(1).replace("str(BACKEND_PORT)", "3874")
    return eval(block, {})  # noqa: S307 - trusted, in-repo literal


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("-o", "--output", default="/tmp/vm-backend.env")
    args = ap.parse_args()

    repo_root = HERE.parent.parent
    env = load_kaggle_env(repo_root)

    mongo_password = secrets.token_urlsafe(24)
    env.update(
        {
            # production posture
            "RUST_ENV": "production",
            "HOST": "127.0.0.1",
            "PORT": "3874",
            "PUBLIC_BASE_URL": f"https://{DOMAIN}",
            "RUST_LOG": "info,livemorph_backend=info",
            "ALLOW_MANUAL_PAYMENTS": "false",
            "ALLOW_CREDITS_ADJUST": "false",
            "LOG_OTP_CODES": "false",
            "TRUSTED_PROXY_IPS": "127.0.0.1",
            "MAX_CONCURRENT_SESSIONS": "1",
            # the shipped catalog economics require this rate
            "CREDITS_PER_SECOND": "6.0",
            # TLS-enforced loopback MongoDB, pinned to the private CA
            "MONGODB_URI": (
                f"mongodb://livemorph:{mongo_password}@127.0.0.1:27017/livemorph"
                "?tls=true&tlsCAFile=/etc/livemorph/mongo/ca.pem"
                f"&directConnection=true&authSource=admin"
            ),
            "MONGODB_DB": "livemorph",
            "MONGODB_DB_SECONDARY": "secondary",
            # public callbacks
            "GOOGLE_REDIRECT_URI": f"https://{DOMAIN}/api/v1/auth/oauth/google/callback",
            "PAYSTACK_CALLBACK_URL": f"https://{DOMAIN}/api/v1/payments/callback/paystack",
            "PAYSTACK_WEBHOOK_URL": f"https://{DOMAIN}/api/v1/payments/webhook/paystack",
            # Payment provider rails. Empty values keep the rail switched off;
            # fill the keys to switch it on (see backend/.env.example).
            # Production also requires NOWPAYMENTS_IPN_SECRET as soon as
            # NOWPAYMENTS_API_KEY is set. Preserve the source value, otherwise
            # a key present in the source config is guaranteed to fail the
            # production gate; empty means crypto checkout stays off.
            "NOWPAYMENTS_API_KEY": env.get("NOWPAYMENTS_API_KEY", ""),
            "NOWPAYMENTS_IPN_CALLBACK_URL": (
                f"https://{DOMAIN}/api/v1/payments/webhook/nowpayments"
            ),
            "NOWPAYMENTS_IPN_SECRET": env.get("NOWPAYMENTS_IPN_SECRET", ""),
            "NOWPAYMENTS_DEFAULT_PAY_CURRENCY": "usdttrc20",
            # v4 credentials from Dashboard -> "Switch to v4 live API keys".
            "FLUTTERWAVE_CLIENT_ID": env.get("FLUTTERWAVE_CLIENT_ID", ""),
            "FLUTTERWAVE_CLIENT_SECRET": env.get("FLUTTERWAVE_CLIENT_SECRET", ""),
            "FLUTTERWAVE_WEBHOOK_SECRET_HASH": env.get(
                "FLUTTERWAVE_WEBHOOK_SECRET_HASH", ""
            ),
            # Merchant card-encryption key (Dashboard -> Settings -> APIs),
            # Base64 of the 32-byte AES-256 key. Server-side ONLY: it is never
            # compiled into any client binary. Empty keeps the card rail off.
            "FLUTTERWAVE_ENCRYPTION_KEY": env.get("FLUTTERWAVE_ENCRYPTION_KEY", ""),
            # fresh secrets
            "JWT_SECRET": secrets.token_urlsafe(48),
            "OTP_PEPPER": secrets.token_urlsafe(32),
            "ADMIN_SECRET": secrets.token_urlsafe(32),
            "MONGO_PASSWORD": mongo_password,
        }
    )

    out = pathlib.Path(args.output)
    out.write_text("".join(f"{k}={v}\n" for k, v in env.items()))
    out.chmod(0o600)
    print(f"wrote {out} ({len(env)} keys, mode 600)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
