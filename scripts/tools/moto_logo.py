#!/usr/bin/env python3
"""Motorola logo partition tool (MotoLogo container + MotoRun RLE).

The logo partition holds a "MotoLogo" container: a 13-byte header, a table of
32-byte entries (name[24], offset u32, size u32), a version block, and
"MotoRun" RLE images (BGR pixels, runs of up to 0x7FFF).

Subcommands:
    list    LOGO_BIN
    extract LOGO_BIN OUT_DIR          write every image as a PPM
    patch   LOGO_BIN OUT_BIN NAME IMG_RGB
                                      replace one image, in place when it fits
    verify  LOGO_BIN NAME IMG_RGB      check that NAME decodes to IMG_RGB
    recolor LOGO_BIN OUT_BIN NAME SRC=DST...
                                      remap colors of one image (rrggbb anchors)

IMG_RGB is a raw RGB24 file with the image's own dimensions.
"""

import argparse
import struct
import sys

MAGIC = b"MotoLogo\x00"
RUN_MAGIC = b"MotoRun\x00"
ENTRY_SIZE = 0x20
HEADER_SIZE = 0x0D
MAX_RUN = 0x7FFF


def read_container(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:9] != MAGIC:
        raise SystemExit(f"{path}: not a MotoLogo container")
    header_end = struct.unpack_from("<I", data, 9)[0]
    entries = []
    for i in range((header_end - HEADER_SIZE) // ENTRY_SIZE):
        off = HEADER_SIZE + i * ENTRY_SIZE
        name = data[off : off + 24].split(b"\0")[0].decode()
        img_off, size = struct.unpack_from("<II", data, off + 24)
        entries.append({"name": name, "offset": img_off, "size": size})
    return data, header_end, entries


def decode_run(data, offset, size):
    if data[offset : offset + 8] != RUN_MAGIC:
        raise SystemExit(f"no MotoRun header at {offset:#x}")
    w = (data[offset + 8] << 8) | data[offset + 9]
    h = (data[offset + 10] << 8) | data[offset + 11]
    out = bytearray(w * h * 3)
    pos = offset + 12
    end = offset + size
    x = y = 0
    while y < h:
        count = (data[pos] << 8) | data[pos + 1]
        pos += 2
        if count & 0x8000:
            n = count & MAX_RUN
            b, g, r = data[pos], data[pos + 1], data[pos + 2]
            pos += 3
            for _ in range(n):
                i = (y * w + x) * 3
                out[i : i + 3] = bytes((r, g, b))
                x += 1
                if x == w:
                    x, y = 0, y + 1
                    if y == h:
                        break
        else:
            for _ in range(count):
                b, g, r = data[pos], data[pos + 1], data[pos + 2]
                pos += 3
                i = (y * w + x) * 3
                out[i : i + 3] = bytes((r, g, b))
                x += 1
                if x == w:
                    x, y = 0, y + 1
                    if y == h:
                        break
    if pos != end:
        raise SystemExit(f"image ends at {pos:#x}, table says {end:#x}")
    return w, h, bytes(out)


def encode_run(rgb, w, h):
    out = bytearray(RUN_MAGIC)
    out += bytes((w >> 8, w & 0xFF, h >> 8, h & 0xFF))
    for y in range(h):
        row = rgb[y * w * 3 : (y + 1) * w * 3]
        x = 0
        while x < w:
            run = 1
            while (
                x + run < w
                and run < MAX_RUN
                and row[(x + run) * 3 : (x + run) * 3 + 3] == row[x * 3 : x * 3 + 3]
            ):
                run += 1
            if run >= 2:
                r, g, b = row[x * 3], row[x * 3 + 1], row[x * 3 + 2]
                out += bytes((0x80 | (run >> 8), run & 0xFF, b, g, r))
                x += run
            else:
                start = x
                x += 1
                while x < w and x - start < MAX_RUN:
                    if x + 1 < w and row[(x + 1) * 3 : (x + 1) * 3 + 3] == row[x * 3 : x * 3 + 3]:
                        break
                    x += 1
                n = x - start
                out += bytes((n >> 8, n & 0xFF))
                for i in range(start, x):
                    out += row[i * 3 : i * 3 + 3][::-1]
    return bytes(out)


def read_rgb(path, w, h):
    with open(path, "rb") as f:
        data = f.read()
    if len(data) != w * h * 3:
        raise SystemExit(f"{path}: expected {w * h * 3} bytes, got {len(data)}")
    return data


def ppm_write(path, w, h, rgb):
    with open(path, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (w, h))
        f.write(rgb)


def entry(data, entries, name):
    for e in entries:
        if e["name"] == name:
            return e
    raise SystemExit(f"image {name!r} not found")


def cmd_list(args):
    data, header_end, entries = read_container(args.logo)
    version = struct.unpack_from("<i", data, header_end)[0]
    print(f"{len(entries)} images, version {version}")
    for e in entries:
        w, h, _ = decode_run(data, e["offset"], e["size"])
        print(f"{e['name']:20s} {w}x{h} offset={e['offset']:#x} size={e['size']}")


def cmd_extract(args):
    import os

    data, _, entries = read_container(args.logo)
    os.makedirs(args.out_dir, exist_ok=True)
    for e in entries:
        w, h, rgb = decode_run(data, e["offset"], e["size"])
        ppm_write(os.path.join(args.out_dir, e["name"] + ".ppm"), w, h, rgb)


def cmd_patch(args):
    data, _, entries = read_container(args.logo)
    e = entry(data, entries, args.name)
    w, h, _ = decode_run(data, e["offset"], e["size"])
    rgb = read_rgb(args.image, w, h)
    payload = encode_run(rgb, w, h)
    out = bytearray(data)
    table = HEADER_SIZE
    index = entries.index(e)
    if len(payload) <= e["size"]:
        # In place: keep every other byte of the container identical.
        out[e["offset"] : e["offset"] + len(payload)] = payload
        struct.pack_into("<I", out, table + index * ENTRY_SIZE + 28, len(payload))
        print(f"in place: {e['size']} -> {len(payload)} bytes")
    else:
        # Relocate into the free space after the last payload.
        end = max(ent["offset"] + ent["size"] for ent in entries)
        new_off = (end + 0x1FF) & ~0x1FF
        if new_off + len(payload) > len(data):
            raise SystemExit(f"encoded image is {len(payload)} bytes and there is no free space")
        out[new_off : new_off + len(payload)] = payload
        struct.pack_into("<II", out, table + index * ENTRY_SIZE + 24, new_off, len(payload))
        print(f"relocated: {e['offset']:#x}/{e['size']} -> {new_off:#x}/{len(payload)}")
    with open(args.out, "wb") as f:
        f.write(out)
    print(f"wrote {args.out}")


def cmd_verify(args):
    data, _, entries = read_container(args.logo)
    e = entry(data, entries, args.name)
    w, h, rgb = decode_run(data, e["offset"], e["size"])
    want = read_rgb(args.image, w, h)
    if rgb != want:
        bad = sum(1 for i in range(0, len(rgb), 3) if rgb[i : i + 3] != want[i : i + 3])
        raise SystemExit(f"{args.name}: {bad} pixels differ")
    print(f"{args.name}: OK ({w}x{h})")


def parse_color(text):
    text = text.lstrip("#")
    if len(text) != 6:
        raise SystemExit(f"bad color {text!r}, want rrggbb")
    return tuple(int(text[i : i + 2], 16) for i in (0, 2, 4))


def recolor_pixel(rgb, mapping):
    """Blend between the two nearest source anchors, using their targets."""
    dists = []
    for src, _ in mapping:
        d = sum((a - b) ** 2 for a, b in zip(rgb, src, strict=False))
        dists.append(d)
    order = sorted(range(len(mapping)), key=lambda i: dists[i])
    a, b = order[0], order[1] if len(order) > 1 else order[0]
    da, db = dists[a] ** 0.5, dists[b] ** 0.5
    if da + db == 0:
        return mapping[a][1]
    wa, wb = db / (da + db), da / (da + db)
    dst_a, dst_b = mapping[a][1], mapping[b][1]
    return tuple(round(wa * x + wb * y) for x, y in zip(dst_a, dst_b, strict=False))


def cmd_recolor(args):
    data, _, entries = read_container(args.logo)
    e = entry(data, entries, args.name)
    w, h, rgb = decode_run(data, e["offset"], e["size"])
    mapping = []
    for pair in args.map:
        src, _, dst = pair.partition("=")
        mapping.append((parse_color(src), parse_color(dst)))
    cache = {}
    out = bytearray(rgb)
    for i in range(0, len(rgb), 3):
        key = rgb[i : i + 3]
        if key not in cache:
            cache[key] = recolor_pixel(tuple(key), mapping)
        out[i : i + 3] = bytes(cache[key])
    with open(args.out, "wb") as f:
        f.write(out)
    print(f"{args.name}: recolored {w}x{h} -> {args.out}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("list")
    s.add_argument("logo")
    s.set_defaults(func=cmd_list)

    s = sub.add_parser("extract")
    s.add_argument("logo")
    s.add_argument("out_dir")
    s.set_defaults(func=cmd_extract)

    s = sub.add_parser("patch")
    s.add_argument("logo")
    s.add_argument("out")
    s.add_argument("name")
    s.add_argument("image")
    s.set_defaults(func=cmd_patch)

    s = sub.add_parser("verify")
    s.add_argument("logo")
    s.add_argument("name")
    s.add_argument("image")
    s.set_defaults(func=cmd_verify)

    s = sub.add_parser("recolor")
    s.add_argument("logo")
    s.add_argument("out")
    s.add_argument("name")
    s.add_argument("map", nargs="+", metavar="SRC=DST")
    s.set_defaults(func=cmd_recolor)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    sys.exit(main())
