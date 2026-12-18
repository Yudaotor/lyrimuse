"use strict";

browser.runtime.sendMessage({ kind: "status" }).then((s) => {
  const on = !!(s && s.connected);
  document.getElementById("dot").classList.toggle("on", on);
  document.getElementById("status").textContent = browser.i18n.getMessage(on ? "statusConnected" : "statusDisconnected");
}).catch(() => {
  document.getElementById("status").textContent = browser.i18n.getMessage("statusDisconnected");
});
