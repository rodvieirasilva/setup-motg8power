#!/usr/bin/env bash
# Download and deploy Dagu (scheduled jobs + Web UI) to /data/adb/dagu on the
# phone. Started and managed by process-compose (install-process-compose.sh).

set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

require_cmd gh tar curl jq
connect

DAGU_DIR=/data/adb/dagu
BUILD_DIR="$REPO_ROOT/.build/dagu"
mkdir -p "$BUILD_DIR"

VERSION="$(gh release view --repo dagu-org/dagu --json tagName -q .tagName)"
if [[ ! -x "$BUILD_DIR/dagu" || "$(cat "$BUILD_DIR/VERSION" 2>/dev/null || true)" != "$VERSION" ]]; then
	TMP="$(mktemp -d)"
	trap 'rm -rf "$TMP"' EXIT
	log "downloading dagu $VERSION (linux arm64)"
	gh release download "$VERSION" --repo dagu-org/dagu \
		--pattern 'dagu_*_linux_arm64.tar.gz' --dir "$TMP" --clobber
	tar xzf "$TMP"/dagu_*_linux_arm64.tar.gz -C "$TMP"
	cp "$TMP/dagu" "$BUILD_DIR/dagu"
	chmod 755 "$BUILD_DIR/dagu"
	echo "$VERSION" >"$BUILD_DIR/VERSION"
fi

log "installing dagu $VERSION and DAGs to $DAGU_DIR"
adb_dev push "$BUILD_DIR/dagu" /data/local/tmp/dagu >/dev/null
adb_dev push "$REPO_ROOT/dagu/config.yaml" /data/local/tmp/dagu-config.yaml >/dev/null
adb_dev push "$REPO_ROOT/dagu/base.yaml" /data/local/tmp/dagu-base.yaml >/dev/null
adb_dev push "$REPO_ROOT/dagu/run-dagu.sh" /data/local/tmp/run-dagu.sh >/dev/null

# Replace the running binary safely: process-compose would restart it
# immediately after a pkill (restart: always), so stop it there first.
if pc_running; then
	adb_root "$PC_BIN process stop dagu -p $PC_PORT" >/dev/null 2>&1 || true
else
	adb_root "pkill -x dagu" || true
fi
sleep 1

adb_root "mkdir -p $DAGU_DIR/dags $DAGU_DIR/logs $DAGU_DIR/data $DAGU_DIR/ns/upper/tmp $DAGU_DIR/ns/work $DAGU_DIR/ns/root
  cp /data/local/tmp/dagu $DAGU_DIR/dagu
  cp /data/local/tmp/dagu-config.yaml $DAGU_DIR/config.yaml
  cp /data/local/tmp/dagu-base.yaml $DAGU_DIR/base.yaml
  cp /data/local/tmp/run-dagu.sh $DAGU_DIR/run-dagu.sh
  chmod 755 $DAGU_DIR/dagu $DAGU_DIR/run-dagu.sh
  chmod 644 $DAGU_DIR/config.yaml $DAGU_DIR/base.yaml
  rm -f /data/local/tmp/dagu /data/local/tmp/dagu-config.yaml /data/local/tmp/dagu-base.yaml /data/local/tmp/run-dagu.sh"

for dag in "$REPO_ROOT"/dagu/dags/*.yaml; do
	name="$(basename "$dag")"
	adb_dev push "$dag" "/data/local/tmp/dag-$name" >/dev/null
	adb_root "cp /data/local/tmp/dag-$name $DAGU_DIR/dags/$name
    chmod 644 $DAGU_DIR/dags/$name
    rm -f /data/local/tmp/dag-$name"
done

adb_root "chown -R root:root $DAGU_DIR"
if pc_running; then
	pc_restart dagu || true
	sleep 3
fi
adb_root "$DAGU_DIR/dagu version" 2>/dev/null | head -1
log "dagu $VERSION installed in $DAGU_DIR (managed by process-compose)"

# --- Notification channel + global failure route (idempotent) ----------------
DAGU_API_URL="${DAGU_API_URL:-http://jobs.home.arpa/api/v1}"
WAXUM_GROUP="${MAIL_ALERT_GROUP:-120363415340426189@g.us}"
WAXUM_CHANNEL_NAME="waxum-whatsapp"
WAXUM_WEBHOOK_URL="http://127.0.0.1:3451/api/v1/sessions/rodrigo/messages/text"
WAXUM_BODY_TEMPLATE="{\"to\":\"${WAXUM_GROUP}\",\"text\":\"@jobs {{dag.name}} FAILED - http://jobs.home.arpa/dag-runs/{{dag.name}}/{{run.id}}\"}"

WAXUM_TOKEN="${WAXUM_SUPERADMIN_TOKEN:-}"
if [[ -z "$WAXUM_TOKEN" ]]; then
	WAXUM_TOKEN="$(adb_root "sed -n 's/^SUPERADMIN_TOKEN=//p' /data/adb/waxum/.env" 2>/dev/null | tr -d '\r' || true)"
fi

if ! curl -sf "$DAGU_API_URL/notification-channels" >/dev/null 2>&1; then
	warn "Dagu API not reachable at $DAGU_API_URL - re-run install-dagu.sh after process-compose starts Dagu to configure notification channels"
elif [[ -z "$WAXUM_TOKEN" ]]; then
	warn "WAXUM_SUPERADMIN_TOKEN not set and /data/adb/waxum/.env not readable - skipping notification channel setup"
else
	log "configuring Dagu notification channel '$WAXUM_CHANNEL_NAME' and global dag.run.failed route"
	channel_payload="$(jq -n \
		--arg name "$WAXUM_CHANNEL_NAME" \
		--arg url "$WAXUM_WEBHOOK_URL" \
		--arg auth "Bearer $WAXUM_TOKEN" \
		--arg body "$WAXUM_BODY_TEMPLATE" \
		'{
			name: $name,
			type: "webhook",
			enabled: true,
			webhook: {
				url: $url,
				headers: {
					Authorization: $auth,
					"Content-Type": "application/json"
				},
				bodyTemplate: $body,
				allowInsecureHttp: true,
				allowPrivateNetwork: true
			}
		}')"

	existing_id="$(curl -sf "$DAGU_API_URL/notification-channels" |
		jq -r --arg name "$WAXUM_CHANNEL_NAME" '.channels[]? | select(.name == $name) | .id' | head -n1)"

	if [[ -n "$existing_id" ]]; then
		curl -sf -X PUT -H 'Content-Type: application/json' \
			-d "$channel_payload" \
			"$DAGU_API_URL/notification-channels/$existing_id" >/dev/null
		channel_id="$existing_id"
	else
		channel_id="$(curl -sf -X POST -H 'Content-Type: application/json' \
			-d "$channel_payload" \
			"$DAGU_API_URL/notification-channels" | jq -r '.id')"
	fi

	# Upsert global route for dag.run.failed while preserving any other routes.
	current_routes="$(curl -sf "$DAGU_API_URL/notification-routes/global")"
	route_payload="$(printf '%s' "$current_routes" | jq \
		--arg cid "$channel_id" \
		'{
			enabled: true,
			inheritGlobal: true,
			routes: (
				([.routes[]? | select(.channelId != $cid)]) +
				[{channelId: $cid, enabled: true, events: ["dag.run.failed"]}]
			)
		}')"

	curl -sf -X PUT -H 'Content-Type: application/json' \
		-d "$route_payload" \
		"$DAGU_API_URL/notification-routes/global" >/dev/null

	log "Dagu notification channel '$WAXUM_CHANNEL_NAME' ($channel_id) wired to global dag.run.failed route"
fi
