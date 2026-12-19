#!/usr/bin/env python3
"""Sync per-client DNS policies (clients + filtering rules) into AdGuard Home.

The config file is the source of truth for the managed rules. Format:

    client <name> <id>[,<id>...]
    rule   <client> <AdGuard filtering rule>

`client` entries are created (or their ids updated) through the AdGuard API.
`rule` entries are written as custom rules scoped with "$client=<name>",
inside a marked block so hand-written rules are preserved:

    ! BEGIN setup-motog8power client filters (generated - do not edit)
    ||*^$client=philips-tv
    ...
    ! END setup-motog8power client filters

Running it twice is a no-op the second time.

Usage: client_filters.py --file dns-client-filters.conf --url http://IP:3000 \
           --user admin --password secret [--dry-run]
"""

import argparse
import sys

from agh_api import agh_api

BEGIN = "! BEGIN setup-motog8power client filters (generated - do not edit)"
END = "! END setup-motog8power client filters"


def read_config(path):
    clients = {}
    rules = []
    with open(path) as f:
        for n, line in enumerate(f, 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split()
            if parts[0] == "client" and len(parts) >= 3:
                ids = [i for chunk in parts[2:] for i in chunk.split(",") if i]
                clients[parts[1]] = ids
            elif parts[0] == "rule" and len(parts) >= 3:
                rules.append((parts[1], parts[2]))
            else:
                print(f"warning: {path}:{n}: ignored: {line}", file=sys.stderr)
    return clients, rules


def client_body(name, ids):
    return {
        "name": name,
        "ids": ids,
        "use_global_settings": True,
        "filtering_enabled": True,
        "parental_enabled": False,
        "safebrowsing_enabled": False,
        "use_global_blocked_services": True,
        "blocked_services": [],
        "upstreams": [],
        "tags": [],
    }


def sync_clients(call, clients):
    current = {
        c.get("name"): c
        for c in ((call("GET", "clients") or {}).get("clients") or [])
        if c.get("name")
    }
    for name, ids in clients.items():
        body = client_body(name, ids)
        if name not in current:
            print(f"client {name}: add {ids}")
            call("POST", "clients/add", body)
        elif sorted(current[name].get("ids") or []) != sorted(ids):
            print(f"client {name}: update ids -> {ids}")
            call("POST", "clients/update", {"name": name, "data": body})
        else:
            print(f"client {name}: up to date")


def managed_rules(clients, rules):
    lines = [BEGIN]
    for client, rule in rules:
        if client not in clients:
            print(f"warning: rule for undefined client {client}: {rule}", file=sys.stderr)
            continue
        sep = "," if "$" in rule else "$"
        lines.append(f"{rule}{sep}client={client}")
    lines.append(END)
    return lines


def sync_rules(call, clients, rules):
    status = call("GET", "filtering/status") or {}
    current = status.get("user_rules") or []
    kept = []
    inside = False
    for rule in current:
        s = rule.strip()
        if s == BEGIN:
            inside = True
        elif s == END:
            inside = False
        elif not inside:
            kept.append(rule)
    if inside:
        print(
            "warning: unterminated managed block - everything after BEGIN was replaced",
            file=sys.stderr,
        )
    new = kept + managed_rules(clients, rules)
    if new == current:
        print("filtering rules: up to date")
        return
    print(f"filtering rules: {len(current)} -> {len(new)}")
    call("POST", "filtering/set_rules", {"rules": new})


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--file", required=True)
    p.add_argument("--url", required=True)
    p.add_argument("--user", required=True)
    p.add_argument("--password", required=True)
    p.add_argument("--dry-run", action="store_true", help="print what would change, write nothing")
    args = p.parse_args()

    clients, rules = read_config(args.file)
    if not clients:
        print("no clients in the config file", file=sys.stderr)
        return 1

    def call(method, path, body=None):
        if args.dry_run and method != "GET":
            print(f"dry-run: {method} {path} {body}")
            return None
        return agh_api(args.url, args.user, args.password, method, path, body)

    sync_clients(call, clients)
    sync_rules(call, clients, rules)
    return 0


if __name__ == "__main__":
    sys.exit(main())
