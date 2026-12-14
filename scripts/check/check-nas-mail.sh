#!/usr/bin/env bash
# Verify the mail archive on the NAS against the phone, read-only.
#
# Usage: scripts/check/check-nas-mail.sh [--sample N | --all]
#
# Checks:
# - coverage: how many messages the NAS has versus the phone
# - sample (default 30): download the file, normalize it and compare SHA-256
#   with the phone copy
#
# Normalization matters: UBack stores Maildir flags with '!' instead of ':' on
# SMB, and files uploaded before the X-TUID strip still carry that header, so
# the NAS copy has its X-TUID lines removed before hashing - only real
# differences are reported.
#
# The SMB destination is read from the UBack config (UBACK_CONFIG, default
# ~/dev/uback/config.rodrigomotog8power.local.toml).

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

SAMPLE=30
while [[ $# -gt 0 ]]; do
	case "$1" in
	--sample)
		SAMPLE="$2"; shift
		;;
	--all) SAMPLE=0 ;;
	-h | --help)
		sed -n '2,18p' "$0"; exit 0
		;;
	*) die "unknown option: $1" ;;
	esac
	shift
done

UBACK_CONFIG="${UBACK_CONFIG:-$HOME/dev/uback/config.rodrigomotog8power.local.toml}"
[[ -f "$UBACK_CONFIG" ]] || die "no UBack config at $UBACK_CONFIG"
require_cmd smbclient python3

connect

readarray -t NAS < <(python3 - "$UBACK_CONFIG" <<'EOF'
import sys, tomllib
c = tomllib.load(open(sys.argv[1], "rb"))
d = c["destinations"][0]
print(d["host"])
print(d["share"])
print(d["username"])
print(d["password"])
print(f'{d["base_path"]}/{c["device"]["folder"]}')
EOF
)
NAS_HOST="${NAS[0]}"
NAS_SHARE="${NAS[1]}"
NAS_USER="${NAS[2]}"
NAS_PASS="${NAS[3]}"
NAS_ROOT="${NAS[4]}/services/mailbackup/Maildir"
PHONE_MAIL=/data/adb/mailbackup/Maildir

smb() { smbclient "//$NAS_HOST/$NAS_SHARE" -U "$NAS_USER%$NAS_PASS" -c "$1" </dev/null; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

log "listing the phone archive"
adb_root "find $PHONE_MAIL -type f \( -path '*/cur/*' -o -path '*/new/*' \)" | tr -d '\r' >"$WORK/phone.txt"
phone_total=$(wc -l <"$WORK/phone.txt")
log "phone messages: $phone_total"

log "listing the NAS archive (read-only)"
smb "recurse ON; ls \"$NAS_ROOT\"" >"$WORK/nas.txt" 2>/dev/null || true
nas_total=$(($(grep -cE '2026$' "$WORK/nas.txt" || true) - $(grep -cE ' +D +0  ' "$WORK/nas.txt" || true)))
log "NAS files: $nas_total ($((nas_total * 100 / (phone_total ? phone_total : 1)))% of the phone)"

if [[ "$SAMPLE" -eq 0 ]]; then
	exit 0
fi

stride=$((phone_total / SAMPLE))
[[ "$stride" -lt 1 ]] && stride=1
log "sampling every ${stride}th message"
ok=0
missing=0
differ=0
while IFS= read -r f; do
	phone_sha=$(adb_root "sha256sum \"$f\"" </dev/null | tr -d '\r' | cut -d' ' -f1)
	rel=${f#"$PHONE_MAIL"/}
	rel=${rel//:/!} # UBack's Dovecot-style '!' separator on SMB
	rm -f "$WORK/file"
	if ! smb "get \"$NAS_ROOT/$rel\" \"$WORK/file\"" >/dev/null 2>&1; then
		missing=$((missing + 1))
		printf 'MISSING  %s\n' "$rel"
		continue
	fi
	nas_sha=$(grep -v '^X-TUID:' "$WORK/file" | sha256sum | cut -d' ' -f1)
	if [[ "$nas_sha" == "$phone_sha" ]]; then
		ok=$((ok + 1))
	else
		differ=$((differ + 1))
		printf 'DIFFERS  %s\n' "$rel"
	fi
done < <(awk -v s="$stride" 'NR % s == 1' "$WORK/phone.txt" | head -n "$SAMPLE")

log "sample: $ok ok, $missing missing on the NAS, $differ differing"
[[ "$differ" -eq 0 ]]
