// Lyrimuse Bridge 内容脚本:在 music.youtube.com 读这一页此刻在放什么,交给后台转给 Lyrimuse。
//
// 读法逐项照 App 直接发给 Safari、Chromium 系页面的探针(Firefox 不收这类事件,那条路进不来):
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
      const runs = Array.from((d.longBylineText && d.longBylineText.runs) || []);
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
    platform: "youtubeMusic",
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
// ---- App 发来的命令:逐个照 App 里那段注入的 JS 移植,回同一种字符串(App 用同一个解析函数) ----
// 网页控制同 YouTubeMusicWebControls,跳广告门槛与复核同 YouTubeMusicAdSkipper.skipJS / verifyJS,认广告页同
// BrowserTabFocus.adTabJS,队列同 PlayerQueryServer.youTubeMusicQueueCoreJS。判据改动时两边一起改。

function nz(x) {
  return String(x || "").trim().normalize("NFC").toLowerCase();
}

// 同 YouTubeMusicWebControls.titleGuardPrologue:找播放条(经典 bar,没有时新版 mini),核对页面上放的是不是 want。
function playerBars(want) {
  const bar = document.querySelector("ytmusic-player-bar");
  const mini = bar ? null : document.querySelector("ytmusic-miniplayer");
  if (!bar && !mini) return null;
  const pt = pageTitle(metadata());
  if (!nz(pt) || nz(pt) !== nz(want)) return null;
  return { bar, mini };
}

function videoPaused() {
  const v = document.querySelector("video");
  return !!(v && v.paused);
}

function volumeRead() {
  const s = document.querySelector("#volume-slider");
  return s ? String(page(s).value) : "";
}

function queueShuffle() {
  const b = document.querySelector("ytmusic-player-bar");
  const q = b ? page(b).queue : null;
  if (q && q.shuffle) {
    q.shuffle();
    return "OK";
  }
  return "NONE";
}

function miniModes() {
  try {
    const a = document.querySelector("ytmusic-app");
    const app = a ? page(a) : null;
    const st = app && app.getState ? app.getState() : null;
    const q = st && st.queue;
    return q && q.repeatMode ? String(q.repeatMode) + "," + (q.shuffleEnabled ? "1" : "0") : "";
  } catch (e) {
    return "";
  }
}

function ytmRead(args) {
  const pb = playerBars(args.title);
  if (!pb) return "NOTFOUND";
  const { bar, mini } = pb;
  let out;
  if (bar) {
    const lk = bar.querySelector("ytmusic-like-button-renderer");
    const vol = document.querySelector("#volume-slider") ? volumeRead() : "";
    out = "STATE:" + (bar.getAttribute("repeat-mode") || "") + "|" + (lk ? lk.getAttribute("like-status") || "" : "") + "|" + vol + "|" +
      (bar.getAttribute("shuffle-on") !== null ? "1" : "0");
  } else {
    const mm = miniModes().split(",");
    const rb = mini.querySelector(".ytmusicPlayerControlsRepeatButton button");
    const sb = mini.querySelector(".ytmusicPlayerControlsShuffleButton button");
    const lb = mini.querySelector("like-button-view-model button");
    const lp = lb ? lb.getAttribute("aria-pressed") : null;
    const sl = mini.querySelector("slider-shape input#slider");
    const rep = mm.length === 2 ? mm[0] : rb && rb.getAttribute("aria-pressed") === "false" ? "NONE" : "";
    const shuf = mm.length === 2 ? mm[1] : sb ? (sb.getAttribute("aria-pressed") === "true" ? "1" : "0") : "";
    out = "STATE:" + rep + "|" + (lp === "true" ? "LIKE" : lp === "false" ? "INDIFFERENT" : "") + "|" + (sl ? String(sl.value) : "") + "|" + shuf;
  }
  return videoPaused() ? "PAUSED:" + out : out;
}

// 同 setPrologue:force 为假时暂停的页不动、回 PAUSED:SKIP,让后台接着找在放的那页。
function setTarget(args) {
  const pb = playerBars(args.title);
  if (!pb) return { out: "NOTFOUND" };
  if (!args.force && videoPaused()) return { out: "PAUSED:SKIP" };
  return pb;
}

