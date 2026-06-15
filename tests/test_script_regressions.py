"""Script-specific regression tests for known bugs.

These tests catch specific issues that existed (or could exist) in the
original scripts:

1. update-images.sh missing ``set -eu pipefail`` — pull failures go
   unnoticed.
2. create-docker-compose-service.sh using ``sudo cat >`` — redirect
   runs as the current user, not root (the ``sudo tee`` fix).
3. setup-host-server.sh has a bare ``127.0.0.1 video-collector-test.com``
   line that would fail as a command.
4. build_containers.sh with no pre-flight state capture — operator can't
   tell what changed.
"""

from __future__ import annotations

import textwrap

import pytest
from conftest import REPO_ROOT, ScriptEnv


class TestUpdateImagesStrictMode:
    """update-images.sh must use strict error handling."""

    def test_script_has_strict_mode(self):
        """The script must start with set -eu pipefail."""
        script = REPO_ROOT / "book/ch11-example-setup/scripts/update-images.sh"
        content = script.read_text(encoding="utf-8")
        assert "set -eu pipefail" in content, (
            "update-images.sh is missing 'set -eu pipefail' — "
            "pull failures will be silently ignored"
        )

    def test_pull_failure_causes_nonzero_exit(self, script_env: ScriptEnv):
        """A docker pull failure must cause the script to exit nonzero."""
        script_env.set_docker_fail("pull ubuntu*")
        r = script_env.run_script_with_state("scripts/update-images.sh")
        assert not r.ok, (
            "update-images.sh exited 0 despite docker pull failure — "
            "missing set -eu pipefail?"
        )

    def test_pull_failure_reports_error(self, script_env: ScriptEnv):
        script_env.set_docker_fail("pull nginx*")
        r = script_env.run_script_with_state("scripts/update-images.sh")
        assert not r.ok
        assert "ERROR" in r.output or "fail" in r.output.lower(), (
            f"Pull failure not reported: {r.output}"
        )


class TestCreateDockerComposeServiceSudoFix:
    """create-docker-compose-service.sh must use sudo tee, not sudo cat >."""

    def test_script_uses_tee_not_cat_redirect(self):
        """The script should use 'sudo tee' instead of 'sudo cat >'."""
        script = (
            REPO_ROOT
            / "book/ch11-example-setup/scripts/create-docker-compose-service.sh"
        )
        content = script.read_text(encoding="utf-8")
        # The old pattern: sudo cat >/etc/systemd/... <<EOF
        assert "sudo cat >" not in content, (
            "create-docker-compose-service.sh still uses 'sudo cat >' — "
            "the redirect runs as the current user, not root. Use 'sudo tee'."
        )
        assert "sudo tee" in content, (
            "Expected 'sudo tee' pattern not found in script"
        )

    def test_service_file_written_successfully(self, script_env: ScriptEnv):
        """The service file must actually be written to the filesystem."""
        core_app_dir = script_env.posix(
            script_env.fake_repo
            / "book/ch11-example-setup/containers/core-app"
        )
        script = script_env.posix(
            script_env.fake_repo
            / "book/ch11-example-setup/scripts/create-docker-compose-service.sh"
        )

        r = script_env.run_bash(f'cd "{core_app_dir}" && bash "{script}"')
        assert r.ok, f"Service creation failed: {r}"

        svc_file = script_env.fake_etc / "systemd" / "system" / "core-app.service"
        assert svc_file.exists(), (
            f"Service file was not created at {svc_file}"
        )
        content = svc_file.read_text(encoding="utf-8")
        assert "docker compose up" in content, (
            f"Service file content wrong: {content}"
        )

    def test_service_file_has_correct_working_directory(
        self, script_env: ScriptEnv
    ):
        core_app_dir = script_env.posix(
            script_env.fake_repo
            / "book/ch11-example-setup/containers/core-app"
        )
        script = script_env.posix(
            script_env.fake_repo
            / "book/ch11-example-setup/scripts/create-docker-compose-service.sh"
        )
        r = script_env.run_bash(f'cd "{core_app_dir}" && bash "{script}"')
        assert r.ok

        svc_file = script_env.fake_etc / "systemd" / "system" / "core-app.service"
        content = svc_file.read_text(encoding="utf-8")
        assert "WorkingDirectory=" in content


