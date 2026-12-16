#!/usr/bin/env bash
# Test scripts/phone/mail-sync.sh without the phone.
#
# Each iteration builds a throw-away HOME with stub mbsync / xoauth / alert
# binaries and runs the real mail-sync.sh through the failure modes with a
# 5 second sync timeout:
#
#   1. successful sync              -> status ok, lock released
#   2. hung mbsync                  -> killed after 5s, status failed, alert sent
#   3. hung mbsync again             -> alert suppressed by the cooldown
#   4. successful sync, cooldown 0   -> alert window resets
#   5. last success 7h ago          -> staleness alert
#   6. orphaned mbsync holds lock    -> recovered, sync runs
#   7. dead token while sync is ok   -> status failed naming the account
#   8. two accounts                  -> both get their own mbsync run
#   9. dedupe holds the lock         -> sync skips, the dedupe is not killed
#
# Usage: scripts/test/test-mail-sync.sh [ITERATIONS]   (default 3)

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MAIL_SYNC="$REPO_ROOT/scripts/phone/mail-sync.sh"
ITERATIONS="${1:-3}"
TIMEOUT_SECS=5

pass=0
fail=0
check() { # description, command...
	local desc="$1"
	shift
	if "$@"; then
		printf '  ok   %s\n' "$desc"
		pass=$((pass + 1))
	else
		printf '  FAIL %s\n' "$desc"
		fail=$((fail + 1))
	fi
}

make_sandbox() {
	SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/mail-sync-test.XXXXXX")"
	export HOME="$SANDBOX"
	export PATH="$SANDBOX/bin:$PATH"
	mkdir -p "$SANDBOX/bin" "$SANDBOX/.local/bin" \
		"$SANDBOX/mailbackup/bin" "$SANDBOX/mailbackup/state" \
		"$SANDBOX/mailbackup/Maildir/a@example.com/INBOX/cur"
	# the sync script calls `python` for the account list
	command -v python >/dev/null 2>&1 || ln -s "$(command -v python3)" "$SANDBOX/bin/python"
	echo '{"a@example.com": {"host": "imap.example.com"}}' >"$SANDBOX/mailbackup/accounts.json"
	echo 'IMAPAccount a@example.com' >"$SANDBOX/mailbackup/.mbsyncrc"
	echo ok >"$SANDBOX/mbsync.mode"

	cat >"$SANDBOX/.local/bin/mbsync" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HOME/mbsync.calls"
case "$(cat "$HOME/mbsync.mode")" in
sleep) exec sleep 120 ;;
fail) echo "Error: connection lost" >&2; exit 3 ;;
journal)
	if [ ! -f "$HOME/journal-once" ]; then
		touch "$HOME/journal-once"
		printf ':1:1\n+ 1 1\n- 0 2' >"$HOME/mailbackup/Maildir/a@example.com/INBOX/.mbsyncstate.journal"
		echo "Error: malformed journal entry at $HOME/mailbackup/Maildir/a@example.com/INBOX/.mbsyncstate.journal:3" >&2
		exit 1
	fi
	echo "sync ok"
	exit 0
	;;
*) echo "sync ok"; exit 0 ;;
esac
EOF
	cat >"$SANDBOX/mailbackup/bin/alert-send.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >>"$HOME/alerts.log"
EOF
	cat >"$SANDBOX/mailbackup/bin/xoauth.py" <<'EOF'
#!/usr/bin/env bash
if [ -f "$HOME/token-fail" ]; then
	echo "token refresh failed: invalid_grant" >&2
	exit 1
fi
echo fake-access-token
EOF
	chmod +x "$SANDBOX/.local/bin/mbsync" "$SANDBOX/mailbackup/bin/"*.sh "$SANDBOX/mailbackup/bin/"*.py
}

run_sync() { # [extra env...]
	env HOME="$SANDBOX" MBSYNC_BIN="$SANDBOX/.local/bin/mbsync" MAIL_SYNC_TIMEOUT="${TIMEOUT_SECS}s" "$@" \
		bash "$MAIL_SYNC" >/dev/null 2>&1
}

lock_free() {
	(
		exec 9>"$SANDBOX/mailbackup/state/mail-sync.lock"
		flock -n 9
	)
}
lock_held() { ! lock_free; }
status_has() { grep -q -- "$1" "$SANDBOX/mailbackup/state/status" 2>/dev/null; }
log_has() { grep -q -- "$1" "$SANDBOX/mailbackup/state/mail-sync.log" 2>/dev/null; }
alert_count() { grep -c . "$SANDBOX/alerts.log" 2>/dev/null || echo 0; }
alerts_has() { grep -q -- "$1" "$SANDBOX/alerts.log" 2>/dev/null; }

