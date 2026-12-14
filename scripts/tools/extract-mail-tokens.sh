#!/usr/bin/env bash
# Extract mail OAuth credentials from Thunderbird and write mailbackup/.
#
# Sources (first usable one wins):
#   --container [NAME]   Thunderbird docker container on NAS_HOST (ryzen),
#                        profile TB_PROFILE. Needs NAS_* in ~/.credentials
#   --profile DIR        a local Thunderbird profile directory
#   (default)            the local profile(s) from profiles.ini, else the container
#
# Output (gitignored):
#   mailbackup/accounts.json   accounts + OAuth client ids + refresh tokens
#   mailbackup/.mbsyncrc       mbsync config (IMAP -> Maildir), one per account
#
# The logins are encrypted with key4.db; they are decrypted with firepwd
# (no Thunderbird primary password is assumed).
#
# Usage: scripts/tools/extract-mail-tokens.sh [--container NAME | --profile DIR]

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

MODE=auto
SOURCE=""
while [[ $# -gt 0 ]]; do
	case "$1" in
	--container)
		MODE=container
		[[ -n "${2:-}" ]] && {
			SOURCE="$2"; shift
		}
		;;
	--profile)
		MODE=profile
		SOURCE="${2:?--profile needs a directory}"; shift
		;;
	-h | --help)
		sed -n '2,20p' "$0"; exit 0
		;;
	*) die "unknown option: $1" ;;
	esac
	shift
done

TB_CONTAINER="${SOURCE:-${TB_CONTAINER:-thunderbird}}"
TB_PROFILE="${TB_PROFILE:-/config/.thunderbird/n8irr6ci.default-release}"
OUT_DIR="$REPO_ROOT/mailbackup"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tb-extract.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

require_cmd jq

# --- collect key4.db / logins.json / prefs.js into $WORK ---------------------

from_profile() { # DIR
	local dir="$1"
	local prof="$dir"
	[[ -f "$dir/profiles.ini" ]] && prof="$dir/$(sed -n 's/^Path=//p' "$dir/profiles.ini" | head -1)"
	[[ -f "$prof/key4.db" && -f "$prof/logins.json" ]] ||
		die "not a Thunderbird profile (no key4.db/logins.json): $prof"
	cp "$prof/key4.db" "$prof/logins.json" "$prof/prefs.js" "$WORK/"
}

from_container() { # NAME
	: "${NAS_HOST:?NAS_HOST is not set - add it to ~/.credentials}"
	: "${NAS_USER:?NAS_USER is not set - add it to ~/.credentials}"
	: "${NAS_PASSWORD:?NAS_PASSWORD is not set - add it to ~/.credentials}"
	require_cmd sshpass
	require_cmd ssh
	log "reading $TB_CONTAINER on $NAS_HOST"
	sshpass -p "$NAS_PASSWORD" ssh -o ConnectTimeout=8 "$NAS_USER@$NAS_HOST" \
		"docker inspect $TB_CONTAINER" >/dev/null 2>&1 ||
		die "container '$TB_CONTAINER' not found on $NAS_HOST"
	sshpass -p "$NAS_PASSWORD" ssh -o ConnectTimeout=8 "$NAS_USER@$NAS_HOST" \
		"docker exec $TB_CONTAINER cat $TB_PROFILE/key4.db" 2>/dev/null >"$WORK/key4.db"
	sshpass -p "$NAS_PASSWORD" ssh -o ConnectTimeout=8 "$NAS_USER@$NAS_HOST" \
		"docker exec $TB_CONTAINER cat $TB_PROFILE/logins.json" 2>/dev/null >"$WORK/logins.json"
	sshpass -p "$NAS_PASSWORD" ssh -o ConnectTimeout=8 "$NAS_USER@$NAS_HOST" \
		"docker exec $TB_CONTAINER cat $TB_PROFILE/prefs.js" 2>/dev/null >"$WORK/prefs.js"
}

find_local_profiles() {
	local base
	for base in "${HOME}/.thunderbird" "${HOME}/.mozilla/thunderbird" \
		"${HOME}/snap/thunderbird/common/.thunderbird" "${HOME}/.var/app/org.mozilla.Thunderbird/.thunderbird"; do
		[[ -f "$base/profiles.ini" ]] && printf '%s\n' "$base"
	done
}

case "$MODE" in
container) from_container "$TB_CONTAINER" ;;
profile) from_profile "$SOURCE" ;;
auto)
	local_base="$(find_local_profiles | head -1)"
	if [[ -n "$local_base" ]]; then
		log "using the local Thunderbird profile in $local_base"
		from_profile "$local_base"
	else
		from_container "$TB_CONTAINER"
	fi
	;;
esac
[[ -s "$WORK/logins.json" ]] || die "could not read logins.json"

# --- decrypt with firepwd ----------------------------------------------------

