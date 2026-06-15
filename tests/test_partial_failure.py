"""Partial failure and recovery tests.

These tests verify that:
1. If a sub-step fails, the pipeline stops (not continues silently).
2. On failure, the log shows exactly which step failed and what state remains.
3. Already-built tiers are NOT rolled back, but clearly reported.
4. After a partial failure, re-running the pipeline can recover.
"""

from __future__ import annotations

import pytest
from conftest import ScriptEnv


class TestDeployStopsOnFailure:
    """deploy.sh must stop at the first failing sub-script."""

    def test_deploy_stops_when_image_pull_fails(self, script_env: ScriptEnv):
        script_env.set_docker_fail("pull ubuntu*")
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert not r.ok, "Deploy should have failed but succeeded"

        # Subsequent steps should not have run
        commands = script_env.mock_commands()
        # After the first docker pull failure, there should be no
        # "compose build" or "compose up" calls
        build_calls = [c for c in commands if "compose build" in c]
        assert len(build_calls) == 0, (
            f"Build ran despite pull failure: {build_calls}"
        )

    def test_deploy_stops_when_git_pull_fails(self, script_env: ScriptEnv):
        script_env.set_git_fail("pull*")
        r = script_env.run_script_with_state("scripts/deploy.sh")
        assert not r.ok, "Deploy should have failed but succeeded"

        # build_containers should not have run
        commands = script_env.mock_commands()
        build_calls = [c for c in commands if "compose build" in c]
        assert len(build_calls) == 0, (
            f"Build ran despite git failure: {build_calls}"
        )


class TestBuildContainersPartialFailure:
    """build_containers.sh must handle partial build failures gracefully."""

    def test_build_failure_stops_before_restart(self, script_env: ScriptEnv):
        # Make docker compose build fail for the core-app
        script_env.set_docker_fail("compose build")

        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert not r.ok, "Build should have failed"

        # No "compose up" should have been called (restarts skipped on failure)
        commands = script_env.mock_commands()
        up_calls = [c for c in commands if "compose up" in c]
        assert len(up_calls) == 0, (
            f"Containers were restarted despite build failure: {up_calls}"
        )

    def test_build_failure_reports_completed_tiers(self, script_env: ScriptEnv):
        """On build failure, the log must show which tiers completed."""
        script_env.set_docker_fail("compose build")
        r = script_env.run_script_with_state("scripts/build_containers.sh")
        assert not r.ok

        output = r.output
        # The summary should mention which tier failed
        assert "FAILED" in output or "fail" in output.lower(), (
            f"No failure reported in output: {output}"
        )
        # Should report the build summary
        assert "Build summary" in output or "built=" in output, (
            f"No build summary in output: {output}"
        )

    def test_build_failure_preserves_running_containers(
        self, populated_env: ScriptEnv
    ):
        """If build fails, previously running containers should still be tracked."""
        # Record pre-existing running containers
        running_before = {
            k
            for k in populated_env.snapshot_state()
            if k.startswith("running/")
        }
        assert len(running_before) > 0, "Test setup error: no pre-existing containers"

        populated_env.set_docker_fail("compose build")
        r = populated_env.run_script_with_state("scripts/build_containers.sh")
        assert not r.ok

        # Running containers should NOT have been removed
        # (because restarts are skipped on build failure)
        running_after = {
            k
            for k in populated_env.snapshot_state()
            if k.startswith("running/")
        }
        assert running_before == running_after, (
            f"Running containers changed after failed build: "
            f"{running_before} -> {running_after}"
        )


class TestRecoveryAfterFailure:
    """After a partial failure, fixing the cause and re-running should succeed."""

    def test_recover_after_docker_failure(self, script_env: ScriptEnv):
        # First run: docker fails
        script_env.set_docker_fail("pull ubuntu*")
        r1 = script_env.run_script_with_state("scripts/deploy.sh")
        assert not r1.ok

        # Second run: docker works again
        script_env.clear_docker_fail()
        r2 = script_env.run_script_with_state("scripts/deploy.sh")
        assert r2.ok, f"Recovery deploy failed: {r2}"

    def test_recover_after_git_failure(self, script_env: ScriptEnv):
        script_env.set_git_fail("pull*")
        r1 = script_env.run_script_with_state("scripts/deploy.sh")
        assert not r1.ok

        script_env.clear_git_fail()
        r2 = script_env.run_script_with_state("scripts/deploy.sh")
        assert r2.ok, f"Recovery deploy failed: {r2}"

    def test_recover_build_after_fixing_docker(self, script_env: ScriptEnv):
        script_env.set_docker_fail("compose build")
        r1 = script_env.run_script_with_state("scripts/build_containers.sh")
        assert not r1.ok

        script_env.clear_docker_fail()
        r2 = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r2.ok, f"Recovery build failed: {r2}"


class TestUpdateSourcePartialFailure:
    """update-source.sh should stop and report on git pull failure."""

    def test_git_pull_failure_stops_update(self, script_env: ScriptEnv):
        script_env.set_git_fail("pull*")
        r = script_env.run_script_with_state("scripts/update-source.sh")
        assert not r.ok

        output = r.output
        assert "ERROR" in output or "fail" in output.lower(), (
            f"Git failure not reported: {output}"
        )

    def test_git_pull_failure_preserves_local_changes(
        self, script_env: ScriptEnv
    ):
        """When git pull fails, the log should mention local changes are preserved."""
        script_env.set_git_fail("pull*")
        r = script_env.run_script_with_state("scripts/update-source.sh")
        assert not r.ok

        assert "preserved" in r.output.lower() or "local" in r.output.lower(), (
            f"Did not mention preservation of local state: {r.output}"
        )
