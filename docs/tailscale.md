# Tailscale

Private mesh VPN so the phone is reachable from anywhere without opening any
router port. Free tier, no domain needed.

| | |
| --- | --- |
| Runs on | the phone, root daemon from `/data/adb/tailscale` |
| Binary | static arm64 build from `pkgs.tailscale.com` |
| Node name | `motog8power` |
| Tailnet | `bicolor-goanna.ts.net` (MagicDNS + HTTPS certs enabled) |
| State | `/data/adb/tailscale/tailscaled.state` |
| Socket | `/data/adb/tailscale/tailscaled.sock` |
| Boot | `/data/adb/service.d/90-tailscale.sh` |
| Setup | `mise run tailscale` (`scripts/install/install-tailscale.sh`) |

## Android routing fix

Android keeps the default route in a per-network table, and sockets without a
fwmark (like tailscaled's) do not see it - the daemon fails with
`connect: network is unreachable`. The fix is an extra routing rule:

```sh
ip rule add pref 51 from all lookup wlan0
```

The boot script re-adds it on every boot (idempotent). Remove it with
`ip rule del pref 51` if you ever need to.

## Login

Two ways:

- **Auth key**: `TAILSCALE_AUTH_KEY` in `~/.credentials`, used by
  `mise run tailscale`. Generate a *reusable* key in the admin console -
  single-use keys stop working after the first attempt.
- **Interactive**: run `tailscale up` (no key) and open the printed
  `https://login.tailscale.com/a/...` URL. This is how the phone was first
  registered.

## Access from another machine

Install Tailscale on that machine and log in to the same tailnet, e.g. on
Omarchy:

```sh
sudo pacman -S tailscale
sudo systemctl enable --now tailscaled
sudo tailscale up
```

Then every port of the phone is reachable on its tailnet name/IP - SSH
(`22`/`8022`), Caddy (`80`/`443`), AdGuard (`53`/`3000`), waxum (`3451`):

```sh
ssh root@motog8power
curl http://motog8power/
```

Notes:

- `--accept-dns=false` is set so Tailscale never touches the phone's own DNS
  (AdGuard Home stays authoritative).
- SELinux prints a health warning for Tailscale SSH; the regular sshd still
  works fine over the tailnet address.
