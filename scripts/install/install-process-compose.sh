#!/usr/bin/env bash
# Download and deploy process-compose (F1bonacc1/process-compose) to
# /data/adb/process-compose on the phone with a Magisk boot script.

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

require_cmd gh tar
connect

PC_DIR=/data/adb/process-compose
BUILD_DIR="$REPO_ROOT/.build/process-compose"
mkdir -p "$BUILD_DIR"

VERSION="$(cat "$BUILD_DIR/VERSION" 2>/dev/null || true)"
if [[ ! -x "$BUILD_DIR/process-compose" || "${UPDATE:-0}" == "1" ]]; then
	VERSION="$(gh release view --repo F1bonacc1/process-compose --json tagName -q .tagName)"
fi
if [[ ! -x "$BUILD_DIR/process-compose" || "$(cat "$BUILD_DIR/VERSION" 2>/dev/null || true)" != "$VERSION" ]]; then
	TMP_DL="$(mktemp -d)"
	log "downloading process-compose $VERSION (linux arm64)"
	gh release download "$VERSION" --repo F1bonacc1/process-compose \
		--pattern 'process-compose_linux_arm64.tar.gz' --dir "$TMP_DL" --clobber
	tar xzf "$TMP_DL"/process-compose_linux_arm64.tar.gz -C "$TMP_DL"
	cp "$TMP_DL/process-compose" "$BUILD_DIR/process-compose"
	chmod 755 "$BUILD_DIR/process-compose"
	echo "$VERSION" >"$BUILD_DIR/VERSION"
	rm -rf "$TMP_DL"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "installing process-compose $VERSION to $PC_DIR"
adb_dev push "$BUILD_DIR/process-compose" /data/local/tmp/process-compose >/dev/null
adb_dev push "$REPO_ROOT/process-compose/process-compose.yaml" /data/local/tmp/process-compose.yaml >/dev/null

# Stop any standalone daemons or legacy /data/adb/supervisor instance.
# Note: adb_root wraps the command in single quotes, so avoid single quotes inside.
adb_root "mkdir -p $PC_DIR/logs
  for pidf in $PC_DIR/process-compose.pid /data/adb/supervisor/process-compose.pid; do
    if [ -r \"\$pidf\" ]; then
      spid=\$(cat \"\$pidf\" 2>/dev/null)
      if [ -n \"\$spid\" ] && grep -aq process-compose \"/proc/\$spid/cmdline\" 2>/dev/null; then
        kill \"\$spid\" 2>/dev/null || true
        sleep 1
      fi
    fi
  done
  if [ -r /data/adb/battery-guard.pid ]; then
    pid=\$(cat /data/adb/battery-guard.pid 2>/dev/null)
    if [ -n \"\$pid\" ] && grep -aq battery-guard \"/proc/\$pid/cmdline\" 2>/dev/null; then
      kill \"\$pid\" 2>/dev/null || true
    fi
  fi
  for proc in AdGuardHome caddy tailscaled waxum phone-status glance dagu process-compose process-compose-webui; do
    pkill -x \"\$proc\" 2>/dev/null || true
  done
  pkill -f \"[t]elegram-mcp --transport http\" 2>/dev/null || true
  sleep 2
  rm -rf /data/adb/supervisor /data/adb/service.d/80-supervisor.sh /data/adb/service.d/89-glance.sh /data/adb/service.d/90-tailscale.sh /data/adb/service.d/91-waxum.sh /data/adb/service.d/93-telegram-mcp.sh /data/adb/service.d/95-caddy.sh /data/adb/service.d/95-battery-guard.sh /data/adb/service.d/96-adguardhome.sh
  cp /data/local/tmp/process-compose $PC_DIR/process-compose.new
  chmod 755 $PC_DIR/process-compose.new
  mv $PC_DIR/process-compose.new $PC_DIR/process-compose
  cp /data/local/tmp/process-compose.yaml $PC_DIR/process-compose.yaml
  chmod 644 $PC_DIR/process-compose.yaml
  chown -R root:root $PC_DIR
  rm -f /data/local/tmp/process-compose /data/local/tmp/process-compose.yaml"

install_boot_script 80-process-compose.sh --start <<'EOF'
#!/system/bin/sh
# Start process-compose on boot (installed by setup-motog8power)
if [ -r /data/adb/process-compose/process-compose.pid ]; then
	pid="$(cat /data/adb/process-compose/process-compose.pid 2>/dev/null)"
	if [ -n "$pid" ] && grep -aq process-compose "/proc/$pid/cmdline" 2>/dev/null; then
		kill "$pid" 2>/dev/null || true
		sleep 2
	fi
fi
export HOME=/data/adb/process-compose
export PATH=/data/data/com.termux/files/home/.local/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin
export PC_DISABLE_TUI=1
# Android's / is read-only: process-compose keeps its unix socket in $TMPDIR,
# so point it at a writable directory (otherwise "mkdir /tmp: read-only file system").
export TMPDIR=/data/adb/process-compose/tmp
mkdir -p "$TMPDIR"
export USER=root
# Termux lives on encrypted user data: its binaries only exist after Android
# unlocks (no screen lock = automatic, but it still takes a few seconds).
# Wait for it (bounded) so Termux-based services do not crash-loop.
i=0
while [ ! -x /data/data/com.termux/files/usr/bin/bash ] && [ "$i" -lt 120 ]; do
	sleep 2
	i=$((i + 2))
done
# Trim the log at boot - it grows unbounded otherwise (reached 600 MB).
LOG=/data/adb/process-compose/logs/process-compose.log
if [ -f "$LOG" ] && [ "$(wc -c <"$LOG")" -gt 10485760 ]; then
	tail -c 1048576 "$LOG" >"$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi
nohup /data/adb/process-compose/process-compose up -f /data/adb/process-compose/process-compose.yaml -p 9001 -t=false >/data/adb/process-compose/logs/stdout.log 2>&1 </dev/null &
echo "$!" >/data/adb/process-compose/process-compose.pid
EOF

sleep 6
adb_root "$PC_DIR/process-compose process list -p 9001"
log "process-compose $VERSION installed and running (UI/API on 127.0.0.1:9001)"
