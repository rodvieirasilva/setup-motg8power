#!/data/data/com.termux/files/usr/bin/bash
# Mail backup on the phone: mbsync every account in mailbackup/accounts.json,
# then report failure (expired token, network, stale backup) to WhatsApp via
# waxum.
#
# Installed by setup-motog8power as /data/adb/mailbackup/bin/mail-sync.sh and
# run from cron every 15 minutes. The archive lives in root-only
# /data/adb/mailbackup so UBack (a root backup app) can back it up, so this
# script runs as root - Termux cron starts it through su.
#
# Files (all under /data/adb/mailbackup, deployed by
# scripts/setup/install-mailbackup.sh):
#   accounts.json          OAuth accounts (refresh tokens) - never committed
#   .mbsyncrc              generated from the accounts
#   Maildir/<account>/     the archive
#   bin/xoauth.py          access-token helper used by mbsync
#   state/                 last run status, lock, log, last success/alert
#
# Environment: MAILBACKUP_BASE (default ~/mailbackup),
# MAIL_ALERT_COOLDOWN (default 6h), MAIL_STALE_AFTER (default 6h),
# MAIL_SYNC_TIMEOUT (default 50m, split evenly across accounts - cron runs
# every 15m and flock skips the overlapping runs). A pass that hits the
# per-account timeout is reported as "partial", not as a failure: the next run
# continues it.

set -u
set -o pipefail

BASE="${MAILBACKUP_BASE:-$HOME/mailbackup}"
export MAILBACKUP_BASE="$BASE"
STATE="$BASE/state"
LOG="$STATE/mail-sync.log"
STATUS="$STATE/status"
LOCK="$STATE/mail-sync.lock"
ACCOUNTS="$BASE/accounts.json"
# On the phone mbsync is a Termux binary; in the tests it is a stub in PATH.
# MBSYNC_BIN (set by run-mail-sync.sh) pins the SASL/XOAUTH2 build - the
# Termux package in $PREFIX/bin cannot do XOAUTH2 and must never be picked.
MBSYNC="${MBSYNC_BIN:-$(command -v mbsync || echo "$HOME/.local/bin/mbsync")}"
XOAUTH="$BASE/bin/xoauth.py"
TIMEOUT="${MAIL_SYNC_TIMEOUT:-50m}"
COOLDOWN="${MAIL_ALERT_COOLDOWN:-21600}"
STALE_AFTER="${MAIL_STALE_AFTER:-21600}"

mkdir -p "$STATE"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }

# keep the log bounded (2 x 2500 lines)
if [ -f "$LOG" ] && [ "$(wc -l <"$LOG")" -gt 5000 ]; then
	tail -n 2500 "$LOG" >"$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi

# Alert at most once per cooldown window. Returns 0 when an alert was sent.
alert() {
	local msg="$1" now last
	now="$(date +%s)"
	last="$(cat "$STATE/last-alert" 2>/dev/null || echo 0)"
	if [ $((now - last)) -lt "$COOLDOWN" ]; then
		log "alert suppressed (sent $(((now - last) / 60))m ago)"
		return 1
	fi
	if "$BASE/bin/alert-send.sh" "$msg" >>"$LOG" 2>&1; then
		echo "$now" >"$STATE/last-alert"
		return 0
	fi
	warn "could not send the WhatsApp alert"
	return 1
}

if [ ! -f "$ACCOUNTS" ]; then
	log "no $ACCOUNTS - run scripts/tools/extract-mail-tokens.sh on the host and redeploy"
	exit 2
fi
[ -x "$MBSYNC" ] || {
	log "mbsync missing at $MBSYNC - run: mise run mbsync-install"
	exit 2
}

# mbsync processes channels in config order, so one huge account inside a
# single -a run would starve the rest. Split the budget over the accounts and
# run each one separately - every account progresses on every run.
duration_secs() {
	case "$1" in
	*h) echo $((${1%h} * 3600)) ;;
	*m) echo $((${1%m} * 60)) ;;
	*s) echo "${1%s}" ;;
	*) echo "$1" ;;
	esac
}
ACCOUNT_LIST="$(python -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))))' "$ACCOUNTS" 2>/dev/null || true)"
account_count="$(printf '%s\n' "$ACCOUNT_LIST" | grep -c . || true)"
[ "$account_count" -gt 0 ] || account_count=1
PER_ACCOUNT=$(($(duration_secs "$TIMEOUT") / account_count))
[ "$PER_ACCOUNT" -ge 1 ] || PER_ACCOUNT=1

# Never let two syncs overlap: a run that hits the lock just skips.
exec 9>"$LOCK"
if ! flock -n 9; then
	# The holder may be an orphaned mbsync from a killed run (the supervisor
	# died but the child kept the lock). Recover only when no mail-sync.sh
	# other than this one is alive, by killing every process that still has
	# the lock open - that includes stray children, not just mbsync itself.
	others="$(pgrep -f "$BASE/bin/mail-sync\.sh" | grep -vx "$$" || true)"
	if [ -z "$others" ]; then
		for _ in 1 2 3 4 5; do
			holders="$(fuser "$LOCK" 2>/dev/null | tr -s ' ' '\n' | grep -E '^[0-9]+$' | grep -vx "$$" || true)"
			[ -n "$holders" ] || break
			# shellcheck disable=SC2086
			kill -TERM $holders 2>/dev/null || true
			sleep 1
		done
		holders="$(fuser "$LOCK" 2>/dev/null | tr -s ' ' '\n' | grep -E '^[0-9]+$' | grep -vx "$$" || true)"
		if [ -n "$holders" ]; then
			# shellcheck disable=SC2086
			kill -KILL $holders 2>/dev/null || true
			sleep 1
		fi
	fi
	if ! flock -n 9; then
		log "previous sync still running - skipping this run"
		exit 0
	fi
	log "recovered the lock from an orphaned sync"
