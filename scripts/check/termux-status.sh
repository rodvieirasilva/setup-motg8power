#!/usr/bin/env bash
# Check Termux on the phone: installed packages, boot startup, and sshd.

source "$(dirname "$0")/../lib.sh"

connect

TERMUX_HOME=/data/data/com.termux/files/home
TERMUX_PREFIX=/data/data/com.termux/files/usr

log "Termux packages"
adb_dev shell "pm list packages | grep -i termux" | tr -d '\r'

log "Termux:Boot startup scripts ($TERMUX_HOME/.termux/boot)"
adb_root "ls -la $TERMUX_HOME/.termux/boot/ 2>/dev/null || echo none"

log "sshd listening?"
adb_dev shell "ss -tln 2>/dev/null | grep -E ':8022|:22 ' || echo 'nothing listening on 8022/22'"

log "sshd process?"
adb_dev shell "pgrep -x sshd || echo 'sshd not running'"

log "openssh installed?"
adb_root "test -x $TERMUX_PREFIX/bin/sshd && echo yes || echo no"

log "sshd config (port / auth)"
adb_root "grep -hE \"^[[:space:]]*(Port|PasswordAuthentication|PermitRootLogin)\" $TERMUX_PREFIX/etc/ssh/sshd_config $TERMUX_PREFIX/etc/ssh/sshd_config.d/*.conf 2>/dev/null || echo none"

log "boot scripts in Magisk service.d"
adb_root "ls -la /data/adb/service.d/"
