#!/usr/bin/env bash
# Apply the RJ romantic theme to the phone's boot visuals.
#
#   ./scripts/setup/custom-boot.sh --all         # logo + animation + "Phone is starting" text
#   ./scripts/setup/custom-boot.sh --logo        # bootloader logo partition (boot logo + unlocked warning)
#   ./scripts/setup/custom-boot.sh --animation   # boot animation (Magisk module)
#   ./scripts/setup/custom-boot.sh --framework   # the "Phone is starting..." framework string
#   ./scripts/setup/custom-boot.sh --status      # what is currently applied
#   ./scripts/setup/custom-boot.sh --restore     # stock logo partition + remove the Magisk module
#
# A reboot is needed to see the result. The logo partition is written with dd
# from root; the stock image is backed up on the phone (/data/adb/rj-boot) and
# on this machine (.build/boot-backup) before anything is written.
#
# Requires: adb, root on the phone, ffmpeg, zip, fc-match, python3.

source "$(dirname "$0")/../lib.sh"

TOOLS_DIR="$REPO_ROOT/scripts/tools"
RJ_LOGO="$REPO_ROOT/glance/assets/rj-logo.png"
HOST_BACKUP="$REPO_ROOT/.build/boot-backup"
PHONE_BACKUP=/data/adb/rj-boot
MODULE_ID=rj-romantic
MODULE_DIR="/data/adb/modules/$MODULE_ID"

# The RJ romantic palette (same HSL colors as glance/glance.yml).
BG=080F21     # background       hsl(222 62% 8%)
FG=E8F0FF     # main text        hsl(217 100% 75%), lightened
ACCENT=FF7A8A # accents          hsl(353 100% 74%)
DIM=6E7FA8    # secondary text
START_TEXT="RJ romantic theme…"

DO_LOGO=0 DO_ANIM=0 DO_FRAMEWORK=0 DO_RESTORE=0 DO_STATUS=0
for arg in "$@"; do
	case "$arg" in
	--all) DO_LOGO=1 DO_ANIM=1 DO_FRAMEWORK=1 ;;
	--logo) DO_LOGO=1 ;;
	--animation) DO_ANIM=1 ;;
	--framework) DO_FRAMEWORK=1 ;;
	--restore) DO_RESTORE=1 ;;
	--status) DO_STATUS=1 ;;
	-h | --help)
		sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
		exit 0
		;;
	*) die "unknown argument: $arg (try --help)" ;;
	esac
done
if [[ $((DO_LOGO + DO_ANIM + DO_FRAMEWORK + DO_RESTORE + DO_STATUS)) -eq 0 ]]; then
	DO_LOGO=1 DO_ANIM=1 DO_FRAMEWORK=1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

font() { fc-match -f '%{file}' "$1"; }

slot() {
	local slot
	slot="$(adb_root getprop ro.boot.slot_suffix | tr -d '\r')"
	[[ -n "$slot" ]] || die "cannot detect the active slot"
	printf '%s' "$slot"
}

# Use the stock logo as the base (backup first, then the phone's copy, then the
# live partition) and keep a stock backup that is never overwritten.
read_logo() {
	local part slot
	slot="$(slot)"
	part="logo$slot"
	mkdir -p "$HOST_BACKUP"

	if [[ -f "$HOST_BACKUP/logo$slot.stock.bin" ]]; then
		cp "$HOST_BACKUP/logo$slot.stock.bin" "$WORK/logo.bin"
		log "using the stock backup as the base"
	elif adb_root "test -f $PHONE_BACKUP/logo$slot.stock.bin"; then
		adb_root "cp $PHONE_BACKUP/logo$slot.stock.bin /data/local/tmp/logo.bin"
		adb_dev pull /data/local/tmp/logo.bin "$WORK/logo.bin" >/dev/null
		adb_root "rm -f /data/local/tmp/logo.bin"
		cp "$WORK/logo.bin" "$HOST_BACKUP/logo$slot.stock.bin"
		log "restored the stock backup from the phone"
	else
		adb_root "dd if=/dev/block/by-name/$part of=/data/local/tmp/logo.bin bs=1M 2>/dev/null"
		adb_dev pull /data/local/tmp/logo.bin "$WORK/logo.bin" >/dev/null
		adb_root "rm -f /data/local/tmp/logo.bin"
		cp "$WORK/logo.bin" "$HOST_BACKUP/logo$slot.stock.bin"
		log "saved stock backup: $HOST_BACKUP/logo$slot.stock.bin"
	fi

	if ! adb_root "test -f $PHONE_BACKUP/logo$slot.stock.bin"; then
		adb_root "mkdir -p $PHONE_BACKUP"
		adb_dev push "$HOST_BACKUP/logo$slot.stock.bin" /data/local/tmp/logo.stock.bin >/dev/null
		adb_root "cp /data/local/tmp/logo.stock.bin $PHONE_BACKUP/logo$slot.stock.bin && rm /data/local/tmp/logo.stock.bin"
		log "saved stock backup on the phone: $PHONE_BACKUP/logo$slot.stock.bin"
	fi
}

