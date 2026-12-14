# Mail backup (mbsync + Thunderbird tokens)

The phone archives every mailbox (Gmail, Microsoft, IMAP) into a Maildir on
its own storage, so the backup lives on the always-on homelab device instead
of on a laptop.

| | |
| --- | --- |
| Fetcher | `mbsync` (isync) built on the phone from `submodules/isync` |
| Auth | OAuth2/XOAUTH2 with refresh tokens taken from Thunderbird |
| Schedule | cron every 15 minutes (`mail-sync.crontab`) |
| Archive | `~/mailbackup/Maildir/<account>/` (Termux home on the phone) |
| State | `~/mailbackup/state/{status,mail-sync.log,last-alert}` |
| Alerts | WhatsApp via waxum to the homelab group when a sync fails |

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
```

`mail-tokens` reads a Thunderbird source, first usable wins:

- a local Thunderbird profile (`--profile DIR`, or the one in `profiles.ini`)
- the Thunderbird container on the NAS (`--container NAME`, needs `NAS_*` in
  `~/.credentials`)

`mailbackup/` is gitignored - it contains live refresh tokens.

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
