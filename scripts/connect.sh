#!/usr/bin/env bash
# Connect to the phone over adb and print basic device info.
#
# Tries MOTOG8POWER_IP:MOTOG8POWER_ADB_PORT from .env first.
# If that fails, falls back to the wireless debugging port advertised over mDNS.

source "$(dirname "$0")/lib.sh"

connect_or_discover() {
  require_cmd adb

  local state
  state="$(device_state || true)"
  [[ "$state" == "device" ]] && { log "connected: $ADB_SERIAL"; return; }

  log "connecting to $ADB_SERIAL"
  adb connect "$ADB_SERIAL" >/dev/null 2>&1 || true
  state="$(device_state || true)"

  if [[ "$state" != "device" ]]; then
    log "port in .env not reachable, looking for the phone over mDNS"
    local mdns_port
    mdns_port="$(adb mdns services 2>/dev/null \
      | awk '/_adb-tls-connect\._tcp/ { split($3, a, ":"); print a[2] }' \
      | head -1)"
    if [[ -n "$mdns_port" ]]; then
      ADB_SERIAL="$MOTOG8POWER_IP:$mdns_port"
      log "found wireless debugging on port $mdns_port"
      adb connect "$ADB_SERIAL" >/dev/null 2>&1 || true
      state="$(device_state || true)"
    fi
  fi

  case "$state" in
    device) ;;
    unauthorized) die "device unauthorized - accept the adb prompt on the phone" ;;
    *)
      die "cannot connect to the phone (state: ${state:-none}) - is it on and adb enabled?"
      ;;
  esac

  log "connected: $ADB_SERIAL"
}

connect_or_discover

printf 'model:   %s\n' "$(adb_dev shell getprop ro.product.model | tr -d '\r')"
printf 'android: %s (SDK %s)\n' \
  "$(adb_dev shell getprop ro.build.version.release | tr -d '\r')" \
  "$(adb_dev shell getprop ro.build.version.sdk | tr -d '\r')"
printf 'serial:  %s\n' "$ADB_SERIAL"
