# Kaggle notebook script — clone LiveMorph, build the Rust backend, run it
# against a local MongoDB, and expose the API through ngrok.
#
# How to use:
#   1. Kaggle notebook -> Settings -> enable "Internet".
#   2. Kaggle Secrets: add NGROK_AUTH_TOKEN (from ngrok.com dashboard).
#      Optional: DECART_API_KEY (enables realtime WS proxying),
#                GITHUB_TOKEN (only if the repo is private).
#   3. Paste each `# %%` block below into its own notebook cell, run top to
#      bottom. Every step prints a === STEP n === banner and streams its
#      logs, so you can watch the whole build/deploy live in the cell output.
#
# SECURITY: the ngrok URL is PUBLIC — anyone with it can call this throwaway
# demo API. The script generates a fresh JWT_SECRET/OTP_PEPPER, so nothing
# real is exposed. Never add real payment/SMTP secrets to this notebook.

# %%
# %% STEP 0 — parameters & secrets
import base64, os, secrets, shlex, socket, subprocess, sys, time, json

REPO_URL = "https://github.com/collinsbartholomew/omegamorphpro.git"
CARGO_BUILD_TIMEOUT = int(os.environ.get("CARGO_BUILD_TIMEOUT", "3600"))
# When launched via `remote-bridge run`, the repo itself is synced to the
# remote dir — detect that and use it instead of cloning again.
_SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.dirname(_SCRIPT_DIR) if os.path.isdir(os.path.join(_SCRIPT_DIR, "..", "backend", "src")) \
    else "/kaggle/working/livemorph-demo"
BACKEND = os.path.join(WORK, "backend")
PORT = 3874

def _redact_text(value):
    """Keep Kaggle credentials out of notebook command output."""
    text = str(value)
    for name in ("NGROK_TOKEN", "DECART_KEY", "GH_TOKEN"):
        secret = globals().get(name)
        if secret:
            text = text.replace(str(secret), "<redacted>")
    return text


def _kill_process_group(pid, sig=15):
    try:
        os.killpg(int(pid), sig)
    except (ProcessLookupError, PermissionError, OSError):
        pass


def _run_process_group(cmd, timeout=None, kill_grace=5, **kwargs):
    """Run with a process-group TERM/KILL deadline, including descendants."""
    capture_output = kwargs.pop("capture_output", False)
    check = kwargs.pop("check", False)
    if capture_output:
        kwargs["stdout"] = subprocess.PIPE
        kwargs["stderr"] = subprocess.PIPE
    kwargs.pop("start_new_session", None)
    proc = subprocess.Popen(cmd, start_new_session=True, **kwargs)
    try:
        out, err = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        _kill_process_group(proc.pid, 15)
        try:
            out, err = proc.communicate(timeout=kill_grace)
        except subprocess.TimeoutExpired:
            _kill_process_group(proc.pid, 9)
            out, err = proc.communicate()
        else:
            # The direct child may exit on TERM while a descendant survives.
            _kill_process_group(proc.pid, 9)
        raise subprocess.TimeoutExpired(cmd, timeout, output=out, stderr=err) from exc
    if check and proc.returncode != 0:
        raise subprocess.CalledProcessError(proc.returncode, cmd, output=out, stderr=err)
    return subprocess.CompletedProcess(cmd, proc.returncode, out, err)


def sh(cmd, **kw):
    """Run a command with live, credential-redacted notebook output."""
    display = shlex.join(cmd) if isinstance(cmd, (list, tuple)) else cmd
    print(f"\n$ {_redact_text(display)}", flush=True)
    return _run_process_group(cmd, shell=isinstance(cmd, str), **kw)


def _git_env():
    """Authenticate Git without placing the token in the URL or process argv."""
    env = os.environ.copy()
    if GH_TOKEN:
        basic = base64.b64encode(f"x-access-token:{GH_TOKEN}".encode()).decode()
        env["GIT_CONFIG_COUNT"] = "1"
        env["GIT_CONFIG_KEY_0"] = "http.https://github.com/.extraheader"
        env["GIT_CONFIG_VALUE_0"] = f"AUTHORIZATION: basic {basic}"
    return env


