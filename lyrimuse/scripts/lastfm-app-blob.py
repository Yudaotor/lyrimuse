#!/usr/bin/env python3
"""Write the built-in Last.fm API credentials into an .app as Contents/Resources/lastfm-app.dat.

build.sh calls this before signing the bundle. Sources, first match wins:
  1. env LYRIMUSE_LASTFM_API_KEY + LYRIMUSE_LASTFM_SHARED_SECRET (release.yml, from repository secrets),
     optional LYRIMUSE_LASTFM_ACCOUNT
  2. the JSON file in env LYRIMUSE_LASTFM_BUILTIN_FILE, default ~/.config/lyrimuse-secrets/lastfm-builtin.json
     (fields api_key / shared_secret, optional account)
The account is the Last.fm user that owns the key (the app checks its Pro status); without it the app falls back to
LastfmBuiltinCredentials.defaultAccount.
LYRIMUSE_NO_LASTFM_BUILTIN=1 skips both (to try a build without the key).
Neither present: the output file is removed and the build has no built-in key (source builds, forks).

The blob is lightly masked, not encrypted: base64 of ("v1\\n" + key + "\\n" + secret [+ "\\n" + account]) XOR a
SHA-256 keystream seeded with MASK_SEED. Decoders: engine lastfmbuiltin.go, Core LastfmBuiltinCredentials.swift; the
three must agree (both test suites decode the same fixed vectors produced here).

Usage: lastfm-app-blob.py <output path>                prints "injected" or "absent", never the credentials
       lastfm-app-blob.py --encode KEY SECRET [ACCOUNT] print the blob (test vectors only)
"""
import base64
import hashlib
import json
import os
import sys

MASK_SEED = "me.yudaotor.lyrimuse/lastfm-app"


def mask(n):
    out = bytearray()
    i = 0
    while len(out) < n:
        out += hashlib.sha256(f"{MASK_SEED}:{i}".encode()).digest()
        i += 1
    return bytes(out[:n])


def encode(key, secret, account=""):
    plain = f"v1\n{key}\n{secret}{chr(10) + account if account else ''}".encode()
    return base64.b64encode(bytes(a ^ b for a, b in zip(plain, mask(len(plain))))).decode()


def credentials():
    if os.environ.get("LYRIMUSE_NO_LASTFM_BUILTIN") == "1":
        return None
    key = os.environ.get("LYRIMUSE_LASTFM_API_KEY", "").strip()
    secret = os.environ.get("LYRIMUSE_LASTFM_SHARED_SECRET", "").strip()
    if key and secret:
        return key, secret, os.environ.get("LYRIMUSE_LASTFM_ACCOUNT", "").strip()
    path = os.environ.get("LYRIMUSE_LASTFM_BUILTIN_FILE") or os.path.expanduser("~/.config/lyrimuse-secrets/lastfm-builtin.json")
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return None
    key = str(data.get("api_key", "")).strip()
    secret = str(data.get("shared_secret", "")).strip()
    account = str(data.get("account", "")).strip()
    return (key, secret, account) if key and secret else None


def main():
    if len(sys.argv) in (4, 5) and sys.argv[1] == "--encode":
        print(encode(*sys.argv[2:]))
        return 0
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    out = sys.argv[1]
    creds = credentials()
    if creds is None:
        if os.path.exists(out):
            os.remove(out)
        print("absent")
        return 0
    if any(c.isspace() for c in "".join(creds)):
        print("!! built-in Last.fm credentials contain whitespace", file=sys.stderr)
        return 1
    with open(out, "w", encoding="ascii") as f:
        f.write(encode(*creds))
    print("injected")
    return 0


if __name__ == "__main__":
    sys.exit(main())
