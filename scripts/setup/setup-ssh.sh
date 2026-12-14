#!/usr/bin/env bash
# Enable SSH on the phone:
#   - root sshd on port 22, running from /data/adb - works before unlock
#   - Termux sshd on port 8022 for the Termux user - starts after unlock
#     (key auth + password auth; `su` inside gives root)
#
# If MOTOG8POWER_SSH_PASSWORD is set in .env, the Termux password is reset to it.
#
# Usage: ./scripts/setup-ssh.sh [PUBKEY_FILE...]
# Default key: ~/.ssh/id_ed25519.pub
#
# Requires root on the phone (Magisk) and the phone unlocked once.

source "$(dirname "$0")/../lib.sh"

connect

SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"
ROOT_SSH_PORT="${MOTOG8POWER_ROOT_SSH_PORT:-22}"
TERMUX_HOME=/data/data/com.termux/files/home
TERMUX_PREFIX=/data/data/com.termux/files/usr
SSHD_CONFIG_D="$TERMUX_PREFIX/etc/ssh/sshd_config.d"
ADB_SSHD=/data/adb/sshd
TERMUX_USER="$(adb_root "stat -c %U $TERMUX_HOME" | tr -d '\r')"
[[ -n "$TERMUX_USER" ]] || die "could not detect the Termux user (is the phone unlocked?)"

