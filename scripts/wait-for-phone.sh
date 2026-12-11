#!/usr/bin/env bash
# Wait for the phone to come back after a reboot.
#
#   ./scripts/wait-for-phone.sh            # just wait and report
#   ./scripts/wait-for-phone.sh --reboot   # reboot first, then wait
#
# Checks, in order: network ping -> adb port -> root sshd (port 22).
# Termux sshd (8022) only comes up after the phone is unlocked; its state is
# reported at the end.

source "$(dirname "$0")/lib.sh"

REBOOT=0
for arg in "$@"; do
  case "$arg" in
    --reboot) REBOOT=1 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) die "unknown option: $arg" ;;
  esac
done

ROOT_SSH_PORT="${MOTOG8POWER_ROOT_SSH_PORT:-22}"
SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"

port_open() {
  (echo > "/dev/tcp/$MOTOG8POWER_IP/$1") 2>/dev/null
}

ping_ok() {
  ping -c1 -W1 "$MOTOG8POWER_IP" >/dev/null 2>&1
}

adb_ok() {
  adb connect "$ADB_SERIAL" >/dev/null 2>&1
  [[ "$(device_state || true)" == "device" ]]
}

wait_for() { # description, max tries, command...
  local what="$1" tries="$2"; shift 2
  for _ in $(seq 1 "$tries"); do
    "$@" && { log "$what: up"; return 0; }
    sleep 3
  done
  warn "$what: not up after $((tries * 3))s"
  return 1
}

if [[ "$REBOOT" -eq 1 ]]; then
  connect
  log "rebooting the phone"
  adb_dev reboot || die "reboot failed"
  sleep 15
fi

wait_for "network $MOTOG8POWER_IP" 60 ping_ok || exit 1
wait_for "adb $ADB_SERIAL" 40 adb_ok || exit 1
wait_for "root ssh port $ROOT_SSH_PORT" 40 port_open "$ROOT_SSH_PORT" || exit 1

if ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 \
  -i "$HOME/.ssh/id_ed25519" -p "$ROOT_SSH_PORT" root@"$MOTOG8POWER_IP" true 2>/dev/null; then
  log "root ssh login: ok"
else
  warn "root ssh login failed (port open, key not accepted?)"
fi

if port_open "$SSH_PORT"; then
  log "Termux ssh port $SSH_PORT: up (phone unlocked)"
else
  log "Termux ssh port $SSH_PORT: down (phone still locked - unlock it once)"
fi
