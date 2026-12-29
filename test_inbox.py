import json, os, tempfile, threading, urllib.error, urllib.request
os.environ["CLAUDE_INBOX_HOME"] = tempfile.mkdtemp()
import inbox
from http.server import ThreadingHTTPServer

real_dns = inbox.socket.getaddrinfo
def dns(host, port, *a, **k):
    if port != 443: return real_dns(host, port, *a, **k)
    if host == "gone.example": raise OSError
    return [(0, 0, 0, "", ({"tailnet.example": "100.64.0.1", "home.example": "192.168.1.1", "127.0.0.1": "127.0.0.1"}.get(host, "8.8.8.8"), 443))]
inbox.socket.getaddrinfo = dns
ok = "https://www.instagram.com/reel/DeBhOJ6T1Ja/"
assert inbox.clean_url("Look https://www.instagram.com/reel/DeBhOJ6T1Ja/?igsh=abc") == ok
assert inbox.clean_url("https://instagram.com/some.user/p/AB_c-1") == "https://www.instagram.com/some.user/p/AB_c-1/"
assert inbox.clean_url("Watch: https://youtu.be/abc?t=5.") == "https://youtu.be/abc?t=5"
assert inbox.clean_url("https://example.com/a?b=1&c=2") == "https://example.com/a?b=1&c=2"
for bad in ("", "hi", "http://www.instagram.com/reel/A/", "file:///etc/passwd", "https://www.instagram.com@evil.com/reel/A/", "https://example.com:8448/",
            "https://tailnet.example/", "https://home.example/", "https://127.0.0.1/", "https://gone.example/", "https://example.com:bad/"):
    try: inbox.clean_url(bad)
    except ValueError: continue
    raise AssertionError(bad)
try: inbox.load("../x"); raise AssertionError("traversal")
except ValueError: pass

inbox.ITEMS.mkdir(parents=True); inbox.TOKEN.write_text("k\n")
s = ThreadingHTTPServer(("127.0.0.1", 0), inbox.Handler); threading.Thread(target=s.serve_forever, daemon=True).start()
def post(key, body, path="/add"):
    r = urllib.request.Request(f"http://127.0.0.1:{s.server_port}{path}", body, {"Authorization": "Bearer " + key})
    try: return urllib.request.urlopen(r).status
    except urllib.error.HTTPError as e: return e.code
body = json.dumps({"url": ok, "note": "שלום"}).encode()
assert post("wrong", body) == 401
assert post("k", b"{bad") == 400 and post("k", b"[]") == 400 and post("k", b'{"url":"x"}') == 400 and post("k", body, "/no") == 400
assert inbox.all_items() == []
assert post("k", body) == 200
[i] = inbox.all_items(); assert (i["url"], i["note"], i["status"]) == (ok, "שלום", "queued")
assert inbox.clean_url(f"see {ok[:-1]}.") == ok
assert post("k", json.dumps({"url": ok, "note": "x" * 2001}).encode()) == 400
(inbox.ITEMS / "bad").mkdir(); (inbox.ITEMS / "bad/item.json").write_text("")
assert len(inbox.all_items()) == 1
def fake(cmd, timeout):
    if "_transcribe" in map(str, cmd): return "warning: noise\n" + json.dumps({"transcript": "hi", "language": "en"})
    if cmd[0] == "ffprobe": return json.dumps({"format": {"duration": "3"}, "streams": [{"codec_type": "audio"}]})
    d = inbox.ITEMS / i["id"]; (d / "video.mp4").touch(); (d / "video.info.json").write_text("{}"); return ""
inbox.run = fake; inbox.process(i)
assert (inbox.load(i["id"])["status"], inbox.load(i["id"])["transcript"]) == ("ready", "hi")
def page(cmd, timeout): raise RuntimeError("ERROR: Unsupported URL: https://example.com/")
inbox.run = page; inbox.process(i); got = inbox.load(i["id"]); assert got["status"] == "ready" and got["no_video"]
def broken(cmd, timeout): raise RuntimeError("ERROR: login required")
inbox.run = broken; inbox.process(i); assert inbox.load(i["id"])["status"] == "failed"

import io
png = b"\x89PNG\r\n\x1a\n" + b"x" * 50
def call(path, body=None, **h):
    r = urllib.request.Request(f"http://127.0.0.1:{s.server_port}{path}", body, {k.replace("_", "-"): v for k, v in h.items()})
    try: a = urllib.request.urlopen(r); return a.status, a.read()
    except urllib.error.HTTPError as e: return e.code, e.read()
me = {"Tailscale_User_Login": "me@x", "X_Claude_Inbox": "1"}
assert call("/upload", png, **me)[0] == 401  # no owner set
inbox.OWNER = "me@x"
assert call("/upload", png, Tailscale_User_Login="me@x")[0] == 401 and call("/items", Tailscale_User_Login="other@x", X_Claude_Inbox="1")[0] == 401
assert call("/upload", png, X_Note="%D7%A9%D7%9C%D7%95%D7%9D%20a", **me)[0] == 200
[shot] = [i for i in inbox.all_items() if i.get("file")]
assert (shot["file"], shot["note"], shot["status"]) == ("image.png", "שלום a", "ready") and (inbox.ITEMS / shot["id"] / "image.png").read_bytes() == png
before = len(list(inbox.ITEMS.iterdir()))
assert call("/upload", b"<html>nope nope nope", **me)[0] == 400 and call("/upload", b"", **me)[0] == 400
for body, size in ((png, 999), (png, inbox.MAX_UPLOAD + 1)):
    try: inbox.add_file(io.BytesIO(body), size); raise AssertionError("bad size")
    except ValueError: pass
assert len(list(inbox.ITEMS.iterdir())) == before  # nothing half-saved
code, body = call("/items", **me); assert code == 200 and shot["id"] in [x["id"] for x in json.loads(body)["items"]]
assert call("/app/version.json")[0] == 404 and call("/app/../token")[0] == 404 and call("/token")[0] == 404
(inbox.HOME / "app").mkdir(); (inbox.HOME / "app/version.json").write_text("{}"); assert call("/app/version.json") == (200, b"{}")
mov = inbox.add_file(io.BytesIO(b"\0\0\0\x14ftypqt  " + b"x" * 50))
def fake(cmd, timeout):
    assert "yt-dlp" not in str(cmd[0]); return json.dumps({"format": {"duration": "3"}, "streams": []})
inbox.run = fake; inbox.process(mov); assert inbox.load(mov["id"])["status"] == "ready"
print("ok")
