// Lyrimuse Bridge 后台:连本机 Lyrimuse 的 WebSocket,把内容脚本送来的各标签页读数转过去,
// 再替 App 在页面上执行命令(读网页控制、点赞、队列、跳广告门槛……)、切标签页。
//
// 命令只认内容脚本里写好的那几个名字,不执行 App 发来的代码。按域名找标签页、跑命令、挑结果的规则同 App 的
// BrowserTabProbeScript.build:先各窗口的当前标签页、再其余;结果含 NOTFOUND 的跳过,以 PAUSED: 开头的记成备选、接着找,
// 都找完才交回备选(去掉前缀);一个都没有回 NOTFOUND。
//
// 端口跟 App 的 BrowserExtensionBridge.port 一致,两处一起改。
// manifest 里扩展页的 CSP 必须写成不带 upgrade-insecure-requests 的那一份:Firefox MV3 默认 CSP 带它,
// 会把 ws://127.0.0.1 升级成 wss://,连接直接失败。
"use strict";

const PORT = 47317;
const URL_BRIDGE = `ws://127.0.0.1:${PORT}/bridge`;
const PROTOCOL_VERSION = 1;
// 封顶 5 秒:App 升级重启后要尽快连回来,等着的这段广告复核拿不到读数,这一首会被拦。
const RETRY_DELAYS_MS = [1000, 2000, 5000];
// 工具栏面板问状态时最多等多久:Firefox 会挂起空闲约 30 秒的后台,面板打开才把它叫醒,这时连接还在建。
const STATUS_SETTLE_MS = 1500;
// 连上不满这么久就断的(App 拒收、认不出浏览器)不算稳定,退避照旧往上走,免得每秒握手一次。
const STABLE_CONNECTION_MS = 10000;
// 补发时丢掉多旧的读数:App 本来只用 5 秒内的;Zen 里标签页关了收不到 tabs.onRemoved,旧读数靠这个清。
const STALE_REPORT_MS = 10000;
// 连接卡在「正在连」超过这么久就关掉重连(LibreWolf 刚启动时第一条连接会挂 20 多秒才建起来),最多重连这么多次。
const CONNECT_WATCHDOG_MS = 2500;
const CONNECT_WATCHDOG_TRIES = 8;
// 只读命令同时发给各标签页,最多等这么久;要比 App 最短的命令超时(Spotify 进度 3 秒)短。
const READ_TIMEOUT_MS = 2000;
// 写命令(点赞、循环、音量)一页一页发,每页最多等这么久:超时的那页过后照样会执行,等太久会跟下一页叠成两次点击。
const WRITE_TIMEOUT_MS = 1000;
const WRITE_COMMANDS = new Set(["ytmSetLike", "ytmSetMode", "ytmSetVolume"]);
// 也一页一页问,每页等得跟只读命令一样久:同时问的话,开着几个 Spotify 标签页就各建一个内嵌页。
const LOAD_COMMANDS = new Set(["spotifyTranscriptLoad"]);
// 握完手就被断开(App 认不出这个浏览器)连着这么多次,改成隔这么久才重连。连不上(App 没在跑)不算,照常退避。
const REJECTED_LIMIT = 5;
const REJECTED_RETRY_MS = 60000;
// 发完 hello 这么久连接还开着就算连上:不回 welcome 的 App 认出浏览器后也一直开着,认不出会立刻断开。
const WELCOME_FALLBACK_MS = 3000;
// restoreTab 只认最近一次 focusAdTab 切出来的那一组,这么久之内、用一次就作废。
const RESTORE_WINDOW_MS = 10000;
// 内容脚本注入的网站,App 发命令时按 host 找标签页。
const HOSTS = ["music.youtube.com", "open.spotify.com"];

let socket = null;
let connected = false;
let retryIndex = 0;
let retryTimer = null;
let openedAt = 0;
let watchdogTries = 0;
let rejectedCount = 0;
let lastSwitch = null;
let removedListening = false;
// 每个标签页最近一份读数:连上(或重连)后先补发一遍,App 不用等下一拍。
const latest = new Map();

async function hello() {
  let info = { name: "Firefox", version: "" };
  try {
    info = await browser.runtime.getBrowserInfo();
  } catch (e) {}
  return {
    type: "hello",
    v: PROTOCOL_VERSION,
    browser: String(info.name || ""),
    zen: !!info.zen,
    version: String(info.version || ""),
    ext: browser.runtime.getManifest().version,
  };
}