def write_private_env(path, values):
    """Write backend secrets with mode 0600 from creation onward."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)  # Also fix permissions when the file already existed.
    with os.fdopen(fd, "w") as handle:
        for key, value in values.items():
            handle.write(f"{key}={value}\n")


def _write_private_text(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w") as handle:
        handle.write(text)


def _process_identity(pid):
    try:
        with open(f"/proc/{int(pid)}/stat") as handle:
            raw = handle.read()
        closing_paren = raw.rfind(")")
        if closing_paren < 0:
            return None
        fields = raw[closing_paren + 2:].split()
        if fields[0] == "Z":
            return None
        start_time = fields[19]
        return {
            "pid": int(pid),
            "start_time": start_time,
            "exe": os.readlink(f"/proc/{int(pid)}/exe"),
        }
    except (OSError, ValueError, IndexError):
        return None


def build_backend():
    """Require a successful locked, single-job Cargo build and executable."""
    build_env = os.environ.copy()
    build_env["CARGO_BUILD_JOBS"] = "1"
    result = sh(
        ["cargo", "build", "--locked"],
        cwd=BACKEND,
        env=build_env,
        check=False,
        timeout=CARGO_BUILD_TIMEOUT,
    )
    if result.returncode != 0:
        raise RuntimeError(f"Cargo build failed with exit code {result.returncode}")
    binary = os.path.join(BACKEND, "target", "debug", "livemorph-backend")
    if not os.path.isfile(binary) or not os.access(binary, os.X_OK):
        raise RuntimeError("Cargo succeeded without producing an executable backend")
    return binary


def _assert_port_available(port):
    """Refuse to let a previous/foreign backend satisfy the new health check."""
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        probe.bind(("127.0.0.1", int(port)))
    except OSError as exc:
        raise RuntimeError(
            f"Refusing to start over an existing listener on 127.0.0.1:{port}"
        ) from exc
    finally:
        probe.close()


def start_owned_backend(binary, cwd, log_path, pid_path, identity_path):
    """Spawn the exact binary directly and persist its start identity."""
    fd = os.open(log_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    os.fchmod(fd, 0o600)
    log = os.fdopen(fd, "a")
    try:
        proc = subprocess.Popen(
            [os.path.abspath(binary)],
            cwd=cwd,
            stdout=log,
            stderr=log,
            start_new_session=True,
        )
    finally:
        log.close()
    identity = _process_identity(proc.pid)
    expected_exe = os.path.realpath(binary)
    if identity is None or os.path.realpath(identity["exe"]) != expected_exe:
        _kill_process_group(proc.pid, 9)
        raise RuntimeError("Could not verify the newly spawned backend identity")
    _write_private_text(identity_path, json.dumps(identity) + "\n")
    _write_private_text(pid_path, f"{proc.pid}\n")
    return proc, identity


def _stop_owned_backend(proc, identity, kill_grace=5):
    if _process_identity(proc.pid) != identity:
        return
    _kill_process_group(proc.pid, 15)
    try:
        proc.wait(timeout=kill_grace)
    except subprocess.TimeoutExpired:
        if _process_identity(proc.pid) == identity:
            _kill_process_group(proc.pid, 9)
        proc.wait()


def wait_for_owned_backend(proc, identity, url, timeout=30):
    """Accept health only while the newly spawned process identity survives."""
    deadline = time.monotonic() + timeout
    last_error = "not checked"
    while time.monotonic() < deadline:
        if proc.poll() is not None or _process_identity(proc.pid) != identity:
            last_error = "new backend exited or changed identity"
            break
        result = sh(
            ["curl", "-sf", "--max-time", "2", url],
            check=False,
            capture_output=True,
            text=True,
            timeout=5,
        )
        try:
            healthy_payload = json.loads(result.stdout).get("status") == "ok"
        except (json.JSONDecodeError, AttributeError, TypeError):
            healthy_payload = False
        if (
            result.returncode == 0
            and healthy_payload
            and proc.poll() is None
            and _process_identity(proc.pid) == identity
        ):
            print("HEALTH OK:", result.stdout.strip(), flush=True)
            return result.stdout
        last_error = f"health exit {result.returncode} or invalid payload"
        time.sleep(1)
    _stop_owned_backend(proc, identity)
    raise RuntimeError(f"new owned backend did not become healthy: {last_error}")


def get_secret(name, required=False):
    try:
        from kaggle_secrets import UserSecretsClient
        return UserSecretsClient().get_secret(name)
    except Exception:
        v = os.environ.get(name)
        if v:
            return v
        if required:
            raise RuntimeError(f"Missing Kaggle secret {name}")
        return None

NGROK_TOKEN = get_secret("NGROK_AUTH_TOKEN", required=True)
DECART_KEY = get_secret("DECART_API_KEY")          # optional
GH_TOKEN = get_secret("GITHUB_TOKEN")               # optional (private repo)
# Keep REPO_URL credential-free: _git_env() supplies authentication only to Git.

os.makedirs(WORK, exist_ok=True)
print("workdir:", WORK)

# %%
# %% STEP 1 — system deps + Rust toolchain + ngrok (idempotent)
sh("apt-get update -qq && apt-get install -y -qq git curl ca-certificates libssl3 libcurl4 xz-utils >/dev/null 2>&1 || true")

if sh("cargo --version", check=False).returncode != 0:
    sh("curl -sSf https://sh.rustup.rs -o /tmp/rustup.sh && sh /tmp/rustup.sh -y --profile minimal --default-toolchain none")
    os.environ["PATH"] = os.path.expanduser("~/.cargo/bin") + ":" + os.environ["PATH"]
    print("rustup installed; the repo's rust-toolchain.toml pins 1.88 and rustup will fetch it on first cargo run")

sh("pip install -q pyngrok")

# %%
# %% STEP 2 — clone the repo (or reuse the remote-bridge synced copy)
if os.path.isdir(os.path.join(BACKEND, "src")) and os.path.isdir(os.path.join(WORK, "tools")):
    print(f"using already-present project copy at {WORK} (remote-bridge sync)")
else:
    sh(["git", "clone", "--depth", "1", REPO_URL, WORK], env=_git_env(), check=True)
    sh(f"git -C {WORK} log -1 --oneline")

# %%
# %% STEP 3 — local MongoDB 7 (static binary tarball, auto-detects Ubuntu version)
MONGO_DIR = "/tmp/mongo"
if not os.path.exists(os.path.join(MONGO_DIR, "bin/mongod")):
    codename = subprocess.run("lsb_release -cs", shell=True, capture_output=True, text=True).stdout.strip()
    tag = {"jammy": "ubuntu2204", "focal": "ubuntu2004", "noble": "ubuntu2404"}.get(codename, "ubuntu2204")
    candidates = [
        f"https://fastdl.mongodb.org/linux/mongodb-linux-x86_64-{tag}-7.0.14.tgz",
        "https://fastdl.mongodb.org/linux/mongodb-linux-x86_64-ubuntu2204-7.0.14.tgz",
        "https://fastdl.mongodb.org/linux/mongodb-linux-x86_64-ubuntu2004-7.0.14.tgz",
    ]
    import urllib.request
    url = next(u for u in candidates
               if urllib.request.urlopen(urllib.request.Request(u, method="HEAD")).status == 200)
    print("downloading", url)
    sh(f"curl -sSL {url} -o /tmp/mongo.tgz && mkdir -p {MONGO_DIR} && tar -xzf /tmp/mongo.tgz -C {MONGO_DIR} --strip-components=1")

sh("mkdir -p /tmp/mongo-data")
sh(f"{MONGO_DIR}/bin/mongod --dbpath /tmp/mongo-data --bind_ip 127.0.0.1 --port 27017 "
   f"--fork --logpath /tmp/mongod.log && echo 'mongod up (pid in /tmp/mongod.log)'")
sh("tail -n 3 /tmp/mongod.log")

# %%
# %% STEP 4 — backend .env (secrets generated here, never printed)
env = {
    "RUST_ENV": "development",                      # dev mode: allows non-TLS local mongo, ?token= WS, manual payments
    "HOST": "127.0.0.1",
    "PORT": str(PORT),
    "MONGODB_URI": "mongodb://127.0.0.1:27017",
    "MONGODB_DB": "livemorph",
    "JWT_SECRET": secrets.token_hex(32),           # >=32 chars, fresh per run
    "OTP_PEPPER": secrets.token_hex(32),
    "DECART_API_KEY": DECART_KEY or "dev-placeholder-no-realtime",
    "PUBLIC_BASE_URL": f"http://127.0.0.1:{PORT}",
    "ALLOW_MANUAL_PAYMENTS": "true",                # demo checkout without real Paystack keys
    "ALLOW_CREDITS_ADJUST": "true",
    "AUTH_MAX_ATTEMPTS": "500",
    "LOG_OTP_CODES": "true",                        # dev only: OTP codes appear in the log so you can log in
    "SIGNUP_BONUS_CREDITS": "120",
}
write_private_env(os.path.join(BACKEND, ".env"), env)
print(f".env written to {BACKEND}/.env ({len(env)} keys, mode 0600, values hidden)")

# %%
# %% STEP 5 — build the backend (rust-toolchain.toml pins Rust 1.88; first run
# downloads it). Debug build is used for a fast demo; use --release for prod-like.
backend_binary = build_backend()
print("backend binary built OK")

# %%
# %% STEP 6 — start the backend (background, logs streamed to /tmp/backend.log)
_assert_port_available(PORT)
backend_proc, backend_identity = start_owned_backend(
    backend_binary,
    BACKEND,
    "/tmp/backend.log",
    "/tmp/backend.pid",
    "/tmp/backend.identity.json",
)
try:
    wait_for_owned_backend(
        backend_proc,
        backend_identity,
        f"http://127.0.0.1:{PORT}/api/v1/health",
        timeout=30,
    )
except Exception:
    sh("tail -n 30 /tmp/backend.log", check=False, timeout=10)
    raise
sh("tail -n 5 /tmp/backend.log", check=False, timeout=10)

# %%
# %% STEP 7 — expose the API through ngrok (public URL printed once, saved to file)
from pyngrok import ngrok
ngrok.set_auth_token(NGROK_TOKEN)
tunnel = ngrok.connect(PORT, "http", bind_tls=True)
PUBLIC = tunnel.public_url
with open("/tmp/livemorph_url.txt", "w") as f:
    f.write(PUBLIC)
print("\n==================================================")
print("PUBLIC API URL:", PUBLIC)
print("==================================================\n")

# %%
# %% STEP 8 — try it: register / OTP login / authenticated call
# Run these in any later cell (PUBLIC is saved in /tmp/livemorph_url.txt):
#
#   PUBLIC=$(cat /tmp/livemorph_url.txt)
#   curl -s $PUBLIC/api/v1/health
#   curl -s $PUBLIC/api/v1/public/bootstrap
#   curl -s -X POST $PUBLIC/api/v1/auth/register -H 'Content-Type: application/json' \
#        -d '{"email":"demo@example.com","password":"DemoPass123!","display_name":"Demo"}'
#   # OTP login (code is printed in /tmp/backend.log because LOG_OTP_CODES=true):
#   curl -s -X POST $PUBLIC/api/v1/auth/otp/request -H 'Content-Type: application/json' -d '{"email":"demo@example.com"}'
#   tail -n 5 /tmp/backend.log   # grab the code
#   curl -s -X POST $PUBLIC/api/v1/auth/otp/verify -H 'Content-Type: application/json' \
#        -d '{"email":"demo@example.com","code":"123456","device_id":"kaggle-demo"}'
#   # -> {"access_token":"...","refresh_token":"..."} ; then:
#   curl -s $PUBLIC/api/v1/auth/me -H "Authorization: Bearer <access_token>"
#   curl -s $PUBLIC/api/v1/credits/balance -H "Authorization: Bearer <access_token>"
#
# Realtime WS (needs a real DECART_API_KEY secret):
#   wss://<ngrok-host>/api/v1/realtime?model=lucy-2.1  (Authorization: Bearer header)

# %%
# %% STEP 9 — optional watch-all loop. Set KAGGLE_DEMO_WATCH=1 (or run this
# cell in a notebook) to stream both process logs forever. Under
# `remote-bridge run` the script just prints the URL and exits 0; the backend
# and ngrok tunnel keep running in the background on the Kaggle runtime.
if os.environ.get("KAGGLE_DEMO_WATCH") == "1":
    print("streaming /tmp/mongod.log + /tmp/backend.log — interrupt to stop watching\n")
    while True:
        for name, log in (("mongo", "/tmp/mongod.log"), ("api", "/tmp/backend.log")):
            out = subprocess.run(f"tail -n 2 {log}", shell=True,
                                 capture_output=True, text=True).stdout.strip().splitlines()
            for line in out[-2:]:
                print(f"[{name}] {line}", flush=True)
        print(f"[ngrok] {open('/tmp/livemorph_url.txt').read()}  "
              f"(up: {len(ngrok.get_tunnels())} tunnel(s))", flush=True)
        time.sleep(10)
else:
    print("\nDone. Backend + ngrok keep running in the background on the runtime.")
    print("Watch logs with:  remote-bridge shell-command 'tail -n 20 /tmp/backend.log'")
    print("Public API URL:  ", open('/tmp/livemorph_url.txt').read())
