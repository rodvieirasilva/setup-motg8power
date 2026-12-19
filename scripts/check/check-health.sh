#!/usr/bin/env bash
# One-shot health report for the homelab phone: process-compose and every
# service under it, AdGuard DNS (the house's DNS/DHCP), the health guard,
# disk/memory/battery and OOM kills since boot.
#
# Exits 1 when something critical is down. --fix restarts process-compose
# (via its boot script) or a non-running service before re-checking.

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

FIX=0
case "${1:-}" in
--fix) FIX=1 ;;
"") ;;
*) die "usage: $0 [--fix]" ;;
esac

connect

REMOTE="$(mktemp)"
trap 'rm -f "$REMOTE"' EXIT

cat >"$REMOTE" <<'EOF'
#!/system/bin/sh
PREFIX=/data/data/com.termux/files/usr
export PATH="$PREFIX/bin:/system/bin:/system/xbin"
API=http://127.0.0.1:9001
DIR=/data/adb/health-guard
TMP=/data/local/tmp
FIX=${FIX:-0}
fail=0
ok()   { echo "OK   $*"; }
bad()  { echo "FAIL $*"; fail=1; }
warn() { echo "WARN $*"; }

echo "== process-compose =="
if curl -sf --max-time 5 "$API/processes" >"$TMP/.health-procs.json" 2>/dev/null; then
	ok "API on 127.0.0.1:9001 answers"
	python3 - "$TMP/.health-procs.json" <<'PY' >"$TMP/.health-statuses"
import json, sys
d = json.load(open(sys.argv[1]))
for p in d.get("data", d):
    print(p.get("name", "?"), p.get("status", "?"), p.get("restarts", 0))
PY
	while read -r name status restarts; do
		case "$name" in
		hermes | hermes-dashboard) continue ;; # disabled on purpose
		esac
		if [ "$status" = "Running" ]; then
			ok "$name ($status, restarts=$restarts)"
		else
			bad "$name is $status (restarts=$restarts)"
			if [ "$FIX" = 1 ]; then
				echo "     fix: restarting $name"
				curl -s --max-time 5 -X POST "$API/process/restart/$name" >/dev/null
			fi
		fi
	done <"$TMP/.health-statuses"
	rm -f "$TMP/.health-statuses"
else
	bad "process-compose API not answering on 127.0.0.1:9001"
	if [ "$FIX" = 1 ]; then
		echo "     fix: running /data/adb/service.d/80-process-compose.sh"
		sh /data/adb/service.d/80-process-compose.sh
		sleep 8
	fi
fi
rm -f "$TMP/.health-procs.json"

echo "== AdGuard DNS (127.0.0.1:53) =="
dnsrc=0
python3 - 127.0.0.1 53 dns.home.arpa <<'PY' || dnsrc=$?
import socket, struct, sys
server, port, name = sys.argv[1], int(sys.argv[2]), sys.argv[3]
qid = b"\x12\x34"
q = qid + b"\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00"
for part in name.split("."):
    q += bytes([len(part)]) + part.encode()
q += b"\x00\x00\x01\x00\x01"
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(3)
try:
    s.sendto(q, (server, port))
    r, _ = s.recvfrom(2048)
except OSError:
    sys.exit(1)
sys.exit(0 if r[:2] == qid else 1)
PY
if [ "$dnsrc" = 0 ]; then
	ok "UDP query answered"
else
	bad "no UDP answer - the house loses DNS/DHCP"
fi

echo "== health guard =="
if [ -f "$DIR/state.json" ]; then
	cat "$DIR/state.json"
	if [ -f "$DIR/health-guard.pid" ] && kill -0 "$(cat "$DIR/health-guard.pid")" 2>/dev/null; then
		ok "watchdog running (pid $(cat "$DIR/health-guard.pid"))"
	else
		bad "watchdog is NOT running"
	fi
else
	warn "health guard not installed yet (mise run health-guard-install)"
fi
echo "-- last health-guard log lines:"
tail -n 8 "$DIR/health.log" 2>/dev/null || true

echo "== resources =="
echo "uptime:  $(uptime)"
echo "disk:    $(df -h /data | tail -1)"
echo "memory:  $(grep MemAvailable /proc/meminfo)"
echo "battery: $(cat /sys/class/power_supply/battery/capacity 2>/dev/null)% $(cat /sys/class/power_supply/battery/temp 2>/dev/null)"
echo "-- OOM kills since boot:"
dmesg 2>/dev/null | grep -iE 'killed process' | tail -3

exit $fail
EOF

adb_dev push "$REMOTE" /data/local/tmp/health-check.sh >/dev/null
rc=0
adb_root "FIX=$FIX sh /data/local/tmp/health-check.sh" || rc=$?
adb_root "rm -f /data/local/tmp/health-check.sh" || true

if [[ $FIX == 1 && $rc != 0 ]]; then
	log "still failing after fixes - see the report above"
fi
exit "$rc"
