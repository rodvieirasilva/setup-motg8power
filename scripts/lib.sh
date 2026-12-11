#!/usr/bin/env bash
# Shared helpers for the setup-motg8power scripts.
# Source this file, do not execute it directly.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$REPO_ROOT/.env"

# Load .env if present (exported to child processes).
if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
fi

: "${MOTOG8POWER_IP:?MOTOG8POWER_IP is not set - copy .env.example to .env}"
: "${MOTOG8POWER_ADB_PORT:?MOTOG8POWER_ADB_PORT is not set - copy .env.example to .env}"

ADB_SERIAL="${MOTOG8POWER_IP}:${MOTOG8POWER_ADB_PORT}"

log()  { printf '==> %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}

# Run adb against the phone from .env.
adb_dev() {
  adb -s "$ADB_SERIAL" "$@"
}

device_state() {
  adb devices | awk -v serial="$ADB_SERIAL" '$1 == serial { print $2 }'
}

# Connect to the phone and make sure it is authorized and usable.
connect() {
  require_cmd adb

  local state
  state="$(device_state || true)"

  if [[ "$state" != "device" ]]; then
    log "connecting to $ADB_SERIAL"
    adb connect "$ADB_SERIAL" >/dev/null 2>&1 || true
    state="$(device_state || true)"
  fi

  case "$state" in
    device) ;;
    unauthorized)
      die "device unauthorized - accept the adb prompt on the phone"
      ;;
    *)
      die "cannot connect to $ADB_SERIAL (state: ${state:-none}) - is the phone on and the adb port correct?"
      ;;
  esac

  log "connected: $ADB_SERIAL"
}

# Run a shell command as root on the phone.
adb_root() {
  adb_dev shell "su -c '$*'"
}
