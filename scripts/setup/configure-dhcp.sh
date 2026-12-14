#!/usr/bin/env bash
# Configure AdGuard Home's DHCP server from the router's old DHCP table,
# so the router's DHCP can be turned off without any device changing IP.
#
# The reservation table is LOCAL DATA (MAC addresses) and must never be
# committed - the file is gitignored. Format, one device per line:
#
#   hostname<TAB>MAC<TAB>IP[<TAB>anything]
#
# (that is exactly what the router's DHCP client list page shows; the header
# line and lines without a MAC are ignored)
#
# Usage: ./scripts/configure-dhcp.sh [--enable] [RESERVATIONS_FILE]
#
#   --enable   turn the DHCP server on (do this after disabling the router's)
#
# Defaults: gateway 192.168.15.1, range .200-.250, lease 12h.
# The sync itself lives in scripts/dhcp_sync.py.

source "$(dirname "$0")/../lib.sh"

ENABLE=""
FILE=""
for arg in "$@"; do
	case "$arg" in
	--enable) ENABLE=--enable ;;
	--disable) ENABLE=--disable ;;
	-h | --help)
		sed -n '2,21p' "$0"; exit 0
		;;
	*) FILE="$arg" ;;
	esac
done
if [[ -z "$FILE" ]]; then
	if [[ -f "$REPO_ROOT/dhcp-reservations.local" ]]; then
		FILE="$REPO_ROOT/dhcp-reservations.local"
	else
		FILE="$REPO_ROOT/old-dhcp-reservations.txt"
	fi
fi

[[ -f "$FILE" ]] || die "reservations file not found: $FILE"
: "${DNS_UI_PASSWORD:?set MOTOG8POWER_DNS_UI_PASSWORD in .env}"
require_cmd python3

ARGS=(
	--file "$FILE"
	--url "$AGH_URL"
	--user "$DNS_UI_USER"
	--password "$DNS_UI_PASSWORD"
	--gateway "${DHCP_GATEWAY_IP:-192.168.15.1}"
	--mask "${DHCP_SUBNET_MASK:-255.255.255.0}"
	--range-start "${DHCP_RANGE_START:-192.168.15.200}"
	--range-end "${DHCP_RANGE_END:-192.168.15.250}"
	--lease "${DHCP_LEASE_SECONDS:-43200}"
	--interface "${DHCP_INTERFACE:-wlan0}"
)
[[ -n "$ENABLE" ]] && ARGS+=("$ENABLE")

python3 "$REPO_ROOT/scripts/tools/dhcp_sync.py" "${ARGS[@]}"

case "$ENABLE" in
--enable) log "DHCP server is enabled in AdGuard Home" ;;
--disable) log "DHCP server is disabled in AdGuard Home" ;;
*) log "DHCP server state unchanged (use --enable/--disable to change it)" ;;
esac
