#!/usr/bin/env bash
# Wait for the phone after a reboot and verify every service.
#
#   ./scripts/ops/wait-for-phone.sh            # wait and report
#   ./scripts/ops/wait-for-phone.sh --reboot   # reboot first, then wait
#   ./scripts/ops/wait-for-phone.sh --timeout 240
#   ./scripts/ops/wait-for-phone.sh --reboot --mail-wait 960
#
# Checks, in order: network -> adb -> root ssh (22) -> termux ssh (8022) ->
# su from Termux -> DNS (53) -> DoH (8443) -> Caddy (80) -> AdGuard UI (3000) ->
# Glance (8085) -> waxum (3451) -> phone-status (8089, localhost) -> mail
# backup (cron daemon, boot script, dedupe job, fclones, root-only archive).
# Then prints the mail backup state: boot time, last cron tick, running sync,
# last status and last success. --mail-wait SECONDS waits for a cron-triggered
# mail run after the boot before giving up.
# Exits non-zero if a check does not pass before the timeout.

source "$(dirname "$0")/../lib.sh"

REBOOT=0
TIMEOUT=180
MAIL_WAIT=0
while [[ $# -gt 0 ]]; do
	case "$1" in
	--reboot) REBOOT=1 ;;
	--timeout)
		TIMEOUT="$2"; shift
		;;
	--mail-wait)
		# wait up to N seconds for a cron-triggered mail run after the boot
		MAIL_WAIT="$2"; shift
		;;
	-h | --help)
		sed -n '2,19p' "$0"; exit 0
		;;
	*) die "unknown option: $1" ;;
	esac
	shift
done

ROOT_SSH_PORT="${MOTOG8POWER_ROOT_SSH_PORT:-22}"
SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"
DOH_PORT="${MOTOG8POWER_DNS_DOH_PORT:-8443}"
DNS_PORT="${MOTOG8POWER_DNS_PORT:-53}"
AGH_UI_PORT="${MOTOG8POWER_DNS_UI_PORT:-3000}"
GLANCE_PORT="${MOTOG8POWER_GLANCE_PORT:-8085}"
WAXUM_PORT=3451
STATUS_PORT=8089
SSH_KEY="${HOME}/.ssh/id_ed25519"
MAIL_DIR=/data/adb/mailbackup
TERMUX_MAIL=/data/data/com.termux/files/home/mailbackup

if [[ "$REBOOT" -eq 1 ]]; then
	connect
	log "rebooting the phone"
	adb_dev reboot || die "reboot failed"
	sleep 15
fi

DEADLINE=$((SECONDS + TIMEOUT))
RESULTS=()

