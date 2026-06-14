# Python in Production Example Setup

This directory contains the complete production deployment example from Chapter 11 of "Talk Python in Production". It demonstrates a three-tier containerized architecture with NGINX reverse proxy, a Python application (Video Collector), and layered base images.

## Architecture

```
External Traffic (Port 80/443)
        |
  NGINX Container (web-servers)
        | proxy_pass http://174.44.0.100:15000
        | via cluster-network (174.44.0.0/16)
        |
  Video Collector Container (core-app, static IP 174.44.0.100)
        | Granian WSGI server on port 15000
        | Flask application
        |
  Base Images (base-images)
    linux-example-base -> python-example-base -> video-collector
```

Two separate Docker Compose projects (`core-app` and `web-servers`) are connected via a shared external bridge network (`cluster-network`).

## Directory Structure

```
ch11-example-setup/
├── containers/
│   ├── base-images/        # Foundational Docker images
│   │   ├── compose.yaml
│   │   ├── linuxbase/      # Ubuntu + tools
│   │   └── pythonbase/     # Python 3.14 + uv + Rust
│   ├── core-app/           # Video Collector application
│   │   ├── compose.yaml    # Static IP 174.44.0.100
│   │   └── video-collector-docker/
│   └── web-servers/        # NGINX + Certbot
│       ├── compose.yaml
│       ├── local-nginx.conf
│       └── nginx-base-configs/
├── scripts/
│   ├── deploy.sh           # Full deployment pipeline
│   ├── build_containers.sh # Build and start all containers
│   ├── update-source.sh    # Git pull + copy static files
│   ├── update-images.sh    # Pull latest base Docker images
│   └── create-docker-compose-service.sh  # Systemd service creator
├── tests/                  # Acceptance tests (see below)
│   ├── lib_test_helpers.sh # Shared test utilities
│   ├── verify_deployment.sh # Main acceptance test
│   └── verify_rerun.sh     # Re-run stress test
├── setup-host-server.sh   # Initial server setup (run once, manually)
└── README.md              # This file
```

## Quick Start

1. **Set up the host server** (see `setup-host-server.sh` - run sections manually)
2. **Create the Docker network**:
   ```bash
   docker network create -d bridge cluster-network --subnet=174.44.0.0/16
   ```
3. **Create .env files** from templates in each container directory
4. **Deploy**:
   ```bash
   ./scripts/deploy.sh
   ```

## Acceptance Tests

The `tests/` directory provides automated verification that the deployment is actually working end-to-end, not just that scripts exited with code 0.

### verify_deployment.sh

The main acceptance test performs **layered checks** from infrastructure to end-to-end:

| Layer | What it checks |
|-------|---------------|
| 0 - Prerequisites | Docker, Compose, curl available |
| 1 - Network | cluster-network exists with correct subnet |
| 2 - Container State | Both containers running, correct IPs, network attached |
| 3 - Service Health | Granian/NGINX processes, ports listening inside containers |
| 4 - Host Ports | Port 15000 and 80 bound on host |
| 5 - Proxy Chain | **NGINX:80 -> App:15000 returns 200 (not 502)** |
| 6 - Config Audit | Restart policies, healthchecks, script bugs, systemd ordering |

**Usage:**
```bash
# Standard run
./tests/verify_deployment.sh

# With full diagnostics on failure
./tests/verify_deployment.sh --diagnose

# Quiet mode (results only)
./tests/verify_deployment.sh --quiet
```

**Exit codes:** 0 = passed, 1 = failed

### verify_rerun.sh

The re-run stress test simulates the **"false success after re-run"** problem: deployment scripts report success but the proxy chain is silently broken.

| Scenario | Description | Mode |
|----------|-------------|------|
| 1 | Baseline verification (no changes) | safe |
| 2 | Idempotent re-run (deploy again, no cleanup) | safe |
| 3 | Kill app container, verify auto-restart + proxy recovery | safe |
| 4 | Kill NGINX container, verify auto-restart | safe |
| 5 | Partial cleanup: compose down core-app + re-deploy | safe |
| 6 | Partial cleanup: compose down web-servers + re-deploy | safe |
| 7 | Network removed and recreated + full re-deploy | full |
| 8 | Rapid double deploy (idempotency stress) | safe |

**Usage:**
```bash
# Run safe scenarios only (no destructive operations)
./tests/verify_rerun.sh

# Run all scenarios including destructive ones
./tests/verify_rerun.sh --full

# Run a specific scenario
./tests/verify_rerun.sh --scenario 5
```

### lib_test_helpers.sh

Shared utility library sourced by both test scripts. Provides colored output, Docker inspection helpers, HTTP probes, wait helpers, and diagnostic capture functions.

## Known Issues Detected by Tests

### 1. Silent `pipefail` Bug

All deployment scripts use:
```bash
set -eu pipefail    # WRONG: pipefail is NOT enabled
```
The correct syntax is:
```bash
set -euo pipefail   # CORRECT: -o enables pipefail
```
Without `-o`, the word `pipefail` is silently treated as a positional argument (`$1`), not a shell option. Pipeline errors (e.g., `cmd1 | cmd2` where `cmd1` fails) will NOT cause the script to exit. The acceptance test detects and warns about this.

### 2. Commented-Out App Healthcheck

In `core-app/compose.yaml`, the healthcheck is commented out:
```yaml
#    healthcheck:
#      test: curl --fail http://localhost:15000 || exit 1
```
This means Docker cannot detect if the Granian process becomes unresponsive. The container reports "running" while the app may be crashed internally.

### 3. Shallow NGINX Healthcheck

In `web-servers/compose.yaml`, the healthcheck only checks:
```yaml
test: service nginx status || exit 1
```
This verifies the nginx service unit is active but does NOT verify:
- NGINX can actually serve requests
- The backend (proxy_pass target at 174.44.0.100:15000) is reachable
- The proxy chain returns 200 instead of 502

### 4. No Systemd Dependency Ordering

The two systemd services (`core-app` and `web-servers`) are created independently with no `After=` dependency. NGINX may start before the app is ready, causing transient 502 errors.

### 5. Partial Cleanup Network Issues

When `docker compose down` is run in one project directory, it removes that container's network attachment. If the network is recreated without properly re-attaching both containers, the static IP becomes unreachable (IP black hole).

## Recommended Workflow

After every deployment or re-deployment:

```bash
# 1. Deploy as usual
./scripts/deploy.sh

# 2. Verify the proxy chain is actually working
./tests/verify_deployment.sh

# 3. If something is wrong, get full diagnostics
./tests/verify_deployment.sh --diagnose
```

Before committing infrastructure changes, run the stress test:

```bash
./tests/verify_rerun.sh --scenario 5  # The classic partial-cleanup case
```

## Exit Codes (Test Scripts)

| Code | Meaning |
|------|---------|
| `0` | All checks passed (may have warnings) |
| `1` | At least one check failed |
| `2` | Usage error or missing prerequisite |
