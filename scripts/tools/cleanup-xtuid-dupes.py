#!/usr/bin/env python3
"""Audit and safely remove mbsync-uploaded duplicate emails (tagged with X-TUID).

mbsync injects an ``X-TUID:`` header whenever it uploads (APPENDs) a message to
an IMAP server. Normal incoming emails never contain ``X-TUID:``.

Safety invariants:
- Dry-run (read-only ``SELECT readonly=True``) by default; pass ``--apply`` to
  actually move/delete anything.
- ONLY considers messages that have an ``X-TUID:`` header.
- NEVER deletes the last remaining copy of a message: by default, only removes
  an ``X-TUID:`` message when a non-``X-TUID:`` original with the exact same
  ``Message-ID`` (or ``(Date, From, Subject, Size)`` if ``Message-ID`` is
  missing) exists in the same folder.
"""

import argparse
import contextlib
import email.header
import email.parser
import imaplib
import json
import os
import re
import subprocess
import sys
import time
from collections import defaultdict
from dataclasses import dataclass

LIST_RE = re.compile(rb'\((?P<flags>[^)]*)\)\s+"(?P<delim>[^"]*)"\s+(?P<name>.*)')
UID_RE = re.compile(rb"\bUID\s+(\d+)\b")
SIZE_RE = re.compile(rb"\bRFC822\.SIZE\s+(\d+)\b")
HEADER_PARSER = email.parser.BytesHeaderParser()


@dataclass
class MsgInfo:
    uid: int
    size: int
    x_tuid: str | None
    msg_id: str | None
    date: str
    sender: str
    subject: str

    @property
    def dedupe_key(self):
        if self.msg_id:
            return ("mid", self.msg_id.strip().lower())
        return (
            "meta",
            (self.date.strip(), self.sender.strip().lower(), self.subject.strip(), self.size),
        )


def decode_hdr(val: str | None) -> str:
    if not val:
        return ""
    parts = []
    for chunk, enc in email.header.decode_header(val):
        if isinstance(chunk, bytes):
            try:
                parts.append(chunk.decode(enc or "utf-8", errors="replace"))
            except LookupError:
                parts.append(chunk.decode("utf-8", errors="replace"))
        else:
            parts.append(chunk)
    return "".join(parts).replace("\r", " ").replace("\n", " ").strip()


def compress_uids(uids: list[int]) -> str:
    if not uids:
        return ""
    uids = sorted(uids)
    ranges = []
    start = prev = uids[0]
    for u in uids[1:]:
        if u == prev + 1:
            prev = u
        else:
            ranges.append(f"{start}:{prev}" if start != prev else str(start))
            start = prev = u
    ranges.append(f"{start}:{prev}" if start != prev else str(start))
    return ",".join(ranges)


def get_access_token(xoauth_bin: str, accounts_file: str, user: str) -> str:
    env = os.environ.copy()
    env["XOAUTH_ACCOUNTS"] = accounts_file
    out = subprocess.check_output([xoauth_bin, "access", user], env=env, timeout=30)
    return out.decode().strip()


def connect_imap(host: str, user: str, token: str) -> imaplib.IMAP4_SSL:
    auth = f"user={user}\x01auth=Bearer {token}\x01\x01".encode()
    conn = imaplib.IMAP4_SSL(host, 993, timeout=30)
    conn.authenticate("XOAUTH2", lambda _: auth)
    return conn


def list_folders(conn: imaplib.IMAP4_SSL) -> tuple[list[tuple[str, bytes]], str | None]:
    typ, data = conn.list()
    if typ != "OK" or not data:
        return [], None
    folders = []
    trash_folder = None
    for raw in data:
        if not isinstance(raw, bytes):
            continue
        m = LIST_RE.match(raw)
        if not m:
            continue
        flags = m.group("flags")
        name_raw = m.group("name").strip()
        if name_raw.startswith(b'"') and name_raw.endswith(b'"'):
            name = name_raw[1:-1].decode("utf-8", errors="replace")
        else:
            name = name_raw.decode("utf-8", errors="replace")
        if b"\\Noselect" in flags:
            continue
        if b"\\Trash" in flags:
            trash_folder = name
        folders.append((name, flags))
    if not trash_folder:
        for name, _ in folders:
            if name.lower() in ("deleted", "deleted items", "trash"):
                trash_folder = name
                break
    return folders, trash_folder


