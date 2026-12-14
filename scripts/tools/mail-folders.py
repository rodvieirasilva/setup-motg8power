#!/usr/bin/env python3
"""Choose which IMAP mailboxes to archive per account.

Usage: mail-folders.py ACCOUNTS_JSON XOAUTH_PY

Prints one TSV line per account: ``<account>\\t<pattern> [<pattern>...]``,
each pattern ready for mbsync's ``Patterns`` option.

- Gmail-like servers (a mailbox with the \\All attribute): only \\All, \\Junk
  and \\Trash. All Mail already contains INBOX, Sent and every label folder,
  so syncing those again would store most messages 2-3 times.
- every other account: ``*`` - all mailboxes, including ones created later.
- on error: ``*`` as well, so a deploy never silently drops folders.
"""

import imaplib
import json
import os
import re
import subprocess
import sys

LIST_RE = re.compile(r'^\((?P<attrs>[^)]*)\) (?P<delim>"[^"]*"|NIL) (?P<name>.*)$')
SPECIAL = ("\\All", "\\Junk", "\\Trash")


def unquote(name: str) -> str:
    if name.startswith('"') and name.endswith('"'):
        name = name[1:-1].replace('\\"', '"').replace("\\\\", "\\")
    return name


def pattern(name: str) -> str:
    # mbsync splits Patterns on spaces; quote names that contain one.
    if any(c in name for c in " \t"):
        return '"' + name.replace('"', "") + '"'
    return name


def main() -> int:
    with open(sys.argv[1]) as fh:
        accounts = json.load(fh)
    xoauth = sys.argv[2]
    env = {**os.environ, "XOAUTH_ACCOUNTS": sys.argv[1]}
    for user, cfg in accounts.items():
        chosen = ["*"]
        try:
            token = subprocess.check_output([xoauth, "access", user], text=True, env=env).strip()
            conn = imaplib.IMAP4_SSL(cfg["host"], 993)
            conn.authenticate(
                "XOAUTH2",
                lambda _, u=user, t=token: f"user={u}\x01auth=Bearer {t}\x01\x01",
            )
            _, data = conn.list()
            conn.logout()
            special = {}
            for line in data:
                match = LIST_RE.match(line.decode())
                if not match:
                    continue
                attrs = match.group("attrs").split()
                if "\\Noselect" in attrs:
                    continue
                for attr in SPECIAL:
                    if attr in attrs:
                        special[attr] = unquote(match.group("name"))
            if "\\All" in special:
                chosen = [special[a] for a in SPECIAL if a in special]
        except Exception as exc:  # noqa: BLE001 - fall back to everything
            print(f"mail-folders: {user}: {exc}", file=sys.stderr)
        print(user + "\t" + " ".join(pattern(c) for c in chosen))
    return 0


if __name__ == "__main__":
    sys.exit(main())
