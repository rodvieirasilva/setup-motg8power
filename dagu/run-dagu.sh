#!/system/bin/sh
# Launch Dagu inside a private mount namespace that exposes a writable /tmp.
# Dagu v2.29+ hardcodes /tmp for its per-run Unix domain sockets
# (internal/cmn/sock/addr.go), and Android's read-only rootfs has no /tmp.

set -eu

DAGU_DIR=/data/adb/dagu
NS_DIR="$DAGU_DIR/ns"
UPPER="$NS_DIR/upper"
WORK="$NS_DIR/work"
ROOT="$NS_DIR/root"
BB=/data/adb/magisk/busybox

mkdir -p "$UPPER/tmp" "$WORK" "$ROOT"
chmod 1777 "$UPPER/tmp"
rm -f "$UPPER/tmp"/@dagu_*.sock

export WAXUM_SUPERADMIN_TOKEN="$(sed -n 's/^SUPERADMIN_TOKEN=//p' /data/adb/waxum/.env 2>/dev/null || true)"
export TMPDIR=/tmp

exec /system/bin/unshare -m /system/bin/sh -c '
  set -eu
  BB="$1"
  UPPER="$2"
  WORK="$3"
  ROOT="$4"

  "$BB" mount --make-rprivate /
  mount -t overlay overlay -o "lowerdir=/,upperdir=$UPPER,workdir=$WORK" "$ROOT"
  for d in dev proc sys data apex linkerconfig system_ext vendor product odm mnt storage; do
    if [ -d "/$d" ]; then
      "$BB" mount --rbind "/$d" "$ROOT/$d"
    fi
  done

  exec chroot "$ROOT" /system/bin/sh -c "cd /data/adb/dagu && exec /data/adb/dagu/dagu start-all --config /data/adb/dagu/config.yaml"
' -- "$BB" "$UPPER" "$WORK" "$ROOT"
