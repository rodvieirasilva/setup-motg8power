#!/usr/bin/env bash
# Check whether LAN clients get the phone (AdGuard Home) as their DNS server
# from the router's DHCP.
#
# Looks at the DNS servers currently handed out by DHCP to:
#   - this computer (resolvectl)
#   - the phone (adb dumpsys connectivity)
#
# Note: clients keep their DNS until the DHCP lease renews, so right after a
# router change this may still show the old values - renew or reboot the client.
#
# Exits non-zero unless the phone IP shows up as a DHCP-provided DNS server.

source "$(dirname "$0")/../lib.sh"

PHONE="$MOTOG8POWER_IP"
found=0

log "DNS handed to this computer by DHCP"
if command -v resolvectl >/dev/null 2>&1; then
	host_dns="$(resolvectl status 2>/dev/null | awk -F: '/DNS Servers/ && !seen {print $2; seen=1}')"
	echo "  $host_dns"
	grep -qw "$PHONE" <<<"$host_dns" && found=1
else
	warn "resolvectl not found - skipping"
fi

log "DNS handed to the phone by DHCP"
if adb -s "$ADB_SERIAL" get-state >/dev/null 2>&1 || adb connect "$ADB_SERIAL" >/dev/null 2>&1; then
	phone_dns="$(adb -s "$ADB_SERIAL" shell 'dumpsys connectivity 2>/dev/null' |
		tr -d '\r' | grep -o 'DnsAddresses: \[[^]]*\]' | head -1)"
	echo "  $phone_dns"
	grep -qw "$PHONE" <<<"$phone_dns" && found=1
else
	warn "adb not reachable - skipping"
fi

if [[ "$found" -eq 1 ]]; then
	log "OK: the router hands out $PHONE as DNS"
else
	warn "the router does not hand out $PHONE as DNS yet"
	warn "check the router's DHCP/DNS setting, then renew the client lease"
	exit 1
fi
