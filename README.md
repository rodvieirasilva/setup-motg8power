# setup-motog8power

Turning a rooted **Motorola Moto G8 Power** into a home lab server.

|           |                                                                                               |
| --------- | --------------------------------------------------------------------------------------------- |
| Phone     | moto g(8) power (`sofiar`), Snapdragon 665, 6 cores, 4 GB RAM                                 |
| OS        | Android 11 (SDK 30), Magisk 31.1                                                              |
| Storage   | 49 GB on `/data`, 38 GB free                                                                  |
| Network   | `192.168.15.188` (Wi-Fi)                                                                      |
| adb       | `192.168.15.188:5555` (fixed port)                                                            |
| SSH       | `ssh -p 22 root@192.168.15.188` (from boot) / `ssh -p 8022 rvs@192.168.15.188` (after unlock) |
| DNS       | AdGuard Home on `192.168.15.188:53`, web UI on `:3000`                                        |
| Web       | `http(s)://dns.home.arpa` -> AdGuard UI via Caddy (`:80`/`:443`)                              |
| Tailscale | `motog8power` on your tailnet (mesh VPN, no open ports)                                       |

Details are in [docs/device-info.md](docs/device-info.md), regenerated from the phone with `mise run info`.

## Quick start

```bash
cp .env.example .env   # set phone IP and adb port
mise run connect      # adb connect + print model info
mise run info         # refresh docs/device-info.md from the phone
```

`.env` holds the real connection values and is gitignored.

## Phone access over adb

The phone is reached over Wi-Fi with adb. On first use it must be paired
(wireless debugging on Android 11+):

1. Phone: **Settings → Developer options → Wireless debugging → Pair device with pairing code**
2. On the computer:

   ```bash
   adb mdns services                       # find the _adb-tls-pairing port
   adb pair 192.168.15.188:<pairing-port>   # then type the 6-digit code
   adb connect 192.168.15.188:<connect-port>
   ```

After pairing, the connection port is all that is needed.

### Can the adb port be fixed? (yes)

By default the wireless debugging port is random and changes on every reboot.
With root (Magisk) it can be pinned:

```bash
mise run adb-port          # set service.adb.tcp.port=5555 now
mise run adb-port-persist  # keep it on every boot via Magisk service.d
```

`adb-port-persist` installs `/data/adb/service.d/99-adb-tcp.sh`, which runs as
root at boot and restarts adbd on port 5555. The host adb key must already be
authorized on the phone (`/data/misc/adb/adb_keys`).

> The phone IP is still assigned by DHCP. Reserve `192.168.15.188` for the
> phone's MAC on the router so the address never changes.

## Termux and SSH

**Termux app autostart:** no - Termux:Boot is not installed (Termux came from the
Play Store, so the F-Droid add-on cannot match its signature). sshd is started at
boot by a Magisk script instead.

**SSH:** enabled on two channels:

```bash
ssh -p 22 root@192.168.15.188       # root, key-only, works from boot (before unlock)
ssh -p 8022 rvs@192.168.15.188      # Termux user, key or password, after unlock
su                                 # inside the 8022 session: root (Magisk allows Termux)
```

- Port 22 runs a root sshd from `/data/adb` (readable before unlock) with its
  own host keys and `authorized_keys` - the phone works headless after a reboot
- Port 8022 is Termux's sshd; the login name is cosmetic - every login lands in
  the Termux user session, where `su` gives root without a prompt
