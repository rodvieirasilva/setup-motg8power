#!/data/data/com.termux/files/usr/bin/bash
# Update everything on the phone. Installed by setup-motog8power.
#
# Run from Termux:   ua     (or: updateall)
# From the host:     adb shell su u0_a278 /data/data/com.termux/files/home/bin/ua
#
# Updates: Termux packages, AdGuard Home, Caddy.
# Restarts: DNS (AdGuard Home), web (Caddy).
#
# Repo configs (Caddyfile, dns-rewrites.conf, reservations) are applied from
# the host - see scripts/ops/update-all.sh.
#
# GitHub calls: GITHUB_TOKEN (when set) raises the API rate limit; transient
# errors (403 rate limit, 5xx, timeouts) are retried. Configure with
# --retries N / --retry-delay S or UPDATE_HTTP_RETRIES / UPDATE_HTTP_RETRY_DELAY.

set -u
# No `set -e`: every step below is best-effort and reports its own failure,
# so one broken updater must not abort the rest. `pipefail` still catches
# errors hidden at the end of a pipeline.
set -o pipefail

PREFIX=/data/data/com.termux/files/usr
AGH_DIR=/data/adb/adguardhome
CADDY_DIR=/data/adb/caddy
GH=https://github.com
RETRIES="${UPDATE_HTTP_RETRIES:-3}"
RETRY_DELAY="${UPDATE_HTTP_RETRY_DELAY:-2}"
PATH="$PREFIX/bin:$PATH"
export PATH

log() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
asroot() { su -c "$*"; }

usage() { sed -n '2,/^[^#]/p' "$0" | sed '$d'; }

while [ $# -gt 0 ]; do
	case "$1" in
	--retries | --retry-delay)
		if [ $# -lt 2 ]; then
			warn "missing value for $1"
			usage >&2
			exit 2
		fi
		if [ "$1" = --retries ]; then RETRIES="$2"; else RETRY_DELAY="$2"; fi
		shift 2
		;;
	--retries=*) RETRIES="${1#*=}" && shift ;;
	--retry-delay=*) RETRY_DELAY="${1#*=}" && shift ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		warn "unknown option: $1"
		usage >&2
		exit 2
		;;
	esac
done
case "$RETRIES" in '' | *[!0-9]*) RETRIES=3 ;; esac
case "$RETRY_DELAY" in '' | *[!0-9]*) RETRY_DELAY=2 ;; esac

for dep in curl tar sed; do
	command -v "$dep" >/dev/null 2>&1 || {
		warn "missing dependency: $dep"
		exit 1
	}
done