function ytmSetMode(args) {
  const t = setTarget(args);
  if (t.out) return t.out;
  const { bar, mini } = t;
  const mode = String(args.mode || "");
  const want = mode === "shuffle";
  const targetOf = (m) => (mode === "repeatAll" ? "ALL" : mode === "repeatOne" ? "ONE" : m === "ONE" ? "NONE" : m);
  if (!bar) {
    let mm = miniModes().split(",");
    const rb = mini.querySelector(".ytmusicPlayerControlsRepeatButton button");
    const sb = mini.querySelector(".ytmusicPlayerControlsShuffleButton button");
    if (mm.length !== 2 || !rb) return "NOTFOUND";
    if ((mm[1] === "1") !== want) {
      if (!sb) return "NOTFOUND";
      sb.click();
    }
    let m = mm[0];
    const target = targetOf(m);
    if (m !== target) {
      rb.click();
      mm = miniModes().split(",");
      m = mm.length === 2 ? mm[0] : "";
    }
    return (m === target ? "SET:" : "STEP:") + m;
  }
  const b = bar.querySelector("yt-icon-button.repeat");
  if (!b) return "NOTFOUND";
  if ((bar.getAttribute("shuffle-on") !== null) !== want) {
    if (queueShuffle() !== "OK") {
      const sb = bar.querySelector("yt-icon-button.shuffle");
      if (!sb) return "NOTFOUND";
      sb.click();
    }
  }
  let m = bar.getAttribute("repeat-mode") || "";
  const target = targetOf(m);
  for (let i = 0; i < 3 && m !== target; i++) {
    b.click();
    m = bar.getAttribute("repeat-mode") || "";
  }
  return "SET:" + m;
}

function ytmSetLike(args) {
  const t = setTarget(args);
  if (t.out) return t.out;
  const { bar, mini } = t;
  const liked = !!args.liked;
  if (!bar) {
    const lb = mini.querySelector("like-button-view-model button");
    const lp = lb ? lb.getAttribute("aria-pressed") : null;
    if (lp !== "true" && lp !== "false") return "NOTFOUND";
    if ((lp === "true") !== liked) lb.click();
    return "SET:" + (lb.getAttribute("aria-pressed") === "true" ? "LIKE" : "INDIFFERENT");
  }
  const lk = bar.querySelector("ytmusic-like-button-renderer");
  if (!lk) return "NOTFOUND";
  const b = lk.querySelector("#button-shape-like button");
  if (!b) return "NOTFOUND";
  if ((lk.getAttribute("like-status") === "LIKE") !== liked) b.click();
  return "SET:" + (lk.getAttribute("like-status") || "");
}

function ytmSetVolume(args) {
  const t = setTarget(args);
  if (t.out) return t.out;
  const { bar, mini } = t;
  const value = Math.min(100, Math.max(0, Math.round(Number(args.value) || 0)));
  if (!bar) {
    const sl = mini.querySelector("slider-shape input#slider");
    if (!sl) return "NOTFOUND";
    sl.value = value;
    sl.dispatchEvent(new Event("input", { bubbles: true }));
    sl.dispatchEvent(new Event("change", { bubbles: true }));
    return "SET:" + String(sl.value);
  }
  const s = document.querySelector("#volume-slider");
  if (!s) return "NOTFOUND";
  page(s).value = value;
  s.dispatchEvent(new Event("change", { bubbles: true }));
  return "SET:" + String(page(s).value);
}

function adPlayer() {
  return document.querySelector("#movie_player") || document.querySelector(".html5-video-player");
}

function adBadge() {
  const el = document.querySelector(".ytp-ad-simple-ad-badge, .ytp-ad-badge");
  return el ? String(el.textContent || "").trim() : "";
}

const SKIP_BUTTON_SELECTORS = [".ytp-skip-ad-button", ".ytp-ad-skip-button-modern", ".ytp-ad-skip-button", ".ytp-ad-skip-button-slot button",
  ".ytp-ad-skip-button-container button", ".ytp-skip-ad button", "button[id^=skip-button]"];

