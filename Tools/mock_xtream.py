#!/usr/bin/env python3
"""Local stand-in for an Xtream Codes server, for developing Antenna without a real subscription.

Run:   python3 Tools/mock_xtream.py            (listens on http://127.0.0.1:8765)
Login: server http://127.0.0.1:8765 · username antenna-test · password test1234

.ts streams are a real-time MPEG-TS replay of Apple's public sample video (with a burned-in clock, handy
for checking rewind); .m3u8 streams redirect to public HLS test streams. Both need an internet connection.
Channel 999 always fails, to exercise the error screen.

Movies and series (get_vod_*, get_series*) play short generated test videos: an MP4, and an MKV with two
audio tracks and subtitles, made once with ffmpeg into ~/.cache/antenna-mock. Movie 2999 always fails.
"""
import base64
import os
import subprocess
import json
import re
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

USER, PASS = "antenna-test", "test1234"
PORT = int(os.environ.get("MOCK_PORT", "8765"))
# Like many real subscriptions: a second simultaneous stream is refused until the first one closes.
MAX_CONNECTIONS = int(os.environ.get("MOCK_MAX_CONNECTIONS", "0")) or None
_active = [0]

TEST_STREAMS = [
    "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8",
    "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8",
    "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8",
]

LINEUP = {
    "FR| GENERAL": ["FR| TF1 FHD", "FR| FRANCE 2 FHD", "FR| FRANCE 3 HD", "FR| CANAL+ FHD", "FR| FRANCE 5 HD",
                    "FR| M6 FHD", "FR| ARTE FHD", "FR| C8 HD", "FR| W9 HD", "FR| TMC HD"],
    "FR| NEWS": ["FR| BFM TV FHD", "FR| FRANCEINFO HD", "FR| CNEWS HD", "FR| LCI HD", "FR| FRANCE 24 HD", "FR| EURONEWS HD"],
    "FR| SPORTS": ["FR| BEIN SPORTS 1 FHD", "FR| BEIN SPORTS 2 FHD", "FR| CANAL+ SPORT FHD", "FR| RMC SPORT 1 4K",
                   "FR| EUROSPORT 1 FHD", "FR| L'EQUIPE HD", "FR| DAZN 1 FHD"],
    "FR| CINEMA": ["FR| CANAL+ CINEMA FHD", "FR| OCS MAX FHD", "FR| CINE+ PREMIER FHD", "FR| TCM CINEMA HD"],
    "AFRIQUE": ["AF| TV5MONDE AFRIQUE HD", "AF| CANAL+ AFRIQUE HD", "AF| RTS 1 HD", "AF| 2STV HD", "AF| A+ IVOIRE HD"],
    "KIDS": ["FR| GULLI HD", "FR| DISNEY CHANNEL HD", "FR| CARTOON NETWORK HD"],
    "XXX ADULTS": ["XXX| HIDDEN BY DEFAULT"],
}
TITLES = {
    "FR| GENERAL": ["Le Journal", "Koh-Lanta", "Questions pour un champion", "Envoyé spécial", "Top Chef", "Zone interdite"],
    "FR| NEWS": ["Le Journal", "Édition spéciale", "Le débat du soir", "Info en continu", "Grand reportage"],
    "FR| SPORTS": ["Ligue 1: PSG – OM", "Premier League: Arsenal – Chelsea", "NBA: Lakers – Celtics", "Formule 1 : Grand Prix du Japon",
                   "Champions League Magazine"],
    "FR| CINEMA": ["Inception", "Dune: Part Two", "Intouchables", "Heat", "La Haine"],
    "AFRIQUE": ["Journal Afrique", "Lutte: Grand combat", "Le Grand Talk", "Music Afrika"],
    "KIDS": ["Bluey", "Miraculous", "Pokémon", "Gumball"],
    "XXX ADULTS": ["—"],
}

CATEGORIES, STREAMS = [], []
sid = 100
for ci, (cat, names) in enumerate(LINEUP.items(), start=1):
    CATEGORIES.append({"category_id": str(ci), "category_name": cat, "parent_id": 0})
    for name in names:
        sid += 1
        STREAMS.append({"num": len(STREAMS) + 1, "name": name, "stream_type": "live", "stream_id": sid,
                        "stream_icon": "", "epg_channel_id": "" if "TMC" in name else f"ch{sid}.fr",
                        "added": "1700000000", "category_id": str(ci), "tv_archive": 0, "_cat": cat})
