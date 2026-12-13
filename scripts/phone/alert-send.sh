#!/data/data/com.termux/files/usr/bin/bash
# Send one message to the homelab WhatsApp group through waxum.
#
# Installed by setup-motg8power as ~/mailbackup/bin/alert-send.sh.
# Used by mail-sync.sh when the backup fails.
#
# Environment: WAXUM_URL (default http://127.0.0.1:$WAXUM_PORT), WAXUM_SESSION
# (default rodrigo), WAXUM_SUPERADMIN_TOKEN, MAIL_ALERT_GROUP
# (default 120363415340426189@g.us - the homelab group used by phone-status).

set -u

URL="${WAXUM_URL:-http://127.0.0.1:${WAXUM_PORT:-3451}}"
SESSION="${WAXUM_SESSION:-rodrigo}"
GROUP="${MAIL_ALERT_GROUP:-120363415340426189@g.us}"
TOKEN="${WAXUM_SUPERADMIN_TOKEN:-}"

# The sync runs as the Termux user, who cannot read root-only
# /data/adb/waxum/.env - the installer copies the token to a 600 file instead.
if [ -z "$TOKEN" ] && [ -r "$HOME/mailbackup/state/waxum-token" ]; then
	TOKEN="$(cat "$HOME/mailbackup/state/waxum-token")"
fi
if [ -z "$TOKEN" ] && [ -r /data/adb/waxum/.env ]; then
	TOKEN="$(sed -n 's/^SUPERADMIN_TOKEN=//p' /data/adb/waxum/.env)"
fi
[ -n "$TOKEN" ] || {
	echo "alert-send: no waxum token" >&2
	exit 2
}

text="${1:-}"
[ -n "$text" ] || {
	echo "usage: alert-send.sh MESSAGE" >&2
	exit 2
}

# JSON-encode the text without depending on jq
json_text="$(printf '%s' "$text" | python -c 'import json,sys; print(json.dumps(sys.stdin.read()))')"

code="$(curl -s -o /tmp/alert-send.out -w '%{http_code}' \
	-X POST "$URL/api/v1/sessions/$SESSION/messages/text" \
	-H "Authorization: Bearer $TOKEN" \
	-H 'Content-Type: application/json' \
	-d "{\"to\": \"$GROUP\", \"text\": $json_text}" 2>/dev/null)"
if [ "${code:-000}" != 200 ]; then
	echo "alert-send: waxum returned HTTP ${code:-000}: $(head -c 200 /tmp/alert-send.out 2>/dev/null)" >&2
	exit 1
fi
rm -f /tmp/alert-send.out
