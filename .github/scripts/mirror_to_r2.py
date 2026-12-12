#!/usr/bin/env python3
"""把一个版本的更新包和 appcast 镜像到 Cloudflare R2(dl.yudaotor.me),给「更新源」的国内镜像用;
增量包(.delta)和崩溃符号包只放 R2、不进 GitHub Release,也由它上传。

用法:
  只传文件(release.yml 在 appcast 公开之前传增量包和符号包,不写 appcast、不清理):
    mirror_to_r2.py --tag v1.16.0 [--archive A-from-v1.15.1.delta …] [--symbols symbols-for-crash-reports-v1.16.0-arm64.zip …]
  镜像(Release 公开之后):
    mirror_to_r2.py --tag v1.15.1 --appcast appcast.xml --archive A.tar.xz --archive A-intel.tar.xz [--archive A-from-v1.15.0.delta …] [--keep 6]
  都可以加 --dry-run:只打印要传的清单和镜像 appcast 的 enclosure,不连 R2。

桶里的布局(App 侧 `UpdateSource.mirrorBase` 读的就是这几个固定地址):
  lyrimuse/<tag>/<更新包>      这一版的 .tar.xz 和增量包 .delta(appcast 里列的每一个都要传),一年缓存、不可变
  lyrimuse/latest/appcast.xml  最新正式版的 appcast(正式版才写)
  lyrimuse/beta/appcast.xml    含测试版在内最高的那一版的 appcast(版本号不低于桶里那份才覆盖)
  lyrimuse/symbols/<符号包>    symbols-for-crash-reports-v<版本>-arm64|intel.zip,不随 --keep 清理(老版本的崩溃还要还原)
镜像 appcast = GitHub 那份只把整包 enclosure 的 releases/download/<tag>/ 换成 lyrimuse/<tag>/,签名、长度、其余字节不动;
增量包 enclosure 在 GitHub 那份里就已经指着 lyrimuse/<tag>/,原样不动。签名是对文件算的,原样搬过去照样对得上。

先传包、HEAD 核对大小和 sha256 元数据,再写 appcast:appcast 永远不会指向还没传上去的包。
--keep N:只留版本号最高的 N 个版本目录,latest / beta 两份 appcast 指着的目录永远不删。

凭据从环境变量读:R2_ACCOUNT_ID、R2_ACCESS_KEY_ID、R2_SECRET_ACCESS_KEY(只能读写 lyrimuse-dl 这个桶的 S3 凭据)。
只用标准库,本机补传和 release.yml 用同一份。决策见 docs/features 15 章决策 167、170。
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import hmac
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import tempfile
import xml.etree.ElementTree as ET

import check_appcast

BUCKET = "lyrimuse-dl"
PREFIX = "lyrimuse"
PUBLIC_BASE = "https://dl.yudaotor.me/lyrimuse"
GITHUB_DOWNLOAD = "https://github.com/Yudaotor/lyrimuse/releases/download"
ARCHIVE_CACHE = "public, max-age=31536000, immutable"
APPCAST_CACHE = "public, max-age=300"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
TAG_RE = re.compile(r"^v\d+\.\d+\.\d+(-(alpha|beta|rc)\.\d+)?$")


class S3:
    def __init__(self, account: str, key_id: str, secret: str):
        self.host = f"{account}.r2.cloudflarestorage.com"
        self.key_id, self.secret = key_id, secret

    def request(self, method: str, key: str = "", body: bytes = b"", headers: dict[str, str] | None = None,
                query: dict[str, str] | None = None) -> tuple[int, dict[str, str], bytes]:
        now = datetime.datetime.now(datetime.timezone.utc)
        amz, day = now.strftime("%Y%m%dT%H%M%SZ"), now.strftime("%Y%m%d")
        payload_hash = hashlib.sha256(body).hexdigest()
        path = "/" + BUCKET + ("/" + urllib.parse.quote(key, safe="/-_.~") if key else "")
        qs = "&".join(f"{urllib.parse.quote(k, safe='-_.~')}={urllib.parse.quote(v, safe='-_.~')}"
                      for k, v in sorted((query or {}).items()))
        signed = {"host": self.host, "x-amz-content-sha256": payload_hash, "x-amz-date": amz}
        signed.update({k.lower(): v for k, v in (headers or {}).items()})
        names = sorted(signed)
        canonical = "\n".join([method, path, qs, "".join(f"{n}:{signed[n].strip()}\n" for n in names),
                               ";".join(names), payload_hash])
        scope = f"{day}/auto/s3/aws4_request"
        to_sign = "\n".join(["AWS4-HMAC-SHA256", amz, scope, hashlib.sha256(canonical.encode()).hexdigest()])
        k = ("AWS4" + self.secret).encode()
        for part in (day, "auto", "s3", "aws4_request"):
            k = hmac.new(k, part.encode(), hashlib.sha256).digest()
        signature = hmac.new(k, to_sign.encode(), hashlib.sha256).hexdigest()
        send = {n: v for n, v in signed.items() if n != "host"}
        send["authorization"] = (f"AWS4-HMAC-SHA256 Credential={self.key_id}/{scope}, "
                                 f"SignedHeaders={';'.join(names)}, Signature={signature}")
        url = f"https://{self.host}{path}" + (f"?{qs}" if qs else "")
        req = urllib.request.Request(url, data=body if method in ("PUT", "POST") else None, method=method, headers=send)
        try:
            with urllib.request.urlopen(req, timeout=600) as r:
                return r.status, {k.lower(): v for k, v in r.headers.items()}, r.read()
        except urllib.error.HTTPError as e:
            return e.code, {k.lower(): v for k, v in e.headers.items()}, e.read()

    def put(self, key: str, body: bytes, content_type: str, cache: str, extra: dict[str, str] | None = None) -> None:
        headers = {"content-type": content_type, "cache-control": cache}
        headers.update(extra or {})
        status, _, resp = self.request("PUT", key, body, headers)
        if status != 200:
            raise RuntimeError(f"PUT {key} -> {status} {resp[:300]!r}")

    def head(self, key: str) -> dict[str, str] | None:
        status, headers, _ = self.request("HEAD", key)
        if status == 404:
            return None
        if status != 200:
            raise RuntimeError(f"HEAD {key} -> {status}")
        return headers

    def get(self, key: str) -> bytes | None:
        status, _, body = self.request("GET", key)
        if status == 404:
            return None
        if status != 200:
            raise RuntimeError(f"GET {key} -> {status} {body[:300]!r}")
        return body

    def delete(self, key: str) -> None:
        status, _, resp = self.request("DELETE", key)
        if status not in (200, 204):
            raise RuntimeError(f"DELETE {key} -> {status} {resp[:300]!r}")

    def list_keys(self, prefix: str) -> list[str]:
        keys: list[str] = []
        token = None
        while True:
            query = {"list-type": "2", "prefix": prefix}
            if token:
                query["continuation-token"] = token
            status, _, body = self.request("GET", query=query)
            if status != 200:
                raise RuntimeError(f"LIST {prefix} -> {status} {body[:300]!r}")
            root = ET.fromstring(body)
            ns = {"s3": root.tag.split("}")[0].strip("{")} if root.tag.startswith("{") else {}
            find = (lambda el, name: el.findall(f"s3:{name}", ns)) if ns else (lambda el, name: el.findall(name))
            keys += [c.findtext("s3:Key" if ns else "Key", namespaces=ns) for c in find(root, "Contents")]
            truncated = root.findtext("s3:IsTruncated" if ns else "IsTruncated", namespaces=ns) == "true"
            token = root.findtext("s3:NextContinuationToken" if ns else "NextContinuationToken", namespaces=ns)
            if not truncated or not token:
                return keys


def mirror_appcast(text: str, tag: str) -> str:
    """整包 enclosure 地址换到镜像,别的字节不动;增量包必须本来就在镜像上;换完不许再有 GitHub 下载地址。"""
    github_dir = f'url="{GITHUB_DOWNLOAD}/{tag}/'
    mirror_dir = f'url="{PUBLIC_BASE}/{tag}/'
    urls = re.findall(r'<enclosure url="([^"]+)"', text)
    if text.count("<enclosure ") != len(urls):
        raise ValueError("有 enclosure 的第一个属性不是 url,认不出")
    full = [u for u in urls if not u.endswith(".delta")]
    deltas = [u for u in urls if u.endswith(".delta")]
    if not full or text.count(github_dir) != len(full):
        raise ValueError(f"appcast 里 {len(full)} 个整包 enclosure,指向 {GITHUB_DOWNLOAD}/{tag}/ 的有 {text.count(github_dir)} 个,对不上")
    if text.count(mirror_dir) != len(deltas):
        raise ValueError(f"appcast 里 {len(deltas)} 个增量包,在 {PUBLIC_BASE}/{tag}/ 的有 {text.count(mirror_dir)} 个:增量包只放镜像")
    out = text.replace(github_dir, mirror_dir)
    if GITHUB_DOWNLOAD in out:
        raise ValueError("换完还有 GitHub 下载地址")
    attrs = lambda t: re.findall(r'(sparkle:edSignature|length|sparkle:version)="([^"]*)"', t)
    if attrs(out) != attrs(text):
        raise ValueError("签名 / 长度 / 版本属性被改动了")
    return out


def enclosure_names(text: str) -> list[str]:
    return [u.rsplit("/", 1)[1] for u in re.findall(r'<enclosure url="([^"]+)"', text)]


def feed_version(text: str | bytes | None) -> tuple[int, ...] | None:
    """appcast 里最高的 sparkle:version(四段纯数字),读不出就 None。"""
    if not text:
        return None
    root = ET.fromstring(text)
    versions = []
    for item in root.iter("item"):
        v = item.findtext(f"{{{SPARKLE_NS}}}version") or ""
        if re.fullmatch(r"\d+(\.\d+)*", v):
            versions.append(tuple(int(x) for x in v.split(".")))
    return max(versions) if versions else None


def tag_from_feed(text: bytes | None) -> str | None:
    if not text:
        return None
    m = re.search(rf'url="{re.escape(PUBLIC_BASE)}/(v[^/"]+)/', text.decode())
    return m.group(1) if m else None


def tag_version(tag: str) -> tuple[int, ...]:
    """版本目录排序用:正式版排在同号的预发布之后(alpha < beta < rc < 正式)。"""
    m = re.match(r"^v(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?$", tag)
    if not m:
        return (-1,)
    rank = {"alpha": 0, "beta": 1, "rc": 2, None: 3}[m.group(4)]
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), rank, int(m.group(5) or 0))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--tag", required=True)
    ap.add_argument("--appcast", help="GitHub Release 上那份 appcast.xml;不给 = 只传文件,不写 appcast、不清理")
    ap.add_argument("--archive", action="append", default=[], help="传到 <tag>/ 的更新包;给了 --appcast 时必须正好是它列的每一个")
    ap.add_argument("--symbols", action="append", default=[], help="崩溃符号包,传到 symbols/")
    ap.add_argument("--keep", type=int, default=0, help="只留版本号最高的 N 个版本目录(0 = 不删)")
    ap.add_argument("--dry-run", action="store_true", help="只打印要传的清单、生成镜像 appcast 并核对,不连 R2")
    args = ap.parse_args()

    tag = args.tag
    if not TAG_RE.match(tag):
        sys.exit(f"tag 形状不对: {tag!r}")
    prerelease = "-" in tag
    archives = {os.path.basename(p): p for p in args.archive}
    uploads = [(f"{PREFIX}/{tag}/{name}", path) for name, path in archives.items()]
    uploads += [(f"{PREFIX}/symbols/{os.path.basename(p)}", p) for p in args.symbols]
    if any(not re.fullmatch(r"symbols-for-crash-reports-v[^/]+-(arm64|intel)\.zip", os.path.basename(p)) for p in args.symbols):
        sys.exit(f"--symbols 只收 symbols-for-crash-reports-v<版本>-arm64|intel.zip: {args.symbols}")
    if not uploads:
        sys.exit("没有要传的文件")
    mirrored = None
    if args.appcast:
        source = open(args.appcast, encoding="utf-8").read()
        mirrored = mirror_appcast(source, tag)
        if sorted(enclosure_names(source)) != sorted(archives):
            sys.exit(f"appcast 列的包 {enclosure_names(source)} 跟给的 {sorted(archives)} 对不上")
        with tempfile.NamedTemporaryFile("w", suffix=".xml", encoding="utf-8", delete=False) as f:
            f.write(mirrored)
        try:
            problems = check_appcast.check(f.name, tag=tag, source="mirror")
        finally:
            os.remove(f.name)
        if problems:
            sys.exit("镜像 appcast 自检失败:\n  - " + "\n  - ".join(problems))
        for line in mirrored.splitlines():
            if "<enclosure " in line:
                print("镜像 enclosure:", re.sub(r'sparkle:edSignature="([^"]{8})[^"]*"', r'sparkle:edSignature="\1…"', line.strip()))
    for key, path in uploads:
        print(f"要传  {PUBLIC_BASE.rsplit('/', 1)[0]}/{key}({os.path.getsize(path)} 字节)")
    if args.dry_run:
        return 0

    try:
        s3 = S3(os.environ["R2_ACCOUNT_ID"], os.environ["R2_ACCESS_KEY_ID"], os.environ["R2_SECRET_ACCESS_KEY"])
    except KeyError as e:
        sys.exit(f"缺环境变量 {e}")

    for key, path in uploads:
        name = os.path.basename(path)
        data = open(path, "rb").read()
        digest = hashlib.sha256(data).hexdigest()
        have = s3.head(key)
        if have and have.get("content-length") == str(len(data)) and have.get("x-amz-meta-sha256") == digest:
            print(f"已在  {key}({len(data)} 字节,sha256 相同)")
            continue
        content_type = ("application/x-xz" if name.endswith(".tar.xz") else
                        "application/zip" if name.endswith(".zip") else "application/octet-stream")
        s3.put(key, data, content_type, ARCHIVE_CACHE, {"x-amz-meta-sha256": digest})
        got = s3.head(key) or {}
        if got.get("content-length") != str(len(data)) or got.get("x-amz-meta-sha256") != digest:
            raise RuntimeError(f"{key} 传完核对不上: {got.get('content-length')} / {got.get('x-amz-meta-sha256')}")
        print(f"上传  {key}({len(data)} 字节,sha256 {digest[:12]}…)")

    if mirrored is None:
        return 0
    body = mirrored.encode("utf-8")
    new_version = feed_version(body)
    targets = [] if prerelease else ["latest"]
    beta_now = s3.get(f"{PREFIX}/beta/appcast.xml")
    beta_version = feed_version(beta_now)
    if beta_version is None or new_version >= beta_version:
        targets.append("beta")
    else:
        print(f"beta/appcast.xml 留着:桶里那份 {'.'.join(map(str, beta_version))} 比这一版新")
    for t in targets:
        key = f"{PREFIX}/{t}/appcast.xml"
        s3.put(key, body, "application/xml; charset=utf-8", APPCAST_CACHE)
        if s3.get(key) != body:
            raise RuntimeError(f"{key} 回读跟上传的不一样")
        print(f"写入  {key}({'.'.join(map(str, new_version))})")

    if args.keep > 0:
        referenced = {tag_from_feed(s3.get(f"{PREFIX}/{t}/appcast.xml")) for t in ("latest", "beta")}
        keys = s3.list_keys(f"{PREFIX}/v")
        dirs = sorted({k.split("/")[1] for k in keys}, key=tag_version, reverse=True)
        stale = [d for d in dirs[args.keep:] if d not in referenced]
        for k in keys:
            if k.split("/")[1] in stale:
                s3.delete(k)
                print(f"删除  {k}")
        print(f"保留 {len(dirs) - len(stale)} 个版本目录,删了 {len(stale)} 个")
    return 0


if __name__ == "__main__":
    sys.exit(main())
