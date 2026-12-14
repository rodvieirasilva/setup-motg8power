#!/usr/bin/env bash
# Test scripts/tools/maildir-check.py on a sandbox Maildir.
#
# The sandbox has two good messages, one with no header/body separator, one
# with binary content, one empty file - and decoys in tmp/ and as a dotfile
# that must be ignored. A hardlinked pair must be counted as one link group.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECK="$REPO_ROOT/scripts/tools/maildir-check.py"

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

SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/maildir-check-test.XXXXXX")"
MD="$SANDBOX/Maildir"
mkdir -p "$MD/a/INBOX/cur" "$MD/a/INBOX/new" "$MD/a/INBOX/tmp"

printf 'From: a@example.com\nSubject: good\nMessage-ID: <one@example>\n\nbody\n' >"$MD/a/INBOX/cur/1.host,U=1:2,S"
printf 'From: b@example.com\nSubject: good two\nMessage-ID: <two@example>\n\nbody\n' >"$MD/a/INBOX/new/2.host,U=2:2,"
printf 'Subject: broken\nno separator here\n' >"$MD/a/INBOX/cur/3.host,U=3:2,S"
printf 'Subject: binary\n\0\0\0\n\nbody\n' >"$MD/a/INBOX/cur/4.host,U=4:2,S"
printf 'Subject: binary body is fine\n\nbody\0with nul\n' >"$MD/a/INBOX/cur/8.host,U=8:2,S"
: >"$MD/a/INBOX/cur/5.host,U=5:2,S"
printf 'garbage in tmp is ignored\n' >"$MD/a/INBOX/tmp/6.host,U=6:2,S"
printf 'dotfile is ignored\n' >"$MD/a/INBOX/cur/.mbsyncstate"
ln "$MD/a/INBOX/cur/1.host,U=1:2,S" "$MD/a/INBOX/cur/7.host,U=7:2,S"

out="$SANDBOX/out.txt"
python3 "$CHECK" --all "$MD" >"$out" 2>&1
rc=$?
check "broken messages make it exit 1" test "$rc" -eq 1
check "four good messages (the hardlinked twin and a binary body too)" grep -q 'ok: 4' "$out"
check "one empty file" grep -q 'empty: 1' "$out"
check "two broken headers" grep -q 'bad_header: 2' "$out"
check "tmp/ and dotfiles are ignored" bash -c "! grep -q '6.host\|mbsyncstate' '$out'"

python3 "$CHECK" --all --links "$MD" >"$out" 2>&1
check "the hardlink group is counted" grep -q 'hardlink groups: 1, disagreeing: 0' "$out"

# A clean sandbox passes.
rm -rf "$MD/a/INBOX/cur/3.host,U=3:2,S" "$MD/a/INBOX/cur/4.host,U=4:2,S" "$MD/a/INBOX/cur/5.host,U=5:2,S"
python3 "$CHECK" --all "$MD" >"$out" 2>&1
check "a clean archive exits 0" test $? -eq 0

rm -rf "$SANDBOX"
printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
