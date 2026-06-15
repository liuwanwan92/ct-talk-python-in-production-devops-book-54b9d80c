"""Diagnostic quality tests — failure output must be actionable.

These tests verify that when things go wrong, the log output tells the
operator exactly:
1. Which step failed and why.
2. What the container/system state looks like at the point of failure.
3. What was already completed (and therefore NOT rolled back).
4. What hints exist for recovery.
"""

from __future__ import annotations

import pytest
from conftest import ScriptEnv


class TestDeployDiagnostics:
    """deploy.sh output quality."""

    def test_deploy_reports_each_step(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert r.ok, f"Deploy failed: {r}"

        output = r.output
        for step in ("update-images", "update-source", "build-containers"):
            assert step in output, (
                f"Step '{step}' not mentioned in deploy output"
            )

    def test_deploy_summary_on_success(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert r.ok

        assert "summary" in r.output.lower() or "passed" in r.output.lower(), (
            f"No summary in successful deploy output: {r.output}"
        )

    def test_deploy_summary_on_failure(self, script_env: ScriptEnv):
        script_env.set_docker_fail("pull ubuntu*")
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert not r.ok

        output = r.output
        # Must mention which step failed
        assert "FAILED" in output or "fail" in output.lower(), (
            f"Failure not clearly reported: {output}"
        )
        # Must include a summary
        assert "summary" in output.lower(), (
            f"No summary on failure: {output}"
        )

    def test_deploy_logs_container_state(self, script_env: ScriptEnv):
        """Deploy should log container state (pre-existing or post-deploy)."""
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert r.ok

        output = r.output.lower()
        assert "container" in output or "running" in output, (
            f"No container state logged: {r.output}"
        )

    def test_deploy_logs_repo_path(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert "REPO_PATH" in r.output, (
            f"REPO_PATH not logged: {r.output}"
        )


class TestBuildDiagnostics:
    """build_containers.sh output quality."""

    def test_build_reports_each_tier(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r.ok

        output = r.output
        for tier in ("base-images", "core-app", "web-servers"):
            assert tier in output.lower() or tier.replace("-", "") in output.lower(), (
                f"Tier '{tier}' not mentioned in build output"
            )

    def test_build_reports_container_diff(self, script_env: ScriptEnv):
        """Build output should show before/after container state."""
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r.ok

        output = r.output
        assert "before" in output.lower() or "currently running" in output.lower(), (
            f"No pre-build state reported: {r.output}"
        )

    def test_build_failure_reports_recovery_hint(self, script_env: ScriptEnv):
        script_env.set_docker_fail("compose build")
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert not r.ok

        assert "recovery" in r.output.lower() or "hint" in r.output.lower(), (
            f"No recovery hint on failure: {r.output}"
        )

    def test_build_failure_reports_which_tiers_succeeded(
        self, script_env: ScriptEnv
    ):
        script_env.set_docker_fail("compose build")
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert not r.ok

        output = r.output
        assert "built=" in output or "completed" in output.lower(), (
            f"Doesn't report which tiers completed: {r.output}"
        )


class TestUpdateImagesDiagnostics:
    """update-images.sh output quality."""

    def test_pull_reports_each_image(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/update-images.sh")
        assert r.ok

        output = r.output
        assert "ubuntu" in output.lower(), "ubuntu pull not reported"
        assert "nginx" in output.lower(), "nginx pull not reported"

    def test_pull_failure_reports_which_image(self, script_env: ScriptEnv):
        script_env.set_docker_fail("pull ubuntu*")
        r = script_env.run_script_with_state("scripts/update-images.sh")
        assert not r.ok

        assert "ubuntu" in r.output.lower() or "ERROR" in r.output, (
            f"Failing image not identified in output: {r.output}"
        )


class TestUpdateSourceDiagnostics:
    """update-source.sh output quality."""

    def test_source_update_reports_each_step(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/update-source.sh")
        assert r.ok

        output = r.output
        assert "infrastructure" in output.lower() or "Updating" in output, (
            f"Infrastructure update not reported: {r.output}"
        )

    def test_source_update_warns_on_dirty_repo(self, script_env: ScriptEnv):
        script_env.set_git_dirty(True)
        r = script_env.run_script_with_state("scripts/update-source.sh")
        assert r.ok  # dirty repo is a warning, not a failure

        assert "WARNING" in r.output or "uncommitted" in r.output.lower(), (
            f"Dirty repo not warned about: {r.output}"
        )

    def test_source_update_reports_static_file_count(
        self, script_env: ScriptEnv
    ):
        r = script_env.run_script_with_state("scripts/update-source.sh")
        assert r.ok

        # Should report how many static files were synced
        assert "file" in r.output.lower() or "static" in r.output.lower(), (
            f"Static file sync not reported: {r.output}"
        )


class TestTimestamps:
    """All script output should include timestamps."""

    def test_deploy_output_has_timestamps(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert r.ok

        # Timestamps are in [YYYY-MM-DD HH:MM:SS] format
        import re
        ts_pattern = r"\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\]"
        matches = re.findall(ts_pattern, r.stdout)
        assert len(matches) >= 3, (
            f"Expected timestamps in output, found {len(matches)}: {r.stdout[:300]}"
        )

    def test_build_output_has_timestamps(self, script_env: ScriptEnv):
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r.ok

        import re
        ts_pattern = r"\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\]"
        matches = re.findall(ts_pattern, r.stdout)
        assert len(matches) >= 2, (
            f"Expected timestamps in build output: {r.stdout[:300]}"
        )
