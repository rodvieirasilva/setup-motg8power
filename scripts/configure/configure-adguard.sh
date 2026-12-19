#!/usr/bin/env bash
# Configure AdGuard Home as code: encrypted upstreams, DNSSEC, local
# DNS rewrites and per-client DNS policies - and optionally TLS for the
# web UI.
# Idempotent - safe to run any time. Talks to the API, no adb needed.
#
# Usage: ./scripts/configure-adguard.sh [--tls]
#
# Extend the REWRITES list below with your own names, and
# dns-client-filters.conf with per-client policies.

source "$(dirname "$0")/../lib.sh"

: "${DNS_UI_PASSWORD:?set MOTOG8POWER_DNS_UI_PASSWORD in .env}"

ENABLE_TLS=0
for arg in "$@"; do
	case "$arg" in
	--tls) ENABLE_TLS=1 ;;
	*) die "unknown option: $arg" ;;
	esac
done

# Upstream resolvers (DoH, validated with DNSSEC)
UPSTREAMS='["https://cloudflare-dns.com/dns-query","https://dns.google/dns-query"]'
BOOTSTRAP='["9.9.9.9","1.1.1.1","149.112.112.112"]'

log "configuring upstreams"
agh_api POST dns_config "{\"upstream_dns\":$UPSTREAMS,\"bootstrap_dns\":$BOOTSTRAP,\"upstream_mode\":\"parallel\",\"dnssec_enabled\":true}" >/dev/null
log "upstreams: $(agh_api GET dns_info | grep -o '"upstream_dns":\[[^]]*\]')"

log "syncing custom records from $REPO_ROOT/dns-rewrites.conf"
REWRITE_ARGS=(
	--file "$REPO_ROOT/dns-rewrites.conf"
	--url "$AGH_URL"
	--user "$DNS_UI_USER"
	--password "$DNS_UI_PASSWORD"
)
[[ -f "$REPO_ROOT/dhcp-reservations.local" ]] && REWRITE_ARGS+=(--reservations "$REPO_ROOT/dhcp-reservations.local")
python3 "$REPO_ROOT/scripts/tools/dns_rewrites.py" "${REWRITE_ARGS[@]}"

log "syncing client policies from $REPO_ROOT/dns-client-filters.conf"
python3 "$REPO_ROOT/scripts/tools/client_filters.py" \
	--file "$REPO_ROOT/dns-client-filters.conf" \
	--url "$AGH_URL" \
	--user "$DNS_UI_USER" \
	--password "$DNS_UI_PASSWORD"

if [[ "$ENABLE_TLS" -eq 1 ]]; then
	log "enabling web UI TLS with a self-signed certificate"
	TLS_DIR="$AGH_DIR/tls"
	curl -sf -u "$DNS_UI_USER:$DNS_UI_PASSWORD" "$AGH_URL/control/tls/status" >/dev/null ||
		die "web UI not reachable - run install-adguard.sh first"

	TMP="$(mktemp -d)"
	trap 'rm -rf "$TMP"' EXIT
	require_cmd openssl

	openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
		-subj "/CN=$MOTOG8POWER_IP" -addext "subjectAltName=IP:$MOTOG8POWER_IP" \
		-keyout "$TMP/agh.key" -out "$TMP/agh.crt" 2>/dev/null

	adb_dev push "$TMP/agh.crt" /data/local/tmp/agh.crt >/dev/null
	adb_dev push "$TMP/agh.key" /data/local/tmp/agh.key >/dev/null
	adb_root "mkdir -p $TLS_DIR
    mv /data/local/tmp/agh.crt $TLS_DIR/agh.crt
    mv /data/local/tmp/agh.key $TLS_DIR/agh.key
    chmod 600 $TLS_DIR/agh.key"

	agh_api POST tls_configure "{\"enabled\":true,\"server_name\":\"$MOTOG8POWER_IP\",\"force_https\":false,\"port_https\":${MOTOG8POWER_DNS_DOH_PORT:-8443},\"port_dns_over_tls\":853,\"port_dns_over_quic\":853,\"certificate_path\":\"$TLS_DIR/agh.crt\",\"private_key_path\":\"$TLS_DIR/agh.key\",\"certificate_chain\":\"\",\"private_key\":\"\"}" >/dev/null ||
		die "TLS configuration failed"
	log "TLS enabled: https://$MOTOG8POWER_IP (self-signed), DoH :${MOTOG8POWER_DNS_DOH_PORT:-8443}, DoT/DoQ :853"
fi
