#!/usr/bin/env bash
# Mail backup on the phone: recent sync status and update check.
#
# Compares:
#   - mbsync on the phone against submodules/isync (repo) and the latest
#     isync tag upstream
#   - the SASL XOAUTH2 plugin
#   - cron: is the 15-minute job scheduled, is crond running, last success
#
# With --update-check it only reports and exits 1 when a rebuild is needed.
#
# Usage: scripts/check/status-mailbackup.sh [--update-check]

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

UPDATE_CHECK=0
[[ "${1:-}" == --update-check ]] && UPDATE_CHECK=1

PHONE_BASE=/data/adb/mailbackup
LEGACY_BASE="$TERMUX_HOME/mailbackup"
REPO_ISYNC="$REPO_ROOT/submodules/isync"
SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"

connect

termux() {
	ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 \
		-i "$HOME/.ssh/id_ed25519" -p "$SSH_PORT" "$MOTOG8POWER_SSH_USER@$MOTOG8POWER_IP" "$@"
}

# Read something from the root-only mail tree (the ssh user is the Termux user).
root_read() {
	termux "su -c \"$*\""
}

installed="$(termux "$TERMUX_HOME/.local/bin/mbsync --version 2>/dev/null | head -1" || true)"
build_id="$(termux "sed -n 's/^repo=//p' $LEGACY_BASE/state/build-id 2>/dev/null" || true)"
build_source="$(termux "sed -n 's/^source=//p' $LEGACY_BASE/state/build-id 2>/dev/null" || true)"

repo_version=none
if [[ -f "$REPO_ISYNC/configure.ac" ]]; then
	repo_version="$(git -C "$REPO_ISYNC" describe --tags --always 2>/dev/null || echo unknown)"
fi

latest="$(git ls-remote --tags --refs https://git.code.sf.net/p/isync/isync 2>/dev/null |
	sed -n 's#.*refs/tags/##p' | sort -V | tail -1 || true)"
latest="${latest:-unknown}"

xoauth2="$(termux "ls $TERMUX_PREFIX/lib/sasl2/libxoauth2.so 2>/dev/null" || true)"

log "mbsync on the phone: ${installed:-missing}${build_id:+ (repo $build_id${build_source:+, source $build_source})}"
log "  repo submodule:     $repo_version"
log "  upstream release:   $latest"
log "  XOAUTH2 plugin:     ${xoauth2:+installed}${xoauth2:-missing}"

if [[ "$UPDATE_CHECK" -eq 1 ]]; then
	need=0
	if [[ -n "$repo_version" && "$repo_version" != none && "$build_id" != "$repo_version" ]]; then
		log "  -> repo/isync changed ($build_id -> $repo_version): rebuild"
		need=1
	fi
	# The fork is what the phone is built from; upstream is what feeds the fork.
	fork_url="$(git config -f "$REPO_ROOT/.gitmodules" submodule.submodules/isync.url)"
	fork_head="$(git ls-remote "$fork_url" android 2>/dev/null | cut -f1 || true)"
	local_head="$(git -C "$REPO_ISYNC" rev-parse HEAD 2>/dev/null || true)"
	if [[ -n "$fork_head" && "$fork_head" != "$local_head" ]]; then
		log "  -> fork android branch moved ($fork_head): git submodule update --remote submodules/isync"
		need=1
	fi
	latest_num="${latest#v}"
	repo_num="$(sed 's/^v//;s/-.*//' <<<"$repo_version")"
	if [[ "$latest" != unknown && "$latest_num" != "$repo_num" ]]; then
		log "  -> upstream isync $latest is newer than the submodule ($repo_num): rebase the fork"
	fi
	exit "$need"
fi

log "cron:"
termux "pgrep -x crond >/dev/null && echo '  crond running' || echo '  crond NOT running'"
termux "echo \"  run-mail-sync entries: \$(crontab -l 2>/dev/null | grep -c run-mail-sync.sh)\""
termux "test -f /data/adb/service.d/90-mail-cron.sh 2>/dev/null || su -c 'test -f /data/adb/service.d/90-mail-cron.sh' 2>/dev/null &&
	echo '  boot script installed' || echo '  boot script MISSING'"

log "last status:"
root_read "head -n 2 $PHONE_BASE/state/status 2>/dev/null | sed 's/^/  /'" || true
last_success="$(root_read "cat $PHONE_BASE/state/last-success 2>/dev/null" || true)"
if [[ -n "$last_success" ]]; then
	log "  last success: $(date -d "@$last_success" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$last_success")"
fi
log "last log lines:"
root_read "tail -n 5 $PHONE_BASE/state/mail-sync.log 2>/dev/null | sed 's/^/  /'" || true
log "archive:"
messages="$(root_read "find $PHONE_BASE/Maildir -type f | grep -c /cur/" || true)"
size="$(root_read "du -sh $PHONE_BASE/Maildir" 2>/dev/null | cut -f1 || true)"
log "  messages: ${messages:-?}"
log "  size: ${size:-?}"
