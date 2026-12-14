#!/usr/bin/env bash
# Test scripts/phone/mail-dedupe.sh without the phone.
#
# fclones is stubbed (the wrapper is what we test, not fclones itself):
# the stub groups its path arguments by SHA-256 and links the groups it is
# given back on stdin.
#
# Checks:
#   1. identical cur/ files are hardlinked
#   2. tmp/ is never touched
#   3. dotfiles are never touched
#   4. empty files are skipped
#   5. X-TUID is stripped from cur/new, and a marker is written
#   6. a second run only re-strips files newer than the marker
#   7. DRY_RUN reports but changes nothing
#   8. the run waits for the mail-sync lock
#
# Usage: scripts/test/test-mail-dedupe.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DEDUPE="$REPO_ROOT/scripts/phone/mail-dedupe.sh"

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

SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/mail-dedupe-test.XXXXXX")"
BASE="$SANDBOX/mailbackup"
MD="$BASE/Maildir"
mkdir -p "$BASE/bin" "$BASE/state" "$MD/a/INBOX/cur" "$MD/a/INBOX/tmp" "$MD/b/INBOX/cur"

# The stub only understands what mail-dedupe.sh passes: group with the known
# options, and link reading the stub's own GROUP lines.
cat >"$BASE/bin/fclones" <<'EOF'
#!/usr/bin/env bash
cmd="$1"
shift
if [ "$cmd" = group ]; then
	paths=()
	while [ $# -gt 0 ]; do
		case "$1" in
		--cache) shift ;;
		--min | --threads | --hash-fn) shift 2 ;;
		*) paths+=("$1"); shift ;;
		esac
	done
	find "${paths[@]}" -type f -size +0 ! -name '.*' | while IFS= read -r f; do
		printf '%s  %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$f"
	done | sort | awk '{ h=$1; $1=""; f=substr($0,2);
		if (h==ph) { n++; g=g " " f }
		else { if (n>1) print "GROUP" g; g=" " f; ph=h; n=1 } }
		END { if (n>1) print "GROUP" g }'
else
	# link: hardlink every name in a group to the first one
	while read -r _ first rest; do
		for f in $rest; do
			mv "$f" "$f.tmp" && ln "$first" "$f" && rm "$f.tmp"
		done
	done
fi
EOF
chmod +x "$BASE/bin/fclones"

run() { env MAILBACKUP_BASE="$BASE" "$@" bash "$DEDUPE" >/dev/null 2>&1; }
inode() { stat -c %i "$1"; }
same_inode() { [ "$(inode "$1")" = "$(inode "$2")" ]; }

# 1-4. identical messages in two folders, plus the traps
printf 'Subject: one\n\nhello\n' >"$MD/a/INBOX/cur/1.msg"
printf 'Subject: one\n\nhello\n' >"$MD/b/INBOX/cur/2.msg"
printf 'Subject: two\n\nother\n' >"$MD/a/INBOX/cur/3.msg"
printf 'Subject: one\n\nhello\n' >"$MD/a/INBOX/tmp/4.msg"
printf 'Subject: one\n\nhello\n' >"$MD/a/INBOX/cur/.hidden"
: >"$MD/a/INBOX/cur/empty.msg"
run
check "identical cur files are hardlinked" same_inode "$MD/a/INBOX/cur/1.msg" "$MD/b/INBOX/cur/2.msg"
check "different messages stay separate" bash -c "! [ $(inode "$MD/a/INBOX/cur/1.msg") = $(inode "$MD/a/INBOX/cur/3.msg") ]"
check "tmp/ is never touched" bash -c "! [ $(inode "$MD/a/INBOX/cur/1.msg") = $(inode "$MD/a/INBOX/tmp/4.msg") ]"
check "dotfiles are never touched" bash -c "! [ $(inode "$MD/a/INBOX/cur/1.msg") = $(inode "$MD/a/INBOX/cur/.hidden") ]"
check "empty files are skipped" test -f "$MD/a/INBOX/cur/empty.msg"

# 5. X-TUID stripped, marker written
printf 'Subject: three\nX-TUID: abcdefgh\n\nbody\n' >"$MD/a/INBOX/cur/5.msg"
run
check "X-TUID is stripped" bash -c "! grep -q X-TUID '$MD/a/INBOX/cur/5.msg'"
check "the marker is written" test -f "$BASE/state/fclones-last-strip"

# 6. a second run leaves files older than the marker alone
touch -d '2000-01-01' "$MD/a/INBOX/cur/5.msg"
run
check "old files are not re-stripped" bash -c "! grep -q X-TUID '$MD/a/INBOX/cur/5.msg'"

# 7. DRY_RUN reports but does not link or strip
printf 'Subject: four\nX-TUID: zzzz\n\nbody\n' >"$MD/a/INBOX/cur/6.msg"
printf 'Subject: four\nX-TUID: zzzz\n\nbody\n' >"$MD/b/INBOX/cur/7.msg"
run DRY_RUN=1
check "dry run keeps X-TUID" grep -q X-TUID "$MD/a/INBOX/cur/6.msg"
check "dry run does not link" bash -c "! [ $(inode "$MD/a/INBOX/cur/6.msg") = $(inode "$MD/b/INBOX/cur/7.msg") ]"
check "dry run writes the report" test -s "$BASE/state/fclones-groups.txt"

# 8. the run waits for the mail-sync lock
mkdir -p "$BASE/state"
(
	exec 9>"$BASE/state/mail-sync.lock"
	flock 9
	sleep 3
) &
holder=$!
sleep 1
start=$(date +%s)
run
elapsed=$(($(date +%s) - start))
wait "$holder"
check "waits for the lock (${elapsed}s)" test "$elapsed" -ge 2

rm -rf "$SANDBOX"
printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
