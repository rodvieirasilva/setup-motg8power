#!/usr/bin/env bash
# Check Caddy on the phone: process, ports, and the local vhosts.

source "$(dirname "$0")/../lib.sh"

connect

CADDY_DIR=/data/adb/caddy

log "process and ports"
adb_root "pgrep -x caddy >/dev/null && echo caddy:running || echo caddy:NOT-running
  ss -tln | grep -E \":(80|443) \" || true"

log "version"
adb_root "HOME=$CADDY_DIR XDG_DATA_HOME=$CADDY_DIR/data XDG_CONFIG_HOME=$CADDY_DIR/config $CADDY_DIR/caddy version"

log "local vhost check"
curl -s -o /dev/null -w 'http://dns.home.arpa  -> %{http_code}\n' --max-time 5 \
	--resolve dns.home.arpa:80:"$MOTOG8POWER_IP" http://dns.home.arpa/ || true
curl -sk -o /dev/null -w 'https://dns.home.arpa -> %{http_code}\n' --max-time 5 \
	--resolve dns.home.arpa:443:"$MOTOG8POWER_IP" https://dns.home.arpa/ || true

log "recent log"
adb_root "tail -5 $CADDY_DIR/caddy.log"