# MOCK_EXTRA_CHANNELS=6000: a lineup the size of a big subscription, to test the app at scale.
for i in range(int(os.environ.get("MOCK_EXTRA_CHANNELS", "0"))):
    ci = len(LINEUP) + 1 + i // 100
    if i % 100 == 0:
        CATEGORIES.append({"category_id": str(ci), "category_name": f"EXTRA {ci}", "parent_id": 0})
        TITLES[f"EXTRA {ci}"] = ["Programme A", "Programme B", "Programme C"]
    sid += 1
    STREAMS.append({"num": len(STREAMS) + 1, "name": f"XX| EXTRA CHANNEL {i + 1} HD", "stream_type": "live", "stream_id": sid,
                    "stream_icon": "", "epg_channel_id": f"ch{sid}.fr", "added": "1700000000", "category_id": str(ci),
                    "tv_archive": 0, "_cat": f"EXTRA {ci}"})
STREAMS.append({"num": 999, "name": "FR| BROKEN CHANNEL", "stream_type": "live", "stream_id": 999, "stream_icon": "",
                "epg_channel_id": "", "category_id": "1", "tv_archive": 0, "_cat": "FR| GENERAL"})


SAMPLE = "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/gear2/"
_segments, _lock = [], threading.RLock()


def sample_segments(count=12):
    """First `count` segments of the sample as (bytes, seconds), downloaded once."""
    with _lock:
        if not _segments:
            playlist = urllib.request.urlopen(SAMPLE + "prog_index.m3u8").read().decode()
            parts = re.findall(r"#EXTINF:([\d.]+),.*?\n#EXT-X-BYTERANGE:(\d+)@(\d+)", playlist)[:count]
            end = max(int(n) + int(o) for _, n, o in parts)
            req = urllib.request.Request(SAMPLE + "main.ts", headers={"Range": f"bytes=0-{end - 1}"})
            blob = urllib.request.urlopen(req).read()
            for dur, n, o in parts:
                _segments.append((blob[int(o):int(o) + int(n)], float(dur)))
        return list(_segments)


def stream_live_ts(handler):
    """Sends the sample as an endless live stream, paced at real time like a broadcast."""
    with _lock:
        if MAX_CONNECTIONS and _active[0] >= MAX_CONNECTIONS:
            handler.send_response(403); handler.end_headers()
            print("mock: refused stream, connection limit reached")
            return
        _active[0] += 1
    try:
        _stream_live_ts(handler)
    finally:
        with _lock:
            _active[0] -= 1


def _stream_live_ts(handler):
    handler.send_response(200)
    handler.send_header("Content-Type", "video/mp2t")
    handler.end_headers()
    try:
        while True:
            for data, dur in sample_segments():
                # MOCK_BURSTY=1 sends each ~10 s segment in one go, like providers that deliver in bursts.
                pieces = 1 if os.environ.get("MOCK_BURSTY") else 20
                step = len(data) // pieces + 1
                for i in range(0, len(data), step):
                    handler.wfile.write(data[i:i + step])
                    handler.wfile.flush()
                    time.sleep(dur / pieces)
    except (BrokenPipeError, ConnectionResetError):
        pass


def b64(s):
    return base64.b64encode(s.encode()).decode()


def epg_for(stream_id, limit):
    stream = next((s for s in STREAMS if s["stream_id"] == stream_id), None)
    if not stream or not stream["epg_channel_id"]:
        return []
    titles = TITLES[stream["_cat"]]
    durations = [30, 45, 60, 90, 120] if "SPORT" not in stream["_cat"] else [105, 120, 90]
    now = int(time.time())
    t = now - (now % 1800) - (stream_id % 4) * 900
    out = []
    for i in range(limit):
        d = durations[(stream_id + i) % len(durations)] * 60
        title = titles[(stream_id + i) % len(titles)]
        out.append({"id": str(i), "title": b64(title), "description": b64(f"{title}, live on {stream['name'][4:]}."),
                    "start_timestamp": str(t), "stop_timestamp": str(t + d), "channel_id": stream["epg_channel_id"]})
        t += d
    return out


