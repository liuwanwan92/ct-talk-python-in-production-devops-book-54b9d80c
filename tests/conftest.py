"""Shared test infrastructure for deployment-script tests.

Provides:
- ``ScriptEnv`` — spins up an isolated fake filesystem that mirrors the
  real ``/cluster-data`` / ``/cluster-src`` layout, wires up mock
  shell commands (docker, git, systemctl, sudo), and exposes helpers
  for running scripts, creating files, and taking directory snapshots.
- ``script_env`` / ``populated_env`` pytest fixtures.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import textwrap
from pathlib import Path

import pytest

# Root of the real repository (tests/ lives one level below it)
REPO_ROOT = Path(__file__).resolve().parent.parent


# ---------------------------------------------------------------------------
# Directory-snapshot helper
# ---------------------------------------------------------------------------

def take_snapshot(directory: Path) -> dict[str, dict]:
    """Return ``{relative_path: {size, sha256}}`` for every file under *directory*."""
    snap: dict[str, dict] = {}
    for root, _dirs, files in os.walk(directory):
        for fname in files:
            fpath = Path(root) / fname
            # Normalize to forward slashes for cross-platform consistency
            rel = str(fpath.relative_to(directory)).replace("\\", "/")
            data = fpath.read_bytes()
            snap[rel] = {
                "size": len(data),
                "sha256": hashlib.sha256(data).hexdigest()[:16],
            }
    return snap


def snapshot_diff(before: dict, after: dict) -> dict:
    """Compare two snapshots.

    Returns ``{path: 'added'|'removed'|'changed'}``.
    """
    diffs: dict[str, str] = {}
    for p in set(before) | set(after):
        if p not in before:
            diffs[p] = "added"
        elif p not in after:
            diffs[p] = "removed"
        elif before[p]["sha256"] != after[p]["sha256"]:
            diffs[p] = "changed"
    return diffs


# ---------------------------------------------------------------------------
# ScriptEnv — isolated test environment
# ---------------------------------------------------------------------------

class ScriptEnv:
    """One-shot isolated environment for running deployment scripts.

    Typical usage in a test::

        def test_deploy_idempotent(script_env: ScriptEnv):
            env = script_env
            r1 = env.run_script("scripts/deploy.sh")
            r2 = env.run_script("scripts/deploy.sh")
            assert r2.returncode == 0
    """

    def __init__(self, tmp_path: Path):
        self.tmp_path = tmp_path
        self.fake_repo = tmp_path / "cluster-src"
        self.cluster_data = tmp_path / "cluster-data"
        self.mock_bin = tmp_path / "mock-bin"

        self._build_layout()
        self._install_mocks()

    # -- internal setup ---------------------------------------------------

    def _build_layout(self) -> None:
        """Create a directory tree that mirrors the real production layout."""
        # Copy the real book/ tree into the fake repo so that scripts
        # find compose files, Dockerfiles, nginx configs, and sub-scripts
        # at the same relative paths they use in production.
        book_src = REPO_ROOT / "book"
        book_dst = self.fake_repo / "book"
        shutil.copytree(book_src, book_dst)

        # cluster-data skeleton
        for sub in (
            "nginx/static/video-collector",
            "nginx/logs",
            "nginx/sites-enabled",
            "nginx/letsencrypt-etc",
            "nginx/letsencrypt-www",
            "nginx/certbot/www",
            "logs/video-collector",
            "video-collector-data/logs",
        ):
            (self.cluster_data / sub).mkdir(parents=True, exist_ok=True)

        # App source stub — enough for update-source.sh's static-file copy
        app_static = (
            self.fake_repo
            / "book/ch11-example-setup/containers/core-app"
            / "video-collector-docker/src/htmx-python-course"
            / "code/ch7_infinite_scroll/ch7_final_video_collector/static"
        )
        app_static.mkdir(parents=True, exist_ok=True)
        (app_static / "placeholder.css").write_text("/* test stub */\n")

        # .git marker so git-pull mock knows this is a repo
        (self.fake_repo / "book" / ".git").mkdir(exist_ok=True)
        (app_static.parent.parent.parent.parent).joinpath(".git").mkdir(
            exist_ok=True
        )

    def _install_mocks(self) -> None:
        """Create mock shell commands and prepend them to PATH."""
        self.mock_bin.mkdir(exist_ok=True)
        self._mock_docker()
        self._mock_git()
        self._mock_systemctl()
        self._mock_sudo()
        self._mock_tee()

    # ---- mock: docker ---------------------------------------------------

    def _mock_docker(self) -> None:
        self.mock_bin.joinpath("docker").write_text(
            textwrap.dedent(
                '''\
                #!/usr/bin/env bash
                LOG="${MOCK_LOG:-/dev/null}"
                STATE_DIR="${MOCK_STATE_DIR}"
                echo "docker $*" >> "$LOG"

                # ---- failure injection -----------------------------------
                if [ -n "${DOCKER_FAIL_PATTERN:-}" ]; then
                    case "$*" in
                        $DOCKER_FAIL_PATTERN)
                            echo "MOCK-DOCKER: injected failure for: $*" >&2
                            exit 1
                            ;;
                    esac
                fi

                # ---- pull ------------------------------------------------
                if [ "$1" = "pull" ]; then
                    exit 0
                fi

                # ---- image inspect (for reporting) -----------------------
                if [ "$1" = "image" ] && [ "${2:-}" = "inspect" ]; then
                    echo "sha256:mock_image_id_$(date +%s) 2025-01-01"
                    exit 0
                fi

                # ---- compose ---------------------------------------------
                if [ "$1" = "compose" ]; then
                    sub="${2:-}"
                    case "$sub" in
                        build)
                            mkdir -p "${STATE_DIR}/builds"
                            touch "${STATE_DIR}/builds/${3:-unknown}"
                            ;;
                        up)
                            mkdir -p "${STATE_DIR}/running"
                            # derive service name from the compose dir
                            svc="$(basename "${PWD}")"
                            touch "${STATE_DIR}/running/${svc}"
                            ;;
                        down)
                            svc="$(basename "${PWD}")"
                            rm -f "${STATE_DIR}/running/${svc}"
                            ;;
                        ls)
                            if [ -d "${STATE_DIR}/running" ]; then
                                for f in "${STATE_DIR}/running/"*; do
                                    [ -e "$f" ] && basename "$f"
                                done
                            fi
                            ;;
                    esac
                    exit 0
                fi

                # ---- ps --------------------------------------------------
                if [ "$1" = "ps" ]; then
                    if [ -d "${STATE_DIR}/running" ]; then
                        for f in "${STATE_DIR}/running/"*; do
                            [ -e "$f" ] && echo "$(basename "$f") running"
                        done
                    fi
                    exit 0
                fi

                # ---- network inspect -------------------------------------
                if [ "$1" = "network" ] && [ "${2:-}" = "inspect" ]; then
                    svc_name="${3:-}"
                    if [ -f "${STATE_DIR}/networks/${svc_name}" ]; then
                        exit 0
                    fi
                    exit 1
                fi

                # ---- network create --------------------------------------
                if [ "$1" = "network" ] && [ "${2:-}" = "create" ]; then
                    mkdir -p "${STATE_DIR}/networks"
                    # find the network name (last arg or after --name)
                    for arg in "$@"; do
                        case "$arg" in
                            --*) ;;
                            create|bridge|-d|-*) ;;
                            *) touch "${STATE_DIR}/networks/${arg}" ;;
                        esac
                    done
                    exit 0
                fi

                exit 0
                '''
            )
        )
        self.mock_bin.joinpath("docker").chmod(0o755)

    # ---- mock: git ------------------------------------------------------

    def _mock_git(self) -> None:
        self.mock_bin.joinpath("git").write_text(
            textwrap.dedent(
                '''\
                #!/usr/bin/env bash
                LOG="${MOCK_LOG:-/dev/null}"
                echo "git $*" >> "$LOG"

                if [ -n "${GIT_FAIL_PATTERN:-}" ]; then
                    case "$*" in
                        $GIT_FAIL_PATTERN)
                            echo "MOCK-GIT: injected failure for: $*" >&2
                            exit 1
                            ;;
                    esac
                fi

                # status --porcelain → empty (clean working tree by default)
                if [ "$1" = "status" ]; then
                    if [ -n "${GIT_DIRTY_STATUS:-}" ]; then
                        echo " M modified-file.py"
                    fi
                    exit 0
                fi

                # pull → ok
                if [ "$1" = "pull" ]; then
                    exit 0
                fi

                exit 0
                '''
            )
        )
        self.mock_bin.joinpath("git").chmod(0o755)

    # ---- mock: systemctl ------------------------------------------------

    def _mock_systemctl(self) -> None:
        self.mock_bin.joinpath("systemctl").write_text(
            textwrap.dedent(
                '''\
                #!/usr/bin/env bash
                LOG="${MOCK_LOG:-/dev/null}"
                STATE_DIR="${MOCK_STATE_DIR}"
                echo "systemctl $*" >> "$LOG"
                mkdir -p "${STATE_DIR}/systemd"

                if [ "$1" = "enable" ]; then
                    touch "${STATE_DIR}/systemd/$(basename "${2:-svc}" .service).enabled"
                elif [ "$1" = "start" ]; then
                    touch "${STATE_DIR}/systemd/$(basename "${2:-svc}" .service).started"
                elif [ "$1" = "is-enabled" ]; then
                    [ -f "${STATE_DIR}/systemd/$(basename "${2:-svc}" .service).enabled" ]
                fi
                exit 0
                '''
            )
        )
        self.mock_bin.joinpath("systemctl").chmod(0o755)

    # ---- mock: sudo (transparent passthrough) ---------------------------

    def _mock_sudo(self) -> None:
        # `sudo` in the scripts is used for:
        #   - writing to /etc/systemd/system/ (we redirect to fake_etc)
        #   - systemctl (already mocked)
        #   - cp/cat of system files
        # This mock simply executes the command without privilege elevation
        # and patches hardcoded system paths to point inside the temp dir.
        self.mock_bin.joinpath("sudo").write_text(
            textwrap.dedent(
                '''\
                #!/usr/bin/env bash
                LOG="${MOCK_LOG:-/dev/null}"
                echo "sudo $*" >> "$LOG"

                # Rewrite system paths to temp paths
                FAKE_ETC="${FAKE_ETC_SYSTEM}"
                cmd=()
                for arg in "$@"; do
                    case "$arg" in
                        /etc/systemd/system/*)
                            arg="${FAKE_ETC}/systemd/system/$(basename "$arg")"
                            ;;
                        /etc/hosts)
                            arg="${FAKE_ETC}/hosts"
                            ;;
                    esac
                    cmd+=("$arg")
                done

                # Ensure target directories exist for write operations
                case "${cmd[*]}" in
                    tee*|cp*)
                        for arg in "${cmd[@]}"; do
                            dir="$(dirname "$arg" 2>/dev/null)" || continue
                            [ -n "$dir" ] && mkdir -p "$dir" 2>/dev/null || true
                        done
                        ;;
                esac

                # Execute the command
                "${cmd[@]}"
                '''
            ),
            newline="\n",
        )
        self.mock_bin.joinpath("sudo").chmod(0o755)

    # ---- mock: tee (rewrite system paths) -------------------------------

    def _mock_tee(self) -> None:
        # Some scripts use `sudo tee /etc/...` — we need tee to redirect
        # to our fake paths when sudo rewrites them.
        # Actually, the sudo mock above already rewrites paths before
        # executing `tee`, so the real `tee` works fine on the fake paths.
        # No extra mock needed — real tee handles it.
        pass

    # -- public API -------------------------------------------------------

    @staticmethod
    def _to_windows_path(p: Path) -> str:
        """Convert a POSIX path to Windows format (for cygwin PATH)."""
        import sys
        if sys.platform != "win32":
            return str(p)
        try:
            result = subprocess.run(
                ["cygpath", "-w", str(p)],
                capture_output=True, text=True, encoding="utf-8",
            )
            if result.returncode == 0:
                return result.stdout.strip()
        except FileNotFoundError:
            pass
        # Fallback: manual conversion C:\Users\... -> C:/Users/...
        return str(p).replace("/", "\\")

    @staticmethod
    def _to_posix_path(p: Path) -> str:
        """Convert a Windows path to POSIX format (for bash scripts)."""
        import sys
        if sys.platform != "win32":
            return str(p)
        try:
            result = subprocess.run(
                ["cygpath", str(p)],
                capture_output=True, text=True, encoding="utf-8",
            )
            if result.returncode == 0:
                return result.stdout.strip()
        except FileNotFoundError:
            pass
        # Fallback: C:\Users\xxx -> /cygdrive/c/Users/xxx
        s = str(p).replace("\\", "/")
        if len(s) >= 2 and s[1] == ":":
            s = f"/cygdrive/{s[0].lower()}{s[2:]}"
        return s

    @property
    def env(self) -> dict[str, str]:
        """Environment dict for subprocess calls."""
        import sys
        e = os.environ.copy()
        mock_bin_win = self._to_windows_path(self.mock_bin)
        # On Windows/cygwin, PATH uses ';' separator and Windows paths
        path_sep = ";" if sys.platform == "win32" else ":"
        e.update(
            {
                # Bash scripts consume these as POSIX paths
                "REPO_PATH": self._to_posix_path(self.fake_repo),
                "MOCK_LOG": self._to_posix_path(self.mock_log_path),
                "MOCK_STATE_DIR": self._to_posix_path(self.state_dir),
                "FAKE_ETC_SYSTEM": self._to_posix_path(self.fake_etc),
                "PATH": f"{mock_bin_win}{path_sep}{e['PATH']}",
                "HOME": self._to_posix_path(self.tmp_path / "home"),
            }
        )
        # Ensure HOME exists
        (self.tmp_path / "home").mkdir(exist_ok=True)
        return e

    @property
    def mock_log_path(self) -> Path:
        return self.tmp_path / "mock-commands.log"

    @property
    def state_dir(self) -> Path:
        d = self.tmp_path / "mock-state"
        d.mkdir(exist_ok=True)
        return d

    @property
    def fake_etc(self) -> Path:
        d = self.tmp_path / "fake-etc"
        d.mkdir(exist_ok=True)
        (d / "systemd" / "system").mkdir(parents=True, exist_ok=True)
        return d

    def run_script(
        self,
        script_rel: str,
        *,
        extra_env: dict[str, str] | None = None,
        timeout: int = 30,
    ) -> "ScriptResult":
        """Run a script from the fake repo and capture output.

        Parameters
        ----------
        script_rel : str
            Path relative to the fake repo root, e.g. ``"scripts/deploy.sh"``
            or ``"scripts/build_containers.sh"``.
        extra_env : dict, optional
            Additional environment variables merged on top of the base env.
        """
        script_path = self.fake_repo / "book/ch11-example-setup" / script_rel
        e = self.env
        if extra_env:
            e.update(extra_env)

        result = subprocess.run(
            ["bash", str(script_path)],
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=e,
            timeout=timeout,
        )
        return ScriptResult(result)

    def run_bash(
        self,
        code: str,
        *,
        extra_env: dict[str, str] | None = None,
    ) -> "ScriptResult":
        """Run arbitrary bash code in the test environment."""
        e = self.env
        if extra_env:
            e.update(extra_env)
        result = subprocess.run(
            ["bash", "-c", code],
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=e,
            timeout=30,
        )
        return ScriptResult(result)

    def posix(self, p: Path) -> str:
        """Convert a Path to a POSIX string suitable for bash commands."""
        return self._to_posix_path(p)

    def create_cluster_file(self, rel_path: str, content: str) -> Path:
        """Create a file inside the fake ``/cluster-data`` tree."""
        p = self.cluster_data / rel_path
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content)
        return p

    def read_cluster_file(self, rel_path: str) -> str:
        return (self.cluster_data / rel_path).read_text(encoding="utf-8")

    def cluster_file_exists(self, rel_path: str) -> bool:
        return (self.cluster_data / rel_path).exists()

    def snapshot_cluster_data(self) -> dict[str, dict]:
        return take_snapshot(self.cluster_data)

    def snapshot_state(self) -> dict[str, dict]:
        return take_snapshot(self.state_dir)

    def mock_commands(self) -> list[str]:
        """Return the list of mock command invocations logged so far."""
        if self.mock_log_path.exists():
            return self.mock_log_path.read_text(encoding="utf-8").splitlines()
        return []

    def clear_mock_log(self) -> None:
        """Clear the mock command log."""
        if self.mock_log_path.exists():
            self.mock_log_path.write_text("")

    def set_docker_fail(self, pattern: str) -> None:
        """Make the docker mock fail when its args match *pattern*.

        The pattern is matched via bash ``case`` globbing, e.g.
        ``"compose build"*`` or ``"pull ubuntu"*``.
        """
        # Write a control file the docker mock reads
        (self.state_dir / "docker_fail_pattern").write_text(pattern)
        # Actually, the mock reads DOCKER_FAIL_PATTERN env var, so we
        # store it and inject via extra_env in run_script.
        self._docker_fail_pattern = pattern

    def clear_docker_fail(self) -> None:
        self._docker_fail_pattern = ""

    def set_git_fail(self, pattern: str) -> None:
        self._git_fail_pattern = pattern

    def clear_git_fail(self) -> None:
        self._git_fail_pattern = ""

    def set_git_dirty(self, dirty: bool = True) -> None:
        self._git_dirty = dirty

    def get_extra_env(self) -> dict[str, str]:
        """Collect any fail/dirty patterns into env vars."""
        e: dict[str, str] = {}
        if getattr(self, "_docker_fail_pattern", ""):
            e["DOCKER_FAIL_PATTERN"] = self._docker_fail_pattern
        if getattr(self, "_git_fail_pattern", ""):
            e["GIT_FAIL_PATTERN"] = self._git_fail_pattern
        if getattr(self, "_git_dirty", False):
            e["GIT_DIRTY_STATUS"] = "1"
        return e

    def run_script_with_state(
        self,
        script_rel: str,
        *,
        extra_env: dict[str, str] | None = None,
    ) -> "ScriptResult":
        """Like run_script but automatically injects fail/dirty env vars."""
        merged = self.get_extra_env()
        if extra_env:
            merged.update(extra_env)
        return self.run_script(script_rel, extra_env=merged)


# ---------------------------------------------------------------------------
# ScriptResult — thin wrapper around subprocess.CompletedProcess
# ---------------------------------------------------------------------------

class ScriptResult:
    def __init__(self, result: subprocess.CompletedProcess):
        self._r = result
        # Guard against None stdout/stderr (can happen on Windows)
        if self._r.stdout is None:
            self._r.stdout = ""
        if self._r.stderr is None:
            self._r.stderr = ""

    @property
    def returncode(self) -> int:
        return self._r.returncode

    @property
    def stdout(self) -> str:
        return self._r.stdout

    @property
    def stderr(self) -> str:
        return self._r.stderr

    @property
    def ok(self) -> bool:
        return self._r.returncode == 0

    @property
    def output(self) -> str:
        """Combined stdout + stderr for convenience."""
        return self._r.stdout + self._r.stderr

    def __repr__(self) -> str:
        return (
            f"ScriptResult(rc={self._r.returncode}, "
            f"stdout={self._r.stdout[:200]!r}, "
            f"stderr={self._r.stderr[:200]!r})"
        )


# ---------------------------------------------------------------------------
# Pytest fixtures
# ---------------------------------------------------------------------------

@pytest.fixture()
def script_env(tmp_path: Path) -> ScriptEnv:
    """Fresh, empty test environment."""
    return ScriptEnv(tmp_path)


@pytest.fixture()
def populated_env(tmp_path: Path) -> ScriptEnv:
    """Test environment pre-populated with existing configs and containers.

    Simulates a server that has already been deployed to at least once:
    - nginx site config exists with user modifications
    - containers are "running" (mock state)
    - systemd services are enabled
    - static files already present
    """
    env = ScriptEnv(tmp_path)

    # Existing nginx config (user-modified)
    env.create_cluster_file(
        "nginx/sites-enabled/video-collector.nginx",
        "# user-added header\nadd_header X-Custom-Debug true;\n"
        "server { server_name video-collector-test.com; listen 80; }\n",
    )

    # Existing static files
    env.create_cluster_file(
        "nginx/static/video-collector/style.css",
        "body { color: red; }\n",
    )

    # Simulate running containers
    (env.state_dir / "running").mkdir(exist_ok=True)
    (env.state_dir / "running/core-app").touch()
    (env.state_dir / "running/web-servers").touch()

    # Simulate enabled systemd services
    (env.state_dir / "systemd").mkdir(exist_ok=True)
    (env.state_dir / "systemd/core-app.enabled").touch()
    (env.state_dir / "systemd/core-app.started").touch()
    (env.state_dir / "systemd/web-servers.enabled").touch()
    (env.state_dir / "systemd/web-servers.started").touch()

    # Existing systemd service files in fake-etc
    svc_dir = env.fake_etc / "systemd" / "system"
    svc_dir.mkdir(parents=True, exist_ok=True)
    (svc_dir / "core-app.service").write_text(
        "[Unit]\nDescription=core-app\n[Service]\nExecStart=docker compose up\n"
    )
    (svc_dir / "web-servers.service").write_text(
        "[Unit]\nDescription=web-servers\n[Service]\nExecStart=docker compose up\n"
    )

    # Clear the mock log so tests start with a clean slate
    env.clear_mock_log()

    return env
