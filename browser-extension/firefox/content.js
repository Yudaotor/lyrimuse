// Lyrimuse Bridge 内容脚本:在 music.youtube.com 读这一页此刻在放什么,交给后台转给 Lyrimuse。
//
// 读法逐项照 App 里 AppleScript 那条路的探针(Firefox 没有脚本接口,那条路进不来):
//   probe    同 YouTubeMusicAdProbe.probeJS 的五段 ad-showing|徽章|裸标题|计数|页面专辑,App 用同一个 parse 解;
//   duration / elapsed 同 BrowserPositionProbe.youtubeMusicScript 读进度文字里的总时长和已播秒数
//            (App 拿 elapsed 校验 currentTime:电台 / 续播模式下 currentTime 是整个会话的累计时间);
//   ident    同 youtubeMusicVideoIdentityJS 读 #movie_player.getPlayerResponse() 的视频身份。
// 判据改动时两边一起改(selftest browser-extension 组按标志串核对)。
// 页面自己的对象(播放器接口、队列数据)经 wrappedJSObject 读:内容脚本默认看不见页面 JS 挂上去的属性。
"use strict";

const PLAYING_INTERVAL_MS = 1000;
// 暂停时也要比 App 的 BrowserExtensionBridge.reportMaxAge(5 秒)报得勤,不然暂停中的标签页对不上。
const PAUSED_INTERVAL_MS = 2000;
// 这一页的编号:后台拿不到 sender.tab 时(Zen 里会这样)用它区分标签页。
const PAGE_ID = Math.floor(Math.random() * 2147483647);

function page(el) {
  return el && el.wrappedJSObject ? el.wrappedJSObject : el;
}

function text(el) {
  return el ? String(el.textContent || "").trim() : "";
}

function toSecs(s) {
  const f = String(s).trim().split(":");
  if (f.length < 2 || f.length > 3) return -1;
  let n = 0;
  for (const part of f) {
    const v = parseInt(part, 10);
    if (isNaN(v)) return -1;
    n = n * 60 + v;
  }
  return n;
}

function metadata() {
  try {
    const m = navigator.mediaSession && navigator.mediaSession.metadata;
    if (!m) return null;
    const arts = m.artwork || [];
    const art = arts.length ? String(arts[arts.length - 1].src || "") : "";
    return { title: String(m.title || ""), artist: String(m.artist || ""), album: String(m.album || ""), artwork: art };
  } catch (e) {
    return null;
  }
}

// 同 YouTubeMusicAdProbe.titleGuardJS:Media Session 没标题时退回网页标题去后缀,裸的「YouTube Music」当没有。
function pageTitle(md) {
  if (md && md.title) return md.title;
  let t = (document.title || "").trim();
  for (const sfx of [" | YouTube Music", " - YouTube Music"]) {
    if (t.length > sfx.length && t.endsWith(sfx)) {
      t = t.slice(0, t.length - sfx.length);
      break;
    }
  }
  return t === "YouTube Music" ? "" : t;
}

// 新版播放条(没有 ytmusic-player-bar)的专辑名:队列里选中的、视频 ID 跟播放器正放的一样的那一条,同 miniplayerAlbumJS。
function miniplayerAlbum() {
  try {
    const mp = page(document.querySelector("#movie_player"));
    const vd = mp && mp.getVideoData ? mp.getVideoData() : null;
    const vid = vd && vd.video_id ? String(vd.video_id) : "";
    if (!vid) return "";
    for (const item of document.querySelectorAll("ytmusic-player-queue-item")) {
      const d = page(item).data;
      if (!d || String(d.videoId || "") !== vid || !(d.selected || item.hasAttribute("selected"))) continue;
      const runs = (d.longBylineText && d.longBylineText.runs) || [];
      for (const run of runs) {
        const be = run.navigationEndpoint && run.navigationEndpoint.browseEndpoint;
        if (be && String(be.browseId || "").indexOf("MPREb") === 0) return String(run.text || "").trim();
      }
    }
  } catch (e) {}
  return "";
}