function connect() {
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) return;
  clearTimeout(retryTimer);
  retryTimer = null;
  let ws;
  try {
    ws = new WebSocket(URL_BRIDGE);
  } catch (e) {
    scheduleRetry();
    return;
  }
  socket = ws;
  setTimeout(() => {
    if (socket !== ws || ws.readyState !== WebSocket.CONNECTING || watchdogTries >= CONNECT_WATCHDOG_TRIES) return;
    watchdogTries += 1;
    socket = null;
    ws.onclose = null;
    ws.close();
    connect();
  }, CONNECT_WATCHDOG_MS);
  // App 认出浏览器后回 welcome,收到才算连上、补发各标签页的读数;只握了手就被断开的算被拒收。
  ws.onopen = async () => {
    openedAt = Date.now();
    watchdogTries = 0;
    const greeting = await hello();
    if (socket !== ws || ws.readyState !== WebSocket.OPEN) return;
    ws.send(JSON.stringify(greeting));
    setTimeout(() => {
      if (socket === ws && ws.readyState === WebSocket.OPEN) welcomed();
    }, WELCOME_FALLBACK_MS);
  };
  ws.onclose = () => {
    if (socket === ws) {
      socket = null;
      const stable = connected && Date.now() - openedAt >= STABLE_CONNECTION_MS;
      if (stable) retryIndex = 0;
      if (stable) rejectedCount = 0;
      else if (openedAt && !connected) rejectedCount += 1;
      connected = false;
      openedAt = 0;
      scheduleRetry();
    }
  };
  ws.onerror = () => {};
  ws.onmessage = onSocketMessage;
}

function pruneStale() {
  const now = Date.now();
  for (const [tab, report] of latest) {
    if (!(now - report.at <= STALE_REPORT_MS)) latest.delete(tab);
  }
}

function scheduleRetry() {
  pruneStale();
  if (retryTimer || latest.size === 0) return;
  const delay = rejectedCount >= REJECTED_LIMIT
    ? REJECTED_RETRY_MS
    : RETRY_DELAYS_MS[Math.min(retryIndex, RETRY_DELAYS_MS.length - 1)];
  retryIndex += 1;
  retryTimer = setTimeout(() => {
    retryTimer = null;
    connect();
  }, delay);
}

function settledStatus() {
  if (connected) return Promise.resolve({ connected: true });
  connect();
  const started = Date.now();
  return new Promise((resolve) => {
    const poll = () => {
      if (connected || Date.now() - started >= STATUS_SETTLE_MS) resolve({ connected });
      else setTimeout(poll, 100);
    };
    poll();
  });
}

function send(message) {
  if (connected && socket && socket.readyState === WebSocket.OPEN) {
    socket.send(JSON.stringify(message));
  } else if (!retryTimer) {
    connect();
  }
}

function withTimeout(promise, ms) {
  return Promise.race([promise, new Promise((resolve) => setTimeout(() => resolve(null), ms))]);
}

async function tabsFor(host) {
  if (HOSTS.indexOf(host) < 0) return [];
  const tabs = await browser.tabs.query({ url: `*://${host}/*` });
  return tabs.filter((t) => t.active).concat(tabs.filter((t) => !t.active));
}

function askTab(tab, action, args, ms) {
  return withTimeout(browser.tabs.sendMessage(tab.id, { kind: "command", action, args }), ms).catch(() => null);
}

// 只读命令各标签页同时问、按标签页顺序挑;写命令、加载命令一页一页来,哪页答了就停。
async function answersInOrder(tabs, action, args) {
  const loads = LOAD_COMMANDS.has(action);
  if (!loads && !WRITE_COMMANDS.has(action)) return Promise.all(tabs.map((tab) => askTab(tab, action, args, READ_TIMEOUT_MS)));
  const answers = [];
  for (const tab of tabs) {
    const r = await askTab(tab, action, args, loads ? READ_TIMEOUT_MS : WRITE_TIMEOUT_MS);
    answers.push(r);
    if (typeof r === "string" && r.indexOf("NOTFOUND") < 0 && r.indexOf("PAUSED:") !== 0) break;
  }
  return answers;
}

async function runInTabs(host, action, args) {
  let fallback = "";
  for (const r of await answersInOrder(await tabsFor(host), action, args)) {
    if (typeof r !== "string" || r.indexOf("NOTFOUND") >= 0) continue;
    if (r.indexOf("PAUSED:") === 0) {
      if (!fallback) fallback = r.slice(7);
      continue;
    }
    return r;
  }
  return fallback || "NOTFOUND";
}

// 放着歌的那一页:最近读数说在放的优先,其次各窗口的当前标签页,再其次第一个。
async function playingTab(host) {
  const tabs = await tabsFor(host);
  const playing = tabs.find((t) => latest.has(t.id) && !latest.get(t.id).paused);
  return playing || tabs[0] || null;
}

async function reveal(host) {
  const tab = await playingTab(host);
  if (!tab) return "NOTFOUND";
  await browser.tabs.update(tab.id, { active: true });
  await browser.windows.update(tab.windowId, { focused: true });
  return "OK";
}

