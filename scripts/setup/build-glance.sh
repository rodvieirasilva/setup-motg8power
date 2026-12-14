#!/usr/bin/env bash
# Prepare the dashboard binaries for the phone:
#   - Glance: the official linux/arm64 release (pure-Go static build, runs on
#     Android/Termux)
#   - phone-status: the official linux/arm64 release of the phone stats helper
#     (rodvieirasilva/phone-status), the successor of scripts/phone/phone-stats.go
#
# Output: .build/glance/{glance,phone-status,VERSION}
#
# Requires: gh.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$REPO_ROOT/.build/glance"

log() { printf '==> %s\n' "$*"; }

command -v gh >/dev/null 2>&1 || {
	echo "gh not found" >&2
	exit 1
}

mkdir -p "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

VERSION="$(gh release view --repo glanceapp/glance --json tagName -q .tagName)"
log "downloading Glance $VERSION (linux arm64)"
gh release download --repo glanceapp/glance \
	--pattern 'glance-linux-arm64*' --dir "$TMP" --clobber
tar xzf "$TMP"/glance-linux-arm64.tar.gz -C "$TMP"
cp "$TMP/glance" "$OUT/glance"
chmod 755 "$OUT/glance"
echo "$VERSION" >"$OUT/VERSION"

STATUS_VERSION="$(gh release view --repo rodvieirasilva/phone-status --json tagName -q .tagName)"
log "downloading phone-status $STATUS_VERSION (linux arm64)"
gh release download --repo rodvieirasilva/phone-status \
	--pattern 'phone-status_*_linux_arm64.tar.gz' --dir "$TMP" --clobber
tar xzf "$TMP"/phone-status_*_linux_arm64.tar.gz -C "$TMP"
cp "$TMP/phone-status" "$OUT/phone-status"
chmod 755 "$OUT/phone-status"

log "built: $OUT/glance ($VERSION) $OUT/phone-status ($STATUS_VERSION)"
