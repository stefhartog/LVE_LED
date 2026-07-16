#!/usr/bin/env bash
set -euo pipefail

# Applies or rolls back a WirePlumber per-device no-suspend rule
# for Anker PowerConf sinks.

MODE="${1:-apply}"
RULE_DIR="${HOME}/.config/wireplumber/wireplumber.conf.d"
RULE_FILE="${RULE_DIR}/anker-powerconf-nosuspend.conf"

find_anker_sink_name() {
  local sink
  sink="$(pactl list short sinks | awk '/Anker|PowerConf/ {print $2; exit}')"
  if [[ -n "${sink}" ]]; then
    printf '%s\n' "${sink}"
    return 0
  fi

  sink="$(pactl list short sinks | awk '/usb-Anker/ {print $2; exit}')"
  if [[ -n "${sink}" ]]; then
    printf '%s\n' "${sink}"
    return 0
  fi

  return 1
}

verify_user_services() {
  if ! systemctl --user --no-pager --plain --type=service --state=running \
    | grep -Eqi 'pipewire|wireplumber'; then
    echo "ERROR: pipewire/wireplumber user services are not running." >&2
    echo "Run this as the same user who runs your desktop/audio session." >&2
    exit 1
  fi
}

restart_wireplumber() {
  systemctl --user restart wireplumber
}

print_verify_hint() {
  local sink_name="$1"
  echo
  echo "Verification commands:"
  echo "  wpctl status"
  echo "  # Find sink ID for: ${sink_name}"
  echo "  wpctl inspect <SINK_ID> | grep -E 'node.name|session.suspend-timeout-seconds'"
}

apply_fix() {
  local sink_name="$1"
  mkdir -p "${RULE_DIR}"

  cat > "${RULE_FILE}" <<EOF
monitor.alsa.rules = [
  {
    matches = [
      {
        node.name = "${sink_name}"
      }
    ]
    actions = {
      update-props = {
        session.suspend-timeout-seconds = 0
      }
    }
  }
]
EOF

  restart_wireplumber

  echo "Applied no-suspend rule for sink: ${sink_name}"
  echo "Rule file: ${RULE_FILE}"
  print_verify_hint "${sink_name}"
}

rollback_fix() {
  if [[ -f "${RULE_FILE}" ]]; then
    rm -f "${RULE_FILE}"
    restart_wireplumber
    echo "Removed rule file and restarted WirePlumber: ${RULE_FILE}"
  else
    echo "No rule file found at: ${RULE_FILE}"
  fi
}

case "${MODE}" in
  apply)
    verify_user_services
    SINK_NAME="${SINK_NAME:-}"
    if [[ -z "${SINK_NAME}" ]]; then
      SINK_NAME="$(find_anker_sink_name || true)"
    fi
    if [[ -z "${SINK_NAME}" ]]; then
      echo "ERROR: Could not auto-detect Anker sink name." >&2
      echo "Run: pactl list short sinks" >&2
      echo "Then rerun with explicit sink name:" >&2
      echo "  SINK_NAME='alsa_output.usb-Anker_...analog-stereo' $0 apply" >&2
      exit 1
    fi
    apply_fix "${SINK_NAME}"
    ;;
  rollback)
    verify_user_services
    rollback_fix
    ;;
  *)
    echo "Usage: $0 [apply|rollback]" >&2
    exit 1
    ;;
esac
