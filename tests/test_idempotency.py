"""Idempotency tests — running scripts twice must not corrupt state.

These tests verify that:
1. A second deploy after a successful first deploy exits 0.
2. No duplicate entries appear in configs or state.
3. Container state is consistent across runs.
4. Static file sync is safe to repeat.
"""

from __future__ import annotations

import pytest
from conftest import ScriptEnv, snapshot_diff


class TestDeployIdempotency:
    """deploy.sh can be re-run without side-effects."""

    def test_deploy_twice_succeeds(self, script_env: ScriptEnv):
        r1 = script_env.run_script_with_state("scripts/deploy.sh")
        assert r1.ok, f"First deploy failed: {r1}"

        r2 = script_env.run_script_with_state("scripts/deploy.sh")
        assert r2.ok, f"Second deploy failed: {r2}"

    def test_deploy_twice_no_duplicate_container_state(self, script_env: ScriptEnv):
        script_env.run_script_with_state("scripts/deploy.sh")
        state_after_first = script_env.snapshot_state()

        script_env.run_script_with_state("scripts/deploy.sh")
        state_after_second = script_env.snapshot_state()

        # Running markers should be the same set
        running_first = {
            k for k in state_after_first if k.startswith("running/")
        }
        running_second = {
            k for k in state_after_second if k.startswith("running/")
        }
        assert running_first == running_second, (
            f"Container state drifted between deploys: "
            f"{running_first} vs {running_second}"
        )

    def test_deploy_twice_no_duplicate_systemd_state(self, script_env: ScriptEnv):
        """systemd enable/start should not create duplicate markers."""
        script_env.run_script_with_state("scripts/deploy.sh")
        script_env.run_script_with_state("scripts/deploy.sh")

        systemd_files = [
            k
            for k in script_env.snapshot_state()
            if k.startswith("systemd/")
        ]
        # Should not have duplicate .enabled / .started files
        names = [f.split("/")[-1] for f in systemd_files]
        assert len(names) == len(set(names)), f"Duplicate systemd markers: {names}"


class TestBuildContainersIdempotency:
    """build_containers.sh can be re-run without side-effects."""

    def test_build_twice_succeeds(self, script_env: ScriptEnv):
        r1 = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r1.ok, f"First build failed: {r1}"

        r2 = script_env.run_script_with_state("scripts/build_containers.sh")
        assert r2.ok, f"Second build failed: {r2}"

    def test_build_twice_preserves_running_state(self, script_env: ScriptEnv):
        script_env.run_script_with_state("scripts/build_containers.sh")
        snap1 = script_env.snapshot_state()

        script_env.run_script_with_state("scripts/build_containers.sh")
        snap2 = script_env.snapshot_state()

        running1 = {k for k in snap1 if k.startswith("running/")}
        running2 = {k for k in snap2 if k.startswith("running/")}
        assert running1 == running2


class TestUpdateImagesIdempotency:
    """update-images.sh can be re-run safely."""

    def test_pull_twice_succeeds(self, script_env: ScriptEnv):
        r1 = script_env.run_script_with_state("scripts/update-images.sh")
        assert r1.ok, f"First pull failed: {r1}"

        r2 = script_env.run_script_with_state("scripts/update-images.sh")
        assert r2.ok, f"Second pull failed: {r2}"


class TestUpdateSourceIdempotency:
    """update-source.sh can be re-run safely."""

    def test_update_source_twice_succeeds(self, script_env: ScriptEnv):
        r1 = script_env.run_script_with_state("scripts/update-source.sh")
        assert r1.ok, f"First source update failed: {r1}"

        r2 = script_env.run_script_with_state("scripts/update-source.sh")
        assert r2.ok, f"Second source update failed: {r2}"

    def test_static_files_no_duplicates(self, script_env: ScriptEnv):
        """cp -r should overwrite, not create nested duplicates."""
        script_env.run_script_with_state("scripts/update-source.sh")
        snap1 = script_env.snapshot_cluster_data()

        script_env.run_script_with_state("scripts/update-source.sh")
        snap2 = script_env.snapshot_cluster_data()

        static_files_1 = {k for k in snap1 if "static/" in k}
        static_files_2 = {k for k in snap2 if "static/" in k}
        assert static_files_1 == static_files_2, (
            f"Static files changed between runs: "
            f"{snapshot_diff(snap1, snap2)}"
        )


class TestFullPipelineIdempotency:
    """The full setup→deploy→deploy pipeline is stable."""

    def test_deploy_three_times_stable(self, script_env: ScriptEnv):
        """Three consecutive deploys should all succeed with identical end state."""
        results = []
        snapshots = []
        for i in range(3):
            r = script_env.run_script_with_state("scripts/deploy.sh")
            assert r.ok, f"Deploy #{i+1} failed: {r}"
            results.append(r)
            snapshots.append(script_env.snapshot_state())

        # State after deploy 2 and 3 should be identical
        running_2 = {k for k in snapshots[1] if k.startswith("running/")}
        running_3 = {k for k in snapshots[2] if k.startswith("running/")}
        assert running_2 == running_3, "State not stable after repeated deploys"
