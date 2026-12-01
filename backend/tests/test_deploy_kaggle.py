#!/usr/bin/env python3
import contextlib
import importlib.util
import io
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[2] / "deploy_kaggle.py"
if SCRIPT.is_file():
    SPEC = importlib.util.spec_from_file_location("deploy_kaggle", SCRIPT)
    deploy = importlib.util.module_from_spec(SPEC)
    SPEC.loader.exec_module(deploy)
else:
    # This file is intentionally gitignored because it contains local testing
    # credentials. A clean clone must still be able to discover and run tests.
    deploy = None

DEPLOYMENT_SKIP = unittest.skipUnless(
    SCRIPT.is_file(), "gitignored deploy_kaggle.py is not present"
)


@DEPLOYMENT_SKIP
class DeploymentHealthTests(unittest.TestCase):
    def setUp(self):
        self.env = deploy.ENV_VARS.copy()
        self.old_env_file = deploy.DEPLOY_ENV_FILE
        self.old_require_public = deploy.REQUIRE_PUBLIC_TUNNEL
        self.old_static_check = deploy.STATIC_CONFIG_CHECK
        self.old_admin_password = deploy.ADMIN_PASSWORD
        self.old_admin_password_file = deploy.ADMIN_PASSWORD_FILE
        deploy.REQUIRE_PUBLIC_TUNNEL = False

    def tearDown(self):
        deploy.ENV_VARS.clear()
        deploy.ENV_VARS.update(self.env)
        deploy.DEPLOY_ENV_FILE = self.old_env_file
        deploy.REQUIRE_PUBLIC_TUNNEL = self.old_require_public
        deploy.STATIC_CONFIG_CHECK = self.old_static_check
        deploy.ADMIN_PASSWORD = self.old_admin_password
        deploy.ADMIN_PASSWORD_FILE = self.old_admin_password_file

    def test_static_configuration_is_valid(self):
        deploy.validate_deploy_config()

    def test_static_check_allows_missing_secrets(self):
        deploy.STATIC_CONFIG_CHECK = True
        for key in ("JWT_SECRET", "DECART_API_KEY", "PAYSTACK_SECRET_KEY"):
            deploy.ENV_VARS[key] = ""
        deploy.validate_deploy_config()

    def test_decart_prefix_is_enforced(self):
        deploy.ENV_VARS["DECART_API_KEY"] = "not-a-decart-key"
        with self.assertRaises(ValueError):
            deploy.validate_deploy_config()

    def test_invalid_default_model_is_rejected(self):
        deploy.ENV_VARS["DECART_DEFAULT_MODEL"] = "not-a-model"
        with self.assertRaises(ValueError):
            deploy.validate_deploy_config()

    def test_foreign_port_owner_is_not_killed(self):
        with mock.patch.object(deploy, "_port_is_listening", return_value=True), \
             mock.patch.object(deploy, "_find_port_holder", return_value="4242"), \
             mock.patch.object(deploy, "_owned_process_pid", return_value=None), \
             mock.patch.object(deploy, "_process_is_backend", return_value=True), \
             mock.patch.object(deploy.os, "kill") as kill, \
             mock.patch.object(deploy.os, "killpg") as killpg, \
             mock.patch.object(deploy, "sh") as shell:
            with self.assertRaises(RuntimeError):
                deploy._free_port(3874, timeout=1)
            shell.assert_not_called()
            kill.assert_not_called()
            killpg.assert_not_called()

    def test_process_identity_mismatch_denies_ownership_and_signals(self):
        with tempfile.TemporaryDirectory() as directory:
            pid_file = Path(directory) / "backend.pid"
            identity_file = Path(directory) / "backend.identity.json"
            identity = {
                "pid": 4242,
                "start_time": "123456",
                "exe": "/tmp/recorded-backend",
            }
            with mock.patch.object(deploy, "_process_identity", return_value=identity):
                deploy._record_owned_process(pid_file, identity_file, 4242)
                self.assertEqual(
                    deploy._owned_process_pid(pid_file, identity_file), 4242
                )
            reused_pid = dict(identity, start_time="999999")
            with mock.patch.object(deploy, "_process_identity", return_value=reused_pid), \
                 mock.patch.object(deploy.os, "kill") as kill, \
                 mock.patch.object(deploy.os, "killpg") as killpg:
                self.assertIsNone(deploy._owned_process_pid(pid_file, identity_file))
                self.assertFalse(deploy._signal_owned_process(pid_file, identity_file, 9))
                kill.assert_not_called()
                killpg.assert_not_called()

    def test_ngrok_has_no_name_based_process_kill(self):
        source = Path(deploy.__file__).read_text(encoding="utf-8")
        self.assertNotIn('"pkill"', source)
        self.assertIn("Refusing to reuse an unrecorded pyngrok process", source)

    def test_admin_password_fresh_and_rerun_recovery_is_private_and_stable(self):
        with tempfile.TemporaryDirectory() as directory:
            deploy.ADMIN_PASSWORD = None
            deploy.ADMIN_PASSWORD_FILE = Path(directory) / "admin_password"
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output), \
                 mock.patch.object(deploy, "load_secret", return_value=""):
                first = deploy._load_admin_password()
                self.assertGreaterEqual(len(first), 24)
                self.assertEqual(
                    stat.S_IMODE(deploy.ADMIN_PASSWORD_FILE.stat().st_mode), 0o600
                )
                deploy.ADMIN_PASSWORD = None  # Simulate a fresh deployment process.
                with mock.patch.object(
                    deploy.secret_generator, "token_urlsafe",
                    side_effect=AssertionError("rerun rotated the credential"),
                ):
                    second = deploy._load_admin_password()
            self.assertEqual(first, second)
            self.assertNotIn(first, output.getvalue())
            deploy.ADMIN_PASSWORD = None
            with mock.patch.object(
                deploy, "load_secret", return_value="configured-test-value"
            ):
                self.assertEqual(deploy._load_admin_password(), "configured-test-value")
            with mock.patch.object(
                deploy, "ADMIN_PASSWORD", "never-print-this-test-password"
            ):
                self.assertNotIn(
                    "never-print-this-test-password",
                    deploy._redact_text("value=never-print-this-test-password"),
                )

    def test_admin_login_failure_never_falls_back_to_db_provisioning(self):
        password = "synthetic-admin-auth-test-value"
        deploy.ADMIN_PASSWORD = password
        output = io.StringIO()
        with contextlib.redirect_stdout(output), \
             mock.patch.object(deploy, "_wait_for_http", return_value=True), \
             mock.patch.object(
                 deploy, "_post_json",
                 side_effect=[(409, {"error": "exists"}), (401, {"error": "denied"})],
             ), \
             mock.patch.object(deploy, "_db_set_credits") as credits, \
             mock.patch.object(deploy, "_db_set_tier") as tier, \
             mock.patch.object(deploy, "_db_get_user") as get_user:
            self.assertFalse(deploy.auto_create_admin_user())
        credits.assert_not_called()
        tier.assert_not_called()
        get_user.assert_not_called()
        self.assertNotIn(password, output.getvalue())
        self.assertIn("Refusing unauthenticated direct DB provisioning", output.getvalue())

    def test_registration_errors_never_use_existing_db_user_to_provision(self):
        password = "synthetic-registration-auth-test-value"
        for status in (429, 500):
            with self.subTest(status=status):
                deploy.ADMIN_PASSWORD = password
                output = io.StringIO()
                with contextlib.redirect_stdout(output), \
                     mock.patch.object(deploy, "_wait_for_http", return_value=True), \
                     mock.patch.object(
                         deploy, "_post_json",
                         side_effect=[
                             (status, {"error": "registration rejected"}),
                             (200, {"credit_balance": 1000000}),
                         ],
                     ) as post, \
                     mock.patch.object(
                         deploy, "_db_get_user",
                         return_value={"_id": "existing-user", "email": deploy.ADMIN_EMAIL},
                     ) as get_user, \
                     mock.patch.object(deploy, "_db_set_credits") as credits, \
                     mock.patch.object(deploy, "_db_set_tier") as tier:
                    self.assertFalse(deploy.auto_create_admin_user())
                self.assertEqual(post.call_count, 1)
                get_user.assert_not_called()
                credits.assert_not_called()
                tier.assert_not_called()
                self.assertNotIn(password, output.getvalue())
                self.assertIn(
                    "Refusing unauthenticated direct DB provisioning",
                    output.getvalue(),
                )

    def test_retry_is_bounded(self):
        calls = []
        def failing():
            calls.append(1)
            raise RuntimeError("temporary")
        with mock.patch.object(deploy.time, "sleep", return_value=None):
            with self.assertRaises(RuntimeError):
                deploy.retry_call("test", failing, attempts=3, initial_delay=0)
        self.assertEqual(len(calls), 3)

    def test_value_error_is_not_retried(self):
        calls = []
        def invalid():
            calls.append(1)
            raise ValueError("invalid")
        with self.assertRaises(ValueError):
            deploy.retry_call("test", invalid, attempts=3, initial_delay=0)
        self.assertEqual(len(calls), 1)

    def test_health_restart_requires_three_failures(self):
        deploy.ENV_VARS["PUBLIC_BASE_URL"] = "http://127.0.0.1:3874"
        deploy._local_health_failures = 0
        with mock.patch.object(deploy, "_health_error", return_value="down"), \
             mock.patch.object(deploy, "start_backend") as restart:
            for _ in range(2):
                deploy.ensure_deployment_health()
            restart.assert_not_called()
            deploy.ensure_deployment_health()
            restart.assert_called_once()

    def test_env_file_is_private_and_quoted(self):
        with tempfile.TemporaryDirectory() as directory:
            deploy.DEPLOY_ENV_FILE = Path(directory) / "backend.env"
            temp_path = deploy.DEPLOY_ENV_FILE.with_suffix(".tmp")
            temp_path.write_text("stale\n")
            temp_path.chmod(0o644)
            deploy.write_env()
            env_path = deploy.DEPLOY_ENV_FILE
            self.assertEqual(stat.S_IMODE(env_path.stat().st_mode), 0o600)
            text = env_path.read_text()
            self.assertIn("JWT_SECRET=", text)
            self.assertIn("MONGODB_URI=", text)
            self.assertNotIn(" = ", text.split("JWT_SECRET=", 1)[0])

    def test_background_log_is_private(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "backend.log"
            proc, handle = deploy.run_bg(["/bin/sh", "-c", "exit 0"], log)
            handle.close()
            proc.wait(timeout=5)
            self.assertEqual(stat.S_IMODE(log.stat().st_mode), 0o600)

    def test_dpkg_requires_fully_installed_status(self):
        completed = SimpleNamespace(returncode=0, stdout="installed\n")
        with mock.patch.object(deploy, "sh", return_value=completed):
            self.assertTrue(deploy._dpkg_installed("example"))
        completed.stdout = "config-files\n"
        with mock.patch.object(deploy, "sh", return_value=completed):
            self.assertFalse(deploy._dpkg_installed("example"))

    def test_reserved_domain_updates_callbacks(self):
        host = deploy._extract_persistent_domain()
        self.assertIsNotNone(host)
        deploy.update_env_with_ngrok(f"https://{host}")
        self.assertEqual(deploy.ENV_VARS["PUBLIC_BASE_URL"], f"https://{host}")
        self.assertEqual(deploy.ENV_VARS["GOOGLE_REDIRECT_URI"], f"https://{host}/api/v1/auth/oauth/google/callback")
        self.assertEqual(deploy.ENV_VARS["PAYSTACK_CALLBACK_URL"], f"https://{host}/api/v1/payments/callback/paystack")

    def test_auto_update_uses_master_and_30_second_interval(self):
        self.assertEqual(deploy.AUTO_UPDATE_INTERVAL, 30)
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(deploy.git_current_branch(), "master")
        with mock.patch.dict(os.environ, {"DEPLOY_BRANCH": "release"}):
            self.assertEqual(deploy.git_current_branch(), "release")

    def test_existing_main_is_switched_to_master(self):
        commands = []
        def completed(args, cwd=None, env=None, **kwargs):
            commands.append(args)
            if args[:3] == ["git", "rev-parse", "--abbrev-ref"]:
                return SimpleNamespace(returncode=0, stdout="main\n", stderr="")
            return SimpleNamespace(returncode=0, stdout="", stderr="")
        with mock.patch.object(deploy, "sh", side_effect=completed):
            deploy.git_checkout_branch("master")
        self.assertEqual(commands[1], ["git", "fetch", "origin", "master", "--quiet"])
        self.assertEqual(commands[2], ["git", "checkout", "-B", "master", "origin/master"])

    def test_git_fetch_timeout_is_bounded(self):
        with mock.patch.object(
            deploy, "sh", side_effect=subprocess.TimeoutExpired("git", 120)
        ) as shell:
            remote_sha, error = deploy.git_fetch_remote_sha("master")
        self.assertIsNone(remote_sha)
        self.assertEqual(error, "git fetch timed out")
        self.assertEqual(shell.call_args.kwargs["timeout"], 120)

    def test_credit_cap_matches_backend_limit(self):
        self.assertLessEqual(deploy.UNLIMITED_CREDITS, 1000000.0)

    def test_reserved_host_cannot_be_reassigned(self):
        host = deploy._extract_persistent_domain()
        with self.assertRaises(RuntimeError):
            deploy.update_env_with_ngrok("https://example.invalid")

    def test_redaction_does_not_change_public_text(self):
        self.assertEqual(deploy._redact_text("public deployment healthy"), "public deployment healthy")

    def test_redaction_covers_kaggle_tokens_and_encoded_urls(self):
        with mock.patch.object(deploy, "GITHUB_TOKEN", "gh clone/secret"), \
             mock.patch.object(deploy, "NGROK_AUTH_TOKEN", "ngrok-secret"):
            rendered = deploy._redact_text(
                "git clone https://x-access-token:gh clone/secret@github.invalid/repo "
                "https://x-access-token:gh%20clone%2Fsecret@github.invalid/repo ngrok-secret"
            )
        self.assertNotIn("gh clone/secret", rendered)
        self.assertNotIn("gh%20clone%2Fsecret", rendered)
        self.assertNotIn("ngrok-secret", rendered)
        self.assertEqual(rendered.count("<redacted>"), 3)


@DEPLOYMENT_SKIP
class AutoUpdateLoopTests(unittest.TestCase):
    def _run_loop(self, remote_shas, deployed, build_effect=None, start_effect=None, shell_effect=None):
        sleeps = [30] * len(remote_shas) + [StopIteration]
        shell_kwargs = {"side_effect": shell_effect} if shell_effect is not None else {
            "return_value": SimpleNamespace(returncode=0, stdout="", stderr="")
        }
        with mock.patch.object(deploy, "ensure_deployment_health"), \
             mock.patch.object(deploy, "git_checkout_branch") as checkout, \
             mock.patch.object(deploy, "git_fetch_remote_sha", side_effect=[(sha, None) for sha in remote_shas]), \
             mock.patch.object(deploy, "sh", **shell_kwargs), \
             mock.patch.object(deploy, "build_backend", side_effect=build_effect) as build, \
             mock.patch.object(deploy, "start_backend", side_effect=start_effect) as start, \
             mock.patch.object(deploy.time, "sleep", side_effect=sleeps) as sleep:
            with self.assertRaises(StopIteration):
                deploy.auto_update_loop(deployed)
        return checkout, build, start, sleep

    def test_successful_update_deploys_once_and_uses_30_seconds(self):
        deployed = ["old"]
        checkout, build, start, sleep = self._run_loop(["new", "new"], deployed)
        self.assertEqual(deployed[0], "new")
        self.assertEqual(build.call_count, 1)
        self.assertEqual(start.call_count, 1)
        self.assertEqual(checkout.call_count, 2)
        self.assertEqual(sleep.call_args_list, [mock.call(30)] * 3)
        start.assert_called_once_with(recover_from_backup=True, public_url=deploy.ENV_VARS.get("PUBLIC_BASE_URL"))

    def test_failed_build_pauses_same_sha_and_recovers_on_next_commit(self):
        deployed = ["old"]
        _, build, start, _ = self._run_loop(
            ["bad", "bad", "fixed"], deployed,
            build_effect=[RuntimeError("build failed"), SimpleNamespace()],
        )
        self.assertEqual(deployed[0], "fixed")
        self.assertEqual(build.call_count, 2)
        self.assertEqual(start.call_count, 1)

    def test_failed_restart_pauses_same_sha_and_recovers_on_next_commit(self):
        deployed = ["old"]
        _, build, start, _ = self._run_loop(
            ["bad", "bad", "fixed"], deployed,
            start_effect=[RuntimeError("restart failed"), SimpleNamespace()],
        )
        self.assertEqual(deployed[0], "fixed")
        self.assertEqual(build.call_count, 2)
        self.assertEqual(start.call_count, 2)

    def test_pull_and_reset_failure_retries_same_sha(self):
        deployed = ["old"]
        shell_effect = [
            SimpleNamespace(returncode=1, stdout="", stderr="pull failed"),
            SimpleNamespace(returncode=1, stdout="", stderr="reset failed"),
            SimpleNamespace(returncode=0, stdout="", stderr=""),
        ]
        _, build, start, _ = self._run_loop(["new", "new"], deployed, shell_effect=shell_effect)
        self.assertEqual(deployed[0], "new")
        self.assertEqual(build.call_count, 1)
        self.assertEqual(start.call_count, 1)


@DEPLOYMENT_SKIP
class GitUpdateIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.old_repo_dir = deploy.REPO_DIR
        self.tempdir = tempfile.TemporaryDirectory()

    def tearDown(self):
        deploy.REPO_DIR = self.old_repo_dir
        self.tempdir.cleanup()

    def _git(self, cwd, *args):
        return subprocess.run(
            ["git", *args], cwd=cwd, check=True,
            capture_output=True, text=True,
        ).stdout.strip()

    def _commit(self, repo, message):
        self._git(repo, "add", "marker.txt")
        self._git(repo, "commit", "-m", message)

    def test_real_clone_and_existing_main_migrate_to_master(self):
        root = Path(self.tempdir.name)
        remote = root / "remote.git"
        seed = root / "seed"
        clone = root / "clone"
        self._git(root, "init", "--bare", str(remote))
        self._git(root, "init", "-b", "main", str(seed))
        self._git(seed, "config", "user.email", "test@example.com")
        self._git(seed, "config", "user.name", "Test User")
        (seed / "marker.txt").write_text("main-version\n")
        self._commit(seed, "main version")
        self._git(seed, "remote", "add", "origin", str(remote))
        self._git(seed, "push", "-u", "origin", "main")
        self._git(seed, "checkout", "-b", "master")
        (seed / "marker.txt").write_text("master-v1\n")
        self._commit(seed, "master v1")
        self._git(seed, "push", "-u", "origin", "master")

        self._git(root, "clone", str(remote), str(clone))
        self._git(clone, "checkout", "main")
        deploy.REPO_DIR = clone
        deploy.sync_repo(str(remote))
        self.assertEqual(self._git(clone, "rev-parse", "--abbrev-ref", "HEAD"), "master")
        self.assertEqual((clone / "marker.txt").read_text(), "master-v1\n")

        (seed / "marker.txt").write_text("master-v2\n")
        self._commit(seed, "master v2")
        self._git(seed, "push", "origin", "master")
        remote_sha, error = deploy.git_fetch_remote_sha("master")
        self.assertIsNone(error)
        self.assertEqual(remote_sha, self._git(seed, "rev-parse", "master"))
        pulled = deploy.sh(["git", "pull", "--ff-only", "origin", "master"], cwd=str(clone), env=deploy._git_env())
        self.assertEqual(pulled.returncode, 0)
        self.assertEqual((clone / "marker.txt").read_text(), "master-v2\n")

        fresh = root / "fresh"
        deploy.REPO_DIR = fresh
        deploy.sync_repo(str(remote))
        self.assertEqual(self._git(fresh, "rev-parse", "--abbrev-ref", "HEAD"), "master")
        self.assertEqual((fresh / "marker.txt").read_text(), "master-v2\n")


@DEPLOYMENT_SKIP
class BuildBackendTests(unittest.TestCase):
    def setUp(self):
        self.old_backend_dir = deploy.BACKEND_DIR
        self.old_env_file = deploy.DEPLOY_ENV_FILE
        self.old_env_values = deploy.ENV_VARS.copy()
        self.tempdir = tempfile.TemporaryDirectory()
        deploy.BACKEND_DIR = Path(self.tempdir.name) / "backend"
        deploy.BACKEND_DIR.mkdir()
        deploy.DEPLOY_ENV_FILE = Path(self.tempdir.name) / "backend.env"
        self._write_valid_env(deploy.DEPLOY_ENV_FILE)

    def tearDown(self):
        deploy.BACKEND_DIR = self.old_backend_dir
        deploy.DEPLOY_ENV_FILE = self.old_env_file
        deploy.ENV_VARS.clear()
        deploy.ENV_VARS.update(self.old_env_values)
        self.tempdir.cleanup()

    def _binary(self):
        return deploy.BACKEND_DIR / "target" / "release" / "livemorph-backend"

    def _write_valid_env(
        self,
        path,
        public_url="https://old.example.com",
        jwt_secret="old-deployment-test-secret",
        revision=None,
    ):
        text = (
            'MONGODB_URI="mongodb://127.0.0.1:27017"\n'
            'MONGODB_DB="livemorph_test"\n'
            f'JWT_SECRET="{jwt_secret}"\n'
            f'PUBLIC_BASE_URL="{public_url}"\n'
        )
        if revision is not None:
            text += f'CONFIG_REVISION="{revision}"\n'
        path.write_text(text)

    def _successful_build(self, binary, contents):
        def run(args, cwd=None, env=None, **kwargs):
            self.assertEqual(args, ["cargo", "build", "--release", "--locked"])
            self.assertEqual(cwd, str(deploy.BACKEND_DIR))
            self.assertEqual(kwargs["timeout"], 3600)
            self.assertEqual(env["CARGO_BUILD_JOBS"], "1")
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_bytes(contents)
            return SimpleNamespace(returncode=0)
        return run

    def test_first_build_does_not_require_a_backup(self):
        binary = self._binary()
        with mock.patch.dict(os.environ, {"CARGO_BUILD_JOBS": "32"}), \
             mock.patch.object(deploy, "run", side_effect=self._successful_build(binary, b"new-binary")) as runner:
            result = deploy.build_backend()
        self.assertEqual(result, binary)
        self.assertEqual(binary.read_bytes(), b"new-binary")
        self.assertFalse(binary.with_suffix(".bak").exists())
        runner.assert_called_once()
        self.assertEqual(runner.call_args.kwargs["timeout"], 3600)

    def test_update_backup_preserves_binary_and_environment(self):
        binary = self._binary()
        old_binary = b"old-binary" * 256
        binary.parent.mkdir(parents=True)
        binary.write_bytes(old_binary)
        expected_env = deploy.DEPLOY_ENV_FILE.read_text()
        with mock.patch.object(deploy, "run", side_effect=self._successful_build(binary, b"new-binary")):
            result = deploy.build_backend(backup_current=True, force=True)
        self.assertEqual(result, binary)
        self.assertEqual(binary.read_bytes(), b"new-binary")
        self.assertEqual(binary.with_suffix(".bak").read_bytes(), old_binary)
        self.assertEqual(
            deploy.DEPLOY_ENV_FILE.with_suffix(".rollback").read_text(),
            expected_env,
        )

    def test_failed_build_restores_full_size_previous_binary(self):
        binary = self._binary()
        old_binary = b"old-binary" * 2048
        binary.parent.mkdir(parents=True)
        binary.write_bytes(old_binary)
        def fail_build(args, cwd=None, env=None, **kwargs):
            binary.write_bytes(b"broken-new-binary" * 2048)
            raise RuntimeError("cargo failed")
        with mock.patch.object(deploy, "run", side_effect=fail_build):
            with self.assertRaises(RuntimeError):
                deploy.build_backend(backup_current=True, force=True)
        self.assertEqual(binary.read_bytes(), old_binary)

    def test_missing_environment_backup_refuses_update_and_removes_stale_rollback(self):
        binary = self._binary()
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"old-binary" * 256)
        rollback = deploy.DEPLOY_ENV_FILE.with_suffix(".rollback")
        rollback.write_text("stale\n")
        deploy.DEPLOY_ENV_FILE.unlink()
        with mock.patch.object(deploy, "run") as runner:
            with self.assertRaisesRegex(RuntimeError, "environment backup"):
                deploy.build_backend(backup_current=True, force=True)
        runner.assert_not_called()
        self.assertFalse(rollback.exists())
        self.assertEqual(binary.read_bytes(), b"old-binary" * 256)

    def test_rollback_loads_backed_up_environment_values(self):
        binary = self._binary()
        backup = binary.with_suffix(".bak")
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"new-binary")
        backup.write_bytes(b"old-binary")
        self._write_valid_env(
            deploy.DEPLOY_ENV_FILE.with_suffix(".rollback"), revision="old-revision"
        )
        captured = {}
        def launch(_binary, env, _log_path, service):
            captured.update(env)
        with mock.patch.object(deploy, "_stop_backend"), \
             mock.patch.object(deploy, "_check_backend_config"), \
             mock.patch.object(deploy, "_launch_backend", side_effect=launch):
            with self.assertRaises(RuntimeError):
                deploy._restore_and_start(binary, backup, {}, Path(self.tempdir.name) / "backend.log")
        self.assertEqual(binary.read_bytes(), b"old-binary")
        self.assertEqual(captured["PUBLIC_BASE_URL"], "https://old.example.com")
        self.assertEqual(captured["CONFIG_REVISION"], "old-revision")
        self.assertEqual(captured["LIVEMORPH_ENV_FILE"], str(deploy.DEPLOY_ENV_FILE))

    def test_rollback_drops_managed_keys_missing_from_backup(self):
        binary = self._binary()
        backup = binary.with_suffix(".bak")
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"new-binary")
        backup.write_bytes(b"old-binary")
        self._write_valid_env(deploy.DEPLOY_ENV_FILE.with_suffix(".rollback"))
        captured = {}

        def launch(_binary, env, _log_path, service):
            captured.update(env)

        process_values = {
            "APP_LATEST_VERSION": "new-process-version",
            "JWT_SECRET": "new-process-secret",
        }
        with mock.patch.dict(os.environ, process_values, clear=False), \
             mock.patch.object(deploy, "_stop_backend"), \
             mock.patch.object(deploy, "_check_backend_config"), \
             mock.patch.object(deploy, "_launch_backend", side_effect=launch):
            with self.assertRaises(RuntimeError):
                deploy._restore_and_start(
                    binary, backup, {}, Path(self.tempdir.name) / "backend.log"
                )

        self.assertEqual(captured["PUBLIC_BASE_URL"], "https://old.example.com")
        self.assertNotIn("APP_LATEST_VERSION", captured)
        self.assertEqual(captured["JWT_SECRET"], "old-deployment-test-secret")
        self.assertNotIn("DECART_API_KEY", captured)
        self.assertNotIn("CONFIG_REVISION", captured)
        self.assertEqual(captured["LIVEMORPH_ENV_FILE"], str(deploy.DEPLOY_ENV_FILE))

    def test_rollback_survives_two_health_restarts(self):
        binary = self._binary()
        backup = binary.with_suffix(".bak")
        binary.parent.mkdir(parents=True)
        binary.write_bytes(b"new-binary")
        backup.write_bytes(b"old-binary")
        deploy.ENV_VARS["PUBLIC_BASE_URL"] = "https://new.example.com"
        deploy.ENV_VARS["JWT_SECRET"] = "new-deployment-test-secret"
        self._write_valid_env(
            deploy.DEPLOY_ENV_FILE.with_suffix(".rollback"), revision="old-revision"
        )
        launches = []

        def launch(_binary, env, _log_path, service="backend"):
            launches.append(dict(env))

        process_values = {
            "PUBLIC_BASE_URL": "https://process-new.example.com",
            "CONFIG_REVISION": "new-revision",
            "APP_LATEST_VERSION": "new-version",
        }
        with mock.patch.dict(os.environ, process_values, clear=False), \
             mock.patch.object(deploy, "_stop_backend"), \
             mock.patch.object(deploy, "_check_backend_config"), \
             mock.patch.object(deploy, "_launch_backend", side_effect=launch):
            with self.assertRaises(RuntimeError):
                deploy._restore_and_start(
                    binary, backup, {}, Path(self.tempdir.name) / "backend.log"
                )
            deploy.start_backend()  # First health restart after rollback.
            first_persisted = deploy.DEPLOY_ENV_FILE.read_text()
            deploy.start_backend()  # Second health restart must still be old.
            second_persisted = deploy.DEPLOY_ENV_FILE.read_text()

        self.assertEqual(len(launches), 3)
        for env in launches:
            self.assertEqual(env["PUBLIC_BASE_URL"], "https://old.example.com")
            self.assertEqual(env["JWT_SECRET"], "old-deployment-test-secret")
            self.assertEqual(env["CONFIG_REVISION"], "old-revision")
            self.assertNotIn("APP_LATEST_VERSION", env)
        self.assertEqual(first_persisted, second_persisted)
        self.assertNotIn("new-revision", second_persisted)
        self.assertNotIn("new-deployment-test-secret", second_persisted)
        self.assertEqual(
            deploy.ENV_VARS["PUBLIC_BASE_URL"], "https://old.example.com"
        )

    def test_rollback_env_backup_is_mandatory_before_any_old_binary_launch(self):
        binary = self._binary()
        backup = binary.with_suffix(".bak")
        binary.parent.mkdir(parents=True)
        backup.write_bytes(b"old-binary")
        rollback = deploy.DEPLOY_ENV_FILE.with_suffix(".rollback")
        for case in ("missing", "invalid"):
            with self.subTest(case=case):
                binary.write_bytes(b"failed-new-binary")
                if case == "missing":
                    rollback.unlink(missing_ok=True)
                else:
                    rollback.write_text("not-a-valid-environment\n")
                with mock.patch.object(deploy, "_stop_backend") as stop, \
                     mock.patch.object(deploy, "_check_backend_config") as check, \
                     mock.patch.object(deploy, "_launch_backend") as launch, \
                     mock.patch.object(deploy, "write_env") as write:
                    with self.assertRaisesRegex(RuntimeError, "environment backup"):
                        deploy._restore_and_start(
                            binary, backup, {"JWT_SECRET": "failed-new-value"},
                            Path(self.tempdir.name) / "backend.log",
                        )
                    with self.assertRaisesRegex(RuntimeError, "environment backup"):
                        deploy.start_backend(recover_from_backup=True)
                stop.assert_not_called()
                check.assert_not_called()
                launch.assert_not_called()
                write.assert_not_called()
                self.assertEqual(binary.read_bytes(), b"failed-new-binary")

    @unittest.skipUnless(
        Path("/proc/self/stat").exists()
        and shutil.which("sleep")
        and shutil.which("true"),
        "Linux procfs and coreutils are required",
    )
    def test_auto_update_build_then_stop_retains_deleted_binary_ownership(self):
        binary = self._binary()
        binary.parent.mkdir(parents=True)
        shutil.copy2(shutil.which("sleep"), binary)
        pid_file = Path(self.tempdir.name) / "update-backend.pid"
        identity_file = Path(self.tempdir.name) / "update-backend.identity.json"
        proc = None
        try:
            with mock.patch.object(deploy, "BACKEND_PID_FILE", pid_file), \
                 mock.patch.object(deploy, "BACKEND_IDENTITY_FILE", identity_file), \
                 mock.patch.object(deploy, "_port_is_listening", return_value=False):
                proc = subprocess.Popen(
                    [str(binary), "30"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
                deploy._record_owned_process(
                    pid_file, identity_file, proc.pid, expected_executable=binary
                )

                def replace_running_binary(args, cwd=None, env=None, **kwargs):
                    replacement = binary.with_suffix(".replacement")
                    shutil.copy2(shutil.which("true"), replacement)
                    os.replace(replacement, binary)
                    self.assertTrue(
                        os.readlink(f"/proc/{proc.pid}/exe").endswith(" (deleted)")
                    )
                    self.assertEqual(
                        deploy._owned_process_pid(pid_file, identity_file), proc.pid
                    )
                    return SimpleNamespace(returncode=0)

                # Exact auto-update order: build/replace first, then stop the old
                # process through start_backend's ownership-aware cleanup.
                with mock.patch.object(deploy, "run", side_effect=replace_running_binary):
                    deploy.build_backend(backup_current=True, force=True)
                self.assertIsNone(proc.poll())
                self.assertTrue(binary.with_suffix(".bak").exists())
                current = deploy._process_identity(proc.pid)
                with mock.patch.object(
                    deploy, "_process_identity",
                    return_value=dict(current, start_time="pid-reused"),
                ):
                    self.assertIsNone(
                        deploy._owned_process_pid(pid_file, identity_file)
                    )

                deploy._stop_backend()
                proc.wait(timeout=5)
                self.assertIsNotNone(proc.returncode)
                self.assertFalse(pid_file.exists())
                self.assertFalse(identity_file.exists())
        finally:
            if proc is not None and proc.poll() is None:
                deploy._kill_process_group(proc.pid, 9)
                proc.wait(timeout=5)


@DEPLOYMENT_SKIP
class ProcessGroupTests(unittest.TestCase):
    def test_timeout_kills_descendants_that_ignore_term(self):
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
            with self.assertRaises(subprocess.TimeoutExpired):
                deploy._run_process_group(
                    [sys.executable, "-c", parent_code, str(child_pid_file)],
                    capture=True,
                    text=True,
                    timeout=0.5,
                    kill_grace=0.2,
                )
            child_pid = int(child_pid_file.read_text())
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                try:
                    fields = Path(f"/proc/{child_pid}/stat").read_text().split()
                    if fields[2] == "Z":
                        break
                except OSError:
                    break
                time.sleep(0.05)
            try:
                fields = Path(f"/proc/{child_pid}/stat").read_text().split()
                self.assertEqual(fields[2], "Z", "descendant is still running")
            except OSError:
                pass


if __name__ == "__main__":
    unittest.main(verbosity=2)
