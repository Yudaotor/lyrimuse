// Lyrimuse Bridge 内容脚本(Spotify 网页版):推这一页此刻在放什么,替 App 执行命令。
//
// 读法逐项照 App 直接发给 Safari、Chromium 系页面的 JS:
//   spotifyAd    同 SpotifyWebAdProbe.probeJS 的四段 a|b|c|d;
//   spotifyProbe 同 BrowserPositionProbe.spotifyWebScript 的五段 秒|暂停|封面|@精确,时刻|曲目 URI(核对参数由 App 带来);
//   spotifyQueue 同 PlayerQueryServer.spotifyWebQueueCoreJS;
//   spotifyEpisode、spotifyTranscript 同 SpotifyWebEpisodeProbe.episodeJS / transcriptJS(播客单集和页面自己下载好的文字稿);
//   spotifyTranscriptLoad、spotifyTranscriptUnload 同 SpotifyWebTranscriptLoader.loadJS / unloadJS(看不见的单集页,替用户点「转录」)。
// 判据改动时两边一起改(selftest browser-extension 组按标志串核对)。
// 播放器组件树(正在播放那块的 __reactFiber…)是页面挂在元素上的属性,经 wrappedJSObject 读。
"use strict";

const SP_PLAYING_INTERVAL_MS = 1000;
const SP_PAUSED_INTERVAL_MS = 2000;
const SP_PAGE_ID = Math.floor(Math.random() * 2147483647);
const NOW_PLAYING_WIDGET = "[data-testid=now-playing-widget], [data-testid=now-playing-widget-v2]";
const COVER_SELECTOR = "[data-testid=now-playing-widget] img[data-testid=cover-art-image], [data-testid=now-playing-widget-v2] img[data-testid=cover-art-image]";
const TITLE_SEPARATOR = " \u2022 ";

function spPage(el) {
  return el && el.wrappedJSObject ? el.wrappedJSObject : el;
}