fi

# Publish that a sync is in progress, with its start time. phone-status shows
# it on the dashboard as mail.running_text / mail.running_since_text, and the
# file is removed when this run ends (any exit path).
printf '%s %s\n' "$(date +%s)" "$(date '+%Y-%m-%d %H:%M:%S')" >"$STATE/running-since"
trap 'rm -f "$STATE/running-since"' EXIT

# --- sync -------------------------------------------------------------------
# Previous success time - read before this run can overwrite it.
prev_success="$(cat "$STATE/last-success" 2>/dev/null || echo 0)"
failed=""
timed_out=""

run_mbsync() {
	local acc rc=0 r
	: >"$STATE/mbsync.out"
	for acc in $ACCOUNT_LIST; do
		timeout -k 60 "$PER_ACCOUNT" "$MBSYNC" -c "$BASE/.mbsyncrc" "$acc" >>"$STATE/mbsync.out" 2>&1
		r=$?
		[ "$r" -eq 0 ] || rc=$r
	done
	return "$rc"
}

run_mbsync
rc=$?
if [ "$rc" -ne 0 ] && grep -q 'malformed journal' "$STATE/mbsync.out"; then
	# A killed run leaves a corrupt journal. It only records the in-flight
	# transaction, so dropping it is safe - mbsync then rescans the mailbox.
	log "malformed mbsync journal - removing it and retrying"
	find "$BASE/Maildir" -name '.mbsyncstate.journal' -exec rm -f {} + 2>/dev/null
	find "$BASE/Maildir" -name '.mbsyncstate.new' -exec rm -f {} + 2>/dev/null
	run_mbsync
	rc=$?
fi
tail -n 20 "$STATE/mbsync.out" >>"$LOG"

if [ "$rc" -ne 0 ]; then
	if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
		timed_out="${PER_ACCOUNT}s per account"
	else
		failed="$(grep -E 'Error|error|failed|invalid_grant|expired' "$STATE/mbsync.out" | head -n 3 | tr '\n' ' ')"
		[ -n "$failed" ] || failed="mbsync exit $rc"
	fi
fi

# --- token check ------------------------------------------------------------
# Check every account even when mbsync only reported one failure, so the alert
# names all the dead logins.
token_errors=""
while IFS= read -r user; do
	[ -n "$user" ] || continue
	if ! err="$(XOAUTH_ACCOUNTS="$ACCOUNTS" "$XOAUTH" access "$user" 2>&1 >/dev/null)"; then
		token_errors="$token_errors$user: $(printf '%s' "$err" | tail -n 1 | cut -c1-100) "
	fi
done < <(python -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))))' "$ACCOUNTS" 2>/dev/null)

now="$(date +%s)"

if [ -n "$failed" ] || [ -n "$token_errors" ]; then
	msg="mail backup FAILED on motog8power"
	[ -n "$failed" ] && msg="$msg - sync: ${failed:0:280}"
	[ -n "$token_errors" ] && msg="$msg - tokens: ${token_errors:0:380}"
	if [ -n "$token_errors" ]; then
		msg="$msg - fix: log in again in Thunderbird, run 'mise run mail-tokens' + 'mise run mailbackup-install'"
	else
		msg="$msg - fix: check ~/mailbackup/state/mail-sync.log"
	fi
	log "$msg"
	printf 'failed %s\n%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$msg" >"$STATUS"
	alert "$msg" || true
	exit 1
fi

# A timeout only means the per-account slice was not enough for this pass - the
# next run continues where this one stopped. Report it as partial, not failed.
if [ -n "$timed_out" ]; then
	printf 'partial %s\nsync timed out (%s) - it continues on the next run\n' \
		"$(date '+%Y-%m-%d %H:%M:%S')" "$timed_out" >"$STATUS"
	log "sync partial - timed out after $timed_out, continues on the next run"
	exit 0
fi

count="$(find "$BASE/Maildir" -type f -path '*/cur/*' 2>/dev/null | wc -l)"
printf 'ok %s messages=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$count" >"$STATUS"
log "sync ok - $count archived messages"

# --- staleness watchdog -----------------------------------------------------
# Runs after a successful sync: if the previous success is older than
# STALE_AFTER, the backup had silently stopped (cron dead, phone off) - the
# exact case a failure alert never catches.
if [ "$prev_success" -gt 0 ] && [ $((now - prev_success)) -gt "$STALE_AFTER" ]; then
	alert "mail backup on motog8power was stale for $(((now - prev_success) / 3600))h (last success $(date -d "@$prev_success" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$prev_success")) - check cron/mbsync" || true
fi
date +%s >"$STATE/last-success"
