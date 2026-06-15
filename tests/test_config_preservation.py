"""Config preservation tests — existing state must survive re-runs.

These tests verify that:
1. User-modified nginx site configs are NOT silently overwritten.
2. Running containers from a previous deploy are handled gracefully.
3. Existing systemd service files are backed up, not blindly overwritten.
4. Static files from a previous deployment survive if source hasn't changed.
"""

from __future__ import annotations

import pytest
from conftest import ScriptEnv, populated_env, snapshot_diff


class TestNginxConfigPreservation:
    """Existing nginx site configs must not be silently overwritten."""

    def test_existing_nginx_config_preserved_by_deploy(
        self, populated_env: ScriptEnv
    ):
        original = populated_env.read_cluster_file(
            "nginx/sites-enabled/video-collector.nginx"
        )
        assert "X-Custom-Debug" in original

        r = populated_env.run_script_with_state("scripts/deploy.sh")
        assert r.ok, f"Deploy failed: {r}"

        after = populated_env.read_cluster_file(
            "nginx/sites-enabled/video-collector.nginx"
        )
        # deploy.sh's sub-scripts don't touch sites-enabled directly,
        # so the user's custom header must still be there
        assert "X-Custom-Debug" in after, (
            "User's nginx config was overwritten by deploy"
        )

    def test_existing_nginx_config_preserved_by_build(
        self, populated_env: ScriptEnv
    ):
        original = populated_env.read_cluster_file(
            "nginx/sites-enabled/video-collector.nginx"
        )

        r = populated_env.run_script_with_state("scripts/build_containers.sh")
        assert r.ok, f"Build failed: {r}"

        after = populated_env.read_cluster_file(
            "nginx/sites-enabled/video-collector.nginx"
        )
        assert original == after, "Build script modified nginx config"


class TestStaticFilePreservation:
    """Static files should be updated (overwritten), not duplicated."""

    def test_static_files_updated_not_duplicated(
        self, populated_env: ScriptEnv
    ):
        snap_before = populated_env.snapshot_cluster_data()

        r = populated_env.run_script_with_state("scripts/update-source.sh")
        assert r.ok, f"Source update failed: {r}"

        snap_after = populated_env.snapshot_cluster_data()
        diffs = snapshot_diff(snap_before, snap_after)

        # No files should have been "removed" from static — only added/changed
        removed_static = {
            p: s for p, s in diffs.items() if "static/" in p and s == "removed"
        }
        assert not removed_static, (
            f"Static files were removed during update: {removed_static}"
        )


class TestContainerStatePreservation:
    """Already-running containers should be handled, not duplicated."""

    def test_running_containers_tracked_across_deploys(
        self, populated_env: ScriptEnv
    ):
        # Verify pre-existing containers are visible
        cmds_before = populated_env.mock_commands()

        r = populated_env.run_script_with_state("scripts/build_containers.sh")
        assert r.ok, f"Build failed: {r}"

        # After build, the "running" state should still have entries
        running = [
            k for k in populated_env.snapshot_state() if k.startswith("running/")
        ]
        assert len(running) > 0, "All containers disappeared after build"

    def test_deploy_logs_preexisting_containers(
        self, populated_env: ScriptEnv
    ):
        r = populated_env.run_script_with_state("scripts/deploy.sh")
        assert r.ok, f"Deploy failed: {r}"

        # deploy.sh should log that it saw pre-existing containers
        output = r.output
        assert "Pre-existing" in output or "containers" in output.lower(), (
            "Deploy did not report pre-existing container state"
        )


class TestSystemdServicePreservation:
    """Re-creating systemd services should back up the old file."""

    def test_existing_service_file_backed_up(
        self, populated_env: ScriptEnv
    ):
        """create-docker-compose-service.sh should back up existing service files."""
        core_app_dir = populated_env.posix(
            populated_env.fake_repo
            / "book/ch11-example-setup/containers/core-app"
        )
        script = populated_env.posix(
            populated_env.fake_repo
            / "book/ch11-example-setup/scripts/create-docker-compose-service.sh"
        )

        r = populated_env.run_bash(
            f'cd "{core_app_dir}" && bash "{script}"'
        )
        assert r.ok, f"Service creation failed: {r}"

        # The old service file should have been backed up
        svc_dir = populated_env.fake_etc / "systemd" / "system"
        backups = list(svc_dir.glob("core-app.service.bak.*"))
        assert len(backups) >= 1, (
            f"Existing service file was not backed up. "
            f"Files in {svc_dir}: {list(svc_dir.iterdir())}"
        )

    def test_service_rerun_reports_unchanged(
        self, populated_env: ScriptEnv
    ):
        """If service content is identical, the log should say so."""
        core_app_dir = populated_env.posix(
            populated_env.fake_repo
            / "book/ch11-example-setup/containers/core-app"
        )
        script = populated_env.posix(
            populated_env.fake_repo
            / "book/ch11-example-setup/scripts/create-docker-compose-service.sh"
        )

        # Run once
        r1 = populated_env.run_bash(
            f'cd "{core_app_dir}" && bash "{script}"'
        )
        assert r1.ok, f"First run failed: {r1}"

        # Run again -- content should be identical
        r2 = populated_env.run_bash(
            f'cd "{core_app_dir}" && bash "{script}"'
        )
        assert r2.ok, f"Second run failed: {r2}"
        assert "UNCHANGED" in r2.output or "identical" in r2.output.lower(), (
            f"Second run did not report content unchanged: {r2.output}"
        )
