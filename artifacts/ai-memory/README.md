ai-memory prebuilt for the phone
================================

Cross-built on the computer for aarch64-linux-android by
scripts/build/build-ai-memory.sh (Rust + the Android NDK toolchain), from
submodules/ai-memory. The phone cannot build it.

Version: v3.7.5-322-gc2ed13981 (submodule c2ed13981)

Restore (the installer also deploys it):

  adb push ai-memory /data/local/tmp/ai-memory
  adb shell su -c 'cp /data/local/tmp/ai-memory /data/adb/ai-memory/ai-memory
    chmod 755 /data/adb/ai-memory/ai-memory; rm /data/local/tmp/ai-memory'

Or restart it through process-compose after the copy:
  adb shell su -c '/data/adb/process-compose/process-compose process restart ai-memory -p 9001'

sha256:
  3cccc8b67b27d98bab54e8d955efcbf6f5002b8e7c7a1d5b25ef6680d2b322db  ai-memory
