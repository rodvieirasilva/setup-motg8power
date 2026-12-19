#!/system/bin/sh
# Watch the homelab services and process-compose itself, restart what can be
# restarted, and alert through waxum when something critical goes down.
#
# Installed by setup-motog8power at /data/adb/health-guard.sh and started on
# boot by /data/adb/service.d/96-health-guard.sh (Magisk), which respawns it if
# it is killed. It runs OUTSIDE process-compose on purpose: it must survive the
# very failure it watches.
#
# Resilience rules:
# - AdGuard is the root dependency (DNS + DHCP for the house): while DNS is
#   down only AdGuard is touched. Dependents (waxum, telegram-mcp, picoclaw,
#   ai-memory...) are NOT restarted, they recover once DNS does.
# - Every external call has a timeout.
# - A broken probe (missing curl/python3) is not a broken service: no restarts.
# - Restarts back off exponentially (5 min -> ... -> 2.5 h) and never storm.
# - Alerts are spooled to disk when waxum/WhatsApp is unreachable and retried.
# - Low disk is alerted before services start failing.

PREFIX=/data/data/com.termux/files/usr
export PATH="$PREFIX/bin:/system/bin:/system/xbin"

API="${HEALTH_API:-http://127.0.0.1:9001}"
INTERVAL="${HEALTH_INTERVAL:-60}"
DIR="${HEALTH_DIR:-/data/adb/health-guard}"
LOG="$DIR/health.log"
STATE="$DIR/state.json"
PIDFILE="$DIR/health-guard.pid"
SPOOL="$DIR/alert-spool"
# Processes that must stay Running (AdGuard first: DNS + DHCP for everything).
CRITICAL="${HEALTH_CRITICAL:-adguardhome caddy}"
ALERT_BIN="${HEALTH_ALERT_BIN:-/data/adb/mailbackup/bin/alert-send.sh}"
ALERT_PREFIX="${HEALTH_ALERT_PREFIX:-@homelab}"
ALERT_COOLDOWN="${HEALTH_ALERT_COOLDOWN:-900}"
DISK_MIN_MB="${HEALTH_DISK_MIN_MB:-500}"
PC_SCRIPT=/data/adb/service.d/80-process-compose.sh
CURL="$PREFIX/bin/curl"
PY="$PREFIX/bin/python3"
PC_LOG=/data/adb/process-compose/logs/process-compose.log

mkdir -p "$DIR" "$SPOOL"
echo "$$" >"$PIDFILE"

TO=""
command -v timeout >/dev/null 2>&1 && TO="timeout"

log() {
	printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"
	if [ -f "$LOG" ] && [ "$(wc -l <"$LOG")" -gt 600 ]; then
		tail -n 300 "$LOG" >"$LOG.tmp" && mv "$LOG.tmp" "$LOG"
	fi
}

now() { date +%s; }

# --- alerts -----------------------------------------------------------------
send_alert() { # send_alert KEY MESSAGE -> 0 when waxum accepted it
	[ -x "$ALERT_BIN" ] || return 1
	ALERT_PREFIX="$ALERT_PREFIX" MAILBACKUP_BASE=/data/adb/mailbackup \
		$TO 30 "$ALERT_BIN" "$2" >>"$LOG" 2>&1
}

