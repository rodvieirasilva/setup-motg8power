#!/usr/bin/env bash
# Install or update AdGuard Home on the phone and keep it running at boot.
#
# - downloads the latest linux-arm64 release
# - installs it to /data/adb/adguardhome
# - first run: configures web UI + DNS ports and admin credentials from .env
# - installs the Magisk boot script
#
# Existing configuration and data are kept.

source "$(dirname "$0")/../lib.sh"

connect
require_cmd gh
require_cmd curl
: "${DNS_UI_PASSWORD:?set MOTOG8POWER_DNS_UI_PASSWORD in .env}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "downloading latest AdGuard Home (linux arm64)"
gh release download --repo AdguardTeam/AdGuardHome \
	--pattern AdGuardHome_linux_arm64.tar.gz --dir "$TMP" --clobber
tar xzf "$TMP/AdGuardHome_linux_arm64.tar.gz" -C "$TMP"

adb_dev push "$TMP/AdGuardHome/AdGuardHome" /data/local/tmp/AdGuardHome >/dev/null
adb_root "mkdir -p $AGH_DIR
  cp /data/local/tmp/AdGuardHome $AGH_DIR/AdGuardHome
  chmod 755 $AGH_DIR/AdGuardHome
  rm /data/local/tmp/AdGuardHome"

# Boot script (runs as root from Magisk, before/after unlock does not matter).
cat >"$TMP/96-adguardhome.sh" <<EOF
#!/system/bin/sh
# Start AdGuard Home (installed by setup-motog8power)
sleep 10
cd $AGH_DIR
export SSL_CERT_DIR=/system/etc/security/cacerts
nohup $AGH_DIR/AdGuardHome -w $AGH_DIR -c $AGH_DIR/AdGuardHome.yaml --no-check-update >> $AGH_DIR/agh.log 2>&1 &
EOF
adb_dev push "$TMP/96-adguardhome.sh" /data/local/tmp/96-adguardhome.sh >/dev/null
adb_root "cp /data/local/tmp/96-adguardhome.sh /data/adb/service.d/96-adguardhome.sh
  chmod 755 /data/adb/service.d/96-adguardhome.sh
  rm /data/local/tmp/96-adguardhome.sh"

if adb_root "test -f $AGH_DIR/AdGuardHome.yaml"; then
	agh_restart
else
	log "first run: starting the setup wizard"
	adb_root "cd $AGH_DIR; export SSL_CERT_DIR=/system/etc/security/cacerts; nohup $AGH_DIR/AdGuardHome -w $AGH_DIR -c $AGH_DIR/AdGuardHome.yaml --no-check-update >> $AGH_DIR/agh.log 2>&1 &"
	for _ in $(seq 1 10); do
		curl -sf "$AGH_URL/control/install/get_addresses" >/dev/null 2>&1 && break
		sleep 2
	done

	log "configuring ports ($DNS_PORT dns, $DNS_UI_PORT web) and admin user"
	curl -sf -X POST -H 'Content-Type: application/json' \
		-d "{\"web\":{\"ip\":\"0.0.0.0\",\"port\":$DNS_UI_PORT},\"dns\":{\"ip\":\"0.0.0.0\",\"port\":$DNS_PORT},\"username\":\"$DNS_UI_USER\",\"password\":\"$DNS_UI_PASSWORD\"}" \
		"$AGH_URL/control/install/configure" >/dev/null || die "setup wizard configuration failed"
	sleep 3
fi

agh_api GET status >/dev/null || die "AdGuard Home is not answering on $AGH_URL"
log "AdGuard Home $(agh_version) running"
log "web UI: $AGH_URL (user: $DNS_UI_USER)"
