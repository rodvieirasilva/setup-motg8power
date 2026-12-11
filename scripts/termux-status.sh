#!/usr/bin/env bash
# Check Termux on the phone: installed packages, boot startup, and sshd.

source "$(dirname "$0")/lib.sh"

connect

TERMUX_HOME=/data/data/com.termux/files/home

log "Termux packages"
adb_dev shell "pm list packages | grep -i termux" | tr -d '\r'

log "Termux:Boot startup scripts ($TERMUX_HOME/.termux/boot)"
adb_root "ls -la $TERMUX_HOME/.termux/boot/ 2>/dev/null || echo '(none)'"

log "sshd listening?"
adb_dev shell "ss -tln 2>/dev/null | grep -E ':8022|:22 ' || echo 'nothing listening on 8022/22'"

log "sshd process?"
adb_dev shell "pgrep -l -f sshd || echo 'sshd not running'"

log "openssh installed?"
adb_root "test -x /data/data/com.termux/files/usr/bin/sshd && echo yes || echo no"

log "sshd config (port / auth)"
adb_root "grep -E '^[[:space:]]*(Port|PasswordAuthentication|PermitRootLogin)' /data/data/com.termux/files/usr/etc/ssh/sshd_config 2>/dev/null || echo '(no config found)'"
