#!/usr/bin/env python3
"""claude-inbox: links, screenshots and videos shared from an iPhone, prepared so an AI can watch them."""
import argparse, hmac, ipaddress, json, os, re, shutil, socket, subprocess, sys, threading, time, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

HOME = Path(os.environ.get("CLAUDE_INBOX_HOME", Path.home() / "ServerApps/claude-inbox"))
ITEMS, TOKEN = HOME / "items", HOME / "token"
PORT = int(os.environ.get("CLAUDE_INBOX_PORT", "6978"))
MODEL = "large-v3-turbo"
OWNER = os.environ.get("CLAUDE_INBOX_OWNER", "")  # Tailscale login that may use the inbox without the key
MAX_UPLOAD = 300 * 2**20
APP_FILES = {"version.json": "application/json", "manifest.plist": "application/xml", "SendToClaude.ipa": "application/octet-stream"}


def clean_url(text):
    """Return the first public https link in shared text. Instagram links lose their tracking parameters."""
    for raw in re.findall(r"https://[^\s<>\"']+", text or ""):
        u = urlsplit(raw.rstrip(".,;:!?)\u2026"))
        if not u.hostname or u.username is not None or u.port not in (None, 443):
            continue
        # shortcut: checks only the first address, not redirects; enough while only the owner can add links
        try:
            found = {a[4][0] for a in socket.getaddrinfo(u.hostname, 443, type=socket.SOCK_STREAM)}
        except (OSError, UnicodeError):
            raise ValueError(f"cannot find {u.hostname}") from None
        if not all(ipaddress.ip_address(a).is_global for a in found):
            raise ValueError("that address is on a private network")
        if u.hostname in ("instagram.com", "www.instagram.com", "m.instagram.com"):
            return "https://www.instagram.com" + u.path.rstrip("/") + "/"
        return u.geturl()
    raise ValueError("no https link found")


def save(item):
    d = ITEMS / item["id"]
    d.mkdir(parents=True, exist_ok=True)
    tmp = d / f".{uuid.uuid4().hex}.tmp"
    with tmp.open("w") as f:
        f.write(json.dumps(item, ensure_ascii=False, indent=1))
        f.flush()
        os.fsync(f.fileno())
    tmp.replace(d / "item.json")


def load(item_id):
    if not re.fullmatch(r"[\w-]+", item_id):
        raise ValueError("bad id")
    try:
        return json.loads((ITEMS / item_id / "item.json").read_text())
    except FileNotFoundError:
        raise ValueError(f"no such video: {item_id}") from None


def all_items():
    items = []
    for p in sorted(ITEMS.glob("*/item.json")):
        try:
            items.append(json.loads(p.read_text()))
        except (OSError, ValueError) as e:  # one damaged file must not block the rest
            print(f"claude-inbox: skipped {p}: {e}", file=sys.stderr, flush=True)
    return items


def new_item(note, **more):
    note = (note or "").strip()
    if len(note) > 2000:
        raise ValueError("note is longer than 2000 characters")
    return {"id": time.strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:4], "url": "", "note": note,
            "status": "queued", "seen": False, "added": time.strftime("%FT%T%z"), **more}


def add(text, note=""):
    item = new_item(note, url=clean_url(text))
    save(item)
    return item


def add_file(stream, size=None, note=""):
    """Save a shared screenshot, photo or video. size None reads to the end."""
    item = new_item(note)
    if size is not None and not 0 < size <= MAX_UPLOAD:
        raise ValueError("the file is empty or over 300 MB")
    if shutil.disk_usage(ITEMS).free < 5 * 2**30:
        raise ValueError("the server's disk is nearly full")
    head = stream.read(min(16, size or 16))
    if head.startswith(b"\x89PNG"):
        name = "image.png"
    elif head.startswith(b"\xff\xd8\xff"):
        name = "image.jpg"
    elif head[4:8] == b"ftyp" and head[8:12] not in (b"heic", b"heix", b"mif1", b"msf1", b"avif"):
        name = "video.mp4"
    else:
        raise ValueError("only PNG, JPEG, MP4 and MOV files work")
    d = ITEMS / item["id"]
    d.mkdir(parents=True)
    try:
        got = len(head)
        with (d / name).open("wb") as f:
            f.write(head)
            while size is None or got < size:
                chunk = stream.read(2**20 if size is None else min(2**20, size - got))
                if not chunk:
                    break
                got += len(chunk)
                if got > MAX_UPLOAD:
                    raise ValueError("the file is over 300 MB")
                f.write(chunk)
        if size is not None and got != size:
            raise ValueError("the upload stopped before the end")
        item.update(file=name, status="queued" if name == "video.mp4" else "ready")
        save(item)
    except BaseException:
        shutil.rmtree(d, ignore_errors=True)
        raise
    return item


