#!/usr/bin/env bash
# Deploy the homelab health guard to the phone as a Magisk boot daemon
# (/data/adb/service.d/96-health-guard.sh). It runs outside process-compose,
# restarts AdGuard/process-compose when they go down and alerts via waxum.

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

connect

log "copying health-guard.sh"
adb_dev push "$REPO_ROOT/scripts/phone/health-guard.sh" /data/local/tmp/health-guard.sh >/dev/null
adb_root "mkdir -p /data/adb/health-guard
  cp /data/local/tmp/health-guard.sh /data/adb/health-guard.sh
  chmod 755 /data/adb/health-guard.sh
  chown root:root /data/adb/health-guard.sh
  rm -f /data/local/tmp/health-guard.sh"

install_boot_script 96-health-guard.sh --start <<'EOF'
#!/system/bin/sh
# Start the homelab health guard on boot (installed by setup-motog8power).
# The respawn loop keeps the watchdog alive if it is killed (lmkd kills root
# processes under memory pressure too); setsid detaches it from the adb/boot
# session, whose teardown sends SIGTERM to the whole process group.
for p in $(ps -Ao PID,ARGS | grep -F 'while :; do /data/adb/health-guard.sh' | grep -v grep | awk '{ print $1 }'); do
	kill "$p" 2>/dev/null
done
sleep 1
for p in $(ps -Ao PID,ARGS | grep -E '^ *[0-9]+ sh /data/adb/health-guard\.sh$' | awk '{ print $1 }'); do
	kill "$p" 2>/dev/null
done
sleep 1
nohup setsid sh -c 'while :; do /data/adb/health-guard.sh; sleep 15; done' >/dev/null 2>&1 </dev/null &
EOF

sleep 3
adb_root "tail -n 5 /data/adb/health-guard/health.log"
log "health guard installed and running (60s interval, alerts via waxum)"