ping_ok() { ping -c1 -W1 "$MOTOG8POWER_IP" >/dev/null 2>&1; }
adb_ok() {
	adb connect "$ADB_SERIAL" >/dev/null 2>&1
	[[ "$(device_state || true)" == device ]]
}
ssh_root() {
	ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 \
		-i "$SSH_KEY" -p "$ROOT_SSH_PORT" root@"$MOTOG8POWER_IP" "$@"
}
ssh_termux() {
	ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 \
		-i "$SSH_KEY" -p "$SSH_PORT" "$MOTOG8POWER_SSH_USER@$MOTOG8POWER_IP" "$@"
}
ssh_root_ok() { ssh_root true 2>/dev/null; }
ssh_termux_ok() { ssh_termux true 2>/dev/null; }
# The mail pipeline runs as root, started from Termux cron - su must work
# non-interactively after a boot (a Magisk prompt would hang the cron job).
su_ok() { ssh_termux 'timeout 10 su -c true' 2>/dev/null; }
dns_ok() { python3 "$REPO_ROOT/scripts/tools/dns_query.py" --server "$MOTOG8POWER_IP" --port "$DNS_PORT" --resolve example.com >/dev/null 2>&1; }
doh_ok() { python3 "$REPO_ROOT/scripts/tools/dns_query.py" --server "$MOTOG8POWER_IP" --port "$DOH_PORT" --doh --resolve example.com >/dev/null 2>&1; }
caddy_ok() { curl -s -o /dev/null --max-time 5 --resolve "dns.home.arpa:80:$MOTOG8POWER_IP" http://dns.home.arpa/; }
http_ok() { curl -sf -o /dev/null --max-time 5 "$1"; }
tcp_ok() { (exec 3<>"/dev/tcp/$MOTOG8POWER_IP/$1") 2>/dev/null; }
# Services bound to localhost only are checked through the root ssh session.
local_tcp_ok() { ssh_root "ss -tln | grep -q ':$1 '" 2>/dev/null; }
# Everything the mail backup needs after a boot: cron daemon and boot script,
# the dedupe job with its fclones binary, and the root-only archive (the sync
# itself resumes on the next 15m tick).
mail_ok() {
	ssh_root "test -f /data/adb/service.d/90-mail-cron.sh &&
		test -d $MAIL_DIR/Maildir && test -r $MAIL_DIR/state &&
		test -x $MAIL_DIR/bin/fclones &&
		pgrep -x crond >/dev/null" 2>/dev/null &&
		ssh_termux 'crontab -l 2>/dev/null | grep -q mail-dedupe' 2>/dev/null
}

wait_check() { # label, function [args...]
	local label="$1" fn="$2" start=$SECONDS
	shift 2
	while ((SECONDS < DEADLINE)); do
		if "$fn" "$@"; then
			RESULTS+=("OK    $label ($((SECONDS - start))s)")
			log "OK    $label"
			return 0
		fi
		sleep 3
	done
	RESULTS+=("FAIL  $label")
	warn "FAIL  $label (timeout)"
	return 1
}

failed=0
wait_check "network $MOTOG8POWER_IP" ping_ok || failed=1
wait_check "adb $ADB_SERIAL" adb_ok || failed=1
wait_check "ssh root :$ROOT_SSH_PORT" ssh_root_ok || failed=1
wait_check "ssh termux :$SSH_PORT" ssh_termux_ok || failed=1
wait_check "su from termux" su_ok || failed=1
wait_check "dns :$DNS_PORT" dns_ok || failed=1
wait_check "doh :$DOH_PORT" doh_ok || failed=1
wait_check "caddy :80" caddy_ok || failed=1
wait_check "adguard ui :$AGH_UI_PORT" http_ok "http://$MOTOG8POWER_IP:$AGH_UI_PORT/" || failed=1
wait_check "glance :$GLANCE_PORT" http_ok "http://$MOTOG8POWER_IP:$GLANCE_PORT/" || failed=1
wait_check "waxum :$WAXUM_PORT" tcp_ok "$WAXUM_PORT" || failed=1
wait_check "phone-status :$STATUS_PORT" local_tcp_ok "$STATUS_PORT" || failed=1
wait_check "mail backup (cron + archive)" mail_ok || failed=1

# Mail backup state: after a reboot the next cron tick resumes the sync, so
# show whether that already happened (cron.log newer than the boot).
if ssh_root_ok; then
	log "mail backup state:"
	boot="$(ssh_root 'uptime -s' 2>/dev/null || true)"
	boot_epoch=0
	[[ -n "$boot" ]] && boot_epoch="$(date -d "$boot" +%s 2>/dev/null || echo 0)"
	ssh_root "echo \"  boot:          ${boot:-unknown}\"
		echo \"  cron.log:      \$(stat -c %y $TERMUX_MAIL/state/cron.log 2>/dev/null | cut -d. -f1)\"
		echo \"  running-since: \$(cat $MAIL_DIR/state/running-since 2>/dev/null || echo none)\"
		echo \"  last status:   \$(head -1 $MAIL_DIR/state/status 2>/dev/null || echo none)\"
		echo \"  last success:  \$(cat $MAIL_DIR/state/last-success 2>/dev/null || echo none)\"" 2>/dev/null || true
	if [[ "$boot_epoch" -gt 0 ]]; then
		# The boot script drops a pre-boot marker; one older than the boot
		# means the dashboard would claim a sync that died with the reboot.
		rs_epoch="$(ssh_root "stat -c %Y $MAIL_DIR/state/running-since" 2>/dev/null || echo 0)"
		if [[ "${rs_epoch:-0}" -gt 0 && "$rs_epoch" -lt "$boot_epoch" ]]; then
			RESULTS+=("FAIL  stale running-since from before the boot")
			warn "  -> STALE running-since from before the boot (the boot script should have removed it)"
			failed=1
		fi
		cron_epoch="$(ssh_root "stat -c %Y $TERMUX_MAIL/state/cron.log" 2>/dev/null || echo 0)"
		if [[ "${cron_epoch:-0}" -gt "$boot_epoch" ]]; then
			log "  -> cron already ran since the boot"
		else
			log "  -> no cron tick since the boot yet (runs every 15m)"
		fi
		if [[ "$MAIL_WAIT" -gt 0 && "${cron_epoch:-0}" -le "$boot_epoch" ]]; then
			log "  -> waiting up to ${MAIL_WAIT}s for a mail run after the boot"
			deadline=$((SECONDS + MAIL_WAIT))
			while ((SECONDS < deadline)); do
				sleep 15
				cron_epoch="$(ssh_root "stat -c %Y $TERMUX_MAIL/state/cron.log" 2>/dev/null || echo 0)"
				[[ "${cron_epoch:-0}" -gt "$boot_epoch" ]] && break
			done
			if [[ "${cron_epoch:-0}" -gt "$boot_epoch" ]]; then
				RESULTS+=("OK    mail run after the boot")
				log "  -> a mail run started after the boot"
			else
				RESULTS+=("FAIL  no mail run within ${MAIL_WAIT}s")
				warn "  -> no mail run within ${MAIL_WAIT}s"
				failed=1
			fi
		fi
	fi
fi

printf '\n--- summary ---\n'
printf '%s\n' "${RESULTS[@]}"

if [[ "$failed" -eq 0 ]]; then
	log "all checks passed"
else
	die "some checks failed"
fi
