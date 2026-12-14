#!/usr/bin/env python3
"""Sync AdGuard Home DNS rewrites from a config file.

The config file is the source of truth; rewrites not in it are removed.
Format, one record per line:

    domain<TAB>answer

answer is an IP (A/AAAA) or a hostname (CNAME). ${VAR} is expanded from the
environment - .env is loaded by scripts/lib.sh. Comments (#) and empty lines
are ignored. Wildcards like *.local are supported by AdGuard Home, and exact
names take precedence over wildcards.

Usage: dns_rewrites.py --file dns-rewrites.conf --url http://IP:3000 \
           --user admin --password secret
"""

import argparse
import os
import re
import sys

from agh_api import agh_api


def read_config(path):
    records = {}
    with open(path) as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split(None, 1)
            if len(parts) != 2:
                continue
            domain, answer = parts[0], os.path.expandvars(parts[1].strip())
            if "$" in answer:
                print(f"warning: unresolved variable in {domain} -> {answer}")
            records[domain] = answer
    return records


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--file", required=True)
    p.add_argument(
        "--reservations",
        help="DHCP reservation table - every device also gets <name>.local and <name>.home.arpa",
    )
    p.add_argument("--url", required=True)
    p.add_argument("--user", required=True)
    p.add_argument("--password", required=True)
    p.add_argument(
        "--keep-extra",
        action="store_true",
        help="do not remove rewrites that are not in the file",
    )
    args = p.parse_args()

    def call(method, path, body=None):
        return agh_api(args.url, args.user, args.password, method, path, body)

    wanted = read_config(args.file)

    if args.reservations and os.path.exists(args.reservations):
        added = 0
        with open(args.reservations) as f:
            for line in f:
                line = line.split("#", 1)[0].strip()
                if not line:
                    continue
                parts = line.split()
                if len(parts) < 3:
                    continue
                name = re.sub(r"[^a-z0-9-]+", "-", parts[0].lower()).strip("-")
                ip = parts[2]
                if not name:
                    continue
                for zone in ("local", "home.arpa"):
                    fqdn = f"{name}.{zone}"
                    if fqdn not in wanted:
                        wanted[fqdn] = ip
                        added += 1
        print(f"derived {added} record(s) from {args.reservations}")

    current = {(r["domain"], r["answer"]): r for r in call("GET", "rewrite/list") or []}

    for (domain, answer), rec in current.items():
        if wanted.get(domain) != answer:
            if args.keep_extra and domain not in wanted:
                continue
            call("POST", "rewrite/delete", rec)
            print(f"  removed {domain} -> {answer}")

    for domain, answer in wanted.items():
        if current.get((domain, answer)):
            print(f"  {domain} -> {answer} (exists)")
        else:
            call("POST", "rewrite/add", {"domain": domain, "answer": answer})
            print(f"  {domain} -> {answer} (added)")

    total = len(call("GET", "rewrite/list") or [])
    print(f"{total} rewrites active")
    return 0


if __name__ == "__main__":
    sys.exit(main())
