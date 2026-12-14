#!/usr/bin/env bash
# Validate the mail archive on the phone: every message readable and mail-like.
#
# Usage: scripts/check/check-mail-archive.sh [--sample N | --all] [--links]
#
# Runs scripts/tools/maildir-check.py as root on the phone (the archive is
# root-only) and passes the arguments through; a 2000-file sample is the
# default, --all checks everything. With --links it also verifies that names
# sharing an inode carry the same Message-ID. Exit status follows the
# validator: non-zero when a message is broken.

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

PHONE_BASE=/data/adb/mailbackup

connect

args=("$@")
[ ${#args[@]} -gt 0 ] || args=(--sample 2000 --links)

adb_dev push "$REPO_ROOT/scripts/tools/maildir-check.py" /data/local/tmp/maildir-check.py >/dev/null
rc=0
# One line: adb shell turns newlines in the command into '?'.
adb_root "export PATH=$TERMUX_PREFIX/bin:\$PATH; python /data/local/tmp/maildir-check.py ${args[*]} $PHONE_BASE/Maildir; rc=\$?; rm -f /data/local/tmp/maildir-check.py; exit \$rc" || rc=$?
exit "$rc"
