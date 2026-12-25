#!/usr/bin/env bash
set -euo pipefail

# NodePulse Agent Linux systemd installer
# Usage:
#   sudo PULSE_TOKEN="<token>" ./install-linux.sh /path/to/pulse-agent
#
# PULSE_DOCKER=0 keeps the agent out of the docker group, which is equivalent to root access. Upgrades
# keep this choice until PULSE_DOCKER=1 is given.

BIN_SRC="${1:-./pulse-agent}"
INSTALL_BIN="/usr/local/bin/pulse-agent"
CONFIG_DIR="/etc/pulse-agent"
CONFIG_FILE="${CONFIG_DIR}/config.toml"
NEW_CONFIG="${CONFIG_FILE}.new"
SERVICE_DST="/etc/systemd/system/pulse-agent.service"
LISTEN_ADDR="${PULSE_LISTEN:-auto-tailscale}"
PORT="${PULSE_PORT:-9199}"
TOKEN="${PULSE_TOKEN:-}"
TOKEN_IGNORED=false
DOCKER_OFF_MARK="# PULSE_DOCKER=0"
DOCKER="${PULSE_DOCKER:-}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Error: please run as root (e.g. sudo PULSE_TOKEN=... $0 $BIN_SRC)" >&2
  exit 1
fi

if [[ ! -f "${BIN_SRC}" ]]; then
  echo "Error: agent binary not found at ${BIN_SRC}" >&2
  exit 1
fi

# The agent refuses such tokens, and later runs would keep the broken configuration.
if [[ ! -f "${CONFIG_FILE}" && -n "${TOKEN}" ]]; then
  if [[ "${#TOKEN}" -lt 16 || "${TOKEN}" =~ [^[:graph:]] || "${TOKEN}" == *[\"\\]* ]]; then
    echo "Error: the token needs at least 16 characters, without spaces, quotes or backslashes" >&2
    exit 1
  fi
fi

if [[ -z "${DOCKER}" ]]; then
  if grep -qxF "${DOCKER_OFF_MARK}" "${SERVICE_DST}" 2>/dev/null; then
    DOCKER=0
  else
    DOCKER=1
  fi
fi
if [[ "${DOCKER}" != 0 && "${DOCKER}" != 1 ]]; then
  echo "Error: PULSE_DOCKER must be 0 or 1" >&2
  exit 1
fi

if ! id -u pulse-agent >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin pulse-agent
fi

if getent group docker >/dev/null 2>&1; then
  if [[ "${DOCKER}" == 1 ]]; then
    usermod -aG docker pulse-agent || true
  elif id -nG pulse-agent | grep -qw docker; then
    gpasswd -d pulse-agent docker
  fi
fi

install -m 0755 "${BIN_SRC}" "${INSTALL_BIN}"
install -d -m 0750 -o root -g pulse-agent "${CONFIG_DIR}"

if [[ ! -f "${CONFIG_FILE}" ]]; then
  if [[ -z "${TOKEN}" ]]; then
    TOKEN="$("${INSTALL_BIN}" token-gen)"
  fi
  trap 'rm -f "${NEW_CONFIG}"' EXIT
  cat > "${NEW_CONFIG}" <<EOF
listen = "${LISTEN_ADDR}"
port = ${PORT}
token = "${TOKEN}"
allow_all_interfaces = false
fast_interval_secs = 2
slow_interval_secs = 5
history_capacity = 450
top_processes = 10
EOF
  # Saved only if the agent accepts it, because later runs keep an existing configuration.
  if ! "${INSTALL_BIN}" check-config --config "${NEW_CONFIG}" >/dev/null; then
    echo "Error: the agent does not accept these settings, so no configuration was saved." >&2
    echo "Correct PULSE_LISTEN, PULSE_PORT or PULSE_TOKEN and run this again." >&2
    exit 1
  fi
  chown root:pulse-agent "${NEW_CONFIG}"
  chmod 0640 "${NEW_CONFIG}"
  mv "${NEW_CONFIG}" "${CONFIG_FILE}"
  echo "Created ${CONFIG_FILE}"
else
  echo "Keeping existing ${CONFIG_FILE}"
  if ! "${INSTALL_BIN}" check-config --config "${CONFIG_FILE}" >/dev/null; then
    echo "Warning: the agent does not accept this configuration, see the error above." >&2
    echo "Correct it, or delete it and run this again to create a new one." >&2
  fi
  if [[ -n "${TOKEN}" ]] && ! grep -qF "token = \"${TOKEN}\"" "${CONFIG_FILE}"; then
    TOKEN_IGNORED=true
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/pulse-agent.service" ]]; then
  install -m 0644 "${SCRIPT_DIR}/pulse-agent.service" "${SERVICE_DST}"
else
  cat > "${SERVICE_DST}" <<'EOF'
[Unit]
Description=NodePulse Lightweight Telemetry Agent
After=network-online.target tailscaled.service docker.service
Wants=network-online.target

[Service]
Type=simple
User=pulse-agent
Group=pulse-agent
SupplementaryGroups=docker
ExecStart=/usr/local/bin/pulse-agent run --config /etc/pulse-agent/config.toml
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=read-only
ReadOnlyPaths=/etc/pulse-agent

[Install]
WantedBy=multi-user.target
EOF
fi

# The unit grants the group by itself, even to a user who is not a member.
if [[ "${DOCKER}" == 0 ]] || ! getent group docker >/dev/null 2>&1; then
  sed -i '/^SupplementaryGroups=docker$/d' "${SERVICE_DST}"
fi
if [[ "${DOCKER}" == 0 ]]; then
  echo "${DOCKER_OFF_MARK}" >> "${SERVICE_DST}"
fi

systemctl daemon-reload
systemctl enable pulse-agent.service
# Unlike `enable --now`, this also replaces an older version that is already running.
systemctl restart pulse-agent.service
# An agent that cannot start exits within a few seconds, after systemctl already reported success.
sleep 6
systemctl status --no-pager pulse-agent.service || true

echo ""
if ! systemctl is-active --quiet pulse-agent.service; then
  echo "Error: pulse-agent is installed, but does not keep running." >&2
  echo "See: journalctl -u pulse-agent.service" >&2
  exit 1
fi
echo "pulse-agent installed and started."
echo "Config: ${CONFIG_FILE}"
if "${TOKEN_IGNORED}"; then
  echo ""
  echo "Warning: the given token was NOT used, because a configuration already exists." >&2
  echo "Use the token in ${CONFIG_FILE} in the app, or change it there and restart the agent." >&2
fi
