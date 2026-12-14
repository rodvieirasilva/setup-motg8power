#!/data/data/com.termux/files/usr/bin/bash
# Start the cron daemon for the mail backup (installed by setup-motog8power).
# Runs from /data/adb/service.d/90-mail-cron.sh at boot as the Termux user;
# crond is a singleton, so it is safe to run repeatedly.
# The boot environment has Android's PATH (no Termux tools), so set it here.
PATH=/data/data/com.termux/files/usr/bin:$PATH
export PATH
if ! pgrep -x crond >/dev/null; then
	exec crond
fi