- `mise run ssh` sets both up
- sshd starts at boot from `/data/adb/service.d/98-sshd.sh`
- Termux is exempted from battery optimization so sshd keeps running
- Config drop-in: `$PREFIX/etc/ssh/sshd_config.d/10-android.conf`
  (`StrictModes no` - Android's `/data` is group-writable, `PasswordAuthentication yes`, `Port 8022`)
- The Termux password lives in `.env` (`MOTOG8POWER_SSH_PASSWORD`) and is stored
  on the phone in `~/.termux_authinfo`

Check the status from the computer with `mise run termux`.

## DNS (AdGuard Home)

AdGuard Home runs on the phone as root from `/data/adb/adguardhome`:

- DNS on port **53** (UDP+TCP) - the default port, so the router accepts it
- Web UI on port **3000** (`MOTOG8POWER_DNS_UI_*` in `.env`)
- Upstreams: Cloudflare and Google over DoH, DNSSEC on
- Encrypted DNS for clients: DoH on `:8443`, DoT/DoQ on `:853` (self-signed
  cert in `/data/adb/adguardhome/tls`, enabled with `configure-adguard.sh --tls`)
- Custom records: `dns-rewrites.conf` - `domain<TAB>answer`, `${VAR}` expanded
  from `.env`, wildcards supported (`*.local`), exact names win. AdGuard Home
  has no authoritative zones (no SOA/NS) - this file replaces them.
- Per-client policies: `dns-client-filters.conf` - `client <name> <id...>`
  and `rule <client> <rule>`; rules are scoped with `$client=` (e.g. the TV
  gets LAN-only DNS). Hand-written custom rules are preserved.
- Every device in the DHCP reservation table also gets `<name>.local` and
  `<name>.home.arpa` records; `vivo`/`router` point to the gateway
- Starts at boot from `/data/adb/service.d/96-adguardhome.sh`
- Go needs a CA bundle on Android: `SSL_CERT_DIR=/system/etc/security/cacerts`

All configuration lives in code here - no UI changes needed:

| Script                                               | Purpose                                                        |
| ---------------------------------------------------- | -------------------------------------------------------------- |
| `scripts/install-adguard.sh`                         | install/update the binary, first-run setup, boot script        |
| `scripts/configure-adguard.sh`                       | upstreams, DNSSEC, rewrites, client policies, optional `--tls` |
| `scripts/dns_rewrites.py`                            | sync `dns-rewrites.conf` (custom records) into AdGuard Home    |
| `scripts/client_filters.py`                          | sync `dns-client-filters.conf` (clients + per-client rules)    |
| `scripts/configure-dhcp.sh` + `scripts/dhcp_sync.py` | AdGuard Home DHCP synced from `dhcp-reservations.local`        |
| `scripts/find-names.sh` + `scripts/find_names.py`    | discover device names and update the reservation table         |
| `scripts/test-dns.sh`                                | resolve checks against the phone                               |
| `scripts/test-router-dns.sh`                         | check which DNS the router hands out via DHCP                  |
| `scripts/check-adguard.sh`                           | process/ports/version/rewrites                                 |

### DHCP

To turn off the router's DHCP without devices changing IPs, AdGuard Home can
serve DHCP instead. `dhcp-reservations.local` (gitignored - it contains MAC
addresses) is the **single source of truth**:

```text
dhcp-reservations.local          name<TAB>MAC<TAB>IP
   |  mise run find-names        fills placeholder names (device-<n>)
   |                            from DHCP hostnames, HTTP titles, port hints
   |  mise run dhcp-config       syncs the table into AdGuard Home DHCP
   v
AdGuard Home DHCP
```

The file supports comments (`#`), empty lines and space or tab separators.
Edit it by hand or let `find-names` update it, then run `dhcp-config`.
Enable the DHCP server with `./scripts/configure/configure-dhcp.sh --enable` after
disabling the router's DHCP.

## Web frontend (Caddy)

Caddy runs on the phone on ports **80** and **443**:

- `dns.home.arpa` -> AdGuard Home UI (`127.0.0.1:3000`), on both http and https
- Config as code: `caddy/Caddyfile`, deployed by `mise run caddy-install`
  (also validates the file and restarts Caddy through process-compose)
- HTTPS uses Caddy's internal CA - install
  `/data/adb/caddy/data/caddy/pki/authorities/local/root.crt` on clients that
  should trust it (otherwise the browser warns)
- `mise run caddy-status` / `mise run caddy-test` check it

Note: AdGuard Home's own DoH server moved to port **8443** so Caddy can own 443.

### Server mode

The screen lock was removed (Settings → Security → Screen lock → None) so
Android auto-unlocks its encrypted storage at boot and both SSH servers start
without human interaction. Trade-off: anyone with physical access to the phone
can read its data - acceptable for a home lab server, not for a phone carried
around.

### Boot sequence (Magisk `service.d`)

Everything long-running is supervised by **process-compose** (YAML in
`process-compose/`, installed by `mise run process-compose-install`). Only what
must survive process-compose itself lives in Magisk's `service.d`:

| Script                  | Role                                                               |
| ----------------------- | ------------------------------------------------------------------ |
| `80-process-compose.sh` | the supervisor - starts every service in the YAML                  |
| `96-health-guard.sh`    | watchdog - restarts AdGuard/process-compose, sends WhatsApp alerts |
| `97-root-sshd.sh`       | recovery SSH (root sshd from `/data/adb`, before unlock)           |
| `98-sshd.sh`            | recovery SSH (Termux sshd, after unlock)                           |
| `99-adb-tcp.sh`         | adb over TCP 5555 (recovery when the OS UI is unusable)            |

Installers must not add a boot script for a service process-compose owns:
`install_boot_script` in `scripts/lib.sh` is reserved for the rows above, and
the service installers remove legacy copies when process-compose is running.

### Boot visuals

The boot logo, the unlocked-bootloader warning, the boot animation and the
"Phone is starting…" message are themed after the RJ romantic palette -
see [docs/custom-boot.md](docs/custom-boot.md). `mise run boot-install` applies
it, `boot-restore` undoes it, `boot-status` shows what is applied.

## mise tasks

| Task                            | What it does                                        |
| ------------------------------- | --------------------------------------------------- |
| `mise run connect`              | Connect over adb, print model/Android version       |
| `mise run info`                 | Collect device details into `docs/device-info.md`   |
| `mise run adb-port`             | Pin adb to port 5555 for this boot                  |
| `mise run adb-port-persist`     | Pin adb to port 5555 on every boot                  |
| `mise run boot-install`         | Theme the boot visuals (logo, animation, strings)   |
| `mise run boot-status`          | Show which boot visual customizations are applied   |
| `mise run boot-restore`         | Restore the stock boot visuals                      |
| `mise run termux`               | Check Termux boot startup and sshd status           |
| `mise run ssh`                  | Enable SSH (keys, password, starts at boot)         |
| `mise run dns-install`          | Install/update AdGuard Home                         |
| `mise run dns-config`           | Apply DNS upstreams, DNSSEC and rewrites            |
| `mise run dns-status`           | Check AdGuard Home on the phone                     |
| `mise run dns-test`             | Test DNS resolution through the phone               |
| `mise run dhcp-config`          | Sync AdGuard Home DHCP reservations                 |
| `mise run find-names`           | Discover names for reserved devices                 |
| `mise run caddy-install`        | Install/update Caddy and deploy the Caddyfile       |
| `mise run caddy-status`         | Check Caddy on the phone                            |
| `mise run caddy-test`           | Test `dns.home.arpa` on 80 and 443                  |
| `mise run health`               | Check services, AdGuard DNS, process-compose, guard |
| `mise run health-fix`           | Same check, restarting whatever is down             |
| `mise run health-guard-install` | Install the on-phone watchdog (WhatsApp alerts)     |
| `mise run waxum-build`          | Cross-build waxum (static arm64) from the submodule |
| `mise run waxum-install`        | Deploy waxum to the phone and start it              |
| `mise run router-test`          | Check the DNS the router hands out                  |
| `mise run up` (alias `u`)       | Update everything and run checks                    |
| `mise run fmt`                  | Format shell, python, markdown and yaml             |
| `mise run lint`                 | Lint shell, python, markdown and yaml               |
| `mise run dupes`                | Find duplicated code (jscpd)                        |
| `mise run qa`                   | Lint everything and check for duplication           |
| `mise run gitleaks`             | Scan the repo for secrets                           |

## Repo layout

```text
scripts/
├── lib.sh        shared bash helpers (.env, adb, AdGuard API, process-compose)
├── setup/        one-time device bring-up (ssh, adb port, boot visuals, debloat)
├── install/      deploy/update one service on the phone (install-*)
├── build/        cross-build binaries for the phone (build-*)
├── configure/    tune a deployed service (configure-*)
├── check/        read-only status and info (check-*, collect-*, connect)
├── test/         assertions - exit non-zero on failure (test-*)
├── ops/          daily operations (up, wait, find-names)
├── phone/        daemons and helpers that run ON the phone
└── tools/        python helpers used by the bash scripts
caddy/Caddyfile     web frontend config (dns.home.arpa -> AdGuard UI)
dns-rewrites.conf   custom DNS records (domain -> answer)
submodules/waxum   waxum source (git submodule, cross-built for the phone)
docs/              setup notes (device info, telegram-mcp, waxum)
.env.example        template for .env (real values live in .env, gitignored)
mise.toml           tasks and tools
ruff.toml           python lint/format rules
.jscpd.json         duplication check config
.gitleaks.toml      secret scanning config
.github/workflows/  CI (qa, gitleaks)
```

Naming rule: `scripts/<area>/<verb>-<object>.sh`. The area is the lifecycle
stage (`setup`, `install`, `build`, `configure`, `check`, `test`, `ops`), the
file starts with the verb (`install-`, `configure-`, `build-`, `check-`,
`test-`). Daemons in `phone/` are named after the service they run (`waxum`,
`mail-sync`, `health-guard`).