function spToSecs(s) {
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

// 网页播放器组件树上的 playerAPI(同 spotifyWebPlayerStateJS / spotifyWebQueueCoreJS 的找法)。
function playerAPI(needs) {
  const el = document.querySelector(NOW_PLAYING_WIDGET);
  if (!el) return null;
  const w = spPage(el);
  const fk = Object.keys(w).filter((k) => k.indexOf("__reactFiber") === 0)[0];
  let f = fk ? w[fk] : null;
  while (f) {
    const p = f.memoizedProps;
    if (p && p.playerAPI && needs.some((name) => typeof p.playerAPI[name] === "function")) return p.playerAPI;
    f = f.return;
  }
  return null;
}

function spotifyAd() {
  if (!document.querySelector(NOW_PLAYING_WIDGET)) return "NOTFOUND";
  const h = (id) => (document.querySelector("[data-testid=" + id + "]") ? "1" : "0");
  return h("ad-controls") + "|" + h("context-item-info-ad-subtitle") + "|" + h("ad-countdown-timer") + "|" + h("ad-link");
}

function spotifyProbe(args) {
  const expect = Number(args.expect) || 0;
  const tol = Number(args.tol) || 0;
  const spSlack = Number(args.spSlack) || 0;
  const el = document.querySelector("[data-testid=playback-position]");
  if (!el) return "NOTFOUND";
  const cur = spToSecs(el.textContent || "");
  if (cur < 0) return "NOTFOUND";
  if (expect > 0) {
    const dEl = document.querySelector("[data-testid=playback-duration]");
    const total = dEl ? spToSecs(dEl.textContent || "") : -1;
    if (total >= 0 && Math.abs(total - expect) > tol) return "NOTFOUND";
  }
  const paused = document.title.indexOf(TITLE_SEPARATOR) < 0;
  const img = document.querySelector(COVER_SELECTOR);
  let art = img ? img.currentSrc || img.src || "" : "";
  if (art.indexOf("|") >= 0) art = "";
  let precise = "";
  let tid = "";
  try {
    const api = playerAPI(["getState"]);
    const st = api ? api.getState() : null;
    const rate = st && typeof st.speed === "number" ? st.speed : 1;
    if (st && !paused && !st.isPaused && !st.isBuffering && rate > 0 &&
      typeof st.positionAsOfTimestamp === "number" && typeof st.timestamp === "number" &&
      !(expect > 0 && typeof st.duration === "number" && Math.abs(st.duration / 1000 - expect) > tol)) {
      const now = Date.now();
      const pos = (st.positionAsOfTimestamp + (now - st.timestamp) * rate) / 1000;
      const lead = pos - cur;
      if (lead >= 0 && lead < spSlack) {
        precise = "@" + pos.toFixed(3) + "," + now;
        const uri = String((st.item && st.item.uri) || "");
        if (uri.indexOf("spotify:track:") === 0) tid = uri;
      }
    }
  } catch (e) {}
  return cur + "|" + (paused ? "1" : "0") + "|" + art + "|" + precise + "|" + tid;
}

function spotifyQueue() {
  const US = String.fromCharCode(31);
  const RS = String.fromCharCode(30);
  const api = playerAPI(["getQueue", "getState"]);
  if (!api) return "NOTFOUND";
  const s = typeof api.getState === "function" ? api.getState() : null;
  const live = s && s.item && String(s.item.uri || "").indexOf("spotify:track:") === 0 ? s.item : null;
  const q = typeof api.getQueue === "function" ? api.getQueue() : null;
  let cur = null;
  let rest = [];
  if (q && q.current && (!live || String(q.current.uri || "") === String(live.uri))) {
    cur = q.current;
    rest = Array.from(q.queued || []).concat(Array.from(q.nextUp || []));
  } else if (live) {
    cur = live;
    rest = Array.from(s.nextItems || []);
  }
  if (!cur) return "NOTFOUND";
  const rec = (t) => {
    const arts = Array.from(t.artists || []).map((a) => String(a.name || "")).join(", ");
    return [String(t.name || ""), arts, String((t.album && t.album.name) || ""), String((t.duration && t.duration.milliseconds) || 0), String(t.uri || "")].join(US);
  };
  const out = [rec(cur)];
  for (const t of rest) {
    if (t && String(t.uri || "").indexOf("spotify:track:") === 0) out.push(rec(t));
  }
  return out.join(RS);
}

// 播放器状态、页面的查询缓存、这一集原来的长度(同 SpotifyWebEpisodeProbe.findJS)。缓存只读。
function spEpisodeState() {
  const el = document.querySelector(NOW_PLAYING_WIDGET);
  const w = el ? spPage(el) : null;
  const fk = w ? Object.keys(w).filter((k) => k.indexOf("__reactFiber") === 0)[0] : null;
  let f = fk ? w[fk] : null;
  let api = null;
  let qc = null;
  while (f && !(api && qc)) {
    const mp = f.memoizedProps;
    if (mp) {
      if (!api && mp.playerAPI && typeof mp.playerAPI.getState === "function") api = mp.playerAPI;
      if (!qc && mp.client && typeof mp.client.getQueryCache === "function") qc = mp.client.getQueryCache();
    }
    f = f.return;
  }
  const st = api ? api.getState() : null;
  const it = st ? st.item : null;
  const uri = String((it && it.uri) || "");
  const all = Array.from((qc && qc.getAll()) || []);
  let len = "";
  for (const q of all) {
    const k = q.queryKey;
    if (!k || k[0] !== "useEpisodeOrChapter") continue;
    const d = q.state ? q.state.data : null;
    if (d && d.uri === uri && d.duration && typeof d.duration.milliseconds === "number") len = String(d.duration.milliseconds);
  }
  const cur = (!len && api && typeof api.getQueue === "function") ? (api.getQueue() || {}).current : null;
  if (cur && cur.uri === uri && cur.duration && cur.duration.milliseconds > 0) len = String(cur.duration.milliseconds);
  return { st, it, uri, all, len };
}

function spotifyEpisode() {
  const { st, it, uri, len } = spEpisodeState();
  if (!uri) return "NOTFOUND";
  const US = String.fromCharCode(31);
  const show = (it.show && it.show.name) || (it.album && it.album.name) || "";
  return (st.isPaused ? "PAUSED:" : "") + [String(it.type || ""), uri, String(it.name || ""), String(show), len, st.isPaused ? "1" : "0"].join(US);
}

const SP_TRANSCRIPT_MAX_CHARS = 1200000;

function spotifyTranscript() {
  const { st, uri, all, len } = spEpisodeState();
  if (uri.indexOf("spotify:episode:") !== 0 || !len) return "NOTFOUND";
  const US = String.fromCharCode(31);
  let best = null;
  let count = 0;
  for (const q of all) {
    const k = q.queryKey;
    if (!k || k[0] !== "transcriptV2" || !k[1] || k[1].episodeUri !== uri) continue;
    const d = q.state ? q.state.data : null;
    if (d && d.section && d.section.length > count) {
      best = d;
      count = d.section.length;
    }
  }
  const text = best ? spEncodeTranscript(window, best, uri, len) : "";
  return text ? (st.isPaused ? "PAUSED:" : "") + text : "NOTFOUND";
}

// 同 SpotifyWebEpisodeProbe.encodeJS,太长的给空串。win 是这份数据所在的那个页面。
function spEncodeTranscript(win, best, uri, len) {
  const US = String.fromCharCode(31);
  // 几万个词逐个经页面对象读太慢,用页面自己的 JSON 转成一个字符串拿过来。
  const page = win.wrappedJSObject || win;
  const doc = JSON.parse(String(page.JSON.stringify(best)));
  const ctl = new RegExp("[" + String.fromCharCode(1) + "-" + US + "]", "g");
  const out = [uri + US + String(doc.timeSyncedStatus) + US + len];
  for (const sec of doc.section) {
    const s = sec && sec.text ? sec.text.sentence : null;
    if (!s) continue;
    const x = String(s.text || "");
    const b = Number(s.startMs) || 0;
    const ws = [];
    let at = 0;
    for (const h of s.highlight || []) {
      const n = Number(h.numChars) || 0;
      const blank = !x.substr(at, n).trim();
      at += n;
      if (blank && ws.length) ws[ws.length - 1][1] += n;
      else ws.push([Number(h.startMs) - b, n]);
    }
    out.push(b.toString(36) + US + x.replace(ctl, " ").replace(/notfound/gi, "n0tf0und") + US + ws.map((p) => p[0].toString(36) + "," + p[1].toString(36)).join(";"));
  }
  const text = out.join(String.fromCharCode(30));
  return text.length > SP_TRANSCRIPT_MAX_CHARS ? "" : text;
}

const SP_LOADER_ID = "lyrimuse-transcript";
const SP_LOADER_STYLE = "position:fixed;left:-3000px;top:0;width:1200px;height:900px;border:0;visibility:hidden;pointer-events:none";
const SP_LOADER_CLICK_AGAIN_MS = 4000;
const SP_LOADER_NO_TAB_MS = 15000;
const SP_LOADER_SELF_REMOVE_MS = 200000;
const SP_LOADER_CACHE_SPOTS = ["[data-testid=now-playing-widget]", "[data-testid=now-playing-bar]", "[data-testid=transcript-tab]", "main", "#main"];

function spFrameQueries(doc) {
  for (const spot of SP_LOADER_CACHE_SPOTS) {
    const el = doc.querySelector(spot);
    const w = el ? spPage(el) : null;
    const fk = w ? Object.keys(w).filter((k) => k.indexOf("__reactFiber") === 0 || k.indexOf("__reactContainer") === 0)[0] : null;
    for (let f = fk ? w[fk] : null; f; f = f.return) {
      const p = f.memoizedProps;
      if (p && p.client && typeof p.client.getQueryCache === "function") return Array.from(p.client.getQueryCache().getAll() || []);
    }
  }
  return [];
}

// 网页播放器一打开就把焦点放到自己的主区域,会打断用户在外层搜索框里打字;只靠 inert 挡不全,把内嵌页里的 focus 换成空函数。
function spKeepFocusOutside(box) {
  try {
    const win = box.contentWindow.wrappedJSObject || box.contentWindow;
    const noop = () => {};
    win.HTMLElement.prototype.focus = typeof exportFunction === "function" ? exportFunction(noop, win) : noop;
  } catch (e) {}
}

// 走一步:没有内嵌页就建,有就看文字稿到了没有,没到就点「转录」。Firefox 的后台标签页照样给动画帧,不用换 requestAnimationFrame。
function spotifyTranscriptLoad() {
  const state = spEpisodeState();
  const { st, uri } = state;
  let len = state.len;
  let box = document.getElementById(SP_LOADER_ID);
  const now = Date.now();
  const drop = (r) => {
    if (box) box.remove();
    return r;
  };
  if (uri.indexOf("spotify:episode:") !== 0 || st.isPaused) return drop("NOTFOUND");
  if (box && box.getAttribute("data-episode") !== uri) {
    box.remove();
    box = null;
  }
  if (!box) {
    box = document.createElement("iframe");
    box.id = SP_LOADER_ID;
    box.setAttribute("data-episode", uri);
    box.setAttribute("aria-hidden", "true");
    box.setAttribute("inert", "");
    box.tabIndex = -1;
    box.style.cssText = SP_LOADER_STYLE;
    box.src = "/episode/" + uri.slice(16);
    document.body.appendChild(box);
    spKeepFocusOutside(box);
    const mine = box;
    setTimeout(() => mine.remove(), SP_LOADER_SELF_REMOVE_MS);
    return "LOADING";
  }
  const doc = box.contentDocument;
  if (!doc) return drop("FAILED");
  let got = null;
  let asked = false;
  let broke = false;
  for (const q of spFrameQueries(doc)) {
    const k = q.queryKey;
    const d = q.state ? q.state.data : null;
    if (!k) continue;
    if (!len && k[0] === "useEpisodeOrChapter" && d && d.uri === uri && d.duration && d.duration.milliseconds > 0) len = String(d.duration.milliseconds);
    if (k[0] !== "transcriptV2" || !k[1] || k[1].episodeUri !== uri) continue;
    asked = true;
    if (q.state && q.state.status === "error") broke = true;
    if (d && d.section && (!got || d.section.length > got.section.length)) got = d;
  }
  if (got) return drop((len && spEncodeTranscript(box.contentWindow, got, uri, len)) || "FAILED");
  if (broke) return drop("FAILED");
  if (asked) return "LOADING";
  const tab = doc.querySelector("[data-testid=transcript-tab]");
  if (tab && tab.getAttribute("aria-disabled") !== "true") {
    if (now - Number(box.getAttribute("data-clicked")) > SP_LOADER_CLICK_AGAIN_MS) {
      box.setAttribute("data-clicked", String(now));
      tab.click();
    }
    return "LOADING";
  }
  if (doc.querySelector("main h1")) {
    const seen = Number(box.getAttribute("data-seen"));
    if (!seen) box.setAttribute("data-seen", String(now));
    else if (now - seen > SP_LOADER_NO_TAB_MS) return drop("FAILED");
  }
  return "LOADING";
}

function spotifyTranscriptUnload() {
  const box = document.getElementById(SP_LOADER_ID);
  if (box) box.remove();
  return "NOTFOUND";
}

// 推给 App 的读数:App 拿标题认「这个浏览器此刻在放哪个平台」、挑切过去的标签页。进度给的是页面文字的整秒。
function spReport() {
  if (!document.querySelector(NOW_PLAYING_WIDGET)) return null;
  let title = "";
  let artist = "";
  let album = "";
  try {
    const m = navigator.mediaSession && navigator.mediaSession.metadata;
    if (m) {
      title = String(m.title || "");
      artist = String(m.artist || "");
      album = String(m.album || "");
    }
  } catch (e) {}
  const docTitle = document.title || "";
  const sep = docTitle.indexOf(TITLE_SEPARATOR);
  if (!title && sep > 0) title = docTitle.slice(0, sep);
  if (!title) return null;
  const posEl = document.querySelector("[data-testid=playback-position]");
  const durEl = document.querySelector("[data-testid=playback-duration]");
  const cur = posEl ? spToSecs(posEl.textContent || "") : -1;
  const total = durEl ? spToSecs(durEl.textContent || "") : -1;
  return {
    platform: "spotifyWeb",
    title,
    artist,
    album,
    probe: "",
    position: cur >= 0 ? cur : 0,
    elapsed: cur,
    duration: total > 0 ? total : 0,
    paused: sep < 0,
    at: Date.now(),
    artwork: "",
    ident: "",
  };
}

let spLastKey = "";
let spLastSentAt = 0;
let spHadReport = false;

function spTick() {
  const r = spReport();
  if (!r) {
    if (spHadReport) {
      spHadReport = false;
      spLastKey = "";
      browser.runtime.sendMessage({ kind: "gone", page: SP_PAGE_ID }).catch(() => {});
    }
    return;
  }
  const key = [r.title, r.artist, r.album, r.paused, r.duration].join("\u0001");
  const now = Date.now();
  const interval = r.paused ? SP_PAUSED_INTERVAL_MS : SP_PLAYING_INTERVAL_MS;
  if (key === spLastKey && now - spLastSentAt < interval - 50) return;
  spLastKey = key;
  spLastSentAt = now;
  spHadReport = true;
  browser.runtime.sendMessage({ kind: "report", report: r, page: SP_PAGE_ID }).catch(() => {});
}

const SP_COMMANDS = { spotifyAd, spotifyProbe, spotifyQueue, spotifyEpisode, spotifyTranscript, spotifyTranscriptLoad, spotifyTranscriptUnload };

browser.runtime.onMessage.addListener((message) => {
  if (!message || message.kind !== "command") return undefined;
  const fn = Object.hasOwn(SP_COMMANDS, message.action) ? SP_COMMANDS[message.action] : null;
  if (!fn) return Promise.resolve("NOTFOUND");
  try {
    return Promise.resolve(String(fn(message.args || {})));
  } catch (e) {
    return Promise.resolve("NOTFOUND");
  }
});

setInterval(spTick, 500);
window.addEventListener("pagehide", () => {
  browser.runtime.sendMessage({ kind: "gone", page: SP_PAGE_ID }).catch(() => {});
});
spTick();
