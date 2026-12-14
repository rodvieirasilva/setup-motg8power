"""Minimal client for the AdGuard Home control API."""

import base64
import json
import urllib.request


def agh_api(url, user, password, method, path, body=None):
    """Call the AdGuard Home API and return the decoded JSON response."""
    req = urllib.request.Request(url + "/control/" + path, method=method)
    req.add_header(
        "Authorization",
        "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode(),
    )
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, data=data, timeout=10) as resp:
        raw = resp.read()
    return json.loads(raw) if raw.strip() else None
