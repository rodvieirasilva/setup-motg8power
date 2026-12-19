#!/usr/bin/env bash
# Install or update Caddy on the phone and keep it running at boot.
#
# - downloads the latest linux-arm64 release
# - installs it to /data/adb/caddy
# - deploys caddy/Caddyfile from this repo
# - validates the config and restarts it (through process-compose when running)
#
# Requires: gh (host), root on the phone.

source "$(dirname "$0")/../lib.sh"

connect
require_cmd gh

CADDY_DIR=/data/adb/caddy
CADDYFILE="$REPO_ROOT/caddy/Caddyfile"
[[ -f "$CADDYFILE" ]] || die "missing $CADDYFILE"

CONFIG_ONLY=0
for arg in "$@"; do
	case "$arg" in
	--config-only) CONFIG_ONLY=1 ;;
	-h | --help)
		sed -n '2,10p' "$0"; exit 0
		;;
	*) die "unknown option: $arg" ;;
	esac
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ "$CONFIG_ONLY" -eq 0 ]]; then
	log "downloading latest Caddy (linux arm64)"
	gh release download --repo caddyserver/caddy \
		--pattern 'caddy_*_linux_arm64.tar.gz' --dir "$TMP" --clobber
	tar xzf "$TMP"/caddy_*_linux_arm64.tar.gz -C "$TMP"

	adb_dev push "$TMP/caddy" /data/local/tmp/caddy >/dev/null
	adb_root "mkdir -p $CADDY_DIR
    cp /data/local/tmp/caddy $CADDY_DIR/caddy
    chmod 755 $CADDY_DIR/caddy
    rm /data/local/tmp/caddy"
fi

adb_dev push "$CADDYFILE" /data/local/tmp/Caddyfile >/dev/null
adb_root "mkdir -p $CADDY_DIR
  cp /data/local/tmp/Caddyfile $CADDY_DIR/Caddyfile
  rm /data/local/tmp/Caddyfile"

# process-compose owns Caddy while it is running; the Magisk boot script is
# only for a phone without process-compose (nothing else would start it).
if pc_running; then
	remove_boot_scripts 95-caddy.sh
else
	install_boot_script 95-caddy.sh <<EOF
#!/system/bin/sh
# Start Caddy (installed by setup-motog8power)
sleep 12
export HOME=$CADDY_DIR
export XDG_DATA_HOME=$CADDY_DIR/data
export XDG_CONFIG_HOME=$CADDY_DIR/config
cd $CADDY_DIR
nohup $CADDY_DIR/caddy run --config $CADDY_DIR/Caddyfile --adapter caddyfile >> $CADDY_DIR/caddy.log 2>&1 &
EOF
fi

log "validating Caddyfile"
adb_root "export HOME=$CADDY_DIR XDG_DATA_HOME=$CADDY_DIR/data XDG_CONFIG_HOME=$CADDY_DIR/config
  $CADDY_DIR/caddy validate --config $CADDY_DIR/Caddyfile --adapter caddyfile" ||
	die "Caddyfile is invalid"

log "restarting Caddy"
if pc_running; then
	pc_restart caddy
else
	adb_root "pkill -x caddy" || true
	sleep 1
	adb_root "export HOME=$CADDY_DIR XDG_DATA_HOME=$CADDY_DIR/data XDG_CONFIG_HOME=$CADDY_DIR/config
  cd $CADDY_DIR
  nohup $CADDY_DIR/caddy run --config $CADDY_DIR/Caddyfile --adapter caddyfile >> $CADDY_DIR/caddy.log 2>&1 &"
fi
sleep 4

adb_dev shell "pgrep -x caddy" >/dev/null || die "Caddy did not start - check $CADDY_DIR/caddy.log"
log "Caddy running: dns.home.arpa -> AdGuard UI on :80 and :443"
log "root CA: $CADDY_DIR/data/caddy/pki/authorities/local/root.crt"