class TestSetupHostServerHostsLine:
    """setup-host-server.sh must not have a bare IP address as a command."""

    def test_no_bare_hosts_line(self):
        """The /etc/hosts entry must use echo/tee, not a bare string."""
        script = REPO_ROOT / "book/ch11-example-setup/setup-host-server.sh"
        content = script.read_text(encoding="utf-8")

        # The old bug: a line that is just "127.0.0.1 video-collector-test.com"
        # which bash would try to execute as a command
        lines = content.splitlines()
        for i, line in enumerate(lines, 1):
            stripped = line.strip()
            if stripped.startswith("127.0.0.1") and "video-collector-test.com" in stripped:
                # It should be inside an echo/tee command, not bare
                assert stripped.startswith(("echo", "#")), (
                    f"Line {i}: bare IP address will fail as command: '{stripped}'"
                )

    def test_hosts_entry_is_idempotent(self):
        """The hosts entry should check before appending."""
        script = REPO_ROOT / "book/ch11-example-setup/setup-host-server.sh"
        content = script.read_text(encoding="utf-8")

        assert "grep" in content and "video-collector-test.com" in content, (
            "setup-host-server.sh does not check for existing hosts entry"
        )


class TestSetupHostServerNetworkIdempotency:
    """Docker network creation should be idempotent."""

    def test_network_creation_has_guard(self):
        script = REPO_ROOT / "book/ch11-example-setup/setup-host-server.sh"
        content = script.read_text(encoding="utf-8")

        assert "network inspect" in content or "already exists" in content, (
            "setup-host-server.sh does not check for existing docker network"
        )


class TestBuildContainersPreFlight:
    """build_containers.sh should capture state before making changes."""

    def test_build_captures_pre_state(self):
        script = (
            REPO_ROOT
            / "book/ch11-example-setup/scripts/build_containers.sh"
        )
        content = script.read_text(encoding="utf-8")
        assert "docker ps" in content or "snapshot" in content.lower(), (
            "build_containers.sh does not capture pre-build container state"
        )

    def test_build_reports_state_diff(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r.ok

        output = r.output
        assert "Build started" in output or "currently running" in output.lower(), (
            f"Pre-build state not reported: {output}"
        )
        assert "Build complete" in output or "now running" in output.lower(), (
            f"Post-build state not reported: {output}"
        )


class TestDeployScriptOverridableRepoPath:
    """Scripts must allow REPO_PATH override for testing/custom layouts."""

    @pytest.mark.parametrize(
        "script_name",
        ["deploy.sh", "update-source.sh", "build_containers.sh"],
    )
    def test_repo_path_overridable(self, script_name: str):
        script = REPO_ROOT / "book/ch11-example-setup/scripts" / script_name
        content = script.read_text(encoding="utf-8")
        assert "REPO_PATH:-" in content or 'REPO_PATH="${REPO_PATH' in content, (
            f"{script_name} does not allow REPO_PATH env override"
        )


class TestLogToFile:
    """Scripts should support DEPLOY_LOG_FILE for persistent logging."""

    def test_deploy_writes_to_log_file(self, script_env: ScriptEnv):
        log_file = script_env.tmp_path / "deploy.log"
        log_file_posix = script_env._to_posix_path(log_file)
        r = script_env.run_script_with_state(
            "scripts/deploy.sh",
            extra_env={"DEPLOY_LOG_FILE": log_file_posix},
        )
        assert r.ok
        assert log_file.exists(), "Deploy log file was not created"
        log_content = log_file.read_text(encoding="utf-8")
        assert len(log_content) > 0, "Deploy log file is empty"
        assert "Deploy" in log_content, (
            f"Log file doesn't contain deploy entries: {log_content[:200]}"
        )