def xmltv():
    """The whole guide for every channel, as providers serve it at xmltv.php."""
    from xml.sax.saxutils import escape
    out = ['<?xml version="1.0" encoding="UTF-8"?>', "<tv>"]
    for s in STREAMS:
        if s["epg_channel_id"]:
            out.append(f'<channel id="{s["epg_channel_id"]}"><display-name>{escape(s["name"])}</display-name></channel>')
    for s in STREAMS:
        for e in epg_for(s["stream_id"], 12):
            fmt = lambda t: time.strftime("%Y%m%d%H%M%S +0000", time.gmtime(int(t)))
            title = base64.b64decode(e["title"]).decode()
            desc = base64.b64decode(e["description"]).decode()
            out.append(f'<programme start="{fmt(e["start_timestamp"])}" stop="{fmt(e["stop_timestamp"])}" channel="{e["channel_id"]}">'
                       f'<title lang="fr">{escape(title)}</title><desc lang="fr">{escape(desc)}</desc></programme>')
    out.append("</tv>")
    return "\n".join(out).encode()


# ---------------------------------------------------------------- movies and series
MEDIA_DIR = os.path.expanduser("~/.cache/antenna-mock")
VOD_CATEGORIES = [("101", "EN| MOVIES"), ("102", "FR| FILMS"), ("103", "4K| UHD"), ("109", "XXX| ADULT MOVIES")]
SERIES_CATEGORIES = [("201", "EN| SERIES"), ("202", "FR| SÉRIES")]
MOVIE_NAMES = ["Big Buck Bunny", "Sintel", "Tears of Steel", "Elephants Dream", "Cosmos Laundromat", "Spring",
               "Agent 327", "Caminandes", "Glass Half", "Hero", "Coffee Run", "Sprite Fright", "Charge", "Wing It!"]
VODS = []
for ci, (cid, cname) in enumerate(VOD_CATEGORIES):
    for i in range(int(os.environ.get("MOCK_MOVIES_PER_CATEGORY", "24"))):
        mid = 2000 + ci * 100 + i
        base = MOVIE_NAMES[(ci * 5 + i) % len(MOVIE_NAMES)]
        name = f"{cname.split('|')[0]}| {base}" + (f" {i // len(MOVIE_NAMES) + 1}" if i >= len(MOVIE_NAMES) else "") + f" ({2008 + i % 17})"
        VODS.append({"num": len(VODS) + 1, "name": name, "stream_type": "movie", "stream_id": mid,
                     "stream_icon": f"http://{{host}}/poster/{mid}.svg", "rating": str(round(5 + (i * 7 % 50) / 10, 1)),
                     "added": str(1700000000 + mid), "category_id": cid, "container_extension": "mkv" if i % 3 == 1 else "mp4"})
VODS.append({"num": len(VODS) + 1, "name": "EN| Broken Movie (2020)", "stream_type": "movie", "stream_id": 2999, "stream_icon": "",
             "rating": "1", "added": "1700000000", "category_id": "101", "container_extension": "mp4"})
SERIES = []
for ci, (cid, cname) in enumerate(SERIES_CATEGORIES):
    for i, base in enumerate(["The Orchard", "Night Shift", "Coastline", "Harbour Lights"]):
        sid_ = 3000 + ci * 10 + i
        SERIES.append({"num": len(SERIES) + 1, "name": f"{cname.split('|')[0]}| {base}", "series_id": sid_,
                       "cover": f"http://{{host}}/poster/{sid_}.svg", "plot": f"{base}: a test series with two seasons.",
                       "genre": "Drama", "releaseDate": "2021-03-01", "rating": "7.4", "category_id": cid,
                       "last_modified": str(1700000000 + sid_), "backdrop_path": []})


def ensure_media():
    """Makes the test videos once: 90 s with a running counter and a beep, as MP4 (H.264/AAC) and MKV (two audio tracks, subtitles)."""
    os.makedirs(MEDIA_DIR, exist_ok=True)
    mp4, mkv = os.path.join(MEDIA_DIR, "test.mp4"), os.path.join(MEDIA_DIR, "test.mkv")
    srt = os.path.join(MEDIA_DIR, "test.srt")
    if not os.path.exists(srt):
        with open(srt, "w") as f:
            for n in range(1, 30):
                a, b = (n - 1) * 3, (n - 1) * 3 + 2
                f.write(f"{n}\n00:00:{a:02d},000 --> 00:00:{b:02d},500\nSubtitle line {n}\n\n" if b < 60 else
                        f"{n}\n00:01:{a - 60:02d},000 --> 00:01:{b - 60:02d},500\nSubtitle line {n}\n\n")
    # testsrc draws a running seconds counter, so a seek is easy to check by eye
    video = ["-f", "lavfi", "-i", "testsrc=size=1280x720:rate=25:duration=90"]
    if not os.path.exists(mp4):
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", *video, "-f", "lavfi", "-i", "sine=frequency=440:duration=90",
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "veryfast", "-c:a", "aac",
                        "-movflags", "+faststart", mp4], check=True)
    if not os.path.exists(mkv):
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", *video, "-f", "lavfi", "-i", "sine=frequency=440:duration=90",
                        "-f", "lavfi", "-i", "sine=frequency=880:duration=90", "-i", srt,
                        "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                        "-preset", "veryfast", "-c:a", "aac", "-c:s", "srt",
                        "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fra", "-metadata:s:s:0", "language=eng", mkv],
                       check=True)
    return {"mp4": mp4, "mkv": mkv, "srt": srt}


