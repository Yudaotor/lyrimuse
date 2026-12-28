#!/usr/bin/env python3
"""把一个版本的更新包和 appcast 镜像到 Cloudflare R2(dl.yudaotor.me),给「更新源」的 Cloudflare 那一档用;
增量包(.delta)和崩溃符号包只放 R2、不进 GitHub Release,也由它上传;几个 dmg 也传一份,给官网中文页直链下载。

用法:
  只传文件(release.yml 在 appcast 公开之前传增量包和符号包,不写 appcast、不清理):
    mirror_to_r2.py --tag v1.16.0 --unpublished [--archive A-from-v1.15.1.delta …] [--symbols symbols-for-crash-reports-v1.16.0-arm64.zip …]
  标记公开(release.yml 公开 Release 之后立刻跑一次,镜像那步也会写):
    mirror_to_r2.py --tag v1.16.0 --mark-published
  镜像(Release 公开之后):
    mirror_to_r2.py --tag v1.15.1 --appcast appcast.xml --archive A.tar.xz --archive A-intel.tar.xz [--archive A-from-v1.15.0.delta …] [--dmg A.dmg --dmg A-intel.dmg --dmg A-universal.dmg] [--keep 6] [--rollback]
  都可以加 --dry-run:只打印要传的清单和镜像 appcast 的 enclosure,不连 R2。
  backfill.sh 的 --dry-run 自检加 --allow-missing-delta:appcast 列的增量包缺文件只打警告(Sparkle 下不到会退回整包)。

桶里的布局(App 侧 `UpdateSource.mirrorBase` 读的就是这几个固定地址):
  lyrimuse/<tag>/<更新包>      这一版的 .tar.xz 和增量包 .delta(appcast 里列的每一个都要传),一年缓存、不可变
  lyrimuse/<tag>/<dmg>         Lyrimuse-<tag>-macos-apple-silicon.dmg、-macos-intel.dmg、-macos-universal.dmg(官网中文页的下载链接按版本号拼到这里),
                               同样一年缓存、不可变
  lyrimuse/<tag>/PUBLISHED     这一版的 GitHub Release 公开过(公开后立刻写,镜像时再写一次),有它就不许 --unpublished 改写
  lyrimuse/latest/appcast.xml  最新正式版的 appcast(正式版才写,版本号不低于桶里那份才覆盖)
  lyrimuse/beta/appcast.xml    含测试版在内最高的那一版的 appcast(版本号不低于桶里那份才覆盖)
  lyrimuse/symbols/<符号包>    symbols-for-crash-reports-v<版本>-arm64|intel.zip,不随 --keep 清理(老版本的崩溃还要还原)
镜像 appcast = GitHub 那份只把整包 enclosure 的 releases/download/<tag>/ 换成 lyrimuse/<tag>/,签名、长度、其余字节不动;
增量包 enclosure 在 GitHub 那份里就已经指着 lyrimuse/<tag>/,原样不动。签名是对文件算的,原样搬过去照样对得上。

先传包(dmg 跟整包同一批)、HEAD 核对大小和 sha256 元数据,再写 appcast:appcast 永远不会指向还没传上去的包。
<tag>/ 和 symbols/ 下的文件一年 immutable 缓存,桶里已有、内容不同的一律不改写,整批一个都不传就报错退出;
只有带 --unpublished(这一版的 GitHub Release 还没公开:不存在或是草稿)才换成这次的字节,而且 <tag>/ 下
已有 PUBLISHED 标记或整包 .tar.xz(两样都只在公开之后才写)时照样拒绝。latest / beta 两份 appcast 不会被更旧的版本盖掉,确要退回加 --rollback。
--keep N:只留版本号最高的 N 个版本目录,latest / beta 两份 appcast 指着的目录永远不删。

凭据从环境变量读:R2_ACCOUNT_ID、R2_ACCESS_KEY_ID、R2_SECRET_ACCESS_KEY(只能读写 lyrimuse-dl 这个桶的 S3 凭据)。
只用标准库,本机补传和 release.yml 用同一份。决策见 docs/features 15 章决策 167、170、172、174、176。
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
PUBLISHED_MARKER = "PUBLISHED"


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


def fmt(version: tuple[int, ...] | None) -> str:
    return ".".join(map(str, version)) if version else "?"


def notice(message: str) -> None:
    print(("::warning::" if os.environ.get("GITHUB_ACTIONS") else "") + message, flush=True)


def stored_digest(s3, key: str, have: dict[str, str], size: int) -> str | None:
    """桶里那份的 sha256:有元数据就用元数据,没有(wrangler 传的)且大小一样就下回来算;大小不同直接算不同。"""
    if have.get("x-amz-meta-sha256"):
        return have["x-amz-meta-sha256"]
    if have.get("content-length") != str(size):
        return None
    body = s3.get(key)
    return hashlib.sha256(body).hexdigest() if body is not None else None


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--tag", required=True)
    ap.add_argument("--appcast", help="GitHub Release 上那份 appcast.xml;不给 = 只传文件,不写 appcast、不清理")
    ap.add_argument("--archive", action="append", default=[], help="传到 <tag>/ 的更新包;给了 --appcast 时必须正好是它列的每一个")
    ap.add_argument("--symbols", action="append", default=[], help="这一版的崩溃符号包,传到 symbols/")
    ap.add_argument("--dmg", action="append", default=[], help="这一版的 Lyrimuse-<tag>-macos-apple-silicon|-intel|-universal.dmg,传到 <tag>/(不在 appcast 里)")
    ap.add_argument("--keep", type=int, default=0, help="只留版本号最高的 N 个版本目录(0 = 不删)")
    ap.add_argument("--unpublished", action="store_true",
                    help="这一版的 GitHub Release 还没公开:桶里内容不同的同名文件换成这次的(不带时拒绝改写)")
    ap.add_argument("--rollback", action="store_true", help="latest / beta 的 appcast 比这一版新也照样覆盖(退回旧版用)")
    ap.add_argument("--mark-published", action="store_true",
                    help="往 <tag>/ 写 PUBLISHED 标记:这一版公开过,之后 --unpublished 不许改写它的文件")
    ap.add_argument("--allow-missing-delta", action="store_true",
                    help="appcast 列的增量包没给 --archive 时只打警告(只配 --dry-run,backfill 用)")
    ap.add_argument("--dry-run", action="store_true", help="只打印要传的清单、生成镜像 appcast 并核对,不连 R2")
    return ap.parse_args(argv)


def run(args: argparse.Namespace, s3=None) -> int:
    tag = args.tag
    if not TAG_RE.match(tag):
        sys.exit(f"tag 形状不对: {tag!r}")
    if args.unpublished and (args.appcast or args.mark_published):
        sys.exit("--unpublished 只给公开之前的只传文件用,不能跟 --appcast / --mark-published 一起")
    if args.allow_missing_delta and not (args.appcast and args.dry_run):
        sys.exit("--allow-missing-delta 只配 --appcast --dry-run(backfill 的自检)")
    prerelease = "-" in tag
    archives = {os.path.basename(p): p for p in args.archive}
    uploads = [(f"{PREFIX}/{tag}/{name}", path) for name, path in archives.items()]
    dmgs = {os.path.basename(p): p for p in args.dmg}
    # 1.16.0 及更早的 Apple 芯片 dmg 不带后缀,补传旧版要认。
    if any(not re.fullmatch(rf"Lyrimuse-{re.escape(tag)}-macos(-apple-silicon|-intel|-universal)?\.dmg", n) for n in dmgs):
        sys.exit(f"--dmg 只收这一版的 Lyrimuse-{tag}-macos-apple-silicon.dmg / -macos-intel.dmg / -macos-universal.dmg: {args.dmg}")
    uploads += [(f"{PREFIX}/{tag}/{name}", path) for name, path in dmgs.items()]
    uploads += [(f"{PREFIX}/symbols/{os.path.basename(p)}", p) for p in args.symbols]
    if any(not re.fullmatch(rf"symbols-for-crash-reports-{re.escape(tag)}-(arm64|intel)\.zip", os.path.basename(p))
           for p in args.symbols):
        sys.exit(f"--symbols 只收这一版的 symbols-for-crash-reports-{tag}-arm64|intel.zip: {args.symbols}")
    if not uploads and not args.mark_published:
        sys.exit("没有要传的文件")
    mirrored = None
    if args.appcast:
        with open(args.appcast, encoding="utf-8") as f:
            source = f.read()
        mirrored = mirror_appcast(source, tag)
        listed = enclosure_names(source)
        missing = [n for n in listed if n not in archives]
        if args.allow_missing_delta and missing and all(n.endswith(".delta") for n in missing):
            notice(f"appcast 列的增量包没有文件、不传: {missing}(镜像上 404,Sparkle 退回整包)")
            listed = [n for n in listed if n not in missing]
        if sorted(listed) != sorted(archives):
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
    marker = f"{PREFIX}/{tag}/{PUBLISHED_MARKER}"
    for key, path in uploads:
        print(f"要传  {PUBLIC_BASE.rsplit('/', 1)[0]}/{key}({os.path.getsize(path)} 字节)")
    if args.mark_published or args.appcast:
        print(f"要写  {marker}")
    if args.dry_run:
        return 0

    if s3 is None:
        try:
            s3 = S3(os.environ["R2_ACCOUNT_ID"], os.environ["R2_ACCESS_KEY_ID"], os.environ["R2_SECRET_ACCESS_KEY"])
        except KeyError as e:
            sys.exit(f"缺环境变量 {e}")

    # 公开之后的两条路(--mark-published、镜像)先写标记,后面哪一步失败都不影响它。
    if args.mark_published or args.appcast:
        if s3.head(marker) is None:
            s3.put(marker, f"{tag} published\n".encode(), "text/plain; charset=utf-8", "no-store")
            print(f"写入  {marker}")
        else:
            print(f"已在  {marker}")

    # 先把每个文件跟桶里比一遍,有不许改写的就整批不传。
    plan = []
    for key, path in uploads:
        with open(path, "rb") as f:
            data = f.read()
        digest = hashlib.sha256(data).hexdigest()
        have = s3.head(key)
        if have is None:
            state = "new"
        elif have.get("content-length") == str(len(data)) and stored_digest(s3, key, have, len(data)) == digest:
            state = "same"
        else:
            state = "replace"
        plan.append((key, path, data, digest, state))
    replacing = [key for key, _, _, _, state in plan if state == "replace"]
    if replacing:
        public = [k for k in s3.list_keys(f"{PREFIX}/{tag}/") if k.endswith(".tar.xz") or k == marker]
        if not args.unpublished or public:
            why = (f"{tag}/ 下已经有 {public}(公开标记和整包都只在 Release 公开之后才写),这一版公开过"
                   if args.unpublished else "没带 --unpublished(Release 公开之后不改写)")
            sys.exit("R2 上已有这些文件、内容跟这次的不同,一个都没传:\n  - " + "\n  - ".join(replacing)
                     + f"\n{why}。<tag>/ 和 symbols/ 下的文件带一年 immutable 缓存,改写后边缘节点继续给旧字节、"
                     "跟 appcast 里的新签名对不上。已公开的版本别重跑发版,缺的文件用 backfill.sh 从 GitHub Release / "
                     "workflow artifact 补(docs/releasing.md「R2 镜像」)。")

    for key, path, data, digest, state in plan:
        name = os.path.basename(path)
        if state == "same":
            print(f"已在  {key}({len(data)} 字节,sha256 相同)")
            continue
        content_type = ("application/x-xz" if name.endswith(".tar.xz") else
                        "application/x-apple-diskimage" if name.endswith(".dmg") else
                        "application/zip" if name.endswith(".zip") else "application/octet-stream")
        s3.put(key, data, content_type, ARCHIVE_CACHE, {"x-amz-meta-sha256": digest})
        got = s3.head(key) or {}
        if got.get("content-length") != str(len(data)) or got.get("x-amz-meta-sha256") != digest:
            raise RuntimeError(f"{key} 传完核对不上: {got.get('content-length')} / {got.get('x-amz-meta-sha256')}")
        print(f"{'替换' if state == 'replace' else '上传'}  {key}({len(data)} 字节,sha256 {digest[:12]}…)")

    if mirrored is None:
        return 0
    body = mirrored.encode("utf-8")
    new_version = feed_version(body)
    targets = [] if prerelease else ["latest"]
    targets.append("beta")
    for t in targets:
        key = f"{PREFIX}/{t}/appcast.xml"
        current = feed_version(s3.get(key))
        if current is not None and new_version < current:
            if not args.rollback:
                notice(f"{t}/appcast.xml 留着:桶里那份 {fmt(current)} 比这一版 {fmt(new_version)} 新(确要退回加 --rollback)")
                continue
            notice(f"{t}/appcast.xml 退回:{fmt(current)} → {fmt(new_version)}(--rollback)")
        s3.put(key, body, "application/xml; charset=utf-8", APPCAST_CACHE)
        if s3.get(key) != body:
            raise RuntimeError(f"{key} 回读跟上传的不一样")
        print(f"写入  {key}({fmt(new_version)})")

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


def main() -> int:
    return run(parse_args())


if __name__ == "__main__":
    sys.exit(main())
