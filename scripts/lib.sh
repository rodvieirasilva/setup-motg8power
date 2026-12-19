#!/usr/bin/env bash
# Shared helpers for the setup-motog8power scripts.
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

# Host secrets live outside the repo in ~/.credentials (see ai-utils
# conventions). Loaded after .env so it can override it.
CREDENTIALS_FILE="${HOME}/.credentials"
if [[ -f "$CREDENTIALS_FILE" ]]; then
	set -a
	# shellcheck disable=SC1090
	source "$CREDENTIALS_FILE"
	set +a
fi

: "${MOTOG8POWER_IP:?MOTOG8POWER_IP is not set - copy .env.example to .env}"
: "${MOTOG8POWER_ADB_PORT:?MOTOG8POWER_ADB_PORT is not set - copy .env.example to .env}"

# ADB_SERIAL can be overridden to target a USB device (e.g. ADB_SERIAL=0064577125).
ADB_SERIAL="${ADB_SERIAL:-${MOTOG8POWER_IP}:${MOTOG8POWER_ADB_PORT}}"

# Termux paths on the phone
TERMUX_HOME=/data/data/com.termux/files/home
TERMUX_PREFIX=/data/data/com.termux/files/usr

log() { printf '==> %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
die() {
	printf 'ERROR: %s\n' "$*" >&2; exit 1
}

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

# --- process-compose --------------------------------------------------------
PC_BIN=/data/adb/process-compose/process-compose
PC_PORT="${PC_PORT:-9001}"

# True when the process-compose instance on the phone answers. When it does,
# it alone supervises the long-running services - installers must not add a
# second (Magisk boot script) copy.
pc_running() { adb_root "$PC_BIN process list -p $PC_PORT" >/dev/null 2>&1; }

# Restart one process through process-compose; fails when it is not running.
pc_restart() { adb_root "$PC_BIN process restart $1 -p $PC_PORT" >/dev/null 2>&1; }

# Install a Magisk boot script (read from stdin) as service.d/NAME [--start].
# Reserve boot scripts for what process-compose cannot own: the supervisor
# itself, the watchdog, and the recovery daemons (ssh/adb). Everything else is
# a process-compose process.
install_boot_script() {
	local name="$1" start="${2:-}" tmp
	tmp="$(mktemp)"
	cat >"$tmp"
	adb_dev push "$tmp" "/data/local/tmp/$name" >/dev/null
	adb_root "cp /data/local/tmp/$name /data/adb/service.d/$name
  chmod 755 /data/adb/service.d/$name
  chown root:root /data/adb/service.d/$name
  rm /data/local/tmp/$name"
	rm -f "$tmp"
	if [[ "$start" == --start ]]; then
		adb_root "sh /data/adb/service.d/$name"
	fi
}

# Remove boot scripts (legacy copies of services now owned by process-compose).
remove_boot_scripts() {
	local names="" n
	for n in "$@"; do names="$names /data/adb/service.d/$n"; done
	adb_root "rm -f$names"
}

# --- AdGuard Home (DNS) ----------------------------------------------------
AGH_DIR=/data/adb/adguardhome
DNS_PORT="${MOTOG8POWER_DNS_PORT:-53}"
DNS_UI_PORT="${MOTOG8POWER_DNS_UI_PORT:-3000}"
DNS_UI_USER="${MOTOG8POWER_DNS_UI_USER:-admin}"
DNS_UI_PASSWORD="${MOTOG8POWER_DNS_UI_PASSWORD:-}"
AGH_URL="http://${MOTOG8POWER_IP}:${DNS_UI_PORT}"

# Call the AdGuard Home API: agh_api METHOD path [json-body]
agh_api() {
	local method="$1" path="$2" body="${3:-}"
	if [[ -n "$body" ]]; then
		curl -sf -u "$DNS_UI_USER:$DNS_UI_PASSWORD" -X "$method" \
			-H 'Content-Type: application/json' -d "$body" "$AGH_URL/control/$path"
	else
		curl -sf -u "$DNS_UI_USER:$DNS_UI_PASSWORD" -X "$method" "$AGH_URL/control/$path"
	fi
}

agh_version() {
	agh_api GET status 2>/dev/null | grep -o '"version":"[^"]*"' | cut -d'"' -f4 || true
}

agh_restart() {
	adb_root "pkill -x AdGuardHome" || true
	sleep 1
	adb_root "cd $AGH_DIR; export SSL_CERT_DIR=/system/etc/security/cacerts; nohup $AGH_DIR/AdGuardHome -w $AGH_DIR -c $AGH_DIR/AdGuardHome.yaml --no-check-update >> $AGH_DIR/agh.log 2>&1 &"
	sleep 3
}