write_logo() {
	local part local_md5 phone_md5
	part="logo$(slot)"
	local_md5="$(md5sum "$WORK/logo.bin" | cut -d' ' -f1)"
	adb_dev push "$WORK/logo.bin" /data/local/tmp/logo.new.bin >/dev/null
	log "writing $part (backup is on the phone and in $HOST_BACKUP)"
	adb_root "dd if=/data/local/tmp/logo.new.bin of=/dev/block/by-name/$part bs=1M conv=fsync 2>/dev/null"
	phone_md5="$(adb_root "md5sum /dev/block/by-name/$part" | awk '{print $1}')"
	adb_root "rm -f /data/local/tmp/logo.new.bin"
	[[ "$local_md5" == "$phone_md5" ]] ||
		die "read-back mismatch on $part ($phone_md5 != $local_md5) - restore with --restore"
	log "$part written and verified"
}

build_boot_logo() {
	require_cmd ffmpeg
	require_cmd fc-match
	local serif sans
	serif="$(font 'Liberation Serif:italic')"
	sans="$(font 'Liberation Sans')"
	ffmpeg -v error -y \
		-f lavfi -i "color=c=0x$BG:s=1080x2300" \
		-loop 1 -i "$RJ_LOGO" \
		-filter_complex "[1:v]scale=800:240,format=rgba[l];\
[0:v][l]overlay=(W-w)/2:(H-h)/2-120[base];\
[base]drawtext=fontfile=$serif:text='RJ romantic':fontcolor=0x$ACCENT:fontsize=76:x=(w-text_w)/2:y=(h/2)+180,\
drawtext=fontfile=$sans:text='powered by android':fontcolor=0x$DIM:fontsize=38:x=(w-text_w)/2:y=2160" \
		-frames:v 1 -f rawvideo -pix_fmt rgb24 "$WORK/boot_logo.rgb"
}

