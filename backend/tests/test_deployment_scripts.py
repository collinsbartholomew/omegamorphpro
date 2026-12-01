#!/usr/bin/env python3
"""Credential-free regression tests for deployment and clean-clone behavior."""

import ast
import base64
import contextlib
import io
import json
import os
import re
import shlex
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
RUN_SH = ROOT / "backend" / "run.sh"
VERIFY_SH = ROOT / "verify.sh"
DEMO = ROOT / "tools" / "kaggle_demo.py"
OPTIONAL_DEPLOY_TEST = ROOT / "backend" / "tests" / "test_deploy_kaggle.py"


def _demo_helpers(run_mock=None):
    """Load only notebook helper definitions, never its deployment cells."""
    tree = ast.parse(DEMO.read_text(encoding="utf-8"), filename=str(DEMO))
    names = {
        "_redact_text", "sh", "_git_env", "write_private_env",
        "_kill_process_group", "_run_process_group", "_write_private_text",
        "_process_identity", "build_backend", "_assert_port_available",
        "start_owned_backend", "_stop_owned_backend", "wait_for_owned_backend",
    }
    functions = [
        node for node in tree.body
        if isinstance(node, ast.FunctionDef) and node.name in names
    ]
    if {node.name for node in functions} != names:
        raise AssertionError("Kaggle demo helper definitions are incomplete")
    namespace = {
        "base64": base64,
        "json": json,
        "os": os,
        "shlex": shlex,
        "socket": socket,
        "subprocess": subprocess,
        "time": time,
    }
    exec(  # The AST allowlist above excludes every deployment side effect.
        compile(ast.Module(body=functions, type_ignores=[]), str(DEMO), "exec"),
        namespace,
    )
    if run_mock is not None:
        namespace["_run_process_group"] = run_mock
    return namespace


def _shell_function(name):
    source = VERIFY_SH.read_text(encoding="utf-8")
    marker = f"{name}() {{\n"
    body = source.split(marker, 1)[1].split("\n}", 1)[0]
    return marker + body + "\n}"


def _pid_is_running(pid):
    try:
        raw = Path(f"/proc/{pid}/stat").read_text()
        return raw[raw.rfind(")") + 2:].split()[0] != "Z"
    except OSError:
        return False


def _assert_timeout_kills_descendants(testcase, runner):
    with tempfile.TemporaryDirectory() as directory:
        child_pid_file = Path(directory) / "child.pid"
        parent_code = r'''
import signal, subprocess, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
child = subprocess.Popen([
    sys.executable, "-c",
    "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)",
])
with open(sys.argv[1], "w") as handle:
    handle.write(str(child.pid))
time.sleep(60)
'''
        with testcase.assertRaises(subprocess.TimeoutExpired):
            runner(parent_code, child_pid_file)
        child_pid = int(child_pid_file.read_text())
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline and _pid_is_running(child_pid):
            time.sleep(0.05)
        testcase.assertFalse(_pid_is_running(child_pid), "descendant survived TERM/KILL")


