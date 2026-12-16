#!/system/bin/sh
# Keep the Moto G8 Power battery in a healthy 55%-70% band while plugged in
# 24/7, and pause charging if battery temperature exceeds 40.0 C.
#
# Installed by setup-motog8power at /data/adb/battery-guard.sh and started on
# boot by /data/adb/service.d/95-battery-guard.sh (Magisk).
#
# Uses /sys/class/power_supply/battery/input_suspend (0 = allow, 1 = suspend).

SYSFS="${BATTERY_SYSFS:-/sys/class/power_supply/battery}"
STOP_PCT="${BATTERY_STOP_PCT:-70}"
START_PCT="${BATTERY_START_PCT:-55}"
# Below this level, always allow charging even if warm so the phone never dies.
EMERGENCY_PCT="${BATTERY_EMERGENCY_PCT:-25}"
MAX_TEMP="${BATTERY_MAX_TEMP:-440}"   # tenths of C (440 = 44.0 C, tropical-safe)
COOL_TEMP="${BATTERY_COOL_TEMP:-410}" # tenths of C (410 = 41.0 C)
INTERVAL="${BATTERY_INTERVAL:-60}"
LOG="${BATTERY_LOG:-/data/adb/battery-guard.log}"
PIDFILE="${BATTERY_PIDFILE:-/data/adb/battery-guard.pid}"
ALERT_BIN="${BATTERY_ALERT_BIN:-/data/adb/mailbackup/bin/alert-send.sh}"
ALERT_STATE="${BATTERY_ALERT_STATE:-/data/adb/battery-guard.last-alert}"
ALERT_COOLDOWN="${BATTERY_ALERT_COOLDOWN:-3600}"

SUSPEND="$SYSFS/input_suspend"
CAP="$SYSFS/capacity"
TEMP="$SYSFS/temp"

echo "$$" >"$PIDFILE"

log() {
	printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"
	if [ -f "$LOG" ] && [ "$(wc -l <"$LOG")" -gt 400 ]; then
		tail -n 200 "$LOG" >"$LOG.tmp" && mv "$LOG.tmp" "$LOG"
	fi
}

alert_hot() {
	[ -x "$ALERT_BIN" ] || return 0
	now="$(date +%s)"
	last="$(cat "$ALERT_STATE" 2>/dev/null || echo 0)"
	if [ $((now - last)) -lt "$ALERT_COOLDOWN" ]; then
		return 0
	fi
	if PATH="/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin" \
		ALERT_PREFIX="@battery" MAILBACKUP_BASE="/data/adb/mailbackup" \
		"$ALERT_BIN" "$1" >>"$LOG" 2>&1; then
		echo "$now" >"$ALERT_STATE"
	fi
}

fmt_temp() {
	# Convert tenths of C (e.g. 442) to "44.2C" without awk/bc.
	printf '%d.%dC' "$(($1 / 10))" "$(($1 % 10))"
}

# Never leave charging permanently disabled if the daemon is stopped.
trap '[ -w "$SUSPEND" ] && echo 0 >"$SUSPEND"; log "stopped - charging re-enabled"; exit 0' INT TERM

[ -w "$SUSPEND" ] || {
	log "missing writable $SUSPEND - exiting"
	exit 1
}

log "started (stop=${STOP_PCT}% start=${START_PCT}% emergency=${EMERGENCY_PCT}% max_temp=${MAX_TEMP} cool_temp=${COOL_TEMP})"

while :; do
	cap="$(cat "$CAP" 2>/dev/null || echo "")"
	temp="$(cat "$TEMP" 2>/dev/null || echo 0)"
	cur="$(cat "$SUSPEND" 2>/dev/null || echo 0)"

	if [ -n "$cap" ]; then
		if [ "$cap" -le "$EMERGENCY_PCT" ]; then
			if [ "$cur" != "0" ]; then
				echo 0 >"$SUSPEND"
				log "emergency resume charging (cap=${cap}% temp=${temp})"
			fi
			if [ "$temp" -ge "$MAX_TEMP" ]; then
				alert_hot "HOT (motog8power) - $(fmt_temp "$temp") at ${cap}% (emergency charging active)"
			fi
		elif [ "$cur" = "0" ]; then
			if [ "$cap" -ge "$STOP_PCT" ] || [ "$temp" -ge "$MAX_TEMP" ]; then
				echo 1 >"$SUSPEND"
				log "suspend charging (cap=${cap}% temp=${temp})"
				if [ "$temp" -ge "$MAX_TEMP" ]; then
					alert_hot "HOT (motog8power) - $(fmt_temp "$temp") at ${cap}% (charging paused)"
				fi
			fi
		else
			if [ "$cap" -le "$START_PCT" ] && [ "$temp" -le "$COOL_TEMP" ]; then
				echo 0 >"$SUSPEND"
				log "resume charging (cap=${cap}% temp=${temp})"
			fi
		fi
	fi

	sleep "$INTERVAL"
done
