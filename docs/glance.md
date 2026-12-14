# Glance dashboard

The phone's dashboard, served as `home.arpa` (plus `motog8power.home.arpa`,
`local.home.arpa`, `lab.home.arpa`, `rj.home.lab`).

| | |
| --- | --- |
| Runs on | the phone: `/data/adb/glance` (`glance` + `phone-status`) |
| Source | official `linux/arm64` release from `glanceapp/glance` (static Go build - runs on Android) |
| Stats helper | `phone-status` release from `rodvieirasilva/phone-status` (Go, reads Android sysfs/proc) |
| Config | `glance/glance.yml` (theme, widgets), `glance/phone-status.toml` (stats server, WhatsApp watcher and alert channels) |
| Logo | `glance/assets/rj-logo.svg` (RJ mark, also the favicon) |
| Ports | Glance `8085`, phone-status `8089` |
| Access | via Caddy on `home.arpa` (`:80`/`:443`) |
| Boot | `/data/adb/service.d/89-glance.sh` |
| Build | `mise run glance-build` |
| Deploy | `mise run glance-install` |

## Widgets

- **motog8power** - battery %, status, temperature, current, voltage; uptime;
  CPU % + temperature + cores; load (with % of cores); RAM; `/data`; Wi-Fi
  signal; network totals.
- **Services** - TCP check per port (SSH 22/8022, DNS 53, Caddy 80/443,
  AdGuard UI 3000, waxum 3451, telegram-mcp 8765, Glance 8085).
- **Updates** - each service's installed version against its latest GitHub
  release (AdGuard Home, Caddy, Glance, waxum, telegram-mcp). The **Run
  update** button POSTs `/update`, which Caddy routes to phone-status; that
  runs the on-phone updater (`~/bin/update-all.sh`, configured in
  `glance/phone-status.toml`) and `/update/status` shows its log.
- **Bookmarks** and a clock.

## WhatsApp: /status and battery alerts

`phone-status serve` also answers the homelab group on WhatsApp, through the
waxum session `rodrigo`:

- **/status** - a message that is exactly `/status` (`command_match = "exact"`)
  in the homelab group (`120363415340426189@g.us`) gets a snapshot reply:
  health, battery, CPU/load, RAM, disk, services up/down, pending updates by
  name, mail (last sync, next run, mbsync update), UBack (running progress or
  last success) and uptime. waxum posts messages to
  `http://127.0.0.1:8089/webhook/waxum`; `register_webhook = true` makes
  phone-status register that webhook at startup.
- **Battery alerts** - every 10 minutes the battery is sampled; at or below
  20% a message goes to every configured `[[alerts.channels]]` (here one
  waxum channel, which inherits url/session/token/group from `[waxum]`), at
  most once per 6h, never between 23:00 and 07:00.
- **Update runs** - the Updates widget shows `updater: running since ...` or
  the last result (`finished 12:03:11 in 1m2s (exit 0)`), and with
  `notify_update = "always"` the end of a run is also sent to the alert
  channels. Glance is pull-based: it renders what `/stats` exposes, it cannot
  send the notification itself.
- **Run update** opens a new tab on `/update/live`: a full-screen page that
  follows the log as the run happens (`/update/log?offset=` chunks). Through
  Caddy, `/update*` goes to phone-status, so the tab is just `home.arpa/update/live`.

Both are configured in `glance/phone-status.toml`. Messages are signed with a
sender tag (`[waxum] prefix`, default `@phone-status`) because the waxum
session is shared with other services - the mail backup's alerts use
`@mail` (`ALERT_PREFIX`).

Times on the dashboard ("last success", "next run", "checked") are rendered by
Glance's own JS from epoch timestamps (`data-dynamic-relative-time`), so they
use the browser's clock and read the same in any timezone. The boot script also
exports `TZ` from the phone's `persist.sys.timezone` for the absolute times in
the CLI, `/status` replies and logs. The waxum token is not in
the repo: the boot script `/data/adb/service.d/89-glance.sh` reads
`SUPERADMIN_TOKEN` from `/data/adb/waxum/.env` and exports it as
`PHONE_STATUS_WAXUM_TOKEN` (it also exports `SSL_CERT_DIR`, which Go needs on
Android for https release checks).

The theme uses the "Blue Romantic" palette from `rodvieirasilva.github.io`.

## Version files

`build-glance.sh` / `build-waxum.sh` write a `VERSION` file from the
submodule's `git describe`; the installers copy it next to the binaries
(`/data/adb/glance/VERSION`, `/data/adb/waxum/VERSION`), so the dashboard can
compare against upstream releases without git on the phone.

## Notes

- The Termux package count shows `n/a` from inside the daemon (the nested
  `su` check is not reliable there); the updater still upgrades Termux.
- The update button is unauthenticated - anyone on the LAN or tailnet can
  trigger it.