class KaggleDemoHelperTests(unittest.TestCase):
    def test_clone_argv_and_printed_command_exclude_github_token(self):
        run_mock = mock.Mock(return_value=SimpleNamespace(returncode=0))
        helpers = _demo_helpers(run_mock)
        token = "unit-test-kaggle-token"
        helpers["GH_TOKEN"] = token
        helpers["NGROK_TOKEN"] = "unit-test-ngrok-token"
        helpers["DECART_KEY"] = "unit-test-decart-key"
        env = helpers["_git_env"]()
        argv = ["git", "clone", "--depth", "1", "https://github.com/example/repo.git", "/tmp/repo"]

        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            helpers["sh"](argv, env=env, check=True)

        self.assertNotIn(token, output.getvalue())
        self.assertNotIn(token, " ".join(argv))
        self.assertEqual(run_mock.call_args.args[0], argv)
        self.assertFalse(run_mock.call_args.kwargs["shell"])
        self.assertNotIn(token, " ".join(run_mock.call_args.args[0]))
        self.assertIn("GIT_CONFIG_VALUE_0", env)
        self.assertNotIn(token, output.getvalue())

        raw_url = f"https://x-access-token:{token}@github.com/example/repo.git"
        self.assertNotIn(token, helpers["_redact_text"](raw_url))

    def test_private_env_tightens_existing_file_permissions(self):
        helpers = _demo_helpers()
        with tempfile.TemporaryDirectory() as directory:
            env_path = Path(directory) / ".env"
            env_path.write_text("OLD=value\n", encoding="utf-8")
            env_path.chmod(0o644)
            helpers["write_private_env"](
                str(env_path), {"JWT_SECRET": "test-only-secret", "PORT": "3874"}
            )
            self.assertEqual(stat.S_IMODE(env_path.stat().st_mode), 0o600)
            self.assertEqual(
                env_path.read_text(encoding="utf-8"),
                "JWT_SECRET=test-only-secret\nPORT=3874\n",
            )

    def test_demo_cargo_build_is_locked_and_bounded(self):
        source = DEMO.read_text(encoding="utf-8")
        self.assertIn('["cargo", "build", "--locked"]', source)
        self.assertIn("timeout=CARGO_BUILD_TIMEOUT", source)
        self.assertIn('os.environ.get("CARGO_BUILD_TIMEOUT", "3600")', source)

    def test_failed_cargo_status_rejects_existing_stale_binary(self):
        run_mock = mock.Mock(return_value=SimpleNamespace(returncode=7))
        helpers = _demo_helpers(run_mock)
        with tempfile.TemporaryDirectory() as directory:
            backend = Path(directory)
            binary = backend / "target" / "debug" / "livemorph-backend"
            binary.parent.mkdir(parents=True)
            binary.write_text("stale\n")
            binary.chmod(0o755)
            helpers["BACKEND"] = str(backend)
            helpers["CARGO_BUILD_TIMEOUT"] = 5
            with self.assertRaisesRegex(RuntimeError, "exit code 7"):
                helpers["build_backend"]()
        self.assertEqual(run_mock.call_args.kwargs["env"]["CARGO_BUILD_JOBS"], "1")

    def test_successful_cargo_status_requires_an_executable(self):
        run_mock = mock.Mock(return_value=SimpleNamespace(returncode=0))
        helpers = _demo_helpers(run_mock)
        with tempfile.TemporaryDirectory() as directory:
            helpers["BACKEND"] = directory
            helpers["CARGO_BUILD_TIMEOUT"] = 5
            with self.assertRaisesRegex(RuntimeError, "without producing"):
                helpers["build_backend"]()

    def test_existing_listener_is_rejected_before_backend_launch(self):
        helpers = _demo_helpers()
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            listener.bind(("127.0.0.1", 0))
            listener.listen(1)
            port = listener.getsockname()[1]
            with self.assertRaisesRegex(RuntimeError, "existing listener"):
                helpers["_assert_port_available"](port)
        finally:
            listener.close()

    def test_health_from_another_process_is_not_accepted(self):
        helpers = _demo_helpers()
        proc = SimpleNamespace(pid=4242, poll=mock.Mock(return_value=None))
        identity = {"pid": 4242, "start_time": "old", "exe": "/tmp/backend"}
        changed = dict(identity, start_time="reused")
        helpers["_process_identity"] = mock.Mock(
            side_effect=[identity, changed, changed]
        )
        helpers["sh"] = mock.Mock(
            return_value=SimpleNamespace(returncode=0, stdout='{"status":"ok"}')
        )
        helpers["_stop_owned_backend"] = mock.Mock()
        helpers["time"] = SimpleNamespace(monotonic=time.monotonic, sleep=lambda _: None)
        with self.assertRaisesRegex(RuntimeError, "did not become healthy"):
            helpers["wait_for_owned_backend"](proc, identity, "http://127.0.0.1:1", timeout=2)
        helpers["sh"].assert_called_once()
        helpers["_stop_owned_backend"].assert_called_once_with(proc, identity)

    def test_exited_new_backend_fails_even_if_health_could_be_stale(self):
        helpers = _demo_helpers()
        proc = SimpleNamespace(pid=4242, poll=mock.Mock(return_value=1))
        identity = {"pid": 4242, "start_time": "old", "exe": "/tmp/backend"}
        helpers["sh"] = mock.Mock()
        helpers["_stop_owned_backend"] = mock.Mock()
        with self.assertRaisesRegex(RuntimeError, "exited or changed identity"):
            helpers["wait_for_owned_backend"](proc, identity, "http://127.0.0.1:1", timeout=2)
        helpers["sh"].assert_not_called()

    def test_demo_timeout_kills_descendants_that_ignore_term(self):
        helpers = _demo_helpers()

        def runner(parent_code, child_pid_file):
            return helpers["_run_process_group"](
                [sys.executable, "-c", parent_code, str(child_pid_file)],
                capture_output=True,
                text=True,
                timeout=0.5,
                kill_grace=0.2,
            )

        _assert_timeout_kills_descendants(self, runner)


