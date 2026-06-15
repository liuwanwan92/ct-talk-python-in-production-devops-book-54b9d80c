#!/usr/bin/env bash
# Create a systemd service that autostarts & manages a docker-compose instance in the current directory
# Original by Uli Köhler - https://techoverflow.net - Licensed as CC0 1.0 Universal
set -eu pipefail

DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-}"
log() {
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$ts] $*"
    if [ -n "$DEPLOY_LOG_FILE" ]; then
        echo "[$ts] $*" >> "$DEPLOY_LOG_FILE"
    fi
}

SERVICENAME=$(basename "$(pwd)")
SERVICE_FILE="/etc/systemd/system/${SERVICENAME}.service"

log "Creating systemd service at ${SERVICE_FILE}"

# ---- detect pre-existing service ----------------------------------------
# Use sudo for the existence check because /etc/systemd/system/ may not
# be readable without elevated privileges.
if sudo test -f "${SERVICE_FILE}" 2>/dev/null; then
    # back up so we can diff / restore
    BACKUP_FILE="${SERVICE_FILE}.bak.$(date '+%Y%m%d%H%M%S')"
    log "Existing service file found -- backing up to ${BACKUP_FILE}"
    sudo cp "${SERVICE_FILE}" "${BACKUP_FILE}"
    EXISTING_CONTENT="$(sudo cat "${SERVICE_FILE}" 2>/dev/null || true)"
else
    EXISTING_CONTENT=""
fi

# ---- write new service file (use sudo tee to avoid redirect-perm issue) -
sudo tee "${SERVICE_FILE}" >/dev/null <<EOF
[Unit]
Description=$SERVICENAME
Requires=docker.service
After=docker.service

[Service]
Restart=always
User=root
Group=docker
TimeoutStopSec=15
WorkingDirectory=$(pwd)
# Shutdown container (if running) when unit is started
# ExecStartPre=docker compose down
# Start container when unit is started
ExecStart=docker compose up
# Stop container when unit is stopped
ExecStop=docker compose down

[Install]
WantedBy=multi-user.target
EOF

log "Service file written"

# ---- report what changed ------------------------------------------------
if [ -n "${EXISTING_CONTENT}" ]; then
    NEW_CONTENT="$(sudo cat "${SERVICE_FILE}" 2>/dev/null || true)"
    if [ "${EXISTING_CONTENT}" = "${NEW_CONTENT}" ]; then
        log "Service file content UNCHANGED (identical to previous)"
    else
        log "Service file content CHANGED -- diff available via:"
        log "  diff ${BACKUP_FILE} ${SERVICE_FILE}"
    fi
fi

log "Enabling & starting ${SERVICENAME}"
sudo systemctl enable "${SERVICENAME}.service"
sudo systemctl start "${SERVICENAME}.service"
log "Service ${SERVICENAME} enabled and started"