PUBKEYS=("$@")
if [[ ${#PUBKEYS[@]} -eq 0 ]]; then
	PUBKEYS=("$HOME/.ssh/id_ed25519.pub")
fi
for key in "${PUBKEYS[@]}"; do
	[[ -f "$key" ]] || die "public key not found: $key"
done

adb_root "test -x $TERMUX_PREFIX/bin/sshd" || die "sshd is not installed in Termux"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

KEYS_TMP="$TMP/authorized_keys"
: >"$KEYS_TMP"
for key in "${PUBKEYS[@]}"; do
	cat "$key" >>"$KEYS_TMP"
	printf '\n' >>"$KEYS_TMP"
done
adb_dev push "$KEYS_TMP" /data/local/tmp/authorized_keys >/dev/null

# ===========================================================================
# Root sshd on port 22, running from /data/adb (available before unlock)
# ===========================================================================
# OpenSSH 10 splits into sshd + sshd-session + sshd-auth, all built with
# Termux paths. Copy them and rewrite the compiled-in prefix
# /data/data/com.termux/files/usr -> /data/adb/sshd, so nothing depends on
# the encrypted storage (locked until the phone is unlocked).
adb_root "rm -rf /data/local/tmp/sshd-orig; mkdir -p /data/local/tmp/sshd-orig
  cp $TERMUX_PREFIX/bin/sshd /data/local/tmp/sshd-orig/sshd
  cp $TERMUX_PREFIX/libexec/sshd-session /data/local/tmp/sshd-orig/sshd-session
  cp $TERMUX_PREFIX/libexec/sshd-auth /data/local/tmp/sshd-orig/sshd-auth
  chmod 644 /data/local/tmp/sshd-orig/*"
require_cmd python3
adb_dev pull /data/local/tmp/sshd-orig/ "$TMP/sshd-orig/" >/dev/null
adb_root "rm -rf /data/local/tmp/sshd-orig"

require_cmd python3
python3 "$REPO_ROOT/scripts/tools/patch_termux_prefix.py" \
	"$TMP/sshd-orig/sshd" "$TMP/sshd-orig/sshd-session" "$TMP/sshd-orig/sshd-auth"

for f in sshd sshd-session sshd-auth; do
	adb_dev push "$TMP/sshd-orig/$f" "/data/local/tmp/$f" >/dev/null
done
adb_root "mkdir -p $ADB_SSHD/bin $ADB_SSHD/libexec $ADB_SSHD/lib $ADB_SSHD/etc/ssh $ADB_SSHD/var/empty
  cp /data/local/tmp/sshd $ADB_SSHD/bin/sshd
  cp /data/local/tmp/sshd-session $ADB_SSHD/libexec/sshd-session
  cp /data/local/tmp/sshd-auth $ADB_SSHD/libexec/sshd-auth
  rm /data/local/tmp/sshd /data/local/tmp/sshd-session /data/local/tmp/sshd-auth
  chmod 755 $ADB_SSHD/bin/sshd $ADB_SSHD/libexec/sshd-session $ADB_SSHD/libexec/sshd-auth
  chmod 755 $ADB_SSHD/var/empty
  ln -sf /system/bin/sh $ADB_SSHD/bin/bash
  for lib in libcrypto.so.3 libssl.so.3 libldns.so; do
    if [ ! -f $ADB_SSHD/lib/\$lib ]; then cp $TERMUX_PREFIX/lib/\$lib $ADB_SSHD/lib/; fi
  done
  chmod 644 $ADB_SSHD/lib/*
  cp $TERMUX_PREFIX/etc/ssh/moduli $ADB_SSHD/etc/ssh/moduli 2>/dev/null || true
  if [ ! -f $ADB_SSHD/etc/ssh_host_ed25519_key ]; then
    $TERMUX_PREFIX/bin/ssh-keygen -t ed25519 -f $ADB_SSHD/etc/ssh_host_ed25519_key -N \"\" -q
  fi
  cp /data/local/tmp/authorized_keys $ADB_SSHD/authorized_keys
  chmod 600 $ADB_SSHD/authorized_keys"
log "root sshd files installed in $ADB_SSHD"

cat >"$TMP/sshd_config" <<EOF
# Root sshd running from /data/adb - available before unlock
# Installed by setup-motog8power
Port $ROOT_SSH_PORT
HostKey $ADB_SSHD/etc/ssh_host_ed25519_key
AuthorizedKeysFile $ADB_SSHD/authorized_keys
PermitRootLogin yes
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
StrictModes no
PidFile $ADB_SSHD/sshd.pid
EOF
adb_dev push "$TMP/sshd_config" /data/local/tmp/sshd_config >/dev/null
adb_root "cp /data/local/tmp/sshd_config $ADB_SSHD/etc/sshd_config
  chmod 600 $ADB_SSHD/etc/sshd_config
  rm /data/local/tmp/sshd_config"

cat >"$TMP/97-root-sshd.sh" <<EOF
#!/system/bin/sh
# Root sshd from /data/adb - works before unlock (installed by setup-motog8power)
sleep 5
export LD_LIBRARY_PATH=$ADB_SSHD/lib
$ADB_SSHD/bin/sshd -f $ADB_SSHD/etc/sshd_config -E $ADB_SSHD/sshd.log
EOF
adb_dev push "$TMP/97-root-sshd.sh" /data/local/tmp/97-root-sshd.sh >/dev/null
adb_root "cp /data/local/tmp/97-root-sshd.sh /data/adb/service.d/97-root-sshd.sh
  chmod 755 /data/adb/service.d/97-root-sshd.sh
  rm /data/local/tmp/97-root-sshd.sh"

adb_root "if [ -f $ADB_SSHD/sshd.pid ]; then kill \$(cat $ADB_SSHD/sshd.pid) 2>/dev/null; fi" || true

# ===========================================================================
# Termux sshd on 8022 (after unlock)
# ===========================================================================
adb_root "mkdir -p $TERMUX_HOME/.ssh
  cat /data/local/tmp/authorized_keys >> $TERMUX_HOME/.ssh/authorized_keys
  sort -u -o $TERMUX_HOME/.ssh/authorized_keys $TERMUX_HOME/.ssh/authorized_keys
  chown -R $TERMUX_USER:$TERMUX_USER $TERMUX_HOME/.ssh
  chmod 700 $TERMUX_HOME/.ssh
  chmod 600 $TERMUX_HOME/.ssh/authorized_keys
  rm /data/local/tmp/authorized_keys"
log "Termux authorized_keys updated"

cat >"$TMP/start-sshd.sh" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
# Start the Termux sshd with a proper Termux environment.
# Runs as the Termux app user ($TERMUX_USER).

export HOME=$TERMUX_HOME
export PREFIX=$TERMUX_PREFIX
export PATH="\$PREFIX/bin:\$PATH"
export LD_LIBRARY_PATH="\$PREFIX/lib"
export TMPDIR="\$PREFIX/tmp"

mkdir -p "\$TMPDIR"
exec sshd "\$@"
EOF
adb_dev push "$TMP/start-sshd.sh" /data/local/tmp/start-sshd.sh >/dev/null
adb_root "mkdir -p $TERMUX_HOME/.termux
  cat /data/local/tmp/start-sshd.sh > $TERMUX_HOME/.termux/start-sshd.sh
  chown $TERMUX_USER:$TERMUX_USER $TERMUX_HOME/.termux/start-sshd.sh
  chmod 700 $TERMUX_HOME/.termux/start-sshd.sh
  rm /data/local/tmp/start-sshd.sh"
log "installed $TERMUX_HOME/.termux/start-sshd.sh"

cat >"$TMP/10-android.conf" <<EOF
# Android: /data and /data/data are group-writable, so sshd strict mode
# would always reject authorized_keys (installed by setup-motog8power)
StrictModes no
PasswordAuthentication yes
Port $SSH_PORT
EOF
adb_dev push "$TMP/10-android.conf" /data/local/tmp/10-android.conf >/dev/null
adb_root "mkdir -p $SSHD_CONFIG_D
  cat /data/local/tmp/10-android.conf > $SSHD_CONFIG_D/10-android.conf
  chown $TERMUX_USER:$TERMUX_USER $SSHD_CONFIG_D/10-android.conf
  chmod 600 $SSHD_CONFIG_D/10-android.conf
  rm /data/local/tmp/10-android.conf"
log "installed $SSHD_CONFIG_D/10-android.conf (port $SSH_PORT)"

adb_root "pkill -x sshd" || true
sleep 1
adb_dev shell "su $TERMUX_USER $TERMUX_HOME/.termux/start-sshd.sh" || true
sleep 2
adb_dev shell "pgrep -x sshd" >/dev/null || die "Termux sshd did not start"

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -i "${PUBKEYS[0]%.pub}" -p "$SSH_PORT")
ssh "${SSH_OPTS[@]}" "$TERMUX_USER@$MOTOG8POWER_IP" 'echo ssh-ok' >/dev/null ||
	die "cannot log in over ssh on port $SSH_PORT"
log "Termux sshd is running on port $SSH_PORT"

if [[ -n "${MOTOG8POWER_SSH_PASSWORD:-}" ]]; then
	if printf '%s\n%s\n' "$MOTOG8POWER_SSH_PASSWORD" "$MOTOG8POWER_SSH_PASSWORD" |
		ssh -tt "${SSH_OPTS[@]}" "$TERMUX_USER@$MOTOG8POWER_IP" passwd >/dev/null 2>&1; then
		log "Termux password set"
	else
		warn "could not set the Termux password"
	fi

	# the root sshd reads the hash from its own prefix after the path patch
	if adb_root "cp $TERMUX_HOME/.termux_authinfo $ADB_SSHD/.termux_authinfo
    chmod 600 $ADB_SSHD/.termux_authinfo"; then
		log "root sshd accepts the same password"
	else
		warn "could not copy the password hash for the root sshd"
	fi
fi

# --- root sshd: start last (the Termux sshd restart above kills all sshd) ---
adb_root "export LD_LIBRARY_PATH=$ADB_SSHD/lib
  $ADB_SSHD/bin/sshd -f $ADB_SSHD/etc/sshd_config -E $ADB_SSHD/sshd.log"
sleep 1
ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -i "${PUBKEYS[0]%.pub}" -p "$ROOT_SSH_PORT" root@"$MOTOG8POWER_IP" true ||
	die "root ssh login failed on port $ROOT_SSH_PORT"
log "root sshd is running on port $ROOT_SSH_PORT (key or password, works before unlock)"

if adb_dev shell "dumpsys deviceidle whitelist +com.termux" >/dev/null 2>&1; then
	log "Termux exempted from battery optimization"
else
	warn "could not whitelist Termux from battery optimization"
fi

cat >"$TMP/98-sshd.sh" <<EOF
#!/system/bin/sh
# Start Termux sshd after the user unlocks the phone (CE storage).
# Installed by setup-motog8power
while [ ! -d $TERMUX_HOME ]; do sleep 10; done
/system/xbin/su $TERMUX_USER $TERMUX_HOME/.termux/start-sshd.sh > /data/local/tmp/sshd-boot.log 2>&1
EOF
adb_dev push "$TMP/98-sshd.sh" /data/local/tmp/98-sshd.sh >/dev/null
adb_root "cp /data/local/tmp/98-sshd.sh /data/adb/service.d/98-sshd.sh
  chmod 755 /data/adb/service.d/98-sshd.sh
  rm /data/local/tmp/98-sshd.sh"
log "installed /data/adb/service.d/98-sshd.sh - Termux sshd starts after unlock"

log "SSH ready:"
log "  root:   ssh -p $ROOT_SSH_PORT root@$MOTOG8POWER_IP       (key or password)"
log "  termux: ssh -p $SSH_PORT $TERMUX_USER@$MOTOG8POWER_IP    (key or password, then: su)"
