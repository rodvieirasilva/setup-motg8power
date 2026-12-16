# Mail backup (mbsync + Thunderbird tokens)

The phone archives every mailbox (Gmail, Microsoft, IMAP) into a Maildir on
its own storage, so the backup lives on the always-on homelab device instead
of on a laptop.

| | |
| --- | --- |
| Fetcher | `mbsync` (isync) built on the phone from `submodules/isync` |
| Auth | OAuth2/XOAUTH2 with refresh tokens taken from Thunderbird |
| Schedule | cron every 15 minutes in Termux, which starts the sync as root (`mail-sync.crontab`); the dedupe runs every 6 hours |
| Parallel | 2 accounts at a time (`MAIL_BATCH`), 32 IMAP commands in flight each (`PipelineDepth`) |
| Archive | `/data/adb/mailbackup/Maildir/<account>/` (root-only, so UBack can back it up) |
| State | `/data/adb/mailbackup/state/{status,mail-sync.log,last-alert}` |
| Alerts | WhatsApp via waxum to the homelab group when a sync fails |

## Why root

UBack is a root backup app: its staging runs through `su`, and it can read
root-only paths such as `/data/adb`, but not Termux's private storage
(SELinux app isolation). The archive therefore lives in `/data/adb/mailbackup`,
`mbsync` runs as root, and only the 15-minute cron trigger stays in Termux:

```cron
*/15 * * * * su -c /data/adb/mailbackup/run-mail-sync.sh
```

## What is archived

Every mailbox of every account (`Patterns *`, `Create Near` - new server
folders are mirrored locally, nothing is ever removed). For Gmail this means
All Mail *and* every label folder: the same message is stored once per label,
which is what preserves the label structure. `mail-dedupe.sh` runs `fclones`
on a schedule and replaces identical message files with hardlinks, so the
phone pays once per unique message while the structure stays complete.

## Hardlink dedupe

Gmail's label folders store the same message many times. `mail-dedupe.sh`
(installed to `/data/adb/mailbackup/bin`, cron every 6 hours) runs `fclones`
over `cur/` and `new/` only - never `tmp/`, dotfiles or empty files - with a
persistent hash cache in `state/cache`, replacing identical files with
hardlinks. It waits on the same flock as the sync, so it never runs while
mbsync is writing; mbsync only creates/renames/deletes names, so shared inodes
are safe.

`fclones` has no ARM64 release and no Termux package; it is cross-built on the
host from crates.io:

```bash
rustup target add aarch64-unknown-linux-musl   # once
CC_aarch64_unknown_linux_musl="zig cc -target aarch64-linux-musl" \
CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld \
cargo install fclones --locked --target aarch64-unknown-linux-musl --root .build/fclones
```

(`zig` provides the C compiler blake3 wants; `llvm-ar` is in the Rust toolchain.)
The binary is gitignored - `install-mailbackup.sh` pushes it when present.

## Why mbsync and not Thunderbird on the phone

Thunderbird is a GUI (Gecko) application: it needs a display and hundreds of
MB of RAM to do what `mbsync` does natively in a few MB. Thunderbird stays on
the NAS/desktop where it is used to sign in; the phone only fetches mail.

## Tokens

`accounts.json` holds, per account, the OAuth client id and a **refresh
token**. Access tokens are short-lived (~1h) and are refreshed on demand by
`scripts/tools/xoauth.py`.

Refresh tokens are long-lived but not forever:

- **Google:** expire after ~6 months of inactivity, or when the password
  changes / access is revoked
- **Microsoft:** the grant expires after ~90 days of inactivity, or when the
  password changes or sessions are revoked

If mbsync keeps running, the tokens keep renewing. If the backup is idle for
months, sign in again in Thunderbird and re-run `mise run mail-tokens`.

## Workflow

```bash
mise run mbsync-install      # build isync + XOAUTH2 plugin on the phone (first time)
mise run mail-tokens        # extract tokens from Thunderbird -> mailbackup/accounts.json
mise run mailbackup-install  # deploy to the phone, install cron, run once
mise run mailbackup-status  # cron, last status, message count, update check
mise run mail-check        # validate a sample of the archive (readable, mail-like)
```

`mail-tokens` reads a Thunderbird source, first usable wins:

- a local Thunderbird profile (`--profile DIR`, or the one in `profiles.ini`)
- the Thunderbird container on the NAS (`--container NAME`, needs `NAS_*` in
  `~/.credentials`)

`mailbackup/` is gitignored - it contains live refresh tokens.

`mise run mailbackup-install` copies an existing `~/mailbackup/Maildir` into
`/data/adb/mailbackup/Maildir` (verifying file count and bytes) and keeps the
source. Remove the old tree once the new sync is confirmed:

```bash
adb shell su -c 'rm -rf /data/data/com.termux/files/home/mailbackup/Maildir'
```

## What stays in Termux (and why it is not backed up)

Only the cron trigger (Termux's crontab), its log (`state/cron.log`) and the
mbsync build id stay in `~/mailbackup`. They are reproducible from this repo
(`mise run mailbackup-install`) or disposable, so UBack backs up nothing from
Termux itself. The same goes for `~/.ssh/authorized_keys` and
`~/.termux/start-sshd.sh`, which `mise run ssh` regenerates.

Why not just back them up: UBack's `su` child inherits the app's SELinux MLS
categories (`s0:c35,...`), while Termux's data carries its own
(`s0:c22,...`) - one differing category is enough to block access. `/data/adb`
is `s0`, which is exactly why the archive lives there.

## Why mbsync is compiled

No usable prebuilt binary exists for Termux:

- the Termux `isync` package is built **without SASL** (`-HAVE_LIBSASL`), so
  XOAUTH2 is impossible
- Termux's `libsasl` has no XOAUTH2 plugin

So `mise run mbsync-install` compiles `cyrus-sasl-xoauth2` and isync (with
`--with-sasl`) on the phone. The Android/bionic fix (`%n` format strings abort
the process on Android) lives in the isync fork:
[rodvieirasilva/isync](https://github.com/rodvieirasilva/isync), branch
`android`.

## Updates

`mise run up` checks mbsync on the phone against the repo submodule and
rebuilds only when they differ (see `scripts/check/status-mailbackup.sh
--update-check`). The submodule points at the fork
`rodvieirasilva/isync` (branch `android`, upstream plus the Android fix);
`cyrus-sasl-xoauth2` is unmodified upstream.

## Failure alerts

When a sync fails (expired token, network) `mail-sync.sh`:

1. writes the error to `state/status` and the log
2. checks every account's token so the alert names the dead logins
3. sends one WhatsApp message through waxum
   (`POST /api/v1/sessions/<session>/messages/text`) to the homelab group,
   at most once per `MAIL_ALERT_COOLDOWN` (default 6h)

The message tells you to sign in again in Thunderbird and re-run
`mise run mail-tokens` + `mise run mailbackup-install`.