build_animation() {
	require_cmd ffmpeg
	require_cmd zip
	local serif sans
	serif="$(font 'Liberation Serif:italic')"
	sans="$(font 'Liberation Sans')"
	mkdir -p "$WORK/anim"
	ffmpeg -v error -y \
		-f lavfi -i "color=c=0x$BG:s=1080x2300" \
		-loop 1 -i "$RJ_LOGO" \
		-filter_complex "[1:v]scale=800:240,format=rgba[l];\
[0:v][l]overlay=(W-w)/2:(H-h)/2-120[base];\
[base]drawtext=fontfile=$serif:text='RJ romantic':fontcolor=0x$ACCENT:fontsize=76:x=(w-text_w)/2:y=(h/2)+180,\
drawtext=fontfile=$sans:text='powered by android':fontcolor=0x$DIM:fontsize=38:x=(w-text_w)/2:y=2160" \
		-frames:v 1 "$WORK/anim/base1.png"
	ffmpeg -v error -y \
		-f lavfi -i "color=c=0x$BG:s=1080x2300" \
		-loop 1 -i "$RJ_LOGO" \
		-filter_complex "[1:v]scale=800:240,format=rgba[l];[0:v][l]overlay=(W-w)/2:(H-h)/2" \
		-frames:v 1 "$WORK/anim/base2.png"

	# One-shot: fade the logo in from the background color.
	ffmpeg -v error -y -loop 1 -i "$WORK/anim/base1.png" \
		-vf "fade=in:st=0:d=1.5:color=0x$BG" -t 3 -r 24 \
		-c:v libx264 -profile:v high -level 4.0 -pix_fmt yuv420p \
		-movflags +faststart "$WORK/anim/01_moto.mp4"
	# Loop: gentle breathing around the logo.
	ffmpeg -v error -y -loop 1 -i "$WORK/anim/base2.png" \
		-vf "fade=out:st=0.5:d=0.3:color=0x$BG,fade=in:st=0.8:d=0.3:color=0x$BG" \
		-t 1.583333 -r 24 \
		-c:v libx264 -profile:v high -level 4.0 -pix_fmt yuv420p \
		-movflags +faststart "$WORK/anim/02_loop.mp4"
	printf '1 0\n0 1\n' >"$WORK/anim/videodesc.txt"

	# The player reads the videos straight from the zip: entries must be stored.
	adb_root "cp /product/media/bootanimation.zip /data/local/tmp/orig_ba.zip; chmod 644 /data/local/tmp/orig_ba.zip"
	adb_dev pull /data/local/tmp/orig_ba.zip "$WORK/orig_ba.zip" >/dev/null
	adb_root "rm -f /data/local/tmp/orig_ba.zip"
	unzip -p "$WORK/orig_ba.zip" sol.png >"$WORK/anim/sol.png"
	(
		cd "$WORK/anim" || exit 1
		zip -0 -q "$WORK/bootanimation.zip" 01_moto.mp4 02_loop.mp4 sol.png videodesc.txt
	)
	log "boot animation built ($(du -h "$WORK/bootanimation.zip" | cut -f1))"
}

install_module() {
	# $1 = module dir on the host (already populated with system/... files).
	# Merge into an existing module so a partial run (--framework after
	# --animation) never drops the other files.
	adb_root "rm -rf /data/local/tmp/module"
	adb_dev push "$1" /data/local/tmp/module >/dev/null
	adb_root "mkdir -p $MODULE_DIR && cp -r /data/local/tmp/module/. $MODULE_DIR/ && rm -rf /data/local/tmp/module && find $MODULE_DIR -type d -exec chmod 755 {} + && find $MODULE_DIR -type f -exec chmod 644 {} + && chown -R root:root $MODULE_DIR"
	if adb_root "test -f $MODULE_DIR/disable"; then
		warn "module is disabled ($MODULE_DIR/disable) - remove it to enable the theme"
	fi
	log "installed Magisk module $MODULE_ID (enabled on next boot)"
}

module_prop() {
	cat <<EOF
id=$MODULE_ID
name=RJ romantic boot theme
version=1.0.0
versionCode=1
author=rvs
description=RJ romantic boot logo, boot animation and framework strings (setup-motg8power)
EOF
}

do_logo() {
	read_logo
	build_boot_logo
	python3 "$TOOLS_DIR/moto_logo.py" patch "$WORK/logo.bin" "$WORK/logo.bin" logo_boot "$WORK/boot_logo.rgb"
	python3 "$TOOLS_DIR/moto_logo.py" verify "$WORK/logo.bin" logo_boot "$WORK/boot_logo.rgb"

	local name rgb
	for name in orange1 orange2; do
		rgb="$WORK/$name.rgb"
		python3 "$TOOLS_DIR/moto_logo.py" recolor "$WORK/logo.bin" "$rgb" "$name" \
			"000000=$BG" "ffffff=$FG" "ff9800=$ACCENT"
		python3 "$TOOLS_DIR/moto_logo.py" patch "$WORK/logo.bin" "$WORK/logo.bin" "$name" "$rgb"
		python3 "$TOOLS_DIR/moto_logo.py" verify "$WORK/logo.bin" "$name" "$rgb"
	done

	write_logo
}

do_animation() {
	build_animation
	mkdir -p "$WORK/module/system/product/media"
	cp "$WORK/bootanimation.zip" "$WORK/module/system/product/media/bootanimation.zip"
}