def poster_svg(pid):
    item = next((v for v in VODS if v["stream_id"] == pid), None) or next((s for s in SERIES if s["series_id"] == pid), None)
    title = (item["name"].split("| ", 1)[-1] if item else str(pid)).replace("&", "&amp;").replace("<", "")
    hue = pid * 47 % 360
    words, lines, line = title.split(), [], ""
    for w in words:
        if len(line) + len(w) > 12 and line:
            lines.append(line); line = w
        else:
            line = (line + " " + w).strip()
    lines.append(line)
    text = "".join(f'<text x="150" y="{230 + k * 46}" font-size="38" text-anchor="middle" fill="white" '
                   f'font-family="Helvetica" font-weight="bold">{t}</text>' for k, t in enumerate(lines))
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="300" height="450"><defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1">'
            f'<stop offset="0" stop-color="hsl({hue},60%,45%)"/><stop offset="1" stop-color="hsl({(hue + 40) % 360},70%,15%)"/>'
            f'</linearGradient></defs><rect width="300" height="450" fill="url(#g)"/>{text}</svg>').encode()


def serve_file(handler, path, ctype):
    """A file with HTTP Range support, as providers serve movies (players seek with ranges)."""
    size = os.path.getsize(path)
    start, end = 0, size - 1
    rng = handler.headers.get("Range")
    if rng and rng.startswith("bytes="):
        a, _, b = rng[6:].split(",")[0].partition("-")
        if a:
            start = int(a)
            if b:
                end = min(int(b), size - 1)
        elif b:
            start = max(0, size - int(b))
        handler.send_response(206)
        handler.send_header("Content-Range", f"bytes {start}-{end}/{size}")
    else:
        handler.send_response(200)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Accept-Ranges", "bytes")
    handler.send_header("Content-Length", str(end - start + 1))
    handler.end_headers()
    if handler.command == "HEAD":
        return
    try:
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                chunk = f.read(min(65536, left))
                if not chunk:
                    break
                handler.wfile.write(chunk)
                left -= len(chunk)
    except (BrokenPipeError, ConnectionResetError):
        pass


def with_host(obj, host):
    return json.loads(json.dumps(obj).replace("{host}", host))


