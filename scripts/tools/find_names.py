#!/usr/bin/env python3
"""Find friendly names for the devices in dhcp-reservations.local.

The reservation table is the source of truth and is rewritten in place.
For every device it tries, in order:

  1. the hostname the device reports in its DHCP lease (AdGuard Home)
  2. the HTTP <title> on port 80
  3. an open-port fingerprint (9100/631/515 -> printer, 5555 -> android,
     22 -> server, 443/3000 -> dns)

Only entries whose name is still a placeholder (device-<last octet>) are
updated, unless --force is given.

The file supports comments (#), empty lines, and space or tab separators:

    name<TAB>MAC<TAB>IP
"""

import argparse
import html
import re
import socket
import sys
import urllib.request

PLACEHOLDER = re.compile(r"^device-\d+$")


def read_table(path):
    rows = []
    with open(path) as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) < 3 or parts[1].count(":") != 5:
                continue
            rows.append({"name": parts[0], "mac": parts[1].lower(), "ip": parts[2]})
    return rows


def write_table(path, rows):
    with open(path, "w") as f:
        for row in rows:
            f.write(f"{row['name']}\t{row['mac']}\t{row['ip']}\n")


def slugify(text, limit=32):
    text = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return text[:limit].rstrip("-") or None


def http_title(ip, timeout=1.5):
    try:
        with urllib.request.urlopen(f"http://{ip}/", timeout=timeout) as r:
            data = r.read(8192).decode("utf-8", "ignore")
    except Exception:
        return None
    m = re.search(r"<title[^>]*>(.*?)</title>", data, re.I | re.S)
    return html.unescape(m.group(1)).strip() if m else None


def port_open(ip, port, timeout=0.4):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        return s.connect_ex((ip, port)) == 0
    finally:
        s.close()


def fingerprint(ip):
    if any(port_open(ip, p) for p in (9100, 631, 515)):
        return "printer"
    if port_open(ip, 5555):
        return "android"
    if port_open(ip, 22):
        return "server"
    if port_open(ip, 3000):
        return "dns"
    return None


def dhcp_hostnames(agh_url, user, password):
    import base64
    import json

    req = urllib.request.Request(agh_url + "/control/dhcp/status")
    req.add_header(
        "Authorization",
        "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode(),
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            status = json.load(r)
    except Exception:
        return {}
    out = {}
    for lease in status.get("leases") or []:
        host = (lease.get("hostname") or "").strip()
        if host and lease.get("mac"):
            out[lease["mac"].lower()] = host
    return out


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--file", default="dhcp-reservations.local")
    p.add_argument("--force", action="store_true", help="overwrite non-placeholder names")
    p.add_argument("--agh-url", default="http://192.168.15.188:3000")
    p.add_argument("--agh-user", default="admin")
    p.add_argument("--agh-password", default="")
    args = p.parse_args()

    rows = read_table(args.file)
    if not rows:
        print(f"no devices in {args.file}")
        return 1

    leases = dhcp_hostnames(args.agh_url, args.agh_user, args.agh_password)

    changed = 0
    for row in rows:
        if not args.force and not PLACEHOLDER.match(row["name"]):
            print(f"{row['ip']:<15} {row['name']} (kept)")
            continue

        found = None
        if row["mac"] in leases:
            found = slugify(leases[row["mac"]])
        if not found:
            title = http_title(row["ip"])
            if title:
                found = slugify(title)
        if not found:
            hint = fingerprint(row["ip"])
            if hint:
                found = f"{hint}-{row['ip'].rsplit('.', 1)[-1]}"

        if found and found != row["name"]:
            print(f"{row['ip']:<15} {row['name']} -> {found}")
            row["name"] = found
            changed += 1
        else:
            print(f"{row['ip']:<15} {row['name']} (no better name)")

    if changed:
        write_table(args.file, rows)
        print(f"{changed} name(s) updated in {args.file}")
    else:
        print(f"nothing to update in {args.file}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