def run(cmd, timeout):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=timeout)
    if r.returncode:
        raise RuntimeError((r.stderr.strip() or r.stdout.strip() or "failed").splitlines()[-1][:500])
    return r.stdout


def process(item):
    d = ITEMS / item["id"]
    try:
        if not item.get("file"):
            run([HOME / "venv/bin/yt-dlp", "--ignore-config", "--no-playlist", "--max-filesize", "300M", "-f", "bv*+ba/b", "-S", "vcodec:h264,res:720",
                 "--merge-output-format", "mp4", "--remux-video", "mp4", "--write-info-json", "-o", d / "video.%(ext)s", "--", item["url"]], 300)
        video = d / "video.mp4"
        if not video.exists():
            raise RuntimeError("the video is over 300 MB")
        info = {} if item.get("file") else json.loads((d / "video.info.json").read_text())
        probe = json.loads(run(["ffprobe", "-v", "error", "-show_entries", "format=duration:stream=codec_type", "-of", "json", video], 30))
        seconds = float(probe["format"]["duration"])
        item.update(author=info.get("channel") or info.get("uploader"), caption=info.get("description") or "", seconds=round(seconds, 1))
        run([HOME / "venv/bin/python", __file__, "_frames", video, d / "frames.jpg"], 180)
        item["transcript"] = ""
        if any(s["codec_type"] == "audio" for s in probe["streams"]):
            try:
                item.update(json.loads(run([HOME / "venv/bin/python", __file__, "_transcribe", video], 900).splitlines()[-1]))
            except (RuntimeError, ValueError, IndexError, subprocess.TimeoutExpired) as e:
                item["transcript_error"] = str(e)[:500]
        item["status"] = "ready"
    except Exception as e:
        if re.search(r"Unsupported URL|no video in this post", str(e), re.I):  # a page or photo: the link itself is the content
            item.update(status="ready", no_video=True)
        else:
            item.update(status="failed", error=str(e)[:500])
    save(item)


def worker():
    while True:
        try:
            for item in all_items():
                if item["status"] == "queued":
                    process(item)
        except Exception as e:
            print("worker:", e, file=sys.stderr, flush=True)
            time.sleep(60)  # e.g. disk full: do not download again every second
        time.sleep(1)


def transcribe(path):
    from faster_whisper import WhisperModel
    segments, info = WhisperModel(MODEL, device="cpu", compute_type="int8", cpu_threads=4).transcribe(path, vad_filter=True)
    text = "\n".join(f"[{s.start:.0f}s] {s.text.strip()}" for s in segments)
    print(json.dumps({"transcript": text, "language": info.language if text else None}))


