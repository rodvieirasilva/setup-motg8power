#!/usr/bin/env bash
# Install/update Tailscale on the phone and connect it to your tailnet.
#
# - downloads the static arm64 binaries from pkgs.tailscale.com
# - installs them to /data/adb/tailscale and runs tailscaled as root
#   (full TUN networking, every port of the phone reachable on its tailnet IP)
# - installs the Magisk boot script
# - with TAILSCALE_AUTHKEY set (env or ~/.credentials), logs in
#
# Requires: root on the phone (Magisk).

source "$(dirname "$0")/../lib.sh"

connect

TS_DIR=/data/adb/tailscale
TS="$TS_DIR/tailscale --socket=$TS_DIR/tailscaled.sock"
HOSTNAME="${TAILSCALE_HOSTNAME:-motog8power}"
AUTHKEY="${TAILSCALE_AUTH_KEY:-${TAILSCALE_AUTHKEY:-}}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "finding the latest Tailscale arm64 release"
URL="https://pkgs.tailscale.com/stable/$(curl -fsSL https://pkgs.tailscale.com/stable/ | grep -oE 'tailscale_[0-9.]+_arm64\.tgz' | head -1)"
[[ "$URL" == *tgz ]] || die "could not find the arm64 release"
log "downloading $URL"
curl -fsSL -o "$TMP/ts.tgz" "$URL"
tar xzf "$TMP/ts.tgz" -C "$TMP"

adb_dev push "$TMP"/tailscale_*_arm64/tailscaled /data/local/tmp/tailscaled >/dev/null
adb_dev push "$TMP"/tailscale_*_arm64/tailscale /data/local/tmp/tailscale >/dev/null
adb_root "mkdir -p $TS_DIR
  cp /data/local/tmp/tailscale /data/local/tmp/tailscaled $TS_DIR/
  chmod 755 $TS_DIR/tailscale $TS_DIR/tailscaled
  rm /data/local/tmp/tailscale /data/local/tmp/tailscaled"

cat >"$TMP/90-tailscale.sh" <<EOF
#!/system/bin/sh
# Start tailscaled (installed by setup-motog8power)
sleep 8
ip rule show | grep -q 'pref 51' || ip rule add pref 51 from all lookup wlan0
$TS_DIR/tailscaled --tun=tailscale0 \\
  --state=$TS_DIR/tailscaled.state \\
  --socket=$TS_DIR/tailscaled.sock \\
  --port=41641 >> $TS_DIR/tailscaled.log 2>&1 &
EOF
adb_dev push "$TMP/90-tailscale.sh" /data/local/tmp/90-tailscale.sh >/dev/null
adb_root "cp /data/local/tmp/90-tailscale.sh /data/adb/service.d/90-tailscale.sh
  chmod 755 /data/adb/service.d/90-tailscale.sh
  rm /data/local/tmp/90-tailscale.sh"
log "installed $TS_DIR and /data/adb/service.d/90-tailscale.sh"

# Android keeps the default route in a per-network table; unmarked sockets
# (like tailscaled's) need an explicit rule to reach it. Idempotent.
adb_root "ip rule show | grep -q 'pref 51' || ip rule add pref 51 from all lookup wlan0" ||
	warn "could not add the routing rule"

adb_root "pkill -x tailscaled" || true
sleep 1
adb_root "$TS_DIR/tailscaled --tun=tailscale0 --state=$TS_DIR/tailscaled.state --socket=$TS_DIR/tailscaled.sock --port=41641 >> $TS_DIR/tailscaled.log 2>&1 &"
sleep 3

if [[ -n "$AUTHKEY" ]]; then
	log "connecting to the tailnet"
	# --accept-dns=false keeps our own AdGuard DNS setup intact
	if ! adb_root "$TS up --auth-key=$AUTHKEY --hostname=$HOSTNAME --accept-dns=false --ssh"; then
		warn "tailscale up failed - the auth key may be expired or single-use"
		log "log in interactively with the URL from:"
		log "  adb shell su -c \"$TS status\""
	fi
	adb_root "$TS status" | head -5
else
	log "daemon running but not logged in. Then run:"
	log "  TAILSCALE_AUTHKEY=<key> mise run tailscale"
	log "or get the login URL with:"
	log "  adb shell su -c \"$TS up --hostname=$HOSTNAME --accept-dns=false\""
fi
