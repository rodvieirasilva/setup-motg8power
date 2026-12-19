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
# scripts/install/install-mailbackup.sh):
#   accounts.json          OAuth accounts (refresh tokens) - never committed
#   .mbsyncrc              generated from the accounts
#   Maildir/<account>/     the archive
#   bin/xoauth.py          access-token helper used by mbsync
#   state/                 last run status, lock, log, last success/alert
#
# Environment: MAILBACKUP_BASE (default ~/mailbackup),
# MAIL_ALERT_COOLDOWN (default 6h), MAIL_STALE_AFTER (default 6h),
# MAIL_SYNC_TIMEOUT (default 50m, split evenly across accounts - cron runs
# every 15m and flock skips the overlapping runs), MAIL_BATCH (default 2,
# accounts synced at the same time). A pass that hits the per-account timeout
# is reported as "partial", not as a failure: the next run continues it.
#
# Exit: 0 = everything synced, 1 = a failure (alerted), 3 = partial (a timeout
# or a transient network drop - the next cron run continues it). Cron passes
# MAIL_RUN_ONCE=1 so a tick never re-runs the whole pass after a partial one;
# a manual run keeps retrying so it catches up in one go.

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
# Minimum free space (MiB) required on the Maildir filesystem before syncing.
# Set to 0 to disable.
MIN_FREE_MB="${MAIL_MIN_FREE_MB:-2048}"
# Accounts in flight at once. Each account is its own IMAP connection, so
# they are independent; 8 cores and ~2-4 GB of RAM on the phone leave room
# for a handful of mbsync processes.
BATCH="${MAIL_BATCH:-2}"
RUN_ONCE="${MAIL_RUN_ONCE:-0}"
# A manual run retries a partial pass in the same run, up to this many times.
MAX_RETRIES="${MAIL_MAX_RETRIES:-3}"
# A timeout or a dropped connection is not a dead token: the next run
# continues where this one stopped.
TRANSIENT_RE='timeout|timed out|Broken pipe|reset by peer|unexpected BYE|Connection is closed|Secure connection'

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
# Cap each mbsync invocation below the ~60m OAuth2 access-token TTL so a long
# run reconnects with a fresh token instead of getting kicked with
# AccessTokenExpired mid-sync.
MAX_PER_ACCOUNT="$(duration_secs "${MAIL_MAX_PER_ACCOUNT:-40m}")"
[ "$PER_ACCOUNT" -le "$MAX_PER_ACCOUNT" ] || PER_ACCOUNT="$MAX_PER_ACCOUNT"

# Never let two syncs overlap: a run that hits the lock just skips.
exec 9>"$LOCK"
if ! flock -n 9; then
	# The holder may be an orphaned mbsync from a killed run (the supervisor
	# died but the child kept the lock), or the daily dedupe, which waits for
	# the same lock and must never be killed.
	if pgrep -f "$BASE/bin/mail-dedupe\.sh" >/dev/null; then
		log "the mail dedupe holds the lock - skipping this run"
		exit 0
	fi
	# Recover only when no mail-sync.sh other than this one is alive, by
	# killing every process that still has the lock open - that includes
	# stray children, not just mbsync itself.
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

# --- disk headroom guard ----------------------------------------------------
# Refuse to sync when free space is critically low so mbsync never fills /data
# to 100% and takes down Android/Termux.
if [ "$MIN_FREE_MB" -gt 0 ]; then
	free_mb="$(df -Pm "$BASE" 2>/dev/null | awk 'NR==2 {print $4}')"
	if [ -n "$free_mb" ] && [ "$free_mb" -lt "$MIN_FREE_MB" ]; then
		msg="PAUSED (motog8power) - low disk space (${free_mb} MiB free < ${MIN_FREE_MB} MiB required) - run mail-dedupe.sh or free space"
		log "$msg"
		printf 'failed %s\n%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$msg" >"$STATUS"
		alert "$msg" || true
		exit 1
	fi
fi

# --- sync -------------------------------------------------------------------
# Previous success time - read before this run can overwrite it.
prev_success="$(cat "$STATE/last-success" 2>/dev/null || echo 0)"
failed=""
timed_out=""

# One mbsync run per account, BATCH accounts at a time. Each writes its own
# output file so the logs of parallel accounts never interleave.
run_batch() {
	local acc
	: >"$STATE/mbsync.out"
	rm -f "$STATE"/mbsync.out.* "$STATE"/mbsync.rc.*
	for acc in $ACCOUNT_LIST; do
		# Keep at most BATCH mbsync processes in flight (bash's wait -n waits
		# for any one of the background jobs to finish).
		while [ "$(jobs -rp | wc -l)" -ge "$BATCH" ]; do
			wait -n
		done
		(
			timeout -k 60 "$PER_ACCOUNT" "$MBSYNC" -c "$BASE/.mbsyncrc" "$acc" \
				>"$STATE/mbsync.out.$acc" 2>&1
			echo "$?" >"$STATE/mbsync.rc.$acc"
		) &
	done
	wait
}

