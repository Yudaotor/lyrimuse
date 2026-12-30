// 直接 import index.js,用 node:sqlite 当 D1,验心跳顶层的机型(hw_model)与刘海几何(notch)的收法与 /v1/stats 的 notch_by_model。
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import worker from "../src/index.js";

const db = new DatabaseSync(":memory:");
db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
const stmt = (sql, args = []) => ({
  bind: (...b) => stmt(sql, b),
  all: async () => ({ results: db.prepare(sql).all(...args).map((r) => ({ ...r })), success: true, meta: {} }),
  first: async () => { const r = db.prepare(sql).all(...args)[0]; return r ? { ...r } : null; },
  run: async () => { db.prepare(sql).run(...args); return { success: true, meta: {} }; },
  exec: () => ({ results: db.prepare(sql).all(...args).map((r) => ({ ...r })) }),
});
const DB = {
  prepare: (sql) => stmt(sql),
  batch: async (list) => {
    db.exec("BEGIN");
    try { const out = list.map((s) => s.exec()); db.exec("COMMIT"); return out; } catch (e) { db.exec("ROLLBACK"); throw e; }
  },
};
const env = { DB, ADMIN_TOKEN: "local-test-token", INGEST_LIMITER: { limit: async () => ({ success: true }) } };
const today = new Date().toISOString().slice(0, 10);
let ipSeq = 0;
const beat = (installID, extra = {}) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `198.51.100.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day: today, env: { app_version: "9.9.9", arch: "arm64" }, features: {}, activity: [], ...extra }),
}), env);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const row = (id) => ({ ...db.prepare(`SELECT hw_model, notch, app_version FROM heartbeats WHERE install_id = ?`).all(id)[0] });

const NOTCH = {
  safe_top: 32, aux_left: 646, aux_right: 646, touch: 0, width: 179, height: 32,
  windows: [
    { layer: 1500, w: 70, h: 26, y: 6, on: true, process: "apple-other" },
    { layer: 1000, w: 56, h: 30, y: 0, on: false, process: "ControlStrip" },
    { layer: 102, w: 300, h: 400, y: 5, on: true, process: "SecretApp", title: "秘密标题" },
    { layer: 24, w: 1470, h: 33, y: 0, on: true },
    { w: 10, h: 10, y: 0, on: true },
  ],
  extra_key: "x",
};

test("新版心跳带机型和刘海:入库,名单外的进程名和陌生键丢掉,缺层级的窗口丢掉", async () => {
  const id = randomUUID();
  assert.equal((await beat(id, { hw_model: "Mac17,3", notch: NOTCH })).status, 200);
  const r = row(id);
  assert.equal(r.hw_model, "Mac17,3");
  const n = JSON.parse(r.notch);
  assert.deepEqual(Object.keys(n).sort(), ["aux_left", "aux_right", "height", "safe_top", "touch", "width", "windows"]);
  assert.deepEqual(n.windows, [
    { layer: 1500, w: 70, h: 26, y: 6, on: true, process: "apple-other" },
    { layer: 1000, w: 56, h: 30, y: 0, on: false, process: "ControlStrip" },
    { layer: 102, w: 300, h: 400, y: 5, on: true },
    { layer: 24, w: 1470, h: 33, y: 0, on: true },
  ]);
  assert.equal(r.notch.includes("SecretApp") || r.notch.includes("秘密标题") || r.notch.includes("extra_key"), false);
});

test("老版本心跳不带这两项:照常收,两列为空", async () => {
  const id = randomUUID();
  assert.equal((await beat(id)).status, 200);
  assert.deepEqual(row(id), { hw_model: null, notch: null, app_version: "9.9.9" });
});

test("机型格式不对、刘海不是对象时存空,心跳照收;窗口最多 8 扇", async () => {
  const bad = randomUUID(), crowd = randomUUID(), flat = randomUUID();
  assert.equal((await beat(bad, { hw_model: "Mac 17,3; DROP", notch: [1, 2] })).status, 200);
  assert.deepEqual(row(bad), { hw_model: null, notch: null, app_version: "9.9.9" });
  const windows = Array.from({ length: 20 }, (_, i) => ({ layer: 100 + i, w: 10, h: 10, y: 0, on: true }));
  assert.equal((await beat(crowd, { hw_model: "Mac17,4", notch: { ...NOTCH, touch: undefined, windows } })).status, 200);
  const n = JSON.parse(row(crowd).notch);
  assert.equal(n.windows.length, 8);
  assert.equal(n.touch, null);
  assert.equal((await beat(flat, { hw_model: "Mac16,1" })).status, 200);
  assert.deepEqual(row(flat), { hw_model: "Mac16,1", notch: null, app_version: "9.9.9" });
});

test("/v1/stats:机型分布与按机型的刘海几何,老版本记成 (unknown)、不进 notch_by_model", async () => {
  const s = await stats();
  const hw = Object.fromEntries(s.breakdown.hw_model);
  assert.equal(hw["Mac17,3"], 1);
  assert.equal(hw["Mac16,1"], 1);
  assert.equal(hw["(unknown)"], 2);
  const nm = s.notch_by_model;
  assert.equal(nm.reports, 3);
  const m = nm.models.find((x) => x.model === "Mac17,3");
  assert.equal(m.installs, 1);
  assert.equal(m.notched, 1);
  assert.deepEqual(m.shapes, [{ safe_top: 32, aux_left: 646, aux_right: 646, width: 179, height: 32, touch: 0, installs: 1 }]);
  assert.deepEqual(m.windows[0], { process: "apple-other", layer: 1500, w: 70, h: 26, y: 6, on: true, installs: 1 });
  assert.equal(m.windows.some((w) => w.process === "(other)" && w.layer === 102), true);
  assert.equal(nm.models.find((x) => x.model === "Mac17,4").shapes[0].touch, null);
  assert.deepEqual(nm.models.find((x) => x.model === "Mac16,1"), { model: "Mac16,1", installs: 1, notched: 0, shapes: [], windows: [] });
});

test("统计页的脚本认得 notch_by_model,没有数据时不报错", async () => {
  const page = await (await worker.fetch(new Request("http://local/"), env)).text();
  assert.equal(page.includes("notch_by_model") && page.includes("机型(hw.model)"), true);
});

test("系统灵动岛那扇盖满整屏的窗收得下,统计里也列得出", async () => {
  const id = randomUUID();
  const island = { layer: 26, w: 1512, h: 982, y: 0, on: true, process: "MenuBarAgent" };
  assert.equal((await beat(id, { hw_model: "Mac17,13", notch: { ...NOTCH, windows: [island] } })).status, 200);
  assert.deepEqual(JSON.parse(row(id).notch).windows, [island]);
  const model = (await stats()).notch_by_model.models.find((m) => m.model === "Mac17,13");
  assert.deepEqual(model.windows.map((w) => [w.process, w.layer, w.w, w.h]), [["MenuBarAgent", 26, 1512, 982]]);
});