// 只读:不派事件、不碰 currentTime。跳过键只认真实用户输入,按键由 App 用辅助功能做。
function ytmSkipGate() {
  const p = adPlayer();
  if (!p || String(p.className || "").indexOf("ad-showing") < 0) return "NOTFOUND";
  const v = p.querySelector("video");
  const vt = v ? Math.floor(v.currentTime) : -1;
  const pz = v && v.paused ? "PAUSED:" : "";
  let b = null;
  for (let i = 0; i < SKIP_BUTTON_SELECTORS.length && !b; i++) {
    for (const el of p.querySelectorAll(SKIP_BUTTON_SELECTORS[i])) {
      const r = el.getBoundingClientRect();
      if (r.width > 0 && r.height > 0) {
        b = el;
        break;
      }
    }
  }
  if (!b) {
    const prev = document.querySelector(".ytp-ad-preview-text-modern, .ytp-preview-ad__text, .ytp-ad-preview-text, .ytp-ad-preview-container");
    const m = prev ? String(prev.textContent || "").match(/[0-9]+/) : null;
    return pz + "NOTYET|" + (m ? m[0] : "");
  }
  const desc = b.tagName + "." + String(b.className || "").split(" ").join(".");
  return pz + "SKIPPABLE|" + desc + "|" + adBadge() + "|" + vt;
}

function ytmSkipVerify() {
  const p = adPlayer();
  if (!p) return "NOTFOUND";
  const v = p.querySelector("video");
  const pz = v && v.paused ? "PAUSED:" : "";
  if (String(p.className || "").indexOf("ad-showing") < 0) return pz + "CLEAR";
  return pz + "STILL|" + adBadge() + "|" + (v ? Math.floor(v.currentTime) : -1);
}

function ytmAdTab() {
  const p = document.querySelector("#movie_player");
  return p && p.classList.contains("ad-showing") ? "AD" : "NOAD";
}

// 页面上的数组经 wrappedJSObject 拿到时不能直接 for…of / map,先 Array.from 拷成扩展这边的数组。
function runsText(o) {
  return o && o.runs ? Array.from(o.runs).map((r) => String(r.text || "")).join("") : "";
}

function ytmQueue() {
  const US = String.fromCharCode(31);
  const RS = String.fromCharCode(30);
  const items = document.querySelectorAll("ytmusic-player-queue-item");
  if (!items.length) return "NOTFOUND";
  const out = [];
  for (const el of items) {
    if (el.closest("#counterpart-renderer")) continue;
    const d = page(el).data;
    if (!d) continue;
    const runs = Array.from((d.longBylineText && d.longBylineText.runs) || []);
    const artist = [];
    let album = "";
    let afterSep = false;
    for (const run of runs) {
      const t = String(run.text || "");
      const be = run.navigationEndpoint && run.navigationEndpoint.browseEndpoint;
      const id = be ? String(be.browseId || "") : "";
      if (id.indexOf("MPREb") === 0) album = t;
      if (t.trim() === "\u2022") {
        afterSep = true;
        continue;
      }
      if (!afterSep) artist.push(t);
    }
    const sel = d.selected || el.hasAttribute("selected") ? "1" : "0";
    const we = d.navigationEndpoint && d.navigationEndpoint.watchEndpoint;
    const mc = we && we.watchEndpointMusicSupportedConfigs && we.watchEndpointMusicSupportedConfigs.watchEndpointMusicConfig;
    const vt = mc && mc.musicVideoType ? String(mc.musicVideoType) : "";
    out.push([sel, runsText(d.title), artist.join(""), album, runsText(d.lengthText), String(d.videoId || ""), vt].join(US));
  }
  return out.length ? out.join(RS) : "NOTFOUND";
}

const COMMANDS = { ytmRead, ytmSetMode, ytmSetLike, ytmSetVolume, ytmSkipGate, ytmSkipVerify, ytmAdTab, ytmQueue };

browser.runtime.onMessage.addListener((message) => {
  if (!message || message.kind !== "command") return undefined;
  const fn = Object.hasOwn(COMMANDS, message.action) ? COMMANDS[message.action] : null;
  if (!fn) return Promise.resolve("NOTFOUND");
  try {
    return Promise.resolve(String(fn(message.args || {})));
  } catch (e) {
    return Promise.resolve("NOTFOUND");
  }
});

window.addEventListener("pagehide", () => {
  browser.runtime.sendMessage({ kind: "gone", page: PAGE_ID }).catch(() => {});
});
tick();
