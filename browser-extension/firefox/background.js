// Lyrimuse Bridge 后台:连本机 Lyrimuse 的 WebSocket,把内容脚本送来的各标签页读数转过去。
//
// 端口跟 App 的 BrowserExtensionBridge.port 一致,两处一起改。
// manifest 里扩展页的 CSP 必须写成不带 upgrade-insecure-requests 的那一份:Firefox MV3 默认 CSP 带它,
// 会把 ws://127.0.0.1 升级成 wss://,连接直接失败。
"use strict";

const PORT = 47317;
const URL_BRIDGE = `ws://127.0.0.1:${PORT}/bridge`;
const PROTOCOL_VERSION = 1;
const RETRY_DELAYS_MS = [1000, 2000, 5000, 10000, 30000];
// 工具栏面板问状态时最多等多久:Firefox 会挂起空闲约 30 秒的后台,面板打开才把它叫醒,这时连接还在建。
const STATUS_SETTLE_MS = 1500;

let socket = null;
let connected = false;
let retryIndex = 0;
let retryTimer = null;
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
  ws.onopen = async () => {
    ws.send(JSON.stringify(await hello()));
    connected = true;
    retryIndex = 0;
    for (const [tab, report] of latest) ws.send(JSON.stringify(Object.assign({ type: "report", tab }, report)));
  };
  ws.onclose = () => {
    if (socket === ws) {
      socket = null;
      connected = false;
      scheduleRetry();
    }
  };
  ws.onerror = () => {};
}

function scheduleRetry() {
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
  } else {
    connect();
  }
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

connect();
