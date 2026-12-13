#!/data/data/com.termux/files/usr/bin/bash
# Start the cron daemon for the mail backup (installed by setup-motg8power).
# Runs from /data/adb/service.d/90-mail-cron.sh at boot as the Termux user;
# crond is a singleton, so it is safe to run repeatedly.
if ! pgrep -x crond >/dev/null; then
	exec crond
fi
