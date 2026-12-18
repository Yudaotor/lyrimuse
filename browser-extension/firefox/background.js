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
// 一个标签页执行一条命令最多等多久(标签页卡住、被冻结时不拖住整条命令)。
const TAB_COMMAND_TIMEOUT_MS = 3000;
// 内容脚本注入的网站,App 发命令时按 host 找标签页。
const HOSTS = ["music.youtube.com", "open.spotify.com"];

let socket = null;
let connected = false;
let retryIndex = 0;
let retryTimer = null;
let openedAt = 0;
let watchdogTries = 0;
// 每个标签页最近一份读数:连上(或重连)后先补发一遍,App 不用等下一拍。
const latest = new Map();

async function hello() {
  let info = { name: "Firefox", version: "" };
  try {
    info = await browser.runtime.getBrowserInfo();
  } catch (e) {}
  return { type: "hello", v: PROTOCOL_VERSION, browser: String(info.name || ""), zen: !!info.zen, version: String(info.version || "") };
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
  ws.onopen = async () => {
    const greeting = await hello();
    if (socket !== ws || ws.readyState !== WebSocket.OPEN) return;
    ws.send(JSON.stringify(greeting));
    connected = true;
    openedAt = Date.now();
    watchdogTries = 0;
    pruneStale();
    for (const [tab, report] of latest) ws.send(JSON.stringify(Object.assign({ type: "report", tab }, report)));
  };
  ws.onclose = () => {
    if (socket === ws) {
      socket = null;
      if (connected && Date.now() - openedAt >= STABLE_CONNECTION_MS) retryIndex = 0;
      connected = false;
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
  const delay = RETRY_DELAYS_MS[Math.min(retryIndex, RETRY_DELAYS_MS.length - 1)];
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

async function runInTabs(host, action, args) {
  let fallback = "";
  for (const tab of await tabsFor(host)) {
    let r = null;
    try {
      r = await withTimeout(browser.tabs.sendMessage(tab.id, { kind: "command", action, args }), TAB_COMMAND_TIMEOUT_MS);
    } catch (e) {
      r = null;
    }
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
  for (const tab of await tabsFor("music.youtube.com")) {
    let r = null;
    try {
      r = await withTimeout(browser.tabs.sendMessage(tab.id, { kind: "command", action: "ytmAdTab", args: {} }), TAB_COMMAND_TIMEOUT_MS);
    } catch (e) {
      r = null;
    }
    if (r !== "AD") continue;
    if (tab.active) return "ALREADY";
    const win = await browser.windows.get(tab.windowId);
    if (avoidFrontWindow && win.focused) return "FRONTWINDOW";
    const current = (await browser.tabs.query({ windowId: tab.windowId, active: true }))[0];
    if (!current) return "NOTFOUND";
    await browser.tabs.update(tab.id, { active: true });
    return `SWITCHED|${tab.windowId}|${current.id}|${tab.id}`;
  }
  return "NOTFOUND";
}

// 切回原来的标签页;那扇窗口的当前标签页已经不是广告页(用户自己点了别的)就不动。
async function restoreTab(windowId, previousTab, adTab) {
  const current = (await browser.tabs.query({ windowId, active: true }))[0];
  if (!current || current.id !== adTab) return "SKIP";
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
  if (!message || message.type !== "command" || typeof message.id !== "number") return;
  command(message).then((value) => send({ type: "result", id: message.id, value: String(value) }));
}

function forget(tab) {
  if (!latest.has(tab)) return;
  latest.delete(tab);
  send({ type: "gone", tab });
}

browser.runtime.onMessage.addListener((message, sender) => {
  if (!message || typeof message !== "object") return undefined;
  if (message.kind === "status") return settledStatus();
  // Zen 里 sender.tab 可能是空的,退回内容脚本自己生成的页面编号。
  const tab = sender && sender.tab ? sender.tab.id : message.page;
  if (typeof tab !== "number") return undefined;
  if (message.kind === "report" && message.report) {
    latest.set(tab, message.report);
    send(Object.assign({ type: "report", tab }, message.report));
  } else if (message.kind === "gone") {
    forget(tab);
  }
  return undefined;
});

browser.tabs.onRemoved.addListener((tab) => forget(tab));
// 浏览器启动时把后台叫起来连一次,App 那边才知道这个浏览器装着扩展。
browser.runtime.onStartup.addListener(() => connect());

connect();