do_framework() {
	adb_root "cp /system/framework/framework-res.apk /data/local/tmp/framework-res.apk; chmod 644 /data/local/tmp/framework-res.apk"
	adb_dev pull /data/local/tmp/framework-res.apk "$WORK/framework-res.apk" >/dev/null
	adb_root "rm -f /data/local/tmp/framework-res.apk"
	python3 "$TOOLS_DIR/patch_arsc_string.py" patch \
		"$WORK/framework-res.apk" "$WORK/framework-res-rj.apk" \
		"Phone is starting…" "$START_TEXT"
	mkdir -p "$WORK/module/system/framework"
	cp "$WORK/framework-res-rj.apk" "$WORK/module/system/framework/framework-res.apk"
}

do_install_module() {
	mkdir -p "$WORK/module"
	module_prop >"$WORK/module/module.prop"
	install_module "$WORK/module"
}

do_restore() {
	local slot part
	slot="$(slot)"
	part="logo$slot"
	if adb_root "test -f $PHONE_BACKUP/logo$slot.stock.bin"; then
		adb_root "dd if=$PHONE_BACKUP/logo$slot.stock.bin of=/dev/block/by-name/$part bs=1M conv=fsync 2>/dev/null"
		log "restored the stock $part from $PHONE_BACKUP"
	elif [[ -f "$HOST_BACKUP/logo$slot.stock.bin" ]]; then
		adb_dev push "$HOST_BACKUP/logo$slot.stock.bin" /data/local/tmp/logo.stock.bin >/dev/null
		adb_root "dd if=/data/local/tmp/logo.stock.bin of=/dev/block/by-name/$part bs=1M conv=fsync 2>/dev/null && rm /data/local/tmp/logo.stock.bin"
		log "restored the stock $part from $HOST_BACKUP"
	else
		die "no stock backup for $part - nothing to restore"
	fi
	adb_root "rm -rf $MODULE_DIR"
	log "removed Magisk module $MODULE_ID"
	log "reboot the phone to go back to the stock boot visuals"
}

do_status() {
	local slot part
	slot="$(slot)"
	part="logo$slot"
	log "active slot: $slot"
	local stock=""
	if adb_root "test -f $PHONE_BACKUP/logo$slot.stock.bin"; then
		stock="$(adb_root "md5sum $PHONE_BACKUP/logo$slot.stock.bin" | awk '{print $1}')"
	elif [[ -f "$HOST_BACKUP/logo$slot.stock.bin" ]]; then
		stock="$(md5sum "$HOST_BACKUP/logo$slot.stock.bin" | cut -d' ' -f1)"
	fi
	local now
	now="$(adb_root "md5sum /dev/block/by-name/$part" | awk '{print $1}')"
	if [[ -z "$stock" ]]; then
		printf 'logo partition:  %s (no backup yet)\n' "$now"
	elif [[ "$now" == "$stock" ]]; then
		printf 'logo partition:  stock (%s)\n' "$part"
	else
		printf 'logo partition:  themed (%s, stock is %s)\n' "$now" "$stock"
	fi
	if adb_root "test -d $MODULE_DIR"; then
		printf 'magisk module:    %s installed\n' "$MODULE_ID"
		adb_root "find $MODULE_DIR/system -type f" | sed 's/^/                  /'
		if adb_root "test -f $MODULE_DIR/disable"; then
			printf '                  (disabled)\n'
		fi
	else
		printf 'magisk module:    not installed\n'
	fi
}

main() {
	connect
	require_cmd python3
	if [[ "$DO_STATUS" -eq 1 ]]; then
		do_status
		return
	fi
	if [[ "$DO_RESTORE" -eq 1 ]]; then
		do_restore
		return
	fi
	if [[ "$DO_LOGO" -eq 1 ]]; then
		do_logo
	fi
	if [[ "$DO_ANIM" -eq 1 ]]; then
		do_animation
	fi
	if [[ "$DO_FRAMEWORK" -eq 1 ]]; then
		do_framework
	fi
	if [[ "$DO_ANIM" -eq 1 || "$DO_FRAMEWORK" -eq 1 ]]; then
		do_install_module
	fi
	log "done - reboot the phone to see the new boot visuals"
}

main