for i in $(seq 1 "$ITERATIONS"); do
	printf 'iteration %s/%s\n' "$i" "$ITERATIONS"
	make_sandbox

	# 1. successful sync
	run_sync MAIL_ALERT_COOLDOWN=0
	check "ok sync writes ok status" status_has '^ok'
	check "ok sync releases the lock" lock_free
	check "ok sync records the success time" test -s "$SANDBOX/mailbackup/state/last-success"

	# 2. hung mbsync: killed after the 5s timeout - partial, not a failure
	echo sleep >"$SANDBOX/mbsync.mode"
	start="$(date +%s)"
	run_sync MAIL_ALERT_COOLDOWN=3600
	elapsed=$(($(date +%s) - start))
	check "hung sync is killed after the timeout (${elapsed}s)" test "$elapsed" -lt 30
	check "hung sync writes a partial status" status_has '^partial'
	check "hung sync releases the lock" lock_free
	check "a timeout does not alert" test "$(alert_count)" -eq 0

	# 3. a real mbsync error fails and alerts
	echo fail >"$SANDBOX/mbsync.mode"
	run_sync MAIL_ALERT_COOLDOWN=3600
	check "failed sync writes failed status" status_has '^failed'
	check "failed sync sends one alert" test "$(alert_count)" -eq 1
	check "alert names the failure" alerts_has 'FAILED'

	# 4. another failure right away: cooldown suppresses the alert
	run_sync MAIL_ALERT_COOLDOWN=3600
	check "cooldown suppresses a repeated alert" test "$(alert_count)" -eq 1
	check "suppression is logged" log_has 'alert suppressed'

	# 5. success with cooldown 0, then a new alert is allowed
	echo ok >"$SANDBOX/mbsync.mode"
	run_sync MAIL_ALERT_COOLDOWN=0
	check "recovered sync writes ok status" status_has '^ok'

	# 6. staleness watchdog: last success 7h ago
	echo $(($(date +%s) - 7 * 3600)) >"$SANDBOX/mailbackup/state/last-success"
	run_sync MAIL_ALERT_COOLDOWN=0 MAIL_STALE_AFTER=21600
	check "stale backup sends an alert" alerts_has 'stale'

	# 7. orphaned mbsync holds the lock but no supervisor is alive
	echo sleep >"$SANDBOX/mbsync.mode"
	(
		exec 9>"$SANDBOX/mailbackup/state/mail-sync.lock"
		flock 9
		exec "$SANDBOX/.local/bin/mbsync" -c "$SANDBOX/mailbackup/.mbsyncrc" -a
	) &
	orphan=$!
	sleep 1
	check "orphan holds the lock" lock_held
	echo ok >"$SANDBOX/mbsync.mode"
	run_sync MAIL_ALERT_COOLDOWN=0
	check "orphan lock is recovered" log_has 'recovered the lock from an orphaned sync'
	check "orphan is gone" bash -c "! kill -0 $orphan 2>/dev/null"
	check "lock released after recovery" lock_free

	# 8. corrupt journal tail from a killed run: trimmed (not deleted) and retried once
	echo journal >"$SANDBOX/mbsync.mode"
	run_sync MAIL_ALERT_COOLDOWN=0
	check "corrupt journal is recovered" status_has '^ok'
	check "journal recovery is logged" log_has 'malformed mbsync journal'
	check "journal file is preserved (not deleted)" test -f "$SANDBOX/mailbackup/Maildir/a@example.com/INBOX/.mbsyncstate.journal"
	check "valid journal lines are kept" test "$(wc -l <"$SANDBOX/mailbackup/Maildir/a@example.com/INBOX/.mbsyncstate.journal" | tr -d ' ')" -eq 2

	# 9. dead token while the sync itself succeeds
	touch "$SANDBOX/token-fail"
	run_sync MAIL_ALERT_COOLDOWN=0
	check "dead token writes failed status" status_has 'failed'
	check "dead token is named" status_has 'a@example.com'
	check "dead token sends an alert" alerts_has 'invalid_grant'

	# 10. every account gets its own mbsync run (no channel starvation)
	rm -f "$SANDBOX/token-fail" "$SANDBOX/mbsync.calls"
	echo '{"a@example.com": {"host": "imap.example.com"}, "b@example.com": {"host": "imap.example.com"}}' \
		>"$SANDBOX/mailbackup/accounts.json"
	run_sync MAIL_ALERT_COOLDOWN=0
	check "both accounts are synced" grep -q 'b@example.com' "$SANDBOX/mbsync.calls"

	# 11. the dedupe holds the lock: skip, and never kill it
	rm -f "$SANDBOX/mbsync.calls"
	cp "$REPO_ROOT/scripts/phone/mail-dedupe.sh" "$SANDBOX/mailbackup/bin/mail-dedupe.sh"
	(
		exec 9>"$SANDBOX/mailbackup/state/mail-sync.lock"
		flock 9
		exec -a "$SANDBOX/mailbackup/bin/mail-dedupe.sh" sleep 30
	) &
	dedupe=$!
	sleep 1
	run_sync MAIL_ALERT_COOLDOWN=0
	check "dedupe holder is not killed" kill -0 "$dedupe"
	check "dedupe lock is logged" log_has 'the mail dedupe holds the lock'
	check "dedupe lock skips the sync" test ! -s "$SANDBOX/mbsync.calls"
	kill "$dedupe" 2>/dev/null
	wait "$dedupe" 2>/dev/null

	# 12. low disk space guard: refuses to run mbsync and alerts
	rm -f "$SANDBOX/mbsync.calls" "$SANDBOX/alerts.log"
	run_sync MAIL_ALERT_COOLDOWN=0 MAIL_MIN_FREE_MB=999999999
	check "low disk writes failed status" status_has 'low disk space'
	check "low disk skips mbsync" test ! -s "$SANDBOX/mbsync.calls"
	check "low disk sends an alert" alerts_has 'low disk space'

	[ "${KEEP:-0}" = 1 ] || rm -rf "$SANDBOX"
done

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
