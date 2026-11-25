#!/usr/bin/env python3
"""A minimal lyrics server for the self-hosted template (../self-hosted.js). Standard library only.

    python3 server.py [--port 8765] [--dir lyrics] [--token SECRET]

It serves one folder of lyrics files named "Artist - Title.lrc" (synced) or "Artist - Title.txt"
(plain) and answers two LRCLIB-style endpoints:

    GET /api/search?track_name=…&artist_name=…   a JSON array of records
    GET /api/get/<id>                            one record, or 404

The album and the duration come from the [al:…] and [length:mm:ss] tags of an .lrc file. With
--token, requests must carry "Authorization: Bearer SECRET". It listens on 127.0.0.1 only.
"""
import argparse
import json
import os
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

TAG = re.compile(r"^\[(ar|ti|al|length):(.*)\]\s*$", re.I | re.M)
TIMED = re.compile(r"^\[\d+:\d+(?:[.:]\d+)?\]", re.M)


def seconds(text):
    """"03:34" or "214" as seconds; 0 when it is neither."""
    try:
        return sum(float(part) * 60 ** i for i, part in enumerate(reversed(text.strip().split(":"))))
    except ValueError:
        return 0


def load(folder):
    """Every lyrics file in the folder as a record, numbered in file-name order."""
    records = []
    for name in sorted(os.listdir(folder)):
        stem, ext = os.path.splitext(name)
        if ext.lower() not in (".lrc", ".txt") or " - " not in stem:
            continue
        artist, title = stem.split(" - ", 1)
        with open(os.path.join(folder, name), encoding="utf-8") as f:
            text = f.read()
        tags = {key.lower(): value.strip() for key, value in TAG.findall(text)}
        synced = bool(TIMED.search(text))
        plain = "\n".join(line for line in TIMED.sub("", TAG.sub("", text)).splitlines() if line.strip())
        records.append({
            "id": len(records) + 1,
            "trackName": tags.get("ti", title),
            "artistName": tags.get("ar", artist),
            "albumName": tags.get("al", ""),
            "duration": seconds(tags.get("length", "")),
            "instrumental": False,
            "plainLyrics": plain,
            "syncedLyrics": TAG.sub("", text).strip() if synced else None,
        })
    return records


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        token = self.server.token
        if token and self.headers.get("Authorization") != "Bearer " + token:
            return self.reply(401, {"statusCode": 401, "name": "Unauthorized",
                                    "message": "missing or wrong token"})
        records = load(self.server.folder)
        url = urlparse(self.path)
        if url.path == "/api/search":
            query = parse_qs(url.query)
            title = query.get("track_name", [""])[0].casefold()
            artist = query.get("artist_name", [""])[0].casefold()
            return self.reply(200, [r for r in records if title and title in r["trackName"].casefold()
                                    and artist in r["artistName"].casefold()])
        if url.path.startswith("/api/get/"):
            for r in records:
                if str(r["id"]) == url.path[len("/api/get/"):]:
                    return self.reply(200, r)
        return self.reply(404, {"statusCode": 404, "name": "TrackNotFound",
                                "message": "Failed to find specified track"})


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description="Minimal LRCLIB-style lyrics server for the self-hosted template")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--dir", default=os.path.join(here, "lyrics"), help="folder of .lrc / .txt files")
    parser.add_argument("--token", default="", help="require this bearer token")
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.folder, server.token = args.dir, args.token
    print("serving %s on http://127.0.0.1:%d" % (args.dir, args.port), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
