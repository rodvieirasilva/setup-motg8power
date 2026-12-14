#!/usr/bin/env bash
# Test Caddy on the phone: dns.home.arpa must reach the AdGuard UI on
# both http (80) and https (443). Exits non-zero on failure.

source "$(dirname "$0")/../lib.sh"

require_cmd curl

fail=0
check() { # url, extra curl args
	local url="$1"; shift
	local code
	code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "$@" "$url" || true)"
	if [[ "$code" =~ ^(200|302)$ ]]; then
		echo "$url -> $code OK"
	else
		echo "$url -> ${code:-error} FAIL"
		fail=1
	fi
}

check http://dns.home.arpa/ --resolve dns.home.arpa:80:"$MOTOG8POWER_IP"
check https://dns.home.arpa/ -k --resolve dns.home.arpa:443:"$MOTOG8POWER_IP"

exit "$fail"
