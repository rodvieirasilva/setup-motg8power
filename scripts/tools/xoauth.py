#!/usr/bin/env python3
"""XOAUTH2 token helper for mbsync.

Reads accounts from a JSON file (XOAUTH_ACCOUNTS, default
~/.local/state/xoauth/accounts.json), refreshes the access token when needed
and prints it. Rotated refresh tokens are written back to the file.

accounts.json format::

    {
      "user@example.com": {
        "provider": "google" or "microsoft",
        "client_id": "...",
        "client_secret": "...",      # optional
        "refresh_token": "...",
        "token_endpoint": "https://...",
        "scopes": ["..."]
      }
    }

Usage: xoauth.py access <email> [--force]
"""

import fcntl
import json
import os
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

ACCOUNTS_FILE = os.environ.get(
    "XOAUTH_ACCOUNTS", os.path.expanduser("~/.local/state/xoauth/accounts.json")
)


def load():
    with open(ACCOUNTS_FILE) as f:
        return json.load(f)


def save(accounts):
    directory = os.path.dirname(os.path.abspath(ACCOUNTS_FILE)) or "."
    fd, tmp = tempfile.mkstemp(prefix=".accounts.", suffix=".tmp", dir=directory)
    try:
        os.chmod(tmp, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(accounts, f, indent=2)
        os.replace(tmp, ACCOUNTS_FILE)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def access(email, force=False):
    lock_path = ACCOUNTS_FILE + ".lock"
    lock_fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        accounts = load()
        data = accounts[email]
        if not force and data.get("access_token") and data.get("expires_at", 0) - 120 > time.time():
            return data["access_token"]
        form = {
            "client_id": data["client_id"],
            "grant_type": "refresh_token",
            "refresh_token": data["refresh_token"],
        }
        if data.get("client_secret"):
            form["client_secret"] = data["client_secret"]
        if data.get("scopes"):
            form["scope"] = " ".join(data["scopes"])
        req = urllib.request.Request(
            data["token_endpoint"],
            data=urllib.parse.urlencode(form).encode(),
            headers={"Content-Type": "application/x-www-form-urlencoded"},
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                body = json.load(resp)
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode(errors="replace")
            sys.stderr.write(f"token refresh failed for {email}: {exc.code} {detail}\n")
            raise SystemExit(1) from exc
        data["access_token"] = body["access_token"]
        data["expires_at"] = time.time() + int(body.get("expires_in", 3600))
        if body.get("refresh_token"):
            data["refresh_token"] = body["refresh_token"]
        accounts[email] = data
        save(accounts)
        return data["access_token"]
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


def main():
    args = sys.argv[1:]
    if len(args) < 2 or args[0] != "access":
        sys.exit(__doc__)
    print(access(args[1], force="--force" in args))


if __name__ == "__main__":
    main()