def quote_mailbox(name: str) -> str:
    escaped = name.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def fetch_folder_headers(
    conn: imaplib.IMAP4_SSL, folder: str, batch_size: int = 1000, readonly: bool = True
) -> list[MsgInfo]:
    typ, _ = conn.select(quote_mailbox(folder), readonly=readonly)
    if typ != "OK":
        return []
    typ, data = conn.uid("search", None, "ALL")
    if typ != "OK" or not data or not data[0]:
        return []
    all_uids = [int(u) for u in data[0].split()]
    total = len(all_uids)
    msgs: list[MsgInfo] = []
    for i in range(0, total, batch_size):
        chunk = all_uids[i : i + batch_size]
        uid_set = compress_uids(chunk)
        typ, fdata = conn.uid(
            "fetch",
            uid_set,
            "(UID RFC822.SIZE BODY.PEEK[HEADER.FIELDS (X-TUID MESSAGE-ID DATE FROM SUBJECT)])",
        )
        if typ != "OK" or not fdata:
            continue
        for item in fdata:
            if not isinstance(item, tuple):
                continue
            meta, hdr_bytes = item[0], item[1]
            um = UID_RE.search(meta)
            if not um:
                continue
            uid = int(um.group(1))
            sm = SIZE_RE.search(meta)
            size = int(sm.group(1)) if sm else 0
            parsed = HEADER_PARSER.parsebytes(hdr_bytes)
            x_tuid = parsed.get("X-TUID")
            msgs.append(
                MsgInfo(
                    uid=uid,
                    size=size,
                    x_tuid=x_tuid.strip() if x_tuid else None,
                    msg_id=parsed.get("Message-ID"),
                    date=decode_hdr(parsed.get("Date")),
                    sender=decode_hdr(parsed.get("From")),
                    subject=decode_hdr(parsed.get("Subject")),
                )
            )
        done = min(i + batch_size, total)
        if total >= 5000 and (done % 5000 < batch_size or done == total):
            print(f"    [{folder}] scanned {done}/{total} headers...", flush=True)
    return msgs


def classify(msgs: list[MsgInfo]):
    groups: dict[tuple, list[MsgInfo]] = defaultdict(list)
    for m in msgs:
        groups[m.dedupe_key].append(m)

    confirmed_dupes: list[tuple[MsgInfo, MsgInfo]] = []  # (xtuid_dupe, original)
    extra_xtuid_dupes: list[tuple[MsgInfo, MsgInfo]] = []  # (extra_xtuid, kept_xtuid)
    singleton_xtuids: list[MsgInfo] = []

    for group in groups.values():
        originals = [m for m in group if not m.x_tuid]
        xtuids = sorted([m for m in group if m.x_tuid], key=lambda m: m.uid)
        if not xtuids:
            continue
        if originals:
            orig = min(originals, key=lambda m: m.uid)
            for dup in xtuids:
                confirmed_dupes.append((dup, orig))
        elif len(xtuids) > 1:
            kept = xtuids[0]
            for dup in xtuids[1:]:
                extra_xtuid_dupes.append((dup, kept))
        else:
            singleton_xtuids.append(xtuids[0])

    return confirmed_dupes, extra_xtuid_dupes, singleton_xtuids


def delete_uids(
    conn: imaplib.IMAP4_SSL,
    uids: list[int],
    mode: str,
    trash_folder: str | None,
    batch_size: int = 200,
) -> int:
    done = 0
    total = len(uids)
    for i in range(0, total, batch_size):
        chunk = uids[i : i + batch_size]
        uid_set = compress_uids(chunk)
        if mode == "move":
            if not trash_folder:
                raise RuntimeError("No trash/Deleted folder found for --mode move")
            typ, resp = conn.uid("move", uid_set, quote_mailbox(trash_folder))
            if typ != "OK":
                raise RuntimeError(f"UID MOVE failed: {typ} {resp}")
        elif mode == "expunge":
            typ, resp = conn.uid("store", uid_set, "+FLAGS.SILENT", r"(\Deleted)")
            if typ != "OK":
                raise RuntimeError(f"UID STORE failed: {typ} {resp}")
            typ, resp = conn.expunge()
            if typ != "OK":
                raise RuntimeError(f"EXPUNGE failed: {typ} {resp}")
        else:
            raise ValueError(f"Unknown mode: {mode}")
        done += len(chunk)
        if total >= 1000 and (done % 1000 < batch_size or done == total):
            print(f"    moved/deleted {done}/{total} UIDs...", flush=True)
    return done