// 把在放广告的 YouTube Music 页设成它那扇窗口的当前标签页,好让 App 用辅助功能按跳过键(同 BrowserTabFocus.focusScript)。
// 回 ALREADY(本来就是当前标签页)/ FRONTWINDOW(在用户正看着的那扇窗口里,不切)/ SWITCHED|窗口|原标签页|广告页 / NOTFOUND,
// 同 BrowserTabFocus.parse 认的那几种。
async function focusAdTab(avoidFrontWindow) {
  const tabs = await tabsFor("music.youtube.com");
  const answers = await Promise.all(tabs.map((tab) => askTab(tab, "ytmAdTab", {}, READ_TIMEOUT_MS)));
  const tab = tabs.find((t, i) => answers[i] === "AD");
  if (!tab) return "NOTFOUND";
  if (tab.active) return "ALREADY";
  const win = await browser.windows.get(tab.windowId);
  if (avoidFrontWindow && win.focused) return "FRONTWINDOW";
  const current = (await browser.tabs.query({ windowId: tab.windowId, active: true }))[0];
  if (!current) return "NOTFOUND";
  await browser.tabs.update(tab.id, { active: true });
  lastSwitch = { windowId: tab.windowId, previous: current.id, ad: tab.id, at: Date.now() };
  return `SWITCHED|${tab.windowId}|${current.id}|${tab.id}`;
}

// 切回原来的标签页。只认最近一次 focusAdTab 切出来的那一组(RESTORE_WINDOW_MS 内、用一次就作废),
// 那扇窗口的当前标签页已经不是广告页(用户自己点了别的)、原标签页不在那扇窗口里了都不动。
async function restoreTab(windowId, previousTab, adTab) {
  const sw = lastSwitch;
  lastSwitch = null;
  if (!sw || sw.windowId !== windowId || sw.previous !== previousTab || sw.ad !== adTab) return "SKIP";
  if (Date.now() - sw.at > RESTORE_WINDOW_MS) return "SKIP";
  const current = (await browser.tabs.query({ windowId, active: true }))[0];
  if (!current || current.id !== adTab) return "SKIP";
  const previous = await browser.tabs.get(previousTab).catch(() => null);
  if (!previous || previous.windowId !== windowId) return "SKIP";
  await browser.tabs.update(previousTab, { active: true });
  return "OK";
}

async function command(message) {
  const args = message.args && typeof message.args === "object" ? message.args : {};
  try {
    switch (message.action) {
      case "reveal":
        return await reveal(String(message.host || ""));
      case "focusAdTab":
        return await focusAdTab(!!args.avoidFrontWindow);
      case "restoreTab":
        return await restoreTab(Number(args.window), Number(args.previous), Number(args.tab));
      default:
        return await runInTabs(String(message.host || ""), String(message.action || ""), args);
    }
  } catch (e) {
    return "NOTFOUND";
  }
}

function onSocketMessage(event) {
  let message = null;
  try {
    message = JSON.parse(event.data);
  } catch (e) {
    return;
  }
  if (!message) return;
  if (message.type === "welcome") {
    welcomed();
    return;
  }
  if (message.type !== "command" || typeof message.id !== "number") return;
  command(message).then((value) => send({ type: "result", id: message.id, value: String(value) }));
}

// App 收下了这条连接:算连上,补发各标签页的读数。
function welcomed() {
  if (connected) return;
  connected = true;
  pruneStale();
  for (const [tab, report] of latest) send(Object.assign({ type: "report", tab }, report));
}

// 页面自己说走了(pagehide)一律转给 App;标签页关掉(onRemoved)只转报过读数的,别的网站的标签页不管。
function forget(tab, onlyIfReported) {
  const had = latest.delete(tab);
  if (onlyIfReported && !had) return;
  send({ type: "gone", tab });
}

// 关标签页的监听等第一份读数到了才注册:写在顶层的话,挂起之后关任何网站的标签页都会把后台叫醒、连一次 App。
function listenForRemovedTabs() {
  if (removedListening) return;
  removedListening = true;
  browser.tabs.onRemoved.addListener((tab) => forget(tab, true));
}

browser.runtime.onMessage.addListener((message, sender) => {
  if (!message || typeof message !== "object") return undefined;
  if (message.kind === "status") return settledStatus();
  // Zen 里 sender.tab 可能是空的,退回内容脚本自己生成的页面编号。
  const tab = sender && sender.tab ? sender.tab.id : message.page;
  if (typeof tab !== "number") return undefined;
  if (message.kind === "report" && message.report) {
    listenForRemovedTabs();
    latest.set(tab, message.report);
    send(Object.assign({ type: "report", tab }, message.report));
  } else if (message.kind === "gone") {
    forget(tab, false);
  }
  return undefined;
});

// 浏览器启动、扩展装好或更新时连一次,App 那边才知道这个浏览器装着扩展(第一次连上时 App 把它配给各网站)。
// 别的时候后台被叫醒不主动连:有读数要发、面板问状态时才连。
browser.runtime.onStartup.addListener(() => connect());
browser.runtime.onInstalled.addListener(() => connect());