run_once() {
	local acc out repaired entry jpath jline total_lines
	rm -f "$STATE"/mbsync.rc.*
	run_batch
	if ! grep -q 'malformed journal' "$STATE"/mbsync.out.* 2>/dev/null; then
		return 0
	fi
	# A killed run can leave a truncated last line in .mbsyncstate.journal.
	# Never delete the whole journal: before a mailbox completes its first full
	# sync, the journal holds all recorded UIDs, so deleting it forces mbsync
	# to re-download the entire mailbox. Instead, trim only a truncated trailing
	# line at EOF and retry.
	log "malformed mbsync journal - trimming truncated tail and retrying"
	while IFS= read -r out; do
		[ -f "$out" ] || continue
		acc="${out##*/mbsync.out.}"
		repaired=0
		while IFS= read -r entry; do
			jpath="${entry%:*}"
			jline="${entry##*:}"
			[ -f "$jpath" ] || continue
			case "$jline" in '' | *[!0-9]*) continue ;; esac
			total_lines="$(wc -l <"$jpath" | tr -d ' ')"
			# wc -l counts newlines; an unterminated trailing line is at total_lines + 1.
			if [ "$jline" -ge "$total_lines" ] && [ "$jline" -gt 1 ]; then
				head -n $((jline - 1)) "$jpath" >"$jpath.fixed" && mv "$jpath.fixed" "$jpath"
				log "trimmed truncated tail line $jline of $jpath"
				repaired=1
			else
				log "journal error at $jpath:$jline (of $total_lines lines) - not deleting; manual check needed"
			fi
		done < <(sed -n 's/.*malformed journal entry at //p' "$out")
		if [ "$repaired" -eq 1 ]; then
			timeout -k 60 "$PER_ACCOUNT" "$MBSYNC" -c "$BASE/.mbsyncrc" "$acc" >"$STATE/mbsync.out.$acc" 2>&1
			echo "$?" >"$STATE/mbsync.rc.$acc"
		fi
	done < <(grep -l 'malformed journal' "$STATE"/mbsync.out.* 2>/dev/null)
	return 0
}

rc_total=0
attempt=0
while :; do
	attempt=$((attempt + 1))
	run_once
	rc_total=0
	timed_out=""
	partial=0
	for acc in $ACCOUNT_LIST; do
		r="$(cat "$STATE/mbsync.rc.$acc" 2>/dev/null || echo 1)"
		if [ "$r" -eq 124 ] || [ "$r" -eq 137 ]; then
			timed_out="${PER_ACCOUNT}s per account"
			partial=1
		elif [ "$r" -ne 0 ]; then
			if grep -Eq "$TRANSIENT_RE" "$STATE/mbsync.out.$acc" 2>/dev/null; then
				partial=1
			else
				rc_total=1
			fi
		fi
	done
	[ "$RUN_ONCE" = 1 ] && break
	[ "$partial" = 1 ] || break
	# Retry in this same run until every account is clean (a manual run) - but
	# bounded: after MAX_RETRIES the pass is reported as partial.
	[ "$attempt" -ge "$MAX_RETRIES" ] && break
	log "retrying the accounts that timed out or dropped (attempt $((attempt + 1))/$MAX_RETRIES)"
done
for f in "$STATE"/mbsync.out.*; do [ -f "$f" ] && tail -n 20 "$f" >>"$LOG"; done

if [ "$rc_total" -ne 0 ]; then
	failed="$(grep -hE 'Error|error|failed|invalid_grant|expired' "$STATE"/mbsync.out.* 2>/dev/null | head -n 3 | tr '\n' ' ')"
	[ -n "$failed" ] || failed="mbsync exit $rc_total"
fi
rm -f "$STATE"/mbsync.out.* "$STATE"/mbsync.rc.*

# --- token check ------------------------------------------------------------
# Check every account even when mbsync only reported one failure, so the alert
# names all the dead logins. A network timeout is not a dead token.
token_errors=""
while IFS= read -r user; do
	[ -n "$user" ] || continue
	if ! err="$(XOAUTH_ACCOUNTS="$ACCOUNTS" "$XOAUTH" access "$user" 2>&1 >/dev/null)"; then
		if grep -Eqi "$TRANSIENT_RE" <<<"$err"; then
			warn "token check for $user timed out (network) - not counted"
			continue
		fi
		token_errors="$token_errors$user: $(printf '%s' "$err" | tail -n 1 | cut -c1-100) "
	fi
done < <(python -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))))' "$ACCOUNTS" 2>/dev/null)

now="$(date +%s)"

if [ -n "$failed" ] || [ -n "$token_errors" ]; then
	msg="FAILED (motog8power)"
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

# A timeout or a network drop only means this pass was not enough - the next
# run continues where this one stopped. Report it as partial, not failed.
if [ -n "$timed_out" ] || [ "$partial" = 1 ]; then
	printf 'partial %s\nsync incomplete (%s) - it continues on the next run\n' \
		"$(date '+%Y-%m-%d %H:%M:%S')" "${timed_out:-a connection dropped}" >"$STATUS"
	log "sync partial (${timed_out:-a connection dropped}), continues on the next run"
	exit 3
fi

count="$(find "$BASE/Maildir" -type f -path '*/cur/*' 2>/dev/null | wc -l)"
printf 'ok %s messages=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$count" >"$STATUS"
log "sync ok - $count archived messages"

# --- staleness watchdog -----------------------------------------------------
# Runs after a successful sync: if the previous success is older than
# STALE_AFTER, the backup had silently stopped (cron dead, phone off) - the
# exact case a failure alert never catches.
if [ "$prev_success" -gt 0 ] && [ $((now - prev_success)) -gt "$STALE_AFTER" ]; then
	alert "stale (motog8power) for $(((now - prev_success) / 3600))h (last success $(date -d "@$prev_success" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$prev_success")) - check cron/mbsync" || true
fi
date +%s >"$STATE/last-success"