TMP="$(mktemp -d "$PREFIX/tmp/phone-update.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# The GitHub token must not show up in `ps`, so curl reads it from a
# 0600 config file instead of a -H argument.
AUTH_CONF="$TMP/curl-auth.conf"
if [ -n "${GITHUB_TOKEN:-}" ]; then
	(umask 077 && printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" >"$AUTH_CONF")
	# A stale or revoked token would 401 every call: probe once and drop it.
	code="$(curl -s -o /dev/null -w '%{http_code}' -m 8 --config "$AUTH_CONF" \
		https://api.github.com/rate_limit || true)"
	if [ "$code" != 200 ]; then
		warn "GITHUB_TOKEN not usable (HTTP ${code:-no response}) - continuing unauthenticated"
		rm -f "$AUTH_CONF"
	fi
fi

# curl_gh wraps curl with the configured retries and an optional token.
# POSIX on purpose: phone-status starts this through `su u0_a278`, which runs
# it with Android's mksh (the shebang is bypassed) - no bash arrays.
curl_gh() {
	set -- --retry "$RETRIES" --retry-delay "$RETRY_DELAY" --retry-all-errors \
		--retry-max-time "$((RETRIES * (RETRY_DELAY + 10)))" "$@"
	[ -f "$AUTH_CONF" ] && set -- --config "$AUTH_CONF" "$@"
	curl "$@"
}

latest_tag() { # owner/repo -> vX.Y.Z
	curl_gh -fsSL "https://api.github.com/repos/$1/releases/latest" |
		sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1
}

# --- Termux packages -------------------------------------------------------
log "updating Termux packages"
pkg update -y >/dev/null 2>&1 || warn "pkg update failed"
pkg upgrade -y || warn "pkg upgrade failed"

# --- AdGuard Home ----------------------------------------------------------
log "checking AdGuard Home"
agh_cur="$(asroot "$AGH_DIR/AdGuardHome --version" 2>/dev/null | sed -n 's/.*version \(v[0-9][^ ]*\).*/\1/p')"
agh_latest="$(latest_tag AdguardTeam/AdGuardHome)"
if [ -n "$agh_latest" ] && [ "$agh_cur" != "$agh_latest" ]; then
	log "AdGuard Home ${agh_cur:-unknown} -> $agh_latest"
	if curl_gh -fL -o "$TMP/agh.tgz" \
		"$GH/AdguardTeam/AdGuardHome/releases/download/$agh_latest/AdGuardHome_linux_arm64.tar.gz" &&
		(cd "$TMP" && tar xzf agh.tgz); then
		asroot "pkill -x AdGuardHome" || true
		sleep 1
		asroot "cp $TMP/AdGuardHome/AdGuardHome $AGH_DIR/AdGuardHome && chmod 755 $AGH_DIR/AdGuardHome"
		asroot "cd $AGH_DIR; export SSL_CERT_DIR=/system/etc/security/cacerts; nohup $AGH_DIR/AdGuardHome -w $AGH_DIR -c $AGH_DIR/AdGuardHome.yaml --no-check-update >> $AGH_DIR/agh.log 2>&1 &"
	else
		warn "AdGuard Home download failed"
	fi
else
	log "AdGuard Home up to date (${agh_cur:-unknown})"
fi

# --- Caddy -----------------------------------------------------------------
log "checking Caddy"
caddy_cur="$(asroot "$CADDY_DIR/caddy version" 2>/dev/null | awk '{print $1}')"
caddy_latest="$(latest_tag caddyserver/caddy)"
if [ -n "$caddy_latest" ] && [ "$caddy_cur" != "$caddy_latest" ]; then
	log "Caddy ${caddy_cur:-unknown} -> $caddy_latest"
	asset="caddy_${caddy_latest#v}_linux_arm64.tar.gz"
	if curl_gh -fL -o "$TMP/caddy.tgz" \
		"$GH/caddyserver/caddy/releases/download/$caddy_latest/$asset" &&
		(cd "$TMP" && tar xzf caddy.tgz caddy); then
		asroot "pkill -x caddy" || true
		sleep 1
		asroot "cp $TMP/caddy $CADDY_DIR/caddy && chmod 755 $CADDY_DIR/caddy"
		asroot "export HOME=$CADDY_DIR XDG_DATA_HOME=$CADDY_DIR/data XDG_CONFIG_HOME=$CADDY_DIR/config; cd $CADDY_DIR; nohup $CADDY_DIR/caddy run --config $CADDY_DIR/Caddyfile --adapter caddyfile >> $CADDY_DIR/caddy.log 2>&1 &"
	else
		warn "Caddy download failed"
	fi
else
	log "Caddy up to date (${caddy_cur:-unknown})"
fi

# --- telegram-mcp ----------------------------------------------------------
log "checking telegram-mcp"
# The service lives in root-only /data/adb (UBack backs it up), so the update
# runs through su. $HOME is not reliable here: the updater may be started by
# phone-status via `su u0_a278`, which keeps the caller's HOME (usually /).
TG_DIR=/data/adb/telegram-mcp
if asroot "test -d $TG_DIR/.git"; then
	if asroot "cd $TG_DIR && PATH=$PATH HOME=$TG_DIR git -c safe.directory=$TG_DIR pull --ff-only -q && PATH=$PATH HOME=$TG_DIR ANDROID_API_LEVEL=30 uv sync -q"; then
		asroot "pkill -f 'telegram-mcp --transport http'" || true
		sleep 1
		asroot "HOME=$TG_DIR nohup $TG_DIR/run.sh >>$TG_DIR/mcp.log 2>&1 &"
		log "telegram-mcp updated and restarted"
	else
		warn "telegram-mcp update failed"
	fi
else
	log "telegram-mcp not installed - skipping"
fi

# --- Magisk app ------------------------------------------------------------
log "checking Magisk"
magisk_cur="$(asroot "/system/xbin/magisk -v" 2>/dev/null | cut -d: -f1)"
magisk_latest="$(latest_tag topjohnwu/Magisk | sed 's/^v//')"
if [ -n "$magisk_latest" ] && [ "$magisk_cur" != "$magisk_latest" ]; then
	log "Magisk $magisk_cur -> $magisk_latest (app only - the core needs boot flashing)"
	if curl_gh -fL -o "$TMP/magisk.apk" \
		"$GH/topjohnwu/Magisk/releases/download/v$magisk_latest/Magisk-v$magisk_latest.apk"; then
		asroot "pm install -r $TMP/magisk.apk" || warn "Magisk app install failed"
	else
		warn "Magisk download failed"
	fi
else
	log "Magisk up to date (${magisk_cur:-unknown})"
fi

# --- Status ----------------------------------------------------------------
log "status"
asroot "ss -tln | grep -E ':(22|53|80|443|3000|8022|8443|853) ' | sort"