log "setting up firepwd"
FIREPWD="$REPO_ROOT/.build/firepwd/firepwd.py"
if [[ ! -f "$FIREPWD" ]]; then
	mkdir -p "$(dirname "$FIREPWD")"
	curl -fsSL -o "$FIREPWD" \
		https://raw.githubusercontent.com/lclevy/firepwd/master/firepwd.py ||
		die "could not download firepwd"
fi
VENV="$REPO_ROOT/.build/firepwd/venv"
if [[ ! -x "$VENV/bin/python" ]]; then
	python3 -m venv "$VENV"
	"$VENV/bin/pip" install --quiet pycryptodome pyasn1
fi

log "decrypting Thunderbird logins"
(cd "$WORK" && "$VENV/bin/python" "$FIREPWD" -d ./) >"$WORK/firepwd.out" 2>&1 || true
grep -q 'decrypting login/password pairs' "$WORK/firepwd.out" ||
	die "firepwd failed - a primary password may be set in Thunderbird (see $WORK/firepwd.out)"

# --- map servers to accounts ------------------------------------------------

log "mapping servers to accounts"
declare -A HOST_OF USER_OF
while IFS= read -r line; do
	[[ "$line" =~ mail\.server\.(server[0-9]+)\.(hostname|userName)\",\ \"(.*)\"\; ]] || continue
	server="${BASH_REMATCH[1]}" field="${BASH_REMATCH[2]}" value="${BASH_REMATCH[3]}"
	if [[ "$field" == hostname ]]; then HOST_OF["$server"]="$value"; else USER_OF["$server"]="$value"; fi
done <"$WORK/prefs.js"

PROVIDER_OF=()
for server in "${!USER_OF[@]}"; do
	user="${USER_OF[$server]}" host="${HOST_OF[$server]:-}"
	[[ "$user" == nobody || "$host" == "Local Folders" ]] && continue
	case "$host" in
	imap.gmail.com | mail.google.com) PROVIDER_OF["$user"]=google ;;
	outlook.office365.com | imap-mail.outlook.com) PROVIDER_OF["$user"]=microsoft ;;
	*) PROVIDER_OF["$user"]=unknown ;;
	esac
done

# --- write accounts.json + .mbsyncrc ----------------------------------------

google_client_id="406964657835-aq8lmia8j95dhl1a2bvharmfk3t1hgqj.apps.googleusercontent.com"
google_client_secret="kSmqreRr0qwBWJgbf5Y-PjSU"
microsoft_client_id="9e5f94bc-e8a4-4e73-b8be-63364c29d753"

mkdir -p "$OUT_DIR"
tmp_json="$WORK/accounts.json"
echo '{}' >"$tmp_json"

while IFS= read -r line; do
	[[ "$line" == oauth://* ]] || continue
	issuer="${line%%:b*}"
	rest="${line#*:b}"
	user="$(sed -E "s/^'(.*)',b'.*/\1/" <<<"$rest")"
	token="$(sed -E "s/^'.*',b'(.*)'\$/\1/" <<<"$rest")"
	provider="${PROVIDER_OF[$user]:-}"
	if [[ -z "$provider" || "$provider" == unknown ]]; then
		case "$issuer" in
		*accounts.google.com) provider=google ;;
		*login.microsoftonline.com) provider=microsoft ;;
		*)
			warn "no provider for $user"; continue
			;;
		esac
	fi
	case "$provider" in
	google)
		host=imap.gmail.com client_id="$google_client_id" client_secret="$google_client_secret"
		endpoint="https://www.googleapis.com/oauth2/v3/token"
		scopes='["https://mail.google.com/"]'
		;;
	microsoft)
		host=outlook.office365.com client_id="$microsoft_client_id" client_secret=""
		endpoint="https://login.microsoftonline.com/common/oauth2/v2.0/token"
		scopes='["https://outlook.office.com/IMAP.AccessAsUser.All","https://outlook.office.com/SMTP.Send","offline_access"]'
		;;
	esac
	log "account: $user ($provider, $host)"
	jq --arg user "$user" --arg provider "$provider" --arg host "$host" \
		--arg client_id "$client_id" --arg client_secret "$client_secret" \
		--arg token "$token" --arg endpoint "$endpoint" --argjson scopes "$scopes" \
		'.[$user] = {provider: $provider, host: $host, client_id: $client_id,
			client_secret: $client_secret, refresh_token: $token,
			token_endpoint: $endpoint, scopes: $scopes}' \
		"$tmp_json" >"$tmp_json.new" && mv "$tmp_json.new" "$tmp_json"
done < <(grep -a '^oauth://' "$WORK/firepwd.out")

count="$(jq 'length' "$tmp_json")"
[[ "$count" -gt 0 ]] || die "no OAuth accounts extracted"

umask 077
cp "$tmp_json" "$OUT_DIR/accounts.json"
chmod 600 "$OUT_DIR/accounts.json"

log "wrote $OUT_DIR/accounts.json ($count accounts)"
log "next: mise run mailbackup-install (deploys it to the phone)"
