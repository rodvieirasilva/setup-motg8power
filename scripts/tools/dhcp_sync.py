#!/usr/bin/env python3
"""Sync AdGuard Home's DHCP config and static leases from a reservation table.

The reservation table is local data (MAC addresses) and must never be
committed. One device per line:

    hostname<TAB>MAC<TAB>IP[<TAB>anything]

The router's DHCP client list page exports exactly this shape. The header
line and lines without a MAC are ignored.
"""

import argparse
import sys

from agh_api import agh_api


def read_reservations(path):
    leases = {}
    with open(path) as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) < 3:
                continue
            host, mac, ip = parts[0], parts[1], parts[2]
            if mac.count(":") != 5:
                continue
            if host in ("N/A", "") or host == ip:
                host = ""
            leases.setdefault(mac.lower(), {"mac": mac.lower(), "ip": ip, "hostname": host})

    # AdGuard Home requires unique hostnames in static leases
    seen = {}
    for lease in leases.values():
        host = lease["hostname"]
        if not host:
            continue
        if host in seen:
            seen[host] += 1
            lease["hostname"] = f"{host}-{seen[host]}"
        else:
            seen[host] = 1
    return leases


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--file", required=True, help="reservation table")
    p.add_argument("--url", required=True, help="AdGuard Home base URL")
    p.add_argument("--user", required=True)
    p.add_argument("--password", required=True)
    p.add_argument("--enable", action="store_true", help="turn the DHCP server on")
    p.add_argument("--disable", action="store_true", help="turn the DHCP server off")
    p.add_argument("--gateway", default="192.168.15.1")
    p.add_argument("--mask", default="255.255.255.0")
    p.add_argument("--range-start", default="192.168.15.200")
    p.add_argument("--range-end", default="192.168.15.250")
    p.add_argument("--lease", type=int, default=43200, help="lease seconds (default 12h)")
    p.add_argument("--interface", default="wlan0")
    args = p.parse_args()

    def call(method, path, body=None):
        return agh_api(args.url, args.user, args.password, method, path, body)

    leases = read_reservations(args.file)
    skipped_gw = [m for m, lease in leases.items() if lease["ip"] == args.gateway]
    for mac in skipped_gw:
        del leases[mac]
    if skipped_gw:
        print(f"skipped {len(skipped_gw)} entr(ies) for the gateway {args.gateway} (implicit)")

    status = call("GET", "dhcp/status") or {}
    if args.enable:
        enabled = True
    elif args.disable:
        enabled = False
    else:
        enabled = bool(status.get("enabled"))

    print(f"reservations: {len(leases)} devices from {args.file}")
    print(
        f"range {args.range_start}-{args.range_end}, gateway {args.gateway}, "
        f"lease {args.lease}s, interface {args.interface}, enabled {enabled}"
    )

    call(
        "POST",
        "dhcp/set_config",
        {
            "enabled": enabled,
            "interface_name": args.interface,
            "v4": {
                "gateway_ip": args.gateway,
                "subnet_mask": args.mask,
                "range_start": args.range_start,
                "range_end": args.range_end,
                "lease_duration": args.lease,
                "icmp_timeout_msec": 0,
                "options": [],
            },
            "v6": {"range_start": "", "lease_duration": 86400, "options": []},
        },
    )

    status = call("GET", "dhcp/status") or {}
    current = {lease["mac"].lower(): lease for lease in (status.get("static_leases") or [])}

    for mac, lease in leases.items():
        cur = current.get(mac)
        if (
            cur
            and cur.get("ip") == lease["ip"]
            and (cur.get("hostname") or "") == lease["hostname"]
        ):
            print(f"  {mac} -> {lease['ip']} {lease['hostname']} (exists)")
            continue
        try:
            if cur:
                call("POST", "dhcp/remove_static_lease", cur)
            call("POST", "dhcp/add_static_lease", lease)
            print(f"  {mac} -> {lease['ip']} {lease['hostname']} ({'updated' if cur else 'added'})")
        except Exception as e:
            print(f"  {mac} -> {lease['ip']} FAILED: {e}")

    for mac, lease in current.items():
        if mac not in leases:
            try:
                call("POST", "dhcp/remove_static_lease", lease)
                print(f"  {mac} -> {lease['ip']} (removed, not in table)")
            except Exception as e:
                print(f"  {mac} remove FAILED: {e}")

    status = call("GET", "dhcp/status") or {}
    print(
        f"DHCP enabled: {status.get('enabled')}, "
        f"static leases: {len(status.get('static_leases') or [])}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