def frames(path, out):
    """Save 12 evenly spaced frames as one picture. PyAV also reads the iPhone's HEVC, which Fedora's ffmpeg cannot."""
    import av
    from PIL import Image
    shots = []
    with av.open(path) as c:
        length = float(c.duration or 0) / av.time_base
        for i in range(12):
            t = length * (i + 0.5) / 12
            c.seek(int(t * av.time_base))
            for f in c.decode(video=0):
                if f.time is None or f.time >= t:
                    break
            img = f.to_image().rotate(f.rotation, expand=True)
            shots.append(img.resize((360, max(1, round(img.height * 360 / img.width)))))
    sheet = Image.new("RGB", (4 * 360, 3 * shots[0].height))
    for i, img in enumerate(shots):
        sheet.paste(img, (i % 4 * 360, i // 4 * img.height))
    sheet.save(out, quality=88)


class Handler(BaseHTTPRequestHandler):
    timeout = 20

    def reply(self, code, message, **more):
        body = json.dumps({"message": message, **more}).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def allowed(self):
        key = "Bearer " + TOKEN.read_text().strip()
        if hmac.compare_digest(self.headers.get("Authorization", "").encode(), key.encode()):
            return True
        # tailscale serve sets the login header itself. The extra header stops web pages from posting: they cannot add it.
        return bool(OWNER) and self.headers.get("Tailscale-User-Login") == OWNER and self.headers.get("X-Claude-Inbox") == "1"

    def do_GET(self):
        name = self.path.removeprefix("/app/")
        if self.path.startswith("/app/") and name in APP_FILES:  # no secrets in these; the iPhone's installer sends no headers
            try:
                f = (HOME / "app" / name).open("rb")
            except FileNotFoundError:
                return self.reply(404, "Not published yet")
            with f:
                self.send_response(200)
                self.send_header("Content-Type", APP_FILES[name])
                self.send_header("Content-Length", str(os.fstat(f.fileno()).st_size))
                self.end_headers()
                return shutil.copyfileobj(f, self.wfile)
        if self.path != "/items":
            return self.reply(404, "Not found")
        if not self.allowed():
            return self.reply(401, "Not allowed")
        keep = ("id", "url", "file", "note", "status", "seen", "added", "author", "error")
        self.reply(200, "ok", items=[{k: i[k] for k in keep if i.get(k) is not None} for i in all_items()[:-31:-1]])

    def do_POST(self):
        self.close_connection = True
        if not self.allowed():
            return self.reply(401, "Wrong key")
        try:
            size = int(self.headers.get("Content-Length", 0))
            if self.path == "/upload":
                add_file(self.rfile, size, unquote(self.headers.get("X-Note", "")))
            elif self.path == "/add" and 0 < size <= 20000:
                data = json.loads(self.rfile.read(size))
                add(str(data.get("url", "")), str(data.get("note") or ""))
            else:
                return self.reply(400, "Bad request")
            self.reply(200, "Sent to Claude")
        except (ValueError, AttributeError) as e:
            self.reply(400, f"Not sent: {e}")
        except OSError as e:
            print("add:", e, file=sys.stderr, flush=True)
            self.reply(500, "Not sent: the server could not save it")


def serve():
    threading.Thread(target=worker, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()


def show(items, as_json):
    if as_json:
        print(json.dumps(items, ensure_ascii=False))
        return
    for i in items:
        print(f"{i['id']}  {i['status']}{'' if i['seen'] else ' (new)'}  {i['url'] or i.get('file')}")
        for k in ("author", "seconds", "note", "caption", "language", "transcript", "transcript_error", "no_video", "error"):
            if i.get(k):
                print(f"  {k}: {i[k]}")
        if i["status"] == "ready":
            print(f"  files: {ITEMS / i['id']}")


def main():
    p = argparse.ArgumentParser(prog="claude-inbox", description=__doc__,
                                epilog="On the Mac there is also: claude-inbox fetch ID DIR")
    sub = p.add_subparsers(dest="cmd", required=True)

    def cmd(name, text, example):
        c = sub.add_parser(name, help=text, description=text, epilog=f"example: claude-inbox {example}")
        c.add_argument("--json", action="store_true", help="print JSON")
        return c
    cmd("list", "List shared links", "list --new --json").add_argument("--new", action="store_true", help="only links not marked seen")
    cmd("get", "Show one video", "get 20261227-230000-ab12").add_argument("id")
    a = cmd("add", "Add a link (use - to read it from stdin)", "add https://www.instagram.com/reel/ABC/ --note 'try this'")
    a.add_argument("url")
    a.add_argument("--note", default="")
    u = cmd("upload", "Add a screenshot, photo or video file (use - to read it from stdin)", "upload shot.png --note 'fix this screen'")
    u.add_argument("file")
    u.add_argument("--note", default="")
    cmd("wait", "Wait until a new video is ready or failed, then print it", "wait --json")
    cmd("seen", "Mark a video as seen", "seen 20261227-230000-ab12").add_argument("id")
    cmd("retry", "Process a video again", "retry 20261227-230000-ab12").add_argument("id")
    cmd("app", "Show the iPhone app version that is published", "app --json")
    cmd("serve", "Run the inbox service", "serve")
    if len(sys.argv) == 3 and sys.argv[1] == "_transcribe":
        return transcribe(sys.argv[2])
    if len(sys.argv) == 4 and sys.argv[1] == "_frames":
        return frames(*sys.argv[2:])
    o = p.parse_args()
    ITEMS.mkdir(parents=True, exist_ok=True)
    if o.cmd == "serve":
        return serve()
    if o.cmd == "app":
        try:
            r = json.loads((HOME / "app/version.json").read_text())
        except FileNotFoundError:
            raise ValueError("no iPhone app is published yet") from None
        print(json.dumps(r) if o.json else f"Send to Claude {r['version']} (build {r['build']})")
        return
    if o.cmd == "list":
        return show([i for i in all_items() if not (o.new and i["seen"])], o.json)
    if o.cmd == "add":
        return show([add(sys.stdin.read() if o.url == "-" else o.url, o.note)], o.json)
    if o.cmd == "upload":
        with (sys.stdin.buffer if o.file == "-" else open(o.file, "rb")) as f:
            return show([add_file(f, note=o.note)], o.json)
    if o.cmd == "wait":
        while not (new := [i for i in all_items() if not i["seen"] and i["status"] in ("ready", "failed")]):
            time.sleep(2)
        return show(new, o.json)
    item = load(o.id)
    if o.cmd != "get":
        if item["status"] == "queued":
            raise ValueError("still being processed, try again when it is ready")
        if o.cmd == "retry" and item.get("file", "").startswith("image"):
            raise ValueError("a picture has nothing to process again")
        item.update({"seen": True} if o.cmd == "seen" else {"status": "queued", "seen": False})
        if o.cmd == "retry":
            for k in ("error", "transcript_error", "no_video"):
                item.pop(k, None)
        save(item)
    show([item], o.json)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as e:
        sys.exit(f"claude-inbox: {e}")
