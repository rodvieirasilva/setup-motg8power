#!/usr/bin/env python3
"""Validate a Maildir archive: every message must be readable and look like mail.

Usage: maildir-check.py [--sample N | --all] [--links] MAILDIR

Only files in cur/ and new/ are checked (never tmp/ or dotfiles):
- regular file, non-empty, readable from start to end
- no NUL bytes in the first block (that would be binary garbage)
- a header section: header lines, optional folded continuations, terminated
  by an empty line
- the filename in mbsync form (...,U=<uid>:2,<flags>) - informational only
- a Message-ID header - informational only

With --links, every inode shared by several names must carry the same
Message-ID in all names (a link merged two different mails if it does not).

Exit status: 0 when every checked message is fine, 1 otherwise.
"""

import argparse
import os
import random
import re
import stat
import sys

HEADER_RE = re.compile(rb"^[!-9;-~]+:")  # RFC 5322 field name
NAME_RE = re.compile(r",U=\d+:2,[A-Za-z]*$")
MAX_HEADER = 256 * 1024
CHUNK = 1 << 20


def message_paths(maildir):
    for root, dirs, files in os.walk(maildir):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        if os.path.basename(root) not in ("cur", "new"):
            continue
        for name in files:
            if not name.startswith("."):
                yield os.path.join(root, name)


def read_head(path):
    """Read the file from start to end (checks readability); return its head."""
    with open(path, "rb") as fh:
        head = fh.read(MAX_HEADER)
        while fh.read(CHUNK):
            pass
    return head


def header_problem(head):
    """Return an error string when the header block is not well formed.

    NUL bytes are only a problem in the headers - a binary body (attachment,
    image) is perfectly valid mail.
    """
    lines = head.splitlines()
    if not lines:
        return "empty file"
    if b"\0" in lines[0]:
        return "NUL bytes in the header"
    if not HEADER_RE.match(lines[0]):
        return "does not start with a header line"
    for line in lines[1:]:
        if not line.strip():
            return None
        if b"\0" in line:
            return "NUL bytes in the header"
        if line[:1] in (b" ", b"\t"):
            continue
        if not HEADER_RE.match(line):
            return f"broken header line: {line[:60]!r}"
    return "no header/body separator"


def message_id(head):
    match = re.search(rb"^message-id:[ \t]*(.*)$", head, re.I | re.M)
    return match.group(1).strip().decode(errors="replace") if match else ""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("maildir")
    parser.add_argument("--sample", type=int, metavar="N")
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--links", action="store_true")
    args = parser.parse_args()

    paths = sorted(message_paths(args.maildir))
    total = len(paths)
    if args.sample and not args.all and total > args.sample:
        paths = sorted(random.Random(0).sample(paths, args.sample))

    stats = {
        "ok": 0,
        "empty": 0,
        "unreadable": 0,
        "not_mail": 0,
        "bad_header": 0,
        "bad_name": 0,
        "no_message_id": 0,
    }
    problems = []
    inodes = {}
    for path in paths:
        try:
            st = os.lstat(path)
        except OSError as exc:
            stats["unreadable"] += 1
            problems.append(f"{path}: {exc}")
            continue
        if not stat.S_ISREG(st.st_mode):
            stats["unreadable"] += 1
            problems.append(f"{path}: not a regular file")
            continue
        if st.st_size == 0:
            stats["empty"] += 1
            problems.append(f"{path}: empty file")
            continue
        try:
            head = read_head(path)
        except OSError as exc:
            stats["unreadable"] += 1
            problems.append(f"{path}: {exc}")
            continue
        problem = header_problem(head)
        if problem == "no header/body separator":
            stats["not_mail"] += 1
            problems.append(f"{path}: {problem}")
            continue
        if problem:
            stats["bad_header"] += 1
            problems.append(f"{path}: {problem}")
            continue
        # Only shared inodes are kept, and only their Message-ID - keeping
        # the whole header of every file would cost hundreds of MB.
        if args.links and st.st_nlink > 1:
            inodes.setdefault((st.st_dev, st.st_ino), []).append((path, message_id(head)))
        if not NAME_RE.search(os.path.basename(path)):
            stats["bad_name"] += 1
        if not message_id(head):
            stats["no_message_id"] += 1
        stats["ok"] += 1

    bad_links = 0
    if args.links:
        for names in inodes.values():
            if len(names) < 2:
                continue
            if len({mid for _, mid in names}) > 1:
                bad_links += 1
                problems.append(f"linked names disagree: {names[0][0]}")

    print(f"maildir-check: {args.maildir}")
    print(f"  files: {total}, checked: {len(paths)}" + (" (sample)" if len(paths) < total else ""))
    print(f"  ok: {stats['ok']}")
    for key in ("empty", "unreadable", "not_mail", "bad_header"):
        if stats[key]:
            print(f"  {key}: {stats[key]}")
    print(f"  no Message-ID (info): {stats['no_message_id']}")
    print(f"  filename not in mbsync form (info): {stats['bad_name']}")
    if args.links:
        shared = sum(1 for names in inodes.values() if len(names) > 1)
        print(f"  hardlink groups: {shared}, disagreeing: {bad_links}")
    for problem in problems[:20]:
        print(f"  !! {problem}")
    if len(problems) > 20:
        print(f"  ... and {len(problems) - 20} more")

    errors = (
        stats["empty"] + stats["unreadable"] + stats["not_mail"] + stats["bad_header"] + bad_links
    )
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
