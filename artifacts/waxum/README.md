waxum prebuilt for the phone
============================

Cross-built on the computer for aarch64-linux-android by
scripts/build/build-waxum.sh (Rust + the Android NDK toolchain), from
submodules/waxum. The phone cannot build it.

Version: v0.17.0 (submodule 05464a9)

Restore (the installer also deploys it + its .env):

  adb push waxum /data/local/tmp/waxum
  adb shell su -c 'cp /data/local/tmp/waxum /data/adb/waxum/waxum
    chmod 755 /data/adb/waxum/waxum; rm /data/local/tmp/waxum'

Or restart it through process-compose after the copy:
  adb shell su -c '/data/adb/process-compose/process-compose process restart waxum -p 9001'

sha256:
  59c175941d81d304f66a19f9f4a0f8a127bcca6e0aff863de33afe5ed50d79dd  waxum
