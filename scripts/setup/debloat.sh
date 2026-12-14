#!/usr/bin/env bash
# Apply the app list from debloat.conf to the phone (fully reversible).
#
# Usage:
#   ./scripts/setup/debloat.sh              # show desired vs current state
#   ./scripts/setup/debloat.sh --apply      # apply debloat.conf
#   ./scripts/setup/debloat.sh --enable     # re-enable everything listed
#   ./scripts/setup/debloat.sh --apply FILE # use another config
#
# Uses `pm disable-user` / `pm enable` - nothing is uninstalled.

source "$(dirname "$0")/../lib.sh"

connect

CONF="$REPO_ROOT/debloat.conf"
ACTION=show
for arg in "$@"; do
	case "$arg" in
	--apply) ACTION=apply ;;
	--enable) ACTION=enable ;;
	--show) ACTION=show ;;
	-h | --help)
		sed -n '2,12p' "$0"; exit 0
		;;
	-*) die "unknown option: $arg" ;;
	*) CONF="$arg" ;;
	esac
done

[[ -f "$CONF" ]] || die "config not found: $CONF"

INSTALLED="$(adb_dev shell "pm list packages" | tr -d '\r' | sed 's/^package://')"
DISABLED="$(adb_dev shell "pm list packages -d" | tr -d '\r' | sed 's/^package://')"

log "config: $CONF  action: $ACTION"

mapfile -t LINES <"$CONF"
for line in "${LINES[@]}"; do
	IFS=$'\t ' read -r action pkg _ <<<"$line"
	[[ -z "${action:-}" || "$action" == \#* ]] && continue
	[[ -n "${pkg:-}" ]] || continue
	case "$action" in
	disable | keep) ;;
	*)
		warn "unknown action '$action' for $pkg - skipping"; continue
		;;
	esac

	if ! grep -qx "$pkg" <<<"$INSTALLED"; then
		log "  $pkg (not installed)"
		continue
	fi
	if grep -qx "$pkg" <<<"$DISABLED"; then
		state=disabled
	else
		state=enabled
	fi

	case "$ACTION" in
	apply)
		if [[ "$action" == disable && "$state" == enabled ]]; then
			adb_root "pm disable-user --user 0 $pkg" >/dev/null || warn "cannot disable $pkg"
			log "  $pkg disabled"
		elif [[ "$action" == keep && "$state" == disabled ]]; then
			adb_root "pm enable $pkg" >/dev/null || warn "cannot enable $pkg"
			log "  $pkg enabled"
		else
			log "  $pkg $state (ok)"
		fi
		;;
	enable)
		if [[ "$state" == disabled ]]; then
			adb_root "pm enable $pkg" >/dev/null || warn "cannot enable $pkg"
			log "  $pkg enabled"
		else
			log "  $pkg enabled (ok)"
		fi
		;;
	show)
		log "  $pkg desired=$action current=$state"
		;;
	esac
done
