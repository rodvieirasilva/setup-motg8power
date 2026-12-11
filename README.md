# setup-motg8power

Turning a rooted **Motorola Moto G8 Power** into a home lab server.

| | |
| --- | --- |
| Phone | moto g(8) power (`sofiar`), Snapdragon 665, 6 cores, 4 GB RAM |
| OS | Android 11 (SDK 30), Magisk 31.1 |
| Storage | 49 GB on `/data`, 38 GB free |
| Network | `192.168.15.188` (Wi-Fi) |
| adb | `192.168.15.188:5555` (fixed port) |
| SSH | `ssh -p 22 root@192.168.15.188` (from boot) / `ssh -p 8022 rvs@192.168.15.188` (after unlock) |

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

## mise tasks

| Task | What it does |
| --- | --- |
| `mise run connect` | Connect over adb, print model/Android version |
| `mise run info` | Collect device details into `docs/device-info.md` |
| `mise run adb-port` | Pin adb to port 5555 for this boot |
| `mise run adb-port-persist` | Pin adb to port 5555 on every boot |
| `mise run termux` | Check Termux boot startup and sshd status |
| `mise run ssh` | Enable SSH (keys, password, starts at boot) |
| `mise run gitleaks` | Scan the repo for secrets |

## Repo layout

```text
scripts/            helper scripts used by the mise tasks
docs/device-info.md generated details from the phone
.env.example        template for .env (real values live in .env, gitignored)
mise.toml           tasks and tools
.gitleaks.toml      secret scanning config
.github/workflows/  CI (gitleaks)
```
