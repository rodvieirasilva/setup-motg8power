#!/usr/bin/env bash
# Test the phone's DNS server:
#   - plain DNS on port 53: resolves a public name through the upstreams
#   - plain DNS on port 53: resolves a local rewrite
#   - DNS-over-HTTPS on port 443 (self-signed cert)
# Exits non-zero if something fails.

source "$(dirname "$0")/../lib.sh"

require_cmd python3

log "plain DNS (port $DNS_PORT)"
python3 "$REPO_ROOT/scripts/tools/dns_query.py" \
	--server "$MOTOG8POWER_IP" --port "$DNS_PORT" \
	--resolve example.com \
	--expect-ip dns.local "$MOTOG8POWER_IP"

log "DNS-over-HTTPS (port ${MOTOG8POWER_DNS_DOH_PORT:-8443})"
python3 "$REPO_ROOT/scripts/tools/dns_query.py" \
	--server "$MOTOG8POWER_IP" --port "${MOTOG8POWER_DNS_DOH_PORT:-8443}" --doh \
	--resolve example.com
