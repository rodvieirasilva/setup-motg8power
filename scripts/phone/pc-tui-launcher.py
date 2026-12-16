#!/usr/bin/env python3
"""On-demand ttyd launcher for process-compose web TUIs (phone, nas, dragonboard).

Listens on 127.0.0.1:9003. Caddy routes:
  - GET /start/<target> -> starts ttyd for <target> if not running, waits for
    its local TCP port, and returns 302 -> /tui/
  - /tui/* -> reverse_proxy directly to ttyd's local port (native WebSocket)

A background reaper checks /proc/net/tcp every 30s and stops any ttyd process
that has had zero established TCP connections for > IDLE_TIMEOUT seconds.
"""

import http.server
import os
import socket
import subprocess
import threading
import time

PC_BIN = "/data/adb/process-compose/process-compose"
TTYD_BIN = "/data/data/com.termux/files/usr/bin/ttyd"
IDLE_TIMEOUT = int(os.environ.get("PC_TUI_IDLE_TIMEOUT", "600"))

TARGETS = {
    "phone": {"port": 9011, "host": "127.0.0.1"},
    "nas": {"port": 9012, "host": "192.168.15.18"},
    "dragonboard": {"port": 9013, "host": "192.168.15.96"},
}

LOCK = threading.Lock()
PROCS: dict[str, dict] = {}


def port_open(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.2)
        return s.connect_ex(("127.0.0.1", port)) == 0


def has_established_conn(port: int) -> bool:
    hex_port = f"{port:04X}"
    try:
        with open("/proc/net/tcp") as f:
            for line in f.readlines()[1:]:
                parts = line.split()
                if len(parts) < 4:
                    continue
                local_addr, state = parts[1], parts[3]
                if local_addr.endswith(f":{hex_port}") and state == "01":
                    return True
    except OSError:
        pass
    return False


def ensure_ttyd(name: str) -> int:
    cfg = TARGETS[name]
    port = cfg["port"]
    with LOCK:
        info = PROCS.get(name)
        if info and info["proc"].poll() is None and port_open(port):
            info["last_active"] = time.time()
            return port
        if info and info["proc"].poll() is None:
            info["proc"].terminate()
        cmd = [
            TTYD_BIN,
            "-W",
            "-i",
            "127.0.0.1",
            "-p",
            str(port),
            "--base-path",
            "/tui",
            PC_BIN,
            "attach",
            "-a",
            cfg["host"],
            "-p",
            "9001",
        ]
        env = os.environ.copy()
        env.setdefault("TERM", "xterm-256color")
        env.setdefault("HOME", "/data/adb/process-compose")
        proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        PROCS[name] = {"proc": proc, "port": port, "last_active": time.time()}

    deadline = time.time() + 3.0
    while time.time() < deadline:
        if port_open(port):
            return port
        time.sleep(0.1)
    return port


def reaper() -> None:
    while True:
        time.sleep(30)
        now = time.time()
        with LOCK:
            for name, info in list(PROCS.items()):
                proc = info["proc"]
                if proc.poll() is not None:
                    PROCS.pop(name, None)
                    continue
                if has_established_conn(info["port"]):
                    info["last_active"] = now
                elif now - info["last_active"] > IDLE_TIMEOUT:
                    proc.terminate()
                    PROCS.pop(name, None)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        parts = [p for p in self.path.split("?")[0].split("/") if p]
        if len(parts) == 2 and parts[0] == "start" and parts[1] in TARGETS:
            ensure_ttyd(parts[1])
            self.send_response(302)
            self.send_header("Location", "/tui/")
            self.end_headers()
            return
        if parts == ["health"]:
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok\n")
            return
        self.send_response(404)
        self.end_headers()

    def log_message(self, format: str, *args) -> None:
        return


if __name__ == "__main__":
    threading.Thread(target=reaper, daemon=True).start()
    http.server.ThreadingHTTPServer(("127.0.0.1", 9003), Handler).serve_forever()