def main() -> int:
    ap = argparse.ArgumentParser(description="Audit/remove mbsync X-TUID duplicate emails.")
    ap.add_argument("--accounts-file", default="mailbackup/accounts.json")
    ap.add_argument("--xoauth", default="scripts/tools/xoauth.py")
    ap.add_argument(
        "--account",
        action="append",
        help="Specific account email(s). Default: all outlook/hotmail/live accounts.",
    )
    ap.add_argument(
        "--folder",
        action="append",
        help="Specific folder(s) to scan. Default: all selectable folders.",
    )
    ap.add_argument(
        "--samples",
        type=int,
        default=5,
        help="Sample duplicate pairs to print per folder (default: 5).",
    )
    ap.add_argument(
        "--apply",
        action="store_true",
        help="Actually remove confirmed duplicates (default: dry-run).",
    )
    ap.add_argument(
        "--mode",
        choices=("move", "expunge"),
        default="move",
        help="move to Deleted (default) or expunge.",
    )
    ap.add_argument(
        "--limit",
        type=int,
        default=0,
        help="Max duplicates to delete per folder when --apply is set (0 = no limit).",
    )
    ap.add_argument(
        "--include-extra-xtuid",
        action="store_true",
        help="Also remove extra X-TUID copies when no non-X-TUID original exists (still keeps 1).",
    )
    args = ap.parse_args()

    with open(args.accounts_file) as f:
        accounts = json.load(f)
    if args.account:
        targets = args.account
    else:
        targets = [
            u
            for u, cfg in accounts.items()
            if "office365" in cfg.get("host", "") or "outlook" in cfg.get("host", "")
        ]

    for user in targets:
        cfg = accounts[user]
        print(f"\n==================== {user} ({cfg['host']}) ====================", flush=True)
        token = get_access_token(args.xoauth, args.accounts_file, user)
        conn = connect_imap(cfg["host"], user, token)
        conn_ts = time.time()
        try:
            folders, trash_folder = list_folders(conn)
            print(f"Trash folder: {trash_folder}", flush=True)
            if args.folder:
                wanted = {f.lower() for f in args.folder}
                folders = [(n, fl) for n, fl in folders if n.lower() in wanted]

            for folder, _flags in folders:
                if args.apply and args.mode == "move" and trash_folder and folder == trash_folder:
                    continue
                if time.time() - conn_ts > 2100:
                    with contextlib.suppress(Exception):
                        conn.logout()
                    token = get_access_token(args.xoauth, args.accounts_file, user)
                    conn = connect_imap(cfg["host"], user, token)
                    conn_ts = time.time()
                msgs = fetch_folder_headers(conn, folder, readonly=not args.apply)
                if not msgs:
                    continue
                confirmed, extra, singletons = classify(msgs)
                total_xt = len(confirmed) + len(extra) + len(singletons)
                if total_xt == 0 and not args.folder:
                    continue
                print(
                    f"  [{folder}] total={len(msgs)}  x-tuid={total_xt}  "
                    f"confirmed_dupes={len(confirmed)}  extra_xtuid={len(extra)}  singletons(KEEP)={len(singletons)}",
                    flush=True,
                )
                for dup, orig in confirmed[: args.samples]:
                    print(
                        f"    SAMPLE dup_uid={dup.uid} (orig_uid={orig.uid}) | "
                        f"Date={dup.date} | From={dup.sender[:50]} | "
                        f"Subject={dup.subject[:70]} | X-TUID={dup.x_tuid}",
                        flush=True,
                    )

                if args.apply:
                    to_delete = [d.uid for d, _ in confirmed]
                    if args.include_extra_xtuid:
                        to_delete.extend(d.uid for d, _ in extra)
                    if args.limit > 0:
                        to_delete = to_delete[: args.limit]
                    if to_delete:
                        removed = delete_uids(conn, to_delete, args.mode, trash_folder)
                        print(
                            f"    -> APPLIED ({args.mode}): removed {removed} duplicate UIDs from [{folder}]",
                            flush=True,
                        )
        finally:
            with contextlib.suppress(Exception):
                conn.logout()
    return 0


if __name__ == "__main__":
    sys.exit(main())
