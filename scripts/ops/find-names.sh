#!/usr/bin/env bash
# Discover device names and update dhcp-reservations.local in place.
# Uses DHCP lease hostnames, HTTP titles and port fingerprints.
#
# Usage: ./scripts/find-names.sh [--force] [FILE]
#
# The reservation table supports comments (#), empty lines and space or tab
# separators. It is local data (MAC addresses) and never committed.

source "$(dirname "$0")/../lib.sh"

FORCE=()
FILE="$REPO_ROOT/dhcp-reservations.local"
for arg in "$@"; do
	case "$arg" in
	--force) FORCE=(--force) ;;
	-h | --help)
		sed -n '2,9p' "$0"; exit 0
		;;
	*) FILE="$arg" ;;
	esac
done

[[ -f "$FILE" ]] || die "reservations file not found: $FILE"
require_cmd python3

python3 "$REPO_ROOT/scripts/tools/find_names.py" \
	--file "$FILE" \
	--agh-url "$AGH_URL" \
	--agh-user "$DNS_UI_USER" \
	--agh-password "$DNS_UI_PASSWORD" \
	"${FORCE[@]}"
