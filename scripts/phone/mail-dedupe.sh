#!/data/data/com.termux/files/usr/bin/bash
# Hardlink-dedupe the mail archive, serialized with the mail sync.
#
# Gmail keeps the same message in All Mail and in every label folder, so the
# Maildir holds identical files under different names. fclones finds them by
# content and keeps one inode for all the names: the folder structure stays
# complete while the phone pays once per message. Hashes are cached, so later
# runs only re-hash files that changed.
#
# mbsync never rewrites a message in place (it creates, renames and deletes
# names), so sharing inodes is safe; deleting one name leaves the others.
#
# Installed by setup-motog8power as /data/adb/mailbackup/bin/mail-dedupe.sh and
# run daily from cron as root (su), after waiting for the mail-sync lock.
#
# Environment: MAILBACKUP_BASE, DRY_RUN=1 (report only), FCLONES_THREADS.

set -u
set -o pipefail

# The su environment may have Android's toybox tools - force the Termux ones
# (GNU find/flock/df, util-linux flock supports -w).
PATH="/data/data/com.termux/files/usr/bin:${PATH:-}"
export PATH

BASE="${MAILBACKUP_BASE:-/data/adb/mailbackup}"
MAILDIR="$BASE/Maildir"
FCLONES="$BASE/bin/fclones"
LOCK="$BASE/state/mail-sync.lock"
LOG="$BASE/state/mail-dedupe.log"
GROUP_REPORT="$BASE/state/fclones-groups.txt"
DRY_RUN="${DRY_RUN:-0}"
THREADS="${FCLONES_THREADS:-4}"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG"; }

[ -x "$FCLONES" ] || {
	log "fclones missing at $FCLONES"
	exit 2
}

# Never run next to mbsync: wait for the sync's lock. The wait is short - on
# the phone the dedupe runs every 6 hours and each incremental pass is a few
# minutes, so a long wait means something is stuck.
exec 9>"$LOCK"
if ! flock -w 3600 9; then
	log "the mail sync held the lock for 1h - giving up"
	exit 1
fi

# Only message files: cur/ and new/ (never tmp/), no dotfiles (--hidden is not
# passed) and no empty files (--min 1). blake3 (not the default 128-bit metro)
# because a wrong link would silently merge two different messages.
mapfile -d '' dirs < <(find "$MAILDIR" -type d \( -name cur -o -name new \) -print0)
if [ "${#dirs[@]}" -eq 0 ]; then
	log "no mailboxes - nothing to do"
	exit 0
fi

# Persistent hash cache across runs, in the root-only state dir.
export XDG_CACHE_HOME="$BASE/state/cache"
mkdir -p "$XDG_CACHE_HOME"

# mbsync records a random X-TUID header on fetched Gmail messages, so copies
# of the same email in All Mail and label folders differ by that header line.
# Strip X-TUID: ONLY from the header block (before the first blank line) on
# files newer than the marker so fclones can hardlink them without ever
# touching message bodies.
MARKER="$BASE/state/fclones-last-strip"
if [ "$DRY_RUN" = 1 ]; then
	log "dry run: skipping the X-TUID header strip (estimate may undercount Gmail copies)"
else
	[ -f "$MARKER" ] || touch -d '1970-01-01' "$MARKER"
	log "stripping X-TUID header from files changed since $(date -d "@$(stat -c %Y "$MARKER")" '+%Y-%m-%d %H:%M' 2>/dev/null || echo the last pass)"
	python - "$MAILDIR" "$MARKER" <<'PY'
import os, sys

maildir, marker = sys.argv[1], sys.argv[2]
cutoff = os.path.getmtime(marker)
for root, _, files in os.walk(maildir):
    if os.path.basename(root) not in ("cur", "new"):
        continue
    for fn in files:
        if fn.startswith("."):
            continue
        p = os.path.join(root, fn)
        try:
            st = os.stat(p)
        except OSError:
            continue
        if st.st_mtime <= cutoff:
            continue
        with open(p, "rb") as f:
            data = f.read()
        if b"\nX-TUID:" not in data and not data.startswith(b"X-TUID:"):
            continue
        sep = b"\r\n\r\n" if b"\r\n\r\n" in data else b"\n\n"
        if sep in data:
            hdr, body = data.split(sep, 1)
            has_body = True
        else:
            hdr, body = data, b""
            has_body = False
        lines = hdr.splitlines(keepends=True)
        new_lines = [ln for ln in lines if not ln.startswith(b"X-TUID:")]
        if len(new_lines) != len(lines):
            with open(p, "wb") as f:
                f.write(b"".join(new_lines) + (sep + body if has_body else b""))
PY
	touch "$MARKER"
fi

before="$(df -B1 /data 2>/dev/null | awk 'NR > 1 { print $3; exit }')"
log "scanning ${#dirs[@]} mailboxes (threads=$THREADS dry-run=$DRY_RUN)"
if [ "$DRY_RUN" = 1 ]; then
	"$FCLONES" group --cache --min 1 --hash-fn blake3 --threads "$THREADS" \
		"${dirs[@]}" >"$GROUP_REPORT"
	rc=$?
	grep "redundant files" "$GROUP_REPORT" >>"$LOG" || true
else
	"$FCLONES" group --cache --min 1 --hash-fn blake3 --threads "$THREADS" \
		"${dirs[@]}" | "$FCLONES" link
	rc=$?
fi
after="$(df -B1 /data 2>/dev/null | awk 'NR > 1 { print $3; exit }')"
if [ -n "$before" ] && [ -n "$after" ]; then
	log "done rc=$rc - reclaimed $(((before - after) / 1024 / 1024)) MiB"
else
	log "done rc=$rc"
fi
exit "$rc"
