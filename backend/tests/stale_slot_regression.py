import json
import os
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import websocket

BASE = os.environ.get("BASE", "http://127.0.0.1:3874").rstrip("/")
MONGODB_URI = os.environ.get("MONGODB_URI", "mongodb://127.0.0.1:27017")
MONGODB_DB = os.environ.get("MONGODB_DB", "livemorph")
host = urllib.parse.urlsplit(MONGODB_URI).hostname
if host not in {"127.0.0.1", "localhost", "::1"} and os.environ.get("LIVEMORPH_TEST_ALLOW_REMOTE_DB") != "1":
    raise SystemExit("refusing stale-slot test against non-loopback MongoDB; set LIVEMORPH_TEST_ALLOW_REMOTE_DB=1 only for a disposable database")
parts = urllib.parse.urlsplit(MONGODB_URI)
database_path = parts.path.rstrip("/") or f"/{MONGODB_DB}"
parts = parts._replace(path=database_path)
mongo = urllib.parse.urlunsplit(parts)
email = f"slot_{time.time_ns()}@test.local"

def request(path, payload=None, token=None):
    headers = {"X-Frontend-Id": "livemorph", "X-Client-Product": "livemorph"}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(BASE + path, data=data, headers=headers, method="POST" if payload is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            return response.status, json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as exc:
        raw = exc.read() or b"{}"
        try:
            body = json.loads(raw)
        except Exception:
            body = {"raw": raw.decode(errors="replace")}
        return exc.code, body

def realtime_status(token):
    url = BASE.replace("http", "ws", 1) + "/api/v1/realtime?model=lucy-2.1&tier=standard"
    headers = ["X-Frontend-Id: livemorph", "X-Client-Product: livemorph", f"Authorization: Bearer {token}"]
    try:
        connection = websocket.create_connection(url, header=headers, timeout=20)
        connection.close()
        return 101
    except websocket.WebSocketBadStatusException as exc:
        return exc.status_code

_, registered = request("/api/v1/auth/register", {"email": email, "password": "TestPass123!", "display_name": "Slot Test", "accepted_terms": True})
token = registered["access_token"]
uid = registered.get("user", {}).get("id") or registered.get("user_id")
if not uid:
    raise SystemExit("registration did not return a user id")
quoted_uid = json.dumps(uid)
try:
    subprocess.run(["mongosh", mongo, "--quiet", "--eval", f"db.users.updateOne({{_id:{quoted_uid}}},{{$set:{{active_sessions:1}}}})"], check=True, stdout=subprocess.DEVNULL)
    code = realtime_status(token)
    remaining = subprocess.check_output(["mongosh", mongo, "--quiet", "--eval", f"print(db.users.findOne({{_id:{quoted_uid}}}).active_sessions)"], text=True).strip()
    print(f"status={code} active_sessions={remaining}")
    if code != 429 or remaining != "1":
        raise SystemExit("stale counter was reset or session admitted")
finally:
    subprocess.run(["mongosh", mongo, "--quiet", "--eval", f"db.morph_sessions.deleteMany({{user_id:{quoted_uid}}})"], stdout=subprocess.DEVNULL)
    subprocess.run(["mongosh", mongo, "--quiet", "--eval", f"db.credit_ledger.deleteMany({{user_id:{quoted_uid}}})"], stdout=subprocess.DEVNULL)
    subprocess.run(["mongosh", mongo, "--quiet", "--eval", f"db.refresh_tokens.deleteMany({{user_id:{quoted_uid}}})"], stdout=subprocess.DEVNULL)
    subprocess.run(["mongosh", mongo, "--quiet", "--eval", f"db.users.deleteOne({{_id:{quoted_uid}}})"], stdout=subprocess.DEVNULL)
print("stale counter preserved and connection rejected")
