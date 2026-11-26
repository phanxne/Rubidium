"""Minimal WebDriverAgent client (stdlib only). WDA must answer on localhost:8100."""
import json, os, time, urllib.request, urllib.error

BASE = os.environ.get("WDA_URL", "http://localhost:8100")
_session = None


def call(method, path, body=None, timeout=60):
    last = None
    for _ in range(4):
        try:
            req = urllib.request.Request(
                BASE + path, method=method,
                data=json.dumps(body).encode() if body is not None else None,
                headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return json.loads(r.read())
        except (OSError, urllib.error.URLError) as e:
            last = e
            time.sleep(1.5)
    raise last


def session():
    global _session
    if _session is None:
        r = call("POST", "/session", {"capabilities": {"alwaysMatch": {}}})
        _session = r["value"].get("sessionId") or r["sessionId"]
    return _session


def launch(bundle):
    call("POST", f"/session/{session()}/wda/apps/launch", {"bundleId": bundle})


def activate(bundle):
    call("POST", f"/session/{session()}/wda/apps/activate", {"bundleId": bundle})


def tap(x, y):
    call("POST", f"/session/{session()}/wda/tap", {"x": x, "y": y})


def swipe(x1, y1, x2, y2, dur=0.3):
    call("POST", f"/session/{session()}/wda/dragfromtoforduration",
         {"fromX": x1, "fromY": y1, "toX": x2, "toY": y2, "duration": dur})


def source():
    return call("GET", f"/session/{session()}/source", timeout=120)["value"]


def screenshot(path):
    import base64
    open(path, "wb").write(base64.b64decode(call("GET", "/screenshot")["value"]))
