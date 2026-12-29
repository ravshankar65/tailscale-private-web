#!/usr/bin/env bash
# Install a systemd unit that brings the private-web stack up at every boot,
# after Docker is ready, in the right order (ts-web first, then the cafe and
# helper attached to its network namespace).
#
# Why this on top of `restart: always`:
#   cafe-web and web-identity borrow ts-web's network (network_mode: service:ts-web).
#   If the daemon restarts them in the wrong order, or ts-web comes back without
#   them, Serve answers 502 even though every container looks "Up".
#   `docker compose up -d --force-recreate` rebuilds all three together. Node
#   identity lives in the ts-web-state volume, so no new auth key is needed.
#
# Usage (on the Ubuntu host, from the repo root):
#   sudo bash scripts/install-autostart.sh            # install + enable + start now
#   sudo bash scripts/install-autostart.sh --remove   # uninstall

source "$(dirname "$0")/lib.sh"
[[ $EUID -eq 0 ]] || die "run with sudo"

UNIT=private-web.service
UNIT_PATH=/etc/systemd/system/$UNIT

if [[ "${1:-}" == "--remove" ]]; then
  systemctl disable --now "$UNIT" 2>/dev/null || true
  rm -f "$UNIT_PATH"; systemctl daemon-reload
  ok "removed $UNIT"; exit 0
fi

[[ -f "$REPO_ROOT/.env" ]] || die "missing $REPO_ROOT/.env"

# Which Docker is installed: the snap (snap.docker.dockerd) or Docker Engine (docker.service)?
if systemctl list-unit-files snap.docker.dockerd.service >/dev/null 2>&1 \
   && systemctl list-unit-files snap.docker.dockerd.service | grep -q snap.docker.dockerd; then
  DOCKER_UNIT=snap.docker.dockerd.service; DOCKER_BIN=/snap/bin/docker
elif systemctl list-unit-files docker.service | grep -q '^docker.service'; then
  DOCKER_UNIT=docker.service; DOCKER_BIN="$(command -v docker)"
else
  die "could not find docker.service or snap.docker.dockerd.service"
fi
[[ -x "$DOCKER_BIN" ]] || die "docker binary not found at $DOCKER_BIN"
info "Docker: $DOCKER_UNIT ($DOCKER_BIN)"

COMPOSE="$DOCKER_BIN compose --env-file .env -f web/compose.yaml"

cat > "$UNIT_PATH" <<UNITEOF
[Unit]
Description=Private cafe site behind its Tailscale sidecar (docker compose)
Requires=$DOCKER_UNIT
After=$DOCKER_UNIT network-online.target tailscaled.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=$REPO_ROOT
# Wait (up to 60s) until the Docker daemon answers.
ExecStartPre=/bin/sh -c 'for i in \$\$(seq 1 30); do $DOCKER_BIN info >/dev/null 2>&1 && exit 0; sleep 2; done; exit 1'
ExecStart=$COMPOSE up -d --force-recreate
TimeoutStartSec=180

[Install]
WantedBy=multi-user.target
UNITEOF

systemctl daemon-reload
systemctl enable "$UNIT" >/dev/null
info "Starting $UNIT now (recreates the three containers)"
systemctl start "$UNIT"
systemctl --no-pager --lines=0 status "$UNIT" | head -3
ok "$UNIT enabled: the stack will be rebuilt at every boot"
