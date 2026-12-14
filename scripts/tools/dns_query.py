#!/usr/bin/env python3
"""Query a DNS server and run simple checks.

Examples:
    dns_query.py --server 192.168.15.188 --resolve example.com
    dns_query.py --server 192.168.15.188 --port 443 --doh --resolve example.com
    dns_query.py --server 192.168.15.1 --expect-ip dns.local 192.168.15.188

--resolve NAME      the name must resolve to at least one A record
--expect-ip NAME IP the name must resolve and include IP
--doh               use DNS-over-HTTPS (POST /dns-query) instead of UDP

Exits non-zero if any check fails.
"""

import argparse
import http.client
import random
import socket
import ssl
import struct
import sys


def build_query(name):
    tid = random.randint(0, 65535)
    header = struct.pack("!HHHHHH", tid, 0x0100, 1, 0, 0, 0)
    qname = b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\x00"
    return header + qname + struct.pack("!HH", 1, 1)


def parse_response(data):
    ancount = struct.unpack("!H", data[6:8])[0]
    rcode = data[3] & 0x0F
    i = 12
    while data[i] != 0:
        i += data[i] + 1
    i += 5
    answers = []
    for _ in range(ancount):
        while True:
            length = data[i]
            if length == 0:
                i += 1
                break
            if length & 0xC0 == 0xC0:
                i += 2
                break
            i += length + 1
        rtype, _, _, rdlen = struct.unpack("!HHIH", data[i : i + 10])
        i += 10
        rdata = data[i : i + rdlen]
        i += rdlen
        if rtype == 1 and rdlen == 4:
            answers.append(socket.inet_ntoa(rdata))
    return rcode, answers


def query_udp(server, port, name, timeout=5):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(timeout)
    s.sendto(build_query(name), (server, port))
    data, _ = s.recvfrom(4096)
    return parse_response(data)


def query_doh(server, port, name, timeout=5):
    conn = http.client.HTTPSConnection(
        server, port, timeout=timeout, context=ssl._create_unverified_context()
    )
    conn.request(
        "POST",
        "/dns-query",
        body=build_query(name),
        headers={"Content-Type": "application/dns-message"},
    )
    data = conn.getresponse().read()
    conn.close()
    return parse_response(data)


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--server", required=True)
    p.add_argument("--port", type=int, default=53)
    p.add_argument("--doh", action="store_true", help="use DNS-over-HTTPS")
    p.add_argument("--resolve", action="append", default=[], metavar="NAME")
    p.add_argument("--expect-ip", nargs=2, action="append", default=[], metavar=("NAME", "IP"))
    args = p.parse_args()

    def query(name):
        if args.doh:
            return query_doh(args.server, args.port, name)
        return query_udp(args.server, args.port, name)

    failed = False
    for name in args.resolve:
        try:
            rcode, ips = query(name)
        except Exception as e:
            print(f"{name:<14} ERROR {e}")
            failed = True
            continue
        ok = rcode == 0 and bool(ips)
        print(f"{name:<14} rcode={rcode} answers={ips} {'OK' if ok else 'FAIL'}")
        failed |= not ok

    for name, ip in args.expect_ip:
        try:
            rcode, ips = query(name)
        except Exception as e:
            print(f"{name:<14} ERROR {e}")
            failed = True
            continue
        ok = rcode == 0 and ip in ips
        print(f"{name:<14} rcode={rcode} answers={ips} {'OK' if ok else f'FAIL (expected {ip})'}")
        failed |= not ok

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
