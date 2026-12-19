#!/usr/bin/env bash
# Check AdGuard Home on the phone: process, ports, version, rewrites.

source "$(dirname "$0")/../lib.sh"

connect

log "process and ports"
adb_root "pgrep -x AdGuardHome >/dev/null && echo AdGuardHome:running || echo AdGuardHome:NOT-running
  ss -tln | grep -E \":(53|$DNS_UI_PORT) \" || true"

log "API status"
agh_api GET status | grep -oE '"(version|running|protection_enabled|dns_port|http_port)":[^,}]*' | tr ',' '\n'

log "rewrites"
agh_api GET rewrite/list | grep -oE '"domain":"[^"]*","answer":"[^"]*"' | sed 's/"domain":"//; s/","answer":"/ -> /; s/"$//'

log "recent log"
adb_root "tail -5 $AGH_DIR/agh.log"
