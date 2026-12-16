#!/usr/bin/env bash
# Deploy the battery charge-limit guard (55%-70%, 40 C thermal pause) to the
# phone as a Magisk boot daemon (/data/adb/service.d/95-battery-guard.sh).

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

connect

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/95-battery-guard.sh" <<'EOF'
#!/system/bin/sh
# Start the battery charge-limit guard on boot (installed by setup-motog8power)
if [ -r /data/adb/battery-guard.pid ]; then
	pid="$(cat /data/adb/battery-guard.pid 2>/dev/null)"
	if [ -n "$pid" ] && tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q 'battery-guard\.sh'; then
		kill "$pid" 2>/dev/null || true
		sleep 1
	fi
fi
nohup /data/adb/battery-guard.sh >/dev/null 2>&1 </dev/null &
EOF

log "copying battery-guard.sh and Magisk boot script"
adb_dev push "$REPO_ROOT/scripts/phone/battery-guard.sh" /data/local/tmp/battery-guard.sh >/dev/null
adb_dev push "$TMP/95-battery-guard.sh" /data/local/tmp/95-battery-guard.sh >/dev/null

adb_root "cp /data/local/tmp/battery-guard.sh /data/adb/battery-guard.sh
  cp /data/local/tmp/95-battery-guard.sh /data/adb/service.d/95-battery-guard.sh
  chmod 755 /data/adb/battery-guard.sh /data/adb/service.d/95-battery-guard.sh
  chown root:root /data/adb/battery-guard.sh /data/adb/service.d/95-battery-guard.sh
  rm -f /data/local/tmp/battery-guard.sh /data/local/tmp/95-battery-guard.sh
  sh /data/adb/service.d/95-battery-guard.sh"

sleep 1
adb_root "tail -n 3 /data/adb/battery-guard.log"
log "battery guard installed and running (55%-70%, emergency <= 25%, max 44.0 C)"
