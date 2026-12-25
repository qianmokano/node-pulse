#!/usr/bin/env bash
set -euo pipefail

# NodePulse Agent macOS LaunchAgent installer (no sudo required)
# Usage:
#   PULSE_TOKEN="<token>" ./install-macos.sh /path/to/pulse-agent

BIN_SRC="${1:-./pulse-agent}"
BIN_DIR="${HOME}/.local/bin"
INSTALL_BIN="${BIN_DIR}/pulse-agent"
CONFIG_DIR="${HOME}/.config/pulse-agent"
CONFIG_FILE="${CONFIG_DIR}/config.toml"
NEW_CONFIG="${CONFIG_FILE}.new"
LOG_DIR="${HOME}/Library/Logs/pulse-agent"
PLIST_DIR="${HOME}/Library/LaunchAgents"
PLIST_DST="${PLIST_DIR}/com.kano.pulse-agent.plist"
LISTEN_ADDR="${PULSE_LISTEN:-auto-tailscale}"
PORT="${PULSE_PORT:-9199}"
TOKEN="${PULSE_TOKEN:-}"
TOKEN_IGNORED=false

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

mkdir -p "${BIN_DIR}" "${CONFIG_DIR}" "${LOG_DIR}" "${PLIST_DIR}"
install -m 0755 "${BIN_SRC}" "${INSTALL_BIN}"

if [[ ! -f "${CONFIG_FILE}" ]]; then
  if [[ -z "${TOKEN}" ]]; then
    TOKEN="$("${INSTALL_BIN}" token-gen)"
  fi
  umask 077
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
  chmod 0600 "${NEW_CONFIG}"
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
TEMPLATE="${SCRIPT_DIR}/com.kano.pulse-agent.plist"

if [[ -f "${TEMPLATE}" ]]; then
  sed \
    -e "s|__INSTALL_BIN__|${INSTALL_BIN}|g" \
    -e "s|__CONFIG_FILE__|${CONFIG_FILE}|g" \
    -e "s|__LOG_DIR__|${LOG_DIR}|g" \
    "${TEMPLATE}" > "${PLIST_DST}"
else
  cat > "${PLIST_DST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.kano.pulse-agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>${INSTALL_BIN}</string>
    <string>run</string>
    <string>--config</string>
    <string>${CONFIG_FILE}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${LOG_DIR}/pulse-agent.out.log</string>
  <key>StandardErrorPath</key>
  <string>${LOG_DIR}/pulse-agent.err.log</string>
</dict>
</plist>
EOF
fi

UID_NUM="$(id -u)"
launchctl bootout "gui/${UID_NUM}" "${PLIST_DST}" 2>/dev/null || true
# bootout can return before the old agent has stopped, and bootstrap fails until then.
ATTEMPT=1
until ERROR="$(launchctl bootstrap "gui/${UID_NUM}" "${PLIST_DST}" 2>&1)"; do
  if [[ "${ATTEMPT}" -ge 10 ]]; then
    echo "Error: could not start the LaunchAgent: ${ERROR}" >&2
    echo "It needs a user who is logged in to the desktop of this Mac." >&2
    exit 1
  fi
  ATTEMPT=$((ATTEMPT + 1))
  sleep 1
done
launchctl kickstart -k "gui/${UID_NUM}/com.kano.pulse-agent"
# An agent that cannot start exits within a few seconds, after launchctl already reported success.
sleep 6
if ! launchctl print "gui/${UID_NUM}/com.kano.pulse-agent" 2>/dev/null | grep -q "state = running"; then
  echo "Error: pulse-agent is installed, but does not keep running." >&2
  echo "See: ${LOG_DIR}/pulse-agent.err.log" >&2
  exit 1
fi

echo ""
echo "pulse-agent LaunchAgent installed and started."
echo "Config: ${CONFIG_FILE}"
echo "Logs:   ${LOG_DIR}"
if "${TOKEN_IGNORED}"; then
  echo ""
  echo "Warning: the given token was NOT used, because a configuration already exists." >&2
  echo "Use the token in ${CONFIG_FILE} in the app, or change it there and restart the agent." >&2
fi
