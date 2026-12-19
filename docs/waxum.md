# waxum (WhatsApp API gateway)

[waxum](https://waxum.imtaqin.id) is a REST API gateway for WhatsApp written in
Rust (Tokio): multi-session, webhook-driven, SQLite by default, with a bundled
dashboard and Swagger UI. It runs on the phone as a native Android arm64
binary.

| | |
| --- | --- |
| Source | `submodules/waxum` (git submodule of [imtaqin/waxum](https://github.com/imtaqin/waxum)) |
| Build | this machine, `aarch64-linux-android` via the Android NDK (`mise run waxum-build`) |
| Install | `/data/adb/waxum` on the phone (`mise run waxum-install`) |
| Listen | `0.0.0.0:3451` (`WAXUM_PORT` in `.env`) |
| Access | `http://waxum.home.arpa` via Caddy, or `http://192.168.15.188:3451` |
| Dashboard | `/` and Swagger UI at `/swagger-ui` |
| Auth | `JWT_SECRET` + `SUPERADMIN_TOKEN` from `~/.credentials` |
| Storage | SQLite `waxum.db` + `whatsapp_sessions/` under `/data/adb/waxum` |
| Boot | `/data/adb/service.d/91-waxum.sh` |

## Why cross-compile instead of running the release binary

The upstream release `waxum-*-linux-arm64` is linked against glibc, which
Android does not have (bionic). We rebuild from source with the Android NDK:

- the NDK's clang is used as C compiler, C++ compiler, archiver (`llvm-ar`) and
  linker for `aarch64-linux-android` (API 30)
- the Rust source comes from the submodule, never from a random checkout
- a static musl build also runs on Android, but needs a separate musl cross
  toolchain - the NDK path is faster and uses the platform libc directly

The NDK is discovered from `ANDROID_NDK_HOME` or `~/Android/Sdk/ndk/<latest>`.

## Build and deploy

```bash
git submodule update --init            # fetch the source
mise install                          # rustup/cargo + zig
mise run waxum-build                  # -> .build/waxum/aarch64-unknown-linux-musl/release/waxum
mise run waxum-install                # push, configure, start, verify
```

## Update

`mise run up` (alias `u`) does everything: submodule update, rebuild, redeploy,
plus the other services. Manually:

```bash
git submodule update --remote submodules/waxum
mise run waxum-build && mise run waxum-install
```

## Configuration

All config is code:

- `.env` (this repo): `WAXUM_PORT`
- `~/.credentials`: `WAXUM_JWT_SECRET`, `WAXUM_SUPERADMIN_TOKEN`
- `scripts/install/install-waxum.sh` writes `/data/adb/waxum/.env` and the boot
  script from those values - do not edit the phone config by hand

Pair a WhatsApp account from the dashboard (QR / phone code) after opening
`http://waxum.home.arpa`.
