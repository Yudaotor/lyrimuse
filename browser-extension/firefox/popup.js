"use strict";

// 跟 manifest 的 host_permissions 一致。用户在 Firefox 的扩展设置里撤掉了网站访问权限时,内容脚本不注入,这里讲清楚并给授权按钮。
const ORIGINS = ["https://music.youtube.com/*", "https://open.spotify.com/*"];
const text = (key) => browser.i18n.getMessage(key);
const status = document.getElementById("status");
const perm = document.getElementById("perm");

status.textContent = text("statusChecking");
browser.runtime.sendMessage({ kind: "status" }).then((s) => {
  const on = !!(s && s.connected);
  document.getElementById("dot").classList.toggle("on", on);
  status.textContent = text(on ? "statusConnected" : "statusDisconnected");
}).catch(() => {
  status.textContent = text("statusDisconnected");
});

document.getElementById("permText").textContent = text("permissionMissing");
const button = document.getElementById("permButton");
button.textContent = text("permissionGrant");
button.addEventListener("click", () => {
  browser.permissions.request({ origins: ORIGINS }).then((granted) => {
    perm.hidden = granted;
  }).catch(() => {});
});
browser.permissions.contains({ origins: ORIGINS }).then((has) => {
  perm.hidden = has;
}).catch(() => {});