def series_info(sid_):
    s = next((x for x in SERIES if x["series_id"] == sid_), None)
    if not s:
        return {"info": {}, "episodes": {}}
    eps = {}
    for season in (1, 2):
        eps[str(season)] = [{"id": str(sid_ * 100 + season * 10 + e), "episode_num": e, "season": season,
                             "title": f"{s['name'].split('| ', 1)[-1]} S{season:02d}E{e:02d} - Episode {e}",
                             "container_extension": "mkv" if e == 2 else "mp4",
                             "info": {"plot": f"Episode {e} of season {season}.", "duration_secs": 90, "duration": "00:01:30",
                                      "movie_image": s["cover"], "releasedate": f"2021-0{season}-1{e}"}}
                            for e in (1, 2, 3)]
    return {"seasons": [{"season_number": 1, "name": "Season 1"}, {"season_number": 2, "name": "Season 2"}],
            "info": {"name": s["name"], "cover": s["cover"], "plot": s["plot"], "genre": "Drama", "releaseDate": "2021-03-01",
                     "rating": "7.4", "backdrop_path": [s["cover"]]},
            "episodes": eps}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print("mock:", self.command, self.path.split("?")[0], fmt % args if "%" in fmt else "")

    def send_json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def end_headers(self):
        # MOCK_CORS=1 lets a web page on another origin call this server (a desktop browser test of the LG app).
        # Off by default, like a real provider, so a TV's behaviour is tested honestly.
        if os.environ.get("MOCK_CORS"):
            self.send_header("Access-Control-Allow-Origin", "*")
        super().end_headers()

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/player_api.php":
            if q.get("username") != USER or q.get("password") != PASS:
                return self.send_json({"user_info": {"auth": 0}})
            action = q.get("action")
            if action is None:
                return self.send_json({
                    "user_info": {"username": USER, "auth": 1, "status": "Active", "exp_date": "1804550400",
                                  "is_trial": "0", "active_cons": "0", "max_connections": "2",
                                  "allowed_output_formats": ["m3u8", "ts"]},
                    "server_info": {"url": "127.0.0.1", "port": str(PORT), "timezone": "Europe/Paris"}})
            if action == "get_live_categories":
                return self.send_json(CATEGORIES)
            if action == "get_live_streams":
                return self.send_json([{k: v for k, v in s.items() if k != "_cat"} for s in STREAMS])
            host = self.headers.get("Host") or f"127.0.0.1:{PORT}"
            cat = q.get("category_id")
            if action == "get_vod_categories":
                return self.send_json([{"category_id": c, "category_name": n, "parent_id": 0} for c, n in VOD_CATEGORIES])
            if action == "get_vod_streams":
                return self.send_json(with_host([v for v in VODS if not cat or v["category_id"] == cat], host))
            if action == "get_vod_info":
                v = next((x for x in VODS if str(x["stream_id"]) == q.get("vod_id")), None)
                if not v:
                    return self.send_json([])
                v = with_host(v, host)
                return self.send_json({"info": {"name": v["name"], "movie_image": v["stream_icon"], "backdrop_path": [v["stream_icon"]],
                                                "plot": f"{v['name']}: a test movie, 90 seconds long, with a running clock.",
                                                "genre": "Animation, Test", "releasedate": "2015-05-01", "duration_secs": 90,
                                                "duration": "00:01:30", "rating": v["rating"], "director": "Mock", "cast": "Nobody"},
                                       "movie_data": {"stream_id": v["stream_id"], "name": v["name"], "container_extension": v["container_extension"]}})
            if action == "get_series_categories":
                return self.send_json([{"category_id": c, "category_name": n, "parent_id": 0} for c, n in SERIES_CATEGORIES])
            if action == "get_series":
                return self.send_json(with_host([s for s in SERIES if not cat or s["category_id"] == cat], host))
            if action == "get_series_info":
                return self.send_json(with_host(series_info(int(q.get("series_id", 0))), host))
            if action == "get_short_epg":
                return self.send_json({"epg_listings": epg_for(int(q.get("stream_id", 0)), int(q.get("limit", 10)))})
            return self.send_json([])
        if url.path == "/xmltv.php":
            if q.get("username") != USER or q.get("password") != PASS:
                self.send_response(401); self.end_headers(); return
            body = xmltv()
            self.send_response(200)
            self.send_header("Content-Type", "application/xml")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        parts = url.path.strip("/").split("/")
        if len(parts) == 2 and parts[0] == "poster":
            body = poster_svg(int(parts[1].split(".")[0]))
            self.send_response(200)
            self.send_header("Content-Type", "image/svg+xml")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if len(parts) == 1 and parts[0] == "test.srt":
            return serve_file(self, ensure_media()["srt"], "text/plain; charset=utf-8")
        if len(parts) == 4 and parts[0] in ("movie", "series"):
            if parts[1] != USER or parts[2] != PASS:
                self.send_response(403); self.end_headers(); return
            if parts[3].startswith("2999."):
                self.send_response(404); self.end_headers(); return
            media = ensure_media()
            ext = parts[3].rsplit(".", 1)[-1]
            return serve_file(self, media["mkv"] if ext == "mkv" else media["mp4"], "video/x-matroska" if ext == "mkv" else "video/mp4")
        if len(parts) == 4 and parts[0] == "live":
            if parts[1] != USER or parts[2] != PASS:
                self.send_response(403); self.end_headers(); return
            stream_id = int(parts[3].split(".")[0])
            if stream_id == 999:
                self.send_response(404); self.end_headers(); return
            if parts[3].endswith(".ts"):
                return stream_live_ts(self)
            self.send_response(302)
            self.send_header("Location", TEST_STREAMS[stream_id % len(TEST_STREAMS)])
            self.end_headers()
            return
        self.send_response(404); self.end_headers()


if __name__ == "__main__":
    print(f"Mock Xtream server on http://127.0.0.1:{PORT}  (user {USER} / pass {PASS})")
    # MOCK_HOST=0.0.0.0 makes it reachable from other devices (e.g. to test casting between simulators).
    ThreadingHTTPServer((os.environ.get("MOCK_HOST", "127.0.0.1"), PORT), Handler).serve_forever()
