#!/usr/bin/env bash
# Deploy waxum (WhatsApp API gateway) to the phone and keep it running at boot.
#
# - installs the cross-built binary to /data/adb/waxum
# - writes the config (.env) from this repo's .env and ~/.credentials
# - installs a Magisk boot script
# - restarts the service and checks the API port
#
# Requires: a built binary (mise run waxum-build), root on the phone.

source "$(dirname "$0")/../lib.sh"

connect

WAXUM_DIR=/data/adb/waxum
PORT="${WAXUM_PORT:-3451}"
BIN="$REPO_ROOT/.build/waxum-android/aarch64-linux-android/release/waxum"

[[ -x "$BIN" ]] || die "waxum not built - run: mise run waxum-build"
: "${WAXUM_JWT_SECRET:?missing WAXUM_JWT_SECRET in ~/.credentials}"
: "${WAXUM_SUPERADMIN_TOKEN:?missing WAXUM_SUPERADMIN_TOKEN in ~/.credentials}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

adb_dev push "$BIN" /data/local/tmp/waxum >/dev/null
VERSION_FILE="$REPO_ROOT/.build/waxum-android/VERSION"
[[ -f "$VERSION_FILE" ]] && adb_dev push "$VERSION_FILE" /data/local/tmp/waxum-version >/dev/null

cat >"$TMP/waxum.env" <<EOF
# waxum on the Moto G8 Power (managed by setup-motog8power)
PORT=$PORT
DATABASE_URL=sqlite://$WAXUM_DIR/waxum.db
WHATSAPP_STORAGE_PATH=$WAXUM_DIR/whatsapp_sessions
JWT_SECRET=$WAXUM_JWT_SECRET
SUPERADMIN_TOKEN=$WAXUM_SUPERADMIN_TOKEN
PUBLIC_BASE_URL=http://waxum.home.arpa
# Allow webhooks to target the LAN (mymessages on the NAS) - opt-in SSRF bypass
WAXUM_ALLOW_PRIVATE_WEBHOOKS=${WAXUM_ALLOW_PRIVATE_WEBHOOKS:-1}
EOF
adb_dev push "$TMP/waxum.env" /data/local/tmp/waxum.env >/dev/null

adb_root "mkdir -p $WAXUM_DIR
  cp /data/local/tmp/waxum $WAXUM_DIR/waxum
  chmod 755 $WAXUM_DIR/waxum
  cp /data/local/tmp/waxum-version $WAXUM_DIR/VERSION 2>/dev/null || true
  cp /data/local/tmp/waxum.env $WAXUM_DIR/.env
  chmod 600 $WAXUM_DIR/.env
  rm -f /data/local/tmp/waxum /data/local/tmp/waxum.env /data/local/tmp/waxum-version"
log "installed $WAXUM_DIR (binary + .env)"

cat >"$TMP/91-waxum.sh" <<EOF
#!/system/bin/sh
# Start waxum (WhatsApp API gateway) - installed by setup-motog8power
# A reboot leaves the instance lock behind with a pid from the previous boot
# (which can be reused), so a lock older than this boot is stale: drop it.
lock=$WAXUM_DIR/whatsapp_sessions/.waxum.lock
btime=\$(grep btime /proc/stat | tr -dc 0-9)
lmtime=\$(stat -c %Y \$lock 2>/dev/null || echo 0)
[ "\$lmtime" -lt "\$btime" ] && rm -f \$lock
sleep 12
cd $WAXUM_DIR
nohup $WAXUM_DIR/waxum >> $WAXUM_DIR/waxum.log 2>&1 &
EOF
adb_dev push "$TMP/91-waxum.sh" /data/local/tmp/91-waxum.sh >/dev/null
adb_root "cp /data/local/tmp/91-waxum.sh /data/adb/service.d/91-waxum.sh
  chmod 755 /data/adb/service.d/91-waxum.sh
  rm /data/local/tmp/91-waxum.sh"
log "installed /data/adb/service.d/91-waxum.sh"

adb_root "pkill -x waxum" || true
sleep 1
adb_root "cd $WAXUM_DIR; nohup $WAXUM_DIR/waxum >> $WAXUM_DIR/waxum.log 2>&1 &"
sleep 5

adb_root "ss -tln | grep \":$PORT \"" >/dev/null ||
	die "waxum is not listening on $PORT - check $WAXUM_DIR/waxum.log"
log "waxum running: http://$MOTOG8POWER_IP:$PORT  (dashboard: http://waxum.home.arpa)"
