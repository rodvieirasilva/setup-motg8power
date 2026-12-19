#!/usr/bin/env bash
# Install the on-phone updater: ~/bin/update-all.sh plus `ua` / `updateall`
# aliases in ~/.bashrc.
#
# Usage: ./scripts/install/install-updater.sh

source "$(dirname "$0")/../lib.sh"

connect

TERMUX_USER="$(adb_root "stat -c %U $TERMUX_HOME" | tr -d '\r')"
[[ -n "$TERMUX_USER" ]] || die "could not detect the Termux user"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/bashrc-block" <<'EOF'
# >>> setup-motog8power aliases >>>
# Update everything on this phone: Termux packages, AdGuard Home, Caddy
alias ua='$HOME/bin/update-all.sh'
alias updateall='$HOME/bin/update-all.sh'
# <<< setup-motog8power aliases <<<
EOF

adb_dev push "$REPO_ROOT/scripts/phone/update-all.sh" /data/local/tmp/update-all.sh >/dev/null
adb_dev push "$TMP/bashrc-block" /data/local/tmp/bashrc-block >/dev/null
adb_root "mkdir -p $TERMUX_HOME/bin
  cp /data/local/tmp/update-all.sh $TERMUX_HOME/bin/update-all.sh
  chown $TERMUX_USER:$TERMUX_USER $TERMUX_HOME/bin $TERMUX_HOME/bin/update-all.sh
  chmod 755 $TERMUX_HOME/bin/update-all.sh
  touch $TERMUX_HOME/.bashrc
  sed -i \"/# >>> setup-motog8power aliases >>>/,/# <<< setup-motog8power aliases <<</d\" $TERMUX_HOME/.bashrc
  cat /data/local/tmp/bashrc-block >> $TERMUX_HOME/.bashrc
  chown $TERMUX_USER:$TERMUX_USER $TERMUX_HOME/.bashrc
  rm -f $TERMUX_PREFIX/bin/ua $TERMUX_PREFIX/bin/updateall
  rm /data/local/tmp/update-all.sh /data/local/tmp/bashrc-block"

log "installed $TERMUX_HOME/bin/update-all.sh"
log "aliases ua / updateall added to $TERMUX_HOME/.bashrc"
log "open a new Termux shell (or: source ~/.bashrc), then run: ua"