function probe() {
  const p = document.querySelector("#movie_player") || document.querySelector(".html5-video-player");
  const cls = p ? String(p.className || "") : "";
  const adShowing = cls.indexOf("ad-showing") >= 0 ? "1" : "0";
  const badge = document.querySelector(".ytp-ad-badge, .ytp-ad-simple-ad-badge, .ytp-ad-text, .ytp-ad-preview-container") ? "1" : "0";
  let slot = "";
  const slotEl = document.querySelector(".ytp-ad-simple-ad-badge, .ytp-ad-badge");
  if (slotEl) {
    const st = text(slotEl).replace(/[0-9]+:[0-9]+/g, "");
    const sm = st.match(/([0-9]+)[^0-9]{1,12}([0-9]+)/);
    if (sm) slot = sm[1] + "/" + sm[2];
  }
  const bare = (document.title || "").trim() === "YouTube Music" ? "1" : "0";
  let album = "";
  for (const a of document.querySelectorAll("ytmusic-player-bar .byline a")) {
    if ((a.getAttribute("href") || "").indexOf("browse/MPREb") >= 0) {
      album = text(a);
      break;
    }
  }
  if (!document.querySelector("ytmusic-player-bar") && adShowing === "0" && badge === "0") album = miniplayerAlbum();
  return [adShowing, badge, bare, slot, album.replace(/[\r\n]+/g, " ")].join("|");
}

function timeInfo() {
  const el = document.querySelector(".time-info") || document.querySelector("ytmusic-miniplayer .ytMusicMiniPlayerTimeInfo");
  const parts = text(el).split("/");
  if (parts.length !== 2) return { elapsed: -1, duration: 0 };
  const cur = toSecs(parts[0]);
  const total = toSecs(parts[1]);
  return { elapsed: cur >= 0 && total >= 0 ? cur : -1, duration: total > 0 ? total : 0 };
}

function ident() {
  try {
    const mp = page(document.querySelector("#movie_player"));
    const pr = mp && mp.getPlayerResponse ? mp.getPlayerResponse() : null;
    const vd = pr && pr.videoDetails;
    return vd && vd.videoId ? "#" + vd.videoId + "," + (vd.musicVideoType || "") : "";
  } catch (e) {
    return "";
  }
}

function report() {
  const video = document.querySelector("video");
  if (!video) return null;
  const md = metadata();
  const title = pageTitle(md);
  if (!title) return null;
  const ti = timeInfo();
  return {
    title,
    artist: md ? md.artist : "",
    album: md ? md.album : "",
    probe: probe(),
    position: Number.isFinite(video.currentTime) ? video.currentTime : 0,
    elapsed: ti.elapsed,
    duration: ti.duration,
    paused: !!video.paused,
    at: Date.now(),
    artwork: md && md.artwork.indexOf("http") === 0 ? md.artwork : "",
    ident: ident(),
  };
}

let lastKey = "";
let lastSentAt = 0;
let hadReport = false;

function stateKey(r) {
  return [r.title, r.artist, r.album, r.probe, r.paused, r.duration, r.artwork, r.ident].join("\u0001");
}

function tick() {
  const r = report();
  if (!r) {
    if (hadReport) {
      hadReport = false;
      lastKey = "";
      browser.runtime.sendMessage({ kind: "gone", page: PAGE_ID }).catch(() => {});
    }
    return;
  }
  const key = stateKey(r);
  const now = Date.now();
  const interval = r.paused ? PAUSED_INTERVAL_MS : PLAYING_INTERVAL_MS;
  if (key === lastKey && now - lastSentAt < interval - 50) return;
  lastKey = key;
  lastSentAt = now;
  hadReport = true;
  browser.runtime.sendMessage({ kind: "report", report: r, page: PAGE_ID }).catch(() => {});
}

setInterval(tick, 500);
for (const type of ["play", "pause", "seeked", "durationchange", "loadedmetadata", "emptied"]) {
  document.addEventListener(type, tick, true);
}
window.addEventListener("pagehide", () => {
  browser.runtime.sendMessage({ kind: "gone", page: PAGE_ID }).catch(() => {});
});
tick();