class DeploymentScriptExecutionTests(unittest.TestCase):
    def test_shell_assets_parse(self):
        scripts = [
            RUN_SH,
            VERIFY_SH,
            ROOT / "apps" / "livemorph" / "build.sh",
            ROOT / "apps" / "livemorph" / "deploy-linux.sh",
            ROOT / "apps" / "livemorph" / "packaging" / "deploy-linux.sh",
            ROOT / "apps" / "livemorph" / "packaging" / "deploy-macos.sh",
        ]
        for script in scripts:
            with self.subTest(script=script):
                completed = subprocess.run(
                    ["bash", "-n", str(script)],
                    capture_output=True,
                    text=True,
                    timeout=20,
                    check=False,
                )
                self.assertEqual(completed.returncode, 0, completed.stderr)

    def _run_sh_with_fake_cargo(self, root, profile, cargo_body):
        backend = root / profile / "backend"
        fake_bin = root / profile / "bin"
        backend.mkdir(parents=True)
        fake_bin.mkdir(parents=True)
        script = backend / "run.sh"
        shutil.copy2(RUN_SH, script)
        args_file = root / profile / "cargo-args.txt"
        cargo = fake_bin / "cargo"
        cargo.write_text(cargo_body, encoding="utf-8")
        cargo.chmod(0o755)
        env = {
            "PATH": f"{fake_bin}{os.pathsep}{os.defpath}",
            "CARGO_ARGS_FILE": str(args_file),
            "CARGO_BUILD_TIMEOUT": "5",
            "CARGO_BUILD_JOBS": "32",  # run.sh must override inherited fan-out.
        }
        completed = subprocess.run(
            ["bash", str(script), profile],
            cwd=backend,
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        return completed, args_file

    def test_run_sh_executes_locked_debug_and_release_builds(self):
        cargo_body = r'''#!/usr/bin/env bash
set -e
printf '%s\n' "$@" > "$CARGO_ARGS_FILE"
printf '%s\n' "$CARGO_BUILD_JOBS" > "$CARGO_ARGS_FILE.jobs"
profile=debug
for arg in "$@"; do
  [ "$arg" != "--release" ] || profile=release
done
mkdir -p "target/$profile"
cat > "target/$profile/livemorph-backend" <<'BINARY'
#!/usr/bin/env bash
exit 0
BINARY
chmod +x "target/$profile/livemorph-backend"
'''
        with tempfile.TemporaryDirectory() as directory:
            for profile in ("debug", "release"):
                with self.subTest(profile=profile):
                    completed, args_file = self._run_sh_with_fake_cargo(
                        Path(directory), profile, cargo_body
                    )
                    self.assertEqual(
                        completed.returncode, 0,
                        completed.stdout + completed.stderr,
                    )
                    args = args_file.read_text(encoding="utf-8").splitlines()
                    self.assertEqual(args[:2], ["build", "--locked"])
                    self.assertEqual("--release" in args, profile == "release")
                    self.assertEqual(
                        Path(str(args_file) + ".jobs").read_text().strip(), "1"
                    )

    def test_run_sh_build_timeout_is_a_hard_deadline(self):
        cargo_body = "#!/usr/bin/env bash\nsleep 30\n"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            backend = root / "debug" / "backend"
            fake_bin = root / "debug" / "bin"
            backend.mkdir(parents=True)
            fake_bin.mkdir(parents=True)
            script = backend / "run.sh"
            shutil.copy2(RUN_SH, script)
            cargo = fake_bin / "cargo"
            cargo.write_text(cargo_body, encoding="utf-8")
            cargo.chmod(0o755)
            started = time.monotonic()
            completed = subprocess.run(
                ["bash", str(script), "debug"],
                cwd=backend,
                env={
                    "PATH": f"{fake_bin}{os.pathsep}{os.defpath}",
                    "CARGO_BUILD_TIMEOUT": "1",
                },
                capture_output=True,
                text=True,
                timeout=8,
                check=False,
            )
            elapsed = time.monotonic() - started
        self.assertNotEqual(completed.returncode, 0, completed.stdout + completed.stderr)
        self.assertLess(elapsed, 8)

    def test_optional_deploy_suite_skips_in_clean_copy(self):
        with tempfile.TemporaryDirectory() as directory:
            clean_root = Path(directory)
            test_dir = clean_root / "backend" / "tests"
            test_dir.mkdir(parents=True)
            shutil.copy2(OPTIONAL_DEPLOY_TEST, test_dir / OPTIONAL_DEPLOY_TEST.name)
            self.assertFalse((clean_root / "deploy_kaggle.py").exists())
            env = os.environ.copy()
            for name in ("GITHUB_TOKEN", "NGROK_AUTH_TOKEN", "DECART_API_KEY"):
                env.pop(name, None)
            completed = subprocess.run(
                [sys.executable, "-m", "unittest", "backend/tests/test_deploy_kaggle.py"],
                cwd=clean_root,
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
        self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
        self.assertIn("skipped=", completed.stderr)

    def test_verify_has_bounded_locked_builds_and_packaging_checks(self):
        source = VERIFY_SH.read_text(encoding="utf-8")
        self.assertIn('run_bounded "$CARGO_BUILD_TIMEOUT" cargo build --locked', source)
        self.assertIn('run_bounded "$CARGO_TEST_TIMEOUT" cargo test --locked', source)
        self.assertIn('run_bounded "$CARGO_CHECK_TIMEOUT" cargo check --locked', source)
        self.assertIn('CARGO_BUILD_TIMEOUT:-3600', source)
        self.assertIn('CARGO_TEST_TIMEOUT:-3600', source)
        self.assertIn('export CARGO_BUILD_JOBS=1', source)
        self.assertNotIn('CARGO_BUILD_JOBS:-', source)
        self.assertIn('"$APP_DIR/deploy-linux.sh"', source)
        self.assertIn("System.Management.Automation.Language.Parser", source)
        self.assertIn('require_named_ctest "$OMEGA_BUILD_DIR" omegamorph_qml_quick', source)
        self.assertIn('ANIM=$(count_motion_violations', source)
        self.assertNotIn('grep -v boundsBehavior', source)
        executable_lines = "\n".join(
            line for line in source.splitlines() if not line.lstrip().startswith("#")
        )
        self.assertNotIn("flock", executable_lines)
        self.assertNotIn(".build.lock", executable_lines)

    def test_required_qml_ctest_rejects_successful_empty_listing(self):
        functions = _shell_function("run_bounded") + "\n" + _shell_function("require_named_ctest")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fake_bin = root / "bin"
            fake_bin.mkdir()
            ctest = fake_bin / "ctest"
            ctest.write_text(r'''#!/usr/bin/env bash
if [[ " $* " == *" -N "* ]]; then
  if [ "$CTEST_MODE" = present ]; then
    echo '  Test #7: omegamorph_qml_quick'
  else
    echo 'Total Tests: 0'
  fi
  exit 0
fi
printf 'executed\n' >> "$CTEST_EXECUTION_LOG"
exit 0
''', encoding="utf-8")
            ctest.chmod(0o755)
            harness = root / "harness.sh"
            harness.write_text(
                "set -uo pipefail\n"
                "TIMEOUT_BIN=\"$(command -v timeout || command -v gtimeout || true)\"\n"
                "DEPLOYMENT_CHECK_TIMEOUT=5\nFRONTEND_TEST_TIMEOUT=5\n"
                + functions
                + "\nrequire_named_ctest \"$1\" omegamorph_qml_quick\n",
                encoding="utf-8",
            )
            results = {}
            for mode in ("missing", "present"):
                execution_log = root / f"{mode}.log"
                env = os.environ.copy()
                env.update({
                    "PATH": f"{fake_bin}{os.pathsep}{os.defpath}",
                    "CTEST_MODE": mode,
                    "CTEST_EXECUTION_LOG": str(execution_log),
                })
                completed = subprocess.run(
                    ["bash", str(harness), str(root)],
                    env=env,
                    capture_output=True,
                    text=True,
                    timeout=15,
                    check=False,
                )
                results[mode] = (completed, execution_log.exists())
            self.assertNotEqual(results["missing"][0].returncode, 0)
            self.assertIn("not registered", results["missing"][0].stderr)
            self.assertFalse(results["missing"][1])
            self.assertEqual(
                results["present"][0].returncode, 0,
                results["present"][0].stdout + results["present"][0].stderr,
            )
            self.assertTrue(results["present"][1])

    def test_motion_filter_removes_only_bounds_behavior_token(self):
        function = _shell_function("count_motion_violations")
        cases = {
            "allowed": "Flickable { boundsBehavior: Flickable.StopAtBounds }\n",
            "mixed": "Flickable { boundsBehavior: Flickable.StopAtBounds; Behavior on x { NumberAnimation {} } }\n",
            "comment": "// boundsBehavior; Behavior on x { NumberAnimation {} }\n",
        }
        expected = {"allowed": 0, "mixed": 1, "comment": 0}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            qml_dir = root / "qml"
            qml_dir.mkdir()
            harness = root / "motion.sh"
            harness.write_text(
                "set -uo pipefail\n" + function + "\ncount_motion_violations \"$1\"\n",
                encoding="utf-8",
            )
            for name, contents in cases.items():
                with self.subTest(case=name):
                    (qml_dir / "Case.qml").write_text(contents, encoding="utf-8")
                    completed = subprocess.run(
                        ["bash", str(harness), str(qml_dir)],
                        capture_output=True,
                        text=True,
                        timeout=15,
                        check=False,
                    )
                    self.assertEqual(completed.returncode, 0, completed.stderr)
                    self.assertEqual(int(completed.stdout.strip()), expected[name])

    def test_powershell_packaging_script_parses_when_host_is_available(self):
        powershell = shutil.which("pwsh") or shutil.which("powershell")
        if not powershell:
            self.skipTest("PowerShell is not installed")
        script = ROOT / "apps" / "livemorph" / "packaging" / "deploy-windows.ps1"
        command = r'''
$tokens = $null
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile(
  $env:POWERSHELL_SCRIPT_TO_PARSE, [ref]$tokens, [ref]$errors
)
if ($null -ne $errors -and $errors.Count -gt 0) {
  $errors | ForEach-Object { Write-Error $_.Message }
  exit 1
}
'''
        env = os.environ.copy()
        env["POWERSHELL_SCRIPT_TO_PARSE"] = str(script)
        completed = subprocess.run(
            [powershell, "-NoProfile", "-NonInteractive", "-Command", command],
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
        self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)


@unittest.skipUnless(shutil.which("cc") and Path("/proc/self/stat").exists(), "C compiler and procfs required")
class VerifyBackendCleanupExecutionTests(unittest.TestCase):
    """Exercise the real verify.sh process functions with a compiled listener."""

    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory()
        self.root = Path(self.tempdir.name)
        self.backend = self.root / "backend"
        binary_dir = self.backend / "target" / "debug"
        scripts_dir = self.backend / "scripts"
        binary_dir.mkdir(parents=True)
        scripts_dir.mkdir()
        self.binary = binary_dir / "livemorph-backend"
        source = self.root / "fake_backend.c"
        source.write_text(r'''
#include <arpa/inet.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static volatile sig_atomic_t stopped = 0;
static void stop_handler(int sig) { (void)sig; stopped = 1; }

int main(void) {
    int server = socket(AF_INET, SOCK_STREAM, 0);
    if (server < 0) return 70;
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    if (bind(server, (struct sockaddr *)&address, sizeof(address)) != 0) return 71;
    if (listen(server, 2) != 0) return 72;
    socklen_t length = sizeof(address);
    if (getsockname(server, (struct sockaddr *)&address, &length) != 0) return 73;
    const char *port_file = getenv("FAKE_BACKEND_PORT_FILE");
    if (!port_file) return 74;
    FILE *output = fopen(port_file, "w");
    if (!output) return 75;
    fprintf(output, "%u\n", (unsigned)ntohs(address.sin_port));
    fclose(output);
    signal(SIGTERM, stop_handler);
    signal(SIGINT, stop_handler);
    signal(SIGHUP, stop_handler);
    while (!stopped) sleep(1);
    close(server);
    return 0;
}
''', encoding="utf-8")
        subprocess.run(
            [shutil.which("cc"), "-O0", str(source), "-o", str(self.binary)],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
        (scripts_dir / "with_dotenv.py").write_text(
            "import os, sys, time\n"
            "time.sleep(float(os.environ.get('FAKE_BACKEND_EXEC_DELAY', '0')))\n"
            "os.execvpe(sys.argv[-1], [sys.argv[-1]], os.environ)\n",
            encoding="utf-8",
        )
        (self.backend / ".env").write_text("", encoding="utf-8")
        functions = "\n".join(
            _shell_function(name)
            for name in (
                "gate_process_identity",
                "record_gate_backend",
                "gate_identity_matches",
                "gate_process_group_alive",
                "probe_gate_backend_health",
                "start_gate_backend",
                "cleanup_gate_backend",
            )
        )
        self.harness = self.root / "cleanup_harness.sh"
        self.harness.write_text(
            "set -uo pipefail\n"
            "BACKEND=\"$1\"\n"
            "VERIFY_BACKEND_PID_FILE=\"$2\"\n"
            "VERIFY_BACKEND_IDENTITY_FILE=\"$3\"\n"
            "VERIFY_BACKEND_LOG=\"$4\"\n"
            "MODE=\"$5\"\n"
            "GATE_STARTED_BACKEND=0\nGATE_CLEANUP_DONE=0\n"
            "GATE_REGISTRATION_CLEANUP_TIMEOUT=10\n"
            + functions
            + r'''
if [ "$MODE" != start ]; then
  trap cleanup_gate_backend EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
fi
if [ "$MODE" = paused-term ]; then
  eval "$(declare -f record_gate_backend | sed '1s/^record_gate_backend /record_gate_backend_impl /')"
  PAUSED_SIGNAL_SENT=0
  record_gate_backend() {
    if [ "$PAUSED_SIGNAL_SENT" = 0 ]; then
      PAUSED_SIGNAL_SENT=1
      kill -TERM $$
      sleep 0.2
    fi
    record_gate_backend_impl "$@"
    local status=$?
    printf 'REGISTRATION_COMPLETED\n'
    printf '%s %s\n' "$(cat "$VERIFY_BACKEND_PID_FILE")" "$(cat "$FAKE_BACKEND_PORT_FILE")"
    return "$status"
  }
fi
case "$MODE" in
  delayed)
    FOREIGN_PORT_FILE="$FAKE_BACKEND_PORT_FILE.foreign"
    FAKE_BACKEND_PORT_FILE="$FOREIGN_PORT_FILE" FAKE_BACKEND_EXEC_DELAY=0 \
      setsid "$BACKEND/target/debug/livemorph-backend" \
      >> "$VERIFY_BACKEND_LOG.foreign" 2>&1 < /dev/null &
    FOREIGN_PID=$!
    for ((attempt=0; attempt<50; attempt++)); do
      [ -s "$FOREIGN_PORT_FILE" ] && break
      sleep 0.1
    done
    [ -s "$FOREIGN_PORT_FILE" ] || exit 93
    start_gate_backend
    start_status=$?
    OWNED_PID="$(cat "$VERIFY_BACKEND_PID_FILE")"
    cleanup_gate_backend
    printf 'START_STATUS=%s FOREIGN_PID=%s FOREIGN_PORT=%s\n' \
      "$start_status" "$FOREIGN_PID" "$(cat "$FOREIGN_PORT_FILE")"
    if kill -0 "$FOREIGN_PID" 2>/dev/null; then
      printf 'FOREIGN_ALIVE=yes\n'
      foreign_alive=0
    else
      foreign_alive=1
    fi
    printf '%s %s\n' "$OWNED_PID" "$(cat "$FAKE_BACKEND_PORT_FILE")"
    [ "$start_status" != 0 ] && [ "$foreign_alive" = 0 ]
    ;;
  paused-term)
    start_gate_backend
    ;;
  start|run|fail|timeout|takeover)
    start_gate_backend || exit 90
    for ((attempt=0; attempt<50; attempt++)); do
      [ -s "$FAKE_BACKEND_PORT_FILE" ] && break
      sleep 0.1
    done
    [ -s "$FAKE_BACKEND_PORT_FILE" ] || exit 91
    printf '%s %s\n' "$(cat "$VERIFY_BACKEND_PID_FILE")" "$(cat "$FAKE_BACKEND_PORT_FILE")"
    [ "$MODE" != fail ] || exit 42
    [ "$MODE" != timeout ] || sleep 30
    if [ "$MODE" = takeover ]; then
      OWNED_PID="$(cat "$VERIFY_BACKEND_PID_FILE")"
      FOREIGN_PORT_FILE="$FAKE_BACKEND_PORT_FILE.foreign"
      FOREIGN_PID=""
      curl() {
        /bin/kill -KILL "$OWNED_PID"
        FAKE_BACKEND_PORT_FILE="$FOREIGN_PORT_FILE" \
          setsid "$BACKEND/target/debug/livemorph-backend" \
          >> "$VERIFY_BACKEND_LOG.foreign" 2>&1 < /dev/null &
        FOREIGN_PID=$!
        for ((attempt=0; attempt<50; attempt++)); do
          [ -s "$FOREIGN_PORT_FILE" ] && break
          sleep 0.1
        done
        [ -s "$FOREIGN_PORT_FILE" ] || return 1
        return 0  # Simulated HTTP 200 from the foreign listener.
      }
      probe_gate_backend_health "http://127.0.0.1/foreign-health"
      probe_status=$?
      printf 'PROBE_STATUS=%s FOREIGN_PID=%s FOREIGN_PORT=%s\n' \
        "$probe_status" "$FOREIGN_PID" "$(cat "$FOREIGN_PORT_FILE")"
      /bin/kill -KILL -- "-$FOREIGN_PID" 2>/dev/null || true
      wait "$FOREIGN_PID" 2>/dev/null || true
      [ "$probe_status" = 2 ]
    fi
    ;;
  cleanup)
    cleanup_gate_backend
    ;;
  *) exit 92 ;;
esac
''',
            encoding="utf-8",
        )
        self.counter = 0
        self.active = []

    def tearDown(self):
        for info in self.active:
            if _pid_is_running(info["pid"]):
                try:
                    os.killpg(info["pid"], 9)
                except OSError:
                    pass
        self.tempdir.cleanup()

    def _invoke(self, mode, info=None):
        if info is None:
            self.counter += 1
            prefix = self.root / f"run-{self.counter}"
            info = {
                "pid_file": Path(str(prefix) + ".pid"),
                "identity_file": Path(str(prefix) + ".identity"),
                "log": Path(str(prefix) + ".log"),
                "port_file": Path(str(prefix) + ".port"),
            }
        command = ["bash", str(self.harness), str(self.backend)]
        command += [
            str(info["pid_file"]), str(info["identity_file"]),
            str(info["log"]), mode,
        ]
        if mode == "timeout":
            command = ["timeout", "2"] + command
        env = os.environ.copy()
        env["FAKE_BACKEND_PORT_FILE"] = str(info["port_file"])
        if mode == "delayed":
            env["FAKE_BACKEND_EXEC_DELAY"] = "6"
        else:
            env.pop("FAKE_BACKEND_EXEC_DELAY", None)
        completed = subprocess.run(
            command,
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        if mode != "cleanup":
            pid_text = port_text = None
            for line in completed.stdout.strip().splitlines():
                fields = line.split()
                if len(fields) == 2 and all(field.isdigit() for field in fields):
                    pid_text, port_text = fields
                    break
            if pid_text is None:
                self.fail(f"backend PID/port missing from output: {completed.stdout!r} {completed.stderr!r}")
            info.update({
                "pid": int(pid_text),
                "port": int(port_text),
                "pid_text": (
                    info["pid_file"].read_text()
                    if info["pid_file"].exists() else f"{pid_text}\n"
                ),
                "identity_text": (
                    info["identity_file"].read_text()
                    if info["identity_file"].exists() else ""
                ),
            })
            if mode == "start":
                self.active.append(info)
        return completed, info

    def _assert_gone(self, info):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if _pid_is_running(info["pid"]) or self._port_open(info["port"]):
                time.sleep(0.05)
            else:
                break
        self.assertFalse(_pid_is_running(info["pid"]), "backend process survived")
        self.assertFalse(self._port_open(info["port"]), "backend listener survived")
        if info in self.active:
            self.active.remove(info)

    def _assert_alive(self, info):
        self.assertTrue(_pid_is_running(info["pid"]), "backend is not running")
        self.assertTrue(self._port_open(info["port"]), "backend listener is closed")

    @staticmethod
    def _port_open(port):
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return True
        except OSError:
            return False

    def test_two_sequential_runs_leave_no_process_or_listener(self):
        for _ in range(2):
            completed, info = self._invoke("run")
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self._assert_gone(info)
            self.assertFalse(info["pid_file"].exists())
            self.assertFalse(info["identity_file"].exists())

    def test_failure_and_timeout_exits_still_reap_owned_group(self):
        failed, failed_info = self._invoke("fail")
        self.assertEqual(failed.returncode, 42, failed.stderr)
        self._assert_gone(failed_info)
        timed_out, timeout_info = self._invoke("timeout")
        self.assertEqual(timed_out.returncode, 124, timed_out.stderr)
        self._assert_gone(timeout_info)

    def test_delayed_exec_after_initial_timeout_is_recovered_without_foreign_kill(self):
        started = time.monotonic()
        completed, info = self._invoke("delayed")
        elapsed = time.monotonic() - started
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertGreaterEqual(elapsed, 5.0)
        self.assertIn("START_STATUS=1", completed.stdout)
        self.assertIn("FOREIGN_ALIVE=yes", completed.stdout)
        self._assert_gone(info)

        match = re.search(
            r"FOREIGN_PID=(\d+) FOREIGN_PORT=(\d+)", completed.stdout
        )
        self.assertIsNotNone(match, completed.stdout)
        foreign = {"pid": int(match.group(1)), "port": int(match.group(2))}
        self.active.append(foreign)
        self._assert_alive(foreign)
        os.killpg(foreign["pid"], 9)
        self._assert_gone(foreign)

    def test_term_during_paused_registration_still_cleans_after_identity_write(self):
        completed, info = self._invoke("paused-term")
        self.assertEqual(completed.returncode, 143, completed.stderr)
        self.assertIn("REGISTRATION_COMPLETED", completed.stdout)
        self._assert_gone(info)
        self.assertFalse(info["pid_file"].exists())
        self.assertFalse(info["identity_file"].exists())

    def test_owned_exit_and_foreign_200_during_curl_is_not_readiness(self):
        completed, info = self._invoke("takeover")
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertIn("PROBE_STATUS=2", completed.stdout)
        self._assert_gone(info)
        match = re.search(
            r"FOREIGN_PID=(\d+) FOREIGN_PORT=(\d+)", completed.stdout
        )
        self.assertIsNotNone(match, completed.stdout)
        foreign = {"pid": int(match.group(1)), "port": int(match.group(2))}
        self._assert_gone(foreign)

    def test_one_run_cannot_kill_another_backend_with_tampered_pid(self):
        _, first = self._invoke("start")
        _, second = self._invoke("start")
        self._assert_alive(first)
        self._assert_alive(second)

        # Simulate a stale/shared writer pointing run 2 at run 1's PID. The
        # start-time mismatch must prevent either backend from being signaled.
        second["pid_file"].write_text(str(first["pid"]) + "\n")
        cleanup, _ = self._invoke("cleanup", second)
        self.assertEqual(cleanup.returncode, 0, cleanup.stderr)
        self._assert_alive(first)
        self._assert_alive(second)

        cleanup, _ = self._invoke("cleanup", first)
        self.assertEqual(cleanup.returncode, 0, cleanup.stderr)
        self._assert_gone(first)
        self._assert_alive(second)

        second["pid_file"].write_text(second["pid_text"])
        second["identity_file"].write_text(second["identity_text"])
        cleanup, _ = self._invoke("cleanup", second)
        self.assertEqual(cleanup.returncode, 0, cleanup.stderr)
        self._assert_gone(second)


if __name__ == "__main__":
    unittest.main(verbosity=2)
