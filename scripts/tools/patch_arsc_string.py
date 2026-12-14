#!/usr/bin/env python3
"""Replace one string inside an APK's resources.arsc, in place.

The global string pool of a resources table stores UTF-8 strings as
[utf16 length][utf8 length][bytes][NUL].  A replacement that is not longer
than the original is padded with NULs, so every offset in the pool and every
other byte of the APK stays identical - nothing else can move or break.

Subcommands:
    show    APK PATTERN       print string pool entries containing PATTERN
    patch   APK OUT_APK OLD NEW
                              replace the exact string OLD with NEW
"""

import argparse
import struct
import sys
import zipfile
import zlib


def arsc_from_apk(apk):
    """Return (whole file bytes, offset of resources.arsc data, arsc bytes)."""
    with open(apk, "rb") as f:
        raw = f.read()
    with zipfile.ZipFile(apk) as z:
        info = next(i for i in z.infolist() if i.filename == "resources.arsc")
        arsc = z.read("resources.arsc")
    if info.compress_type != zipfile.ZIP_STORED:
        raise SystemExit("resources.arsc is compressed - cannot patch in place")
    nlen, elen = struct.unpack_from("<HH", raw, info.header_offset + 26)
    data_off = info.header_offset + 30 + nlen + elen
    if raw[data_off : data_off + len(arsc)] != arsc:
        raise SystemExit("could not locate resources.arsc inside the APK")
    return raw, data_off, arsc


def parse_string_pool(arsc):
    """Yield (index, entry_offset, byte_len, text) for the global UTF-8 pool."""
    table_type, table_hs, _ = struct.unpack_from("<HHI", arsc, 0)
    if table_type != 0x0002:
        raise SystemExit("not a resources table")
    pool_off = table_hs
    typ, hs, _, count, _, flags, strings_start, _ = struct.unpack_from("<HHIIIIII", arsc, pool_off)
    if typ != 0x0001 or not flags & 0x100:
        raise SystemExit("global string pool is not UTF-8")
    offsets = struct.unpack_from(f"<{count}I", arsc, pool_off + hs)
    for index, off in enumerate(offsets):
        p = pool_off + strings_start + off
        first = arsc[p]
        p += 2 if first & 0x80 else 1
        second = arsc[p]
        if second & 0x80:
            byte_len = ((second & 0x7F) << 8) | arsc[p + 1]
            p += 2
        else:
            byte_len = second
            p += 1
        yield index, p, byte_len, arsc[p : p + byte_len].decode("utf-8", "replace")


def encode_entry(text):
    units = len(text.encode("utf-16-le")) // 2
    data = text.encode("utf-8")
    out = bytearray()
    if units > 0x7F:
        out += bytes((0x80 | (units >> 8), units & 0xFF))
    else:
        out += bytes((units,))
    if len(data) > 0x7F:
        out += bytes((0x80 | (len(data) >> 8), len(data) & 0xFF))
    else:
        out += bytes((len(data),))
    out += data
    return bytes(out)


def cmd_show(args):
    _, _, arsc = arsc_from_apk(args.apk)
    for index, _, _, text in parse_string_pool(arsc):
        if args.pattern in text:
            print(f"{index}\t{text!r}")


def cmd_patch(args):
    raw, data_off, arsc = arsc_from_apk(args.apk)
    entries = list(parse_string_pool(arsc))
    matches = [e for e in entries if e[3] == args.old]
    if len(matches) != 1:
        raise SystemExit(f"expected exactly one {args.old!r}, found {len(matches)}")
    index, pos, byte_len, _ = matches[0]

    # [start, end) is owned by this entry: prefixes + data + NUL.
    units = len(arsc[pos : pos + byte_len].decode("utf-8").encode("utf-16-le")) // 2
    prefix_len = (2 if units >= 0x80 else 1) + (2 if byte_len >= 0x80 else 1)
    start = pos - prefix_len
    if arsc[start:pos] != encode_entry(args.old)[:prefix_len]:
        raise SystemExit("unexpected length prefixes - refusing to patch")
    end = pos + byte_len + 1

    new_entry = encode_entry(args.new)
    if len(new_entry) + 1 > end - start:
        raise SystemExit(
            f"{args.new!r} needs {len(new_entry) + 1} bytes, only {end - start} available"
        )
    patched = bytearray(arsc)
    patched[start:end] = new_entry + b"\0" * (end - start - len(new_entry))

    # verify: the pool still parses, the target changed, all else is identical
    before = [t for _, _, _, t in entries]
    after = [t for _, _, _, t in parse_string_pool(bytes(patched))]
    if len(before) != len(after):
        raise SystemExit("string count changed - refusing to write")
    diffs = [i for i in range(len(before)) if before[i] != after[i]]
    if diffs != [index] or after[index] != args.new:
        raise SystemExit(f"unexpected diff {diffs} - refusing to write")
    out = bytearray(raw)
    out[data_off : data_off + len(arsc)] = patched
    fix_crc(out, data_off, len(arsc))
    with open(args.out, "wb") as f:
        f.write(out)
    print(f"patched string #{index}: {args.old!r} -> {args.new!r}")
    print(f"wrote {args.out} ({len(out)} bytes, unchanged size)")


def fix_crc(raw, data_off, size):
    """Refresh the CRC-32 of resources.arsc in the local and central headers."""
    crc = zlib.crc32(raw[data_off : data_off + size]) & 0xFFFFFFFF
    eocd = raw.rfind(b"PK\x05\x06")
    cd_off = struct.unpack_from("<I", raw, eocd + 16)[0]
    pos = cd_off
    while raw[pos : pos + 4] == b"PK\x01\x02":
        name_len, extra_len, comment_len = struct.unpack_from("<HHH", raw, pos + 28)
        name = raw[pos + 46 : pos + 46 + name_len]
        if name == b"resources.arsc":
            struct.pack_into("<I", raw, pos + 16, crc)
            local_off = struct.unpack_from("<I", raw, pos + 42)[0]
            nlen, elen = struct.unpack_from("<HH", raw, local_off + 26)
            if local_off + 30 + nlen + elen != data_off:
                raise SystemExit("resources.arsc layout mismatch")
            struct.pack_into("<I", raw, local_off + 14, crc)
            return
        pos += 46 + name_len + extra_len + comment_len
    raise SystemExit("resources.arsc not found in the central directory")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("show")
    s.add_argument("apk")
    s.add_argument("pattern")
    s.set_defaults(func=cmd_show)

    s = sub.add_parser("patch")
    s.add_argument("apk")
    s.add_argument("out")
    s.add_argument("old")
    s.add_argument("new")
    s.set_defaults(func=cmd_patch)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    sys.exit(main())