spool_alert() { # spool_alert KEY MESSAGE - keep at most 20, oldest dropped
	printf '%s\n' "$2" >"$SPOOL/$(now)-$1"
	set -- "$SPOOL"/*
	while [ $# -gt 20 ]; do
		rm -f "$1"
		shift
	done
}

flush_spool() {
	for f in "$SPOOL"/*; do
		[ -e "$f" ] || continue
		if send_alert "$f" "$(cat "$f")"; then
			rm -f "$f"
		fi
	done
}

alert() { # alert KEY MESSAGE - cooldown per key, spools when delivery fails
	last="$(cat "$DIR/last-alert.$1" 2>/dev/null || echo 0)"
	if [ $(($(now) - last)) -lt "$ALERT_COOLDOWN" ]; then
		log "alert suppressed ($1, cooldown)"
		return 0
	fi
	now >"$DIR/last-alert.$1"
	if send_alert "$1" "$2"; then
		log "alert sent ($1)"
	else
		spool_alert "$1" "$2"
		log "alert spooled ($1) - waxum unreachable"
	fi
}

# --- backoff ----------------------------------------------------------------
can_act() { # can_act KEY - true when the next restart attempt is allowed
	next="$(cat "$DIR/next.$1" 2>/dev/null || echo 0)"
	[ "$(now)" -ge "$next" ]
}

mark_act() { # mark_act KEY - count the attempt and delay the next one
	n=$(($(cat "$DIR/tries.$1" 2>/dev/null || echo 0) + 1))
	echo "$n" >"$DIR/tries.$1"
	case $n in
	1) d=300 ;;
	2) d=600 ;;
	3) d=1200 ;;
	4) d=2400 ;;
	5) d=4800 ;;
	*) d=9600 ;;
	esac
	echo $(($(now) + d)) >"$DIR/next.$1"
}

clear_act() { rm -f "$DIR/tries.$1" "$DIR/next.$1"; }

# --- diagnostics ------------------------------------------------------------
disk_free_mb() { df -k /data 2>/dev/null | tail -1 | awk '{ print int($4 / 1024) }'; }

cause_line() { # cause_line NAME - short "why" for the alert
	c=""
	if oom_kills; then c="OOM kill; "; fi
	f="$(disk_free_mb)"
	if [ -n "$f" ] && [ "$f" -lt "$DISK_MIN_MB" ]; then c="${c}disk ${f}MB; "; fi
	l="$(grep -a "\"process\":\"$1\"" "$PC_LOG" 2>/dev/null | tail -1 | cut -c1-140)"
	[ -n "$l" ] && c="$c$l"
	printf '%s' "$c"
}

oom_kills() { # real OOM/lmkd kills only (libprocessgroup cleanup lines are routine)
	dmesg 2>/dev/null | grep -iE 'killed process|lowmemorykiller|out of memory' |
		grep -qv 'libprocessgroup'
}

diagnose() { # diagnose NAME - detailed "why" into the log
	{
		echo "== $1 diagnostics at $(date '+%Y-%m-%d %H:%M:%S')"
		echo "-- uptime/load: $(uptime)"
		echo "-- memory: $(grep MemAvailable /proc/meminfo 2>/dev/null)"
		echo "-- storage free: $(disk_free_mb) MB"
		echo "-- OOM/lmkd kills:"
		dmesg 2>/dev/null | grep -iE 'killed process|out of memory|lowmemorykiller' | grep -v libprocessgroup | tail -3
		echo "-- last lines for $1:"
		grep -a "\"process\":\"$1\"" "$PC_LOG" 2>/dev/null | tail -6
	} >>"$LOG"
}

# --- probes (exit codes: 0 ok, 1 down, 2 cannot probe) -----------------------
dns_probe() {
	[ -x "$PY" ] || return 2
	$PY - 127.0.0.1 53 dns.home.arpa <<'PY'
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
# Any answer with our transaction id means AdGuard is alive (even NXDOMAIN).
sys.exit(0 if r[:2] == qid else 1)
PY
}

pc_probe() {
	[ -x "$CURL" ] || return 2
	$CURL -sf --max-time 5 "$API/processes" -o "$DIR/.processes.json"
}

waxum_ok() {
	[ -x "$CURL" ] && $CURL -sf --max-time 3 http://127.0.0.1:3451/health >/dev/null 2>&1
}

write_statuses() {
	[ -x "$PY" ] || return 1
	$PY - "$DIR/.processes.json" <<'PY' >"$DIR/.statuses"
import json, sys
d = json.load(open(sys.argv[1]))
for p in d.get("data", d):
    print(p.get("name", "?"), p.get("status", "?"))
PY
}

status_of() { grep "^$1 " "$DIR/.statuses" 2>/dev/null | head -1 | cut -d' ' -f2; }

restart_proc() {
	[ -x "$CURL" ] && $CURL -s --max-time 5 -X POST "$API/process/restart/$1" >/dev/null 2>&1
}

# --- main loop --------------------------------------------------------------
log "started (interval=${INTERVAL}s critical='$CRITICAL')"

while :; do
	pc=-1
	pc_probe
	case $? in
	0) pc=1 ;;
	1) pc=0 ;;
	esac

	dns=-1
	dns_probe
	case $? in
	0) dns=1 ;;
	1) dns=0 ;;
	esac

	if [ "$pc" = 0 ]; then
		# process-compose itself is down: everything under it is down too.
		n=$(($(cat "$DIR/fail-pc" 2>/dev/null || echo 0) + 1))
		echo "$n" >"$DIR/fail-pc"
		log "process-compose API unreachable ($n in a row)"
		if [ "$n" -ge 3 ] && can_act pc; then
			mark_act pc
			diagnose "process-compose down"
			log "restarting process-compose via $PC_SCRIPT"
			sh "$PC_SCRIPT" >>"$LOG" 2>&1
			alert pc-down "motog8power: process-compose was down and has been restarted. Every homelab service depends on it."
			echo 0 >"$DIR/fail-pc"
			# Grace period: let process-compose start its children.
			sleep 60
			continue
		fi
	elif [ "$pc" = 1 ]; then
		echo 0 >"$DIR/fail-pc"
		write_statuses

		for name in $CRITICAL; do
			st="$(status_of "$name")"
			if [ "$st" = "Running" ]; then
				clear_act "$name"
				continue
			fi
			log "$name status: ${st:-unknown}"
			diagnose "$name not running"
			if can_act "$name"; then
				mark_act "$name"
				log "restarting $name"
				restart_proc "$name"
				alert "$name" "motog8power: $name was ${st:-unknown} - restarted. $(cause_line "$name")"
			else
				alert "$name-stuck" "motog8power: $name is still ${st:-unknown} after several restarts - it needs a manual look. $(cause_line "$name")"
			fi
		done

		# AdGuard claims Running but does not answer DNS?
		if [ "$dns" = 0 ] && [ "$(status_of adguardhome)" = "Running" ]; then
			n=$(($(cat "$DIR/fail-dns" 2>/dev/null || echo 0) + 1))
			echo "$n" >"$DIR/fail-dns"
			log "DNS on 127.0.0.1:53 not answering ($n in a row)"
			if [ "$n" -ge 3 ] && can_act dns; then
				mark_act dns
				diagnose "DNS not answering"
				log "restarting adguardhome (DNS hung)"
				restart_proc adguardhome
				alert dns "motog8power: AdGuard stopped answering DNS - restarted. The whole house loses DNS/DHCP if it stays down."
				echo 0 >"$DIR/fail-dns"
			fi
		else
			echo 0 >"$DIR/fail-dns"
		fi
	fi

	# Low disk breaks every service sooner or later - warn before that.
	f="$(disk_free_mb)"
	if [ -n "$f" ] && [ "$f" -lt "$DISK_MIN_MB" ]; then
		alert disk "motog8power: only ${f} MB free on /data - services will start failing. Check: du -sh /data/adb/*"
	fi

	# Retry undelivered alerts once waxum is back (WhatsApp needs DNS too).
	if [ "$(
		set -- "$SPOOL"/*
		[ -e "$1" ] && echo yes
	)" = yes ] && waxum_ok; then
		flush_spool
	fi

	# Snapshot for scripts/check/check-health.sh.
	{
		echo "{"
		echo "  \"ts\": \"$(date '+%Y-%m-%d %H:%M:%S')\","
		echo "  \"process_compose\": $pc,"
		echo "  \"dns\": $dns,"
		echo "  \"waxum\": $(waxum_ok && echo 1 || echo 0),"
		echo "  \"disk_free_mb\": ${f:-null},"
		echo "  \"spooled_alerts\": $(
			set -- "$SPOOL"/*
			[ -e "$1" ] && echo $# || echo 0
		),"
		printf '  "statuses": {'
		first=1
		if [ -f "$DIR/.statuses" ]; then
			while read -r n s; do
				[ "$first" = 1 ] && first=0 || printf ', '
				printf '"%s": "%s"' "$n" "$s"
			done <"$DIR/.statuses"
		fi
		printf '}\n'
		echo "}"
	} >"$STATE.tmp" && mv "$STATE.tmp" "$STATE"

	sleep "$INTERVAL"
done
