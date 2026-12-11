#!/usr/bin/env bash
# Fix the adb TCP port so it does not change on every reboot.
#
#   ./scripts/fix-adb-port.sh            # set port 5555 for the current boot (root)
#   ./scripts/fix-adb-port.sh 5555       # same, explicit port
#   ./scripts/fix-adb-port.sh --persist  # install a Magisk boot script that does it on every boot
#
# Requires root on the phone (Magisk), granted to adb shell.

source "$(dirname "$0")/lib.sh"

PORT=5555
PERSIST=0
for arg in "$@"; do
  case "$arg" in
    --persist) PERSIST=1 ;;
    *) PORT="$arg" ;;
  esac
done

connect

CURRENT="$(adb_dev shell getprop service.adb.tcp.port | tr -d '\r')"

if [[ "$CURRENT" != "$PORT" ]]; then
  log "setting adb TCP port to $PORT for the current boot"
  adb_root "setprop service.adb.tcp.port $PORT"
  # Let init restart adbd - doing stop/start inside the shell would kill itself.
  adb_root "setprop ctl.restart adbd"
  sleep 3

  log "reconnecting on port $PORT"
  adb connect "$MOTOG8POWER_IP:$PORT" >/dev/null 2>&1 || true
  adb devices | grep -q "$MOTOG8POWER_IP:$PORT[[:space:]]*device" \
    || die "could not reconnect on port $PORT - check the phone"
  log "connected on port $PORT"
else
  log "adb already listening on port $PORT"
fi

if [[ "$PERSIST" -eq 1 ]]; then
  if ! adb_root "test -d /data/adb/service.d"; then
    die "Magisk service.d not found - cannot persist the port"
  fi

  local_script="$(mktemp)"
  cat > "$local_script" <<EOF
#!/system/bin/sh
# Keep adb on a fixed TCP port (installed by setup-motg8power)
setprop service.adb.tcp.port $PORT
setprop ctl.restart adbd
EOF

  adb_dev push "$local_script" /data/local/tmp/99-adb-tcp.sh >/dev/null
  adb_root "cp /data/local/tmp/99-adb-tcp.sh /data/adb/service.d/99-adb-tcp.sh && chmod 755 /data/adb/service.d/99-adb-tcp.sh && rm /data/local/tmp/99-adb-tcp.sh"
  rm -f "$local_script"

  log "installed /data/adb/service.d/99-adb-tcp.sh - adb will listen on $PORT after every boot"
  log "MOTOG8POWER_ADB_PORT=$PORT should stay set in .env"
fi
