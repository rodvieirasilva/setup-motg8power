#!/usr/bin/env bash
# Enable SSH on the phone:
#   - key auth for the given public keys, password auth for the Termux user
#   - sshd config that works on Android (StrictModes no)
#   - start sshd at boot from Magisk service.d
#   - exempt Termux from battery optimization (doze)
#
# The SSH user is the Termux app user; `su` inside the session gives root.
# If MOTOG8POWER_SSH_PASSWORD is set in .env, the Termux password is reset to it.
#
# Usage: ./scripts/setup-ssh.sh [PUBKEY_FILE...]
# Default key: ~/.ssh/id_ed25519.pub
#
# Requires root on the phone (Magisk).

source "$(dirname "$0")/lib.sh"

connect

SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"
TERMUX_HOME=/data/data/com.termux/files/home
TERMUX_PREFIX=/data/data/com.termux/files/usr
SSHD_CONFIG_D="$TERMUX_PREFIX/etc/ssh/sshd_config.d"
TERMUX_USER="$(adb_root "stat -c %U $TERMUX_HOME" | tr -d '\r')"
[[ -n "$TERMUX_USER" ]] || die "could not detect the Termux user"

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

# --- authorized_keys -------------------------------------------------------
: > "$TMP/authorized_keys"
for key in "${PUBKEYS[@]}"; do
  cat "$key" >> "$TMP/authorized_keys"
  printf '\n' >> "$TMP/authorized_keys"
done
adb push "$TMP/authorized_keys" /data/local/tmp/authorized_keys >/dev/null
adb_root "mkdir -p $TERMUX_HOME/.ssh
  cat /data/local/tmp/authorized_keys >> $TERMUX_HOME/.ssh/authorized_keys
  sort -u -o $TERMUX_HOME/.ssh/authorized_keys $TERMUX_HOME/.ssh/authorized_keys
  chown -R $TERMUX_USER:$TERMUX_USER $TERMUX_HOME/.ssh
  chmod 700 $TERMUX_HOME/.ssh
  chmod 600 $TERMUX_HOME/.ssh/authorized_keys
  rm /data/local/tmp/authorized_keys"
log "authorized_keys updated"

# --- sshd environment script ----------------------------------------------
cat > "$TMP/start-sshd.sh" <<EOF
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
adb push "$TMP/start-sshd.sh" /data/local/tmp/start-sshd.sh >/dev/null
adb_root "mkdir -p $TERMUX_HOME/.termux
  cat /data/local/tmp/start-sshd.sh > $TERMUX_HOME/.termux/start-sshd.sh
  chown $TERMUX_USER:$TERMUX_USER $TERMUX_HOME/.termux/start-sshd.sh
  chmod 700 $TERMUX_HOME/.termux/start-sshd.sh
  rm /data/local/tmp/start-sshd.sh"
log "installed $TERMUX_HOME/.termux/start-sshd.sh"

# --- sshd config drop-in ---------------------------------------------------
cat > "$TMP/10-android.conf" <<EOF
# Android: /data and /data/data are group-writable, so sshd strict mode
# would always reject authorized_keys (installed by setup-motg8power)
StrictModes no
PasswordAuthentication yes
Port $SSH_PORT
EOF
adb push "$TMP/10-android.conf" /data/local/tmp/10-android.conf >/dev/null
adb_root "mkdir -p $SSHD_CONFIG_D
  cat /data/local/tmp/10-android.conf > $SSHD_CONFIG_D/10-android.conf
  chown $TERMUX_USER:$TERMUX_USER $SSHD_CONFIG_D/10-android.conf
  chmod 600 $SSHD_CONFIG_D/10-android.conf
  rm /data/local/tmp/10-android.conf"
log "installed $SSHD_CONFIG_D/10-android.conf (port $SSH_PORT)"

# --- start now -------------------------------------------------------------
adb_root "pkill -x sshd" || true
sleep 1
adb_dev shell "su $TERMUX_USER $TERMUX_HOME/.termux/start-sshd.sh" || true
sleep 2
adb_dev shell "pgrep -x sshd" >/dev/null || die "sshd did not start"

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -i "${PUBKEYS[0]%.pub}" -p "$SSH_PORT")
ssh "${SSH_OPTS[@]}" "$TERMUX_USER@$MOTOG8POWER_IP" 'echo ssh-ok' >/dev/null \
  || die "cannot log in over ssh - check $TERMUX_PREFIX/var/log/sshd.log"
log "sshd is running and key login works"

# --- password ---------------------------------------------------------------
if [[ -n "${MOTOG8POWER_SSH_PASSWORD:-}" ]]; then
  printf '%s\n%s\n' "$MOTOG8POWER_SSH_PASSWORD" "$MOTOG8POWER_SSH_PASSWORD" \
    | ssh -tt "${SSH_OPTS[@]}" "$TERMUX_USER@$MOTOG8POWER_IP" passwd >/dev/null 2>&1 \
    && log "Termux password set" \
    || warn "could not set the Termux password"
fi

# --- battery optimization ---------------------------------------------------
adb_dev shell "dumpsys deviceidle whitelist +com.termux" >/dev/null 2>&1 \
  && log "Termux exempted from battery optimization" \
  || warn "could not whitelist Termux from battery optimization"

# --- start at boot ----------------------------------------------------------
cat > "$TMP/98-sshd.sh" <<EOF
#!/system/bin/sh
# Start Termux sshd at boot (installed by setup-motg8power)
sleep 15
/system/xbin/su $TERMUX_USER $TERMUX_HOME/.termux/start-sshd.sh > /data/local/tmp/sshd-boot.log 2>&1
EOF
adb push "$TMP/98-sshd.sh" /data/local/tmp/98-sshd.sh >/dev/null
adb_root "cp /data/local/tmp/98-sshd.sh /data/adb/service.d/98-sshd.sh
  chmod 755 /data/adb/service.d/98-sshd.sh
  rm /data/local/tmp/98-sshd.sh"
log "installed /data/adb/service.d/98-sshd.sh - sshd starts after every boot"

log "SSH ready: ssh -p $SSH_PORT $TERMUX_USER@$MOTOG8POWER_IP  (then: su)"
