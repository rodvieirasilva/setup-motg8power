#!/usr/bin/env bash
# Wait for the phone after a reboot and verify every service.
#
#   ./scripts/ops/wait-for-phone.sh            # wait and report
#   ./scripts/ops/wait-for-phone.sh --reboot   # reboot first, then wait
#   ./scripts/ops/wait-for-phone.sh --timeout 240
#
# Checks, in order: network -> adb -> root ssh (22) -> termux ssh (8022) ->
# DNS (53) -> DoH (8443) -> Caddy (80).
# Exits non-zero if a check does not pass before the timeout.

source "$(dirname "$0")/../lib.sh"

REBOOT=0
TIMEOUT=180
while [[ $# -gt 0 ]]; do
	case "$1" in
	--reboot) REBOOT=1 ;;
	--timeout)
		TIMEOUT="$2"; shift
		;;
	-h | --help)
		sed -n '2,13p' "$0"; exit 0
		;;
	*) die "unknown option: $1" ;;
	esac
	shift
done

ROOT_SSH_PORT="${MOTOG8POWER_ROOT_SSH_PORT:-22}"
SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"
DOH_PORT="${MOTOG8POWER_DNS_DOH_PORT:-8443}"
DNS_PORT="${MOTOG8POWER_DNS_PORT:-53}"
SSH_KEY="${HOME}/.ssh/id_ed25519"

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
ssh_root_ok() { ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -i "$SSH_KEY" -p "$ROOT_SSH_PORT" root@"$MOTOG8POWER_IP" true 2>/dev/null; }
ssh_termux_ok() { ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -i "$SSH_KEY" -p "$SSH_PORT" "$MOTOG8POWER_SSH_USER@$MOTOG8POWER_IP" true 2>/dev/null; }
dns_ok() { python3 "$REPO_ROOT/scripts/tools/dns_query.py" --server "$MOTOG8POWER_IP" --port "$DNS_PORT" --resolve example.com >/dev/null 2>&1; }
doh_ok() { python3 "$REPO_ROOT/scripts/tools/dns_query.py" --server "$MOTOG8POWER_IP" --port "$DOH_PORT" --doh --resolve example.com >/dev/null 2>&1; }
caddy_ok() { curl -s -o /dev/null --max-time 5 --resolve "dns.home.arpa:80:$MOTOG8POWER_IP" http://dns.home.arpa/; }

wait_check() { # label, function
	local label="$1" fn="$2"
	while ((SECONDS < DEADLINE)); do
		if "$fn"; then
			RESULTS+=("OK    $label")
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
wait_check "dns :$DNS_PORT" dns_ok || failed=1
wait_check "doh :$DOH_PORT" doh_ok || failed=1
wait_check "caddy :80" caddy_ok || failed=1

printf '\n--- summary ---\n'
printf '%s\n' "${RESULTS[@]}"

if [[ "$failed" -eq 0 ]]; then
	log "all checks passed"
else
	die "some checks failed"
fi
