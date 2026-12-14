#!/usr/bin/env python3
"""Rewrite Termux's compiled-in prefix in a binary, in place.

Replaces NUL-terminated strings starting with /data/data/com.termux/files/usr
by /data/adb/sshd, keeping the file size identical (the remainder of each
string is padded with NULs).

Usage: patch_termux_prefix.py FILE [FILE...]
"""

import sys

OLD = b"/data/data/com.termux/files/usr"
NEW = b"/data/adb/sshd"


def patch(path):
    with open(path, "rb") as f:
        data = f.read()
    out, i = bytearray(), 0
    while True:
        j = data.find(OLD, i)
        if j < 0:
            out += data[i:]
            break
        k = data.find(b"\0", j)
        if k < 0:
            out += data[i:]
            break
        new = NEW + data[j + len(OLD) : k]
        out += data[i:j] + new + b"\0" * (k - j + 1 - len(new))
        i = k + 1
    with open(path, "wb") as f:
        f.write(bytes(out))
    print(f"patched: {path}")


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    for path in sys.argv[1:]:
        patch(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
