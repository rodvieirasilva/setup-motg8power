#!/usr/bin/env bash
# Update everything in the phone homelab setup:
#   - git pull (repo scripts)
#   - Termux packages            (--termux)
#   - AdGuard Home binary        (always, if a newer release exists)
#   - re-apply the DNS config    (always)
#   - checks: adb, ssh, DNS test
#
# Usage: ./scripts/update-all.sh [--termux] [--ssh] [--no-pull]

source "$(dirname "$0")/../lib.sh"

DO_TERMUX=0
DO_SSH=0
DO_PULL=1
for arg in "$@"; do
	case "$arg" in
	--termux) DO_TERMUX=1 ;;
	--ssh) DO_SSH=1 ;;
	--no-pull) DO_PULL=0 ;;
	-h | --help)
		sed -n '2,10p' "$0"; exit 0
		;;
	*) die "unknown option: $arg" ;;
	esac
done

SSH_PORT="${MOTOG8POWER_SSH_PORT:-8022}"
ROOT_SSH_PORT="${MOTOG8POWER_ROOT_SSH_PORT:-22}"

if [[ "$DO_PULL" -eq 1 ]] && git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1 &&
	git -C "$REPO_ROOT" remote | grep -q origin; then
	log "git pull"
	git -C "$REPO_ROOT" pull --ff-only || warn "git pull failed - continuing"
fi

connect

if [[ "$DO_SSH" -eq 1 ]]; then
	log "re-applying the SSH setup"
	"$REPO_ROOT/scripts/setup/setup-ssh.sh" || warn "setup-ssh failed"
fi

if [[ "$DO_TERMUX" -eq 1 ]]; then
	log "updating Termux packages"
	if ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 \
		-i "$HOME/.ssh/id_ed25519" -p "$SSH_PORT" "$MOTOG8POWER_SSH_USER@$MOTOG8POWER_IP" \
		'pkg update -y && pkg upgrade -y'; then
		log "Termux packages updated"
	else
		warn "Termux package update failed (is the phone unlocked and sshd running?)"
	fi
fi

log "checking AdGuard Home"
INSTALLED="$(agh_version)"
LATEST="$(gh release view --repo AdguardTeam/AdGuardHome --json tagName -q .tagName 2>/dev/null || true)"
if [[ -n "$LATEST" && "$INSTALLED" != "$LATEST" ]]; then
	log "AdGuard Home $INSTALLED -> $LATEST, installing"
	"$REPO_ROOT/scripts/install/install-adguard.sh" || warn "AdGuard Home update failed"
else
	log "AdGuard Home up to date ($INSTALLED)"
fi

log "re-applying DNS configuration"
"$REPO_ROOT/scripts/configure/configure-adguard.sh"

log "checking Caddy"
CADDY_DIR=/data/adb/caddy
CADDY_INSTALLED="$(adb_root "test -x $CADDY_DIR/caddy && HOME=$CADDY_DIR XDG_DATA_HOME=$CADDY_DIR/data XDG_CONFIG_HOME=$CADDY_DIR/config $CADDY_DIR/caddy version 2>/dev/null" | awk '{print $1}' || true)"
CADDY_LATEST="$(gh release view --repo caddyserver/caddy --json tagName -q .tagName 2>/dev/null || true)"
if [[ -n "$CADDY_LATEST" && "$CADDY_INSTALLED" != "$CADDY_LATEST" ]]; then
	log "Caddy $CADDY_INSTALLED -> $CADDY_LATEST, installing"
	"$REPO_ROOT/scripts/install/install-caddy.sh" || warn "Caddy update failed"
else
	log "Caddy up to date ($CADDY_INSTALLED), re-applying config"
	"$REPO_ROOT/scripts/install/install-caddy.sh" --config-only || warn "Caddy config failed"
fi

log "checking waxum"
if [[ -d "$REPO_ROOT/submodules/waxum" ]]; then
	"$REPO_ROOT/scripts/build/build-waxum.sh" || warn "waxum build failed"
	"$REPO_ROOT/scripts/install/install-waxum.sh" || warn "waxum deploy failed"
else
	log "waxum submodule not initialized - run: git submodule update --init"
fi

# mbsync is built on the phone from submodules/isync + patches/isync-android.patch.
# Rebuild only when the repo source differs from what was built there last time.
log "checking mbsync (isync)"
if "$REPO_ROOT/scripts/check/check-mailbackup.sh" --update-check; then
	log "mbsync up to date"
else
	"$REPO_ROOT/scripts/install/install-mbsync.sh" || warn "mbsync update failed"
fi

log "checking Dagu"
"$REPO_ROOT/scripts/install/install-dagu.sh" || warn "Dagu deploy failed"

log "checking battery-guard"
"$REPO_ROOT/scripts/install/install-battery-guard.sh" || warn "battery-guard deploy failed"

log "checking process-compose"
"$REPO_ROOT/scripts/install/install-process-compose.sh" || warn "process-compose deploy failed"

log "checks"
adb_dev shell "getprop ro.product.model" | tr -d '\r'
log "  adb:      $ADB_SERIAL"
log "  ssh root: port $ROOT_SSH_PORT"
log "  ssh user: port $SSH_PORT"

"$REPO_ROOT/scripts/test/test-dns.sh"
