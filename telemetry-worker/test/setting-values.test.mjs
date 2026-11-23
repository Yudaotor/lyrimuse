// 直接 import index.js,用 node:sqlite 当 D1,验多选一设置取值(setting_values)的收法与 /v1/stats 的口径。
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
const dayBefore = (n) => new Date(Date.now() - n * 86400e3).toISOString().slice(0, 10);
let ipSeq = 0;
const beat = (installID, features, day = dayBefore(0)) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day, env: { app_version: "9.9.9" }, features, activity: [] }),
}), env);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const storedFeatures = (installID) => JSON.parse(db.prepare(`SELECT features FROM heartbeats WHERE install_id = ? ORDER BY day DESC`)
  .all(installID)[0].features);
const group = (s, setting) => s.setting_values.settings.find((g) => g.setting === setting);
const count = (g, value) => (g.values.find(([v]) => v === value) || [, null])[1];

test("只收名单里的设置和取值,陌生键、名单外的取值、非字符串丢掉;旧版不发时不带这个键", async () => {
  const id = randomUUID(), old = randomUUID(), empty = randomUUID();
  assert.equal((await beat(id, { setting_values: {
    menuBarIconStyle: "vinyl", menuBarIconSize: "large", notchExpandedCardStyle: "inherit",
    menuBarLyricsFontFamily: "Helvetica", fontFamilyName: "PingFang SC", unknownSetting: "x",
    appearanceMode: "sepia", overlayFontWeight: 3, notchExpandedLyricListLines: "5",
  } })).status, 200);
  assert.deepEqual(storedFeatures(id).setting_values,
                   { menuBarIconStyle: "vinyl", menuBarIconSize: "large", notchExpandedCardStyle: "inherit", notchExpandedLyricListLines: "5" });
  assert.equal((await beat(old, { settings_changed: ["menuBarIconStyle"] })).status, 200);
  assert.equal("setting_values" in storedFeatures(old), false);
  assert.equal((await beat(empty, { setting_values: { unknownSetting: "x" } })).status, 200);
  assert.deepEqual(storedFeatures(empty).setting_values, {});
  for (const bad of [null, "vinyl", ["vinyl"]]) {
    const other = randomUUID();
    assert.equal((await beat(other, { setting_values: bad })).status, 200);
    assert.deepEqual(storedFeatures(other).setting_values, {});
  }
});

test("统计按每台最近一次上报算,一台只算一次;开着专辑封面的记到 artwork;没报的旧版不进分母", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM ingest_quota;");
  const a = randomUUID(), b = randomUUID(), c = randomUUID(), legacy = randomUUID();
  // a 昨天用 classic,今天换成 vinyl:只算今天的 vinyl。
  await beat(a, { setting_values: { menuBarIconStyle: "classic", menuBarIconShowsArtwork: "false" } }, dayBefore(1));
  await beat(a, { setting_values: { menuBarIconStyle: "vinyl", menuBarIconShowsArtwork: "false", menuBarIconSize: "small" } });
  await beat(b, { setting_values: { menuBarIconStyle: "vinyl", menuBarIconShowsArtwork: "false", menuBarIconSize: "small" } });
  // c 开着专辑封面,样式还留着 classic:记成 artwork,不算 classic。
  await beat(c, { setting_values: { menuBarIconStyle: "classic", menuBarIconShowsArtwork: "true" } });
  await beat(legacy, { settings_changed: ["menuBarIconStyle"] });
  const s = await stats();
  assert.equal(s.machines, 4);
  assert.equal(s.setting_values.reports, 3);
  const icon = group(s, "menuBarIconStyle");
  assert.deepEqual(icon.values.slice(0, 3), [["vinyl", 2], ["artwork", 1], ["classic", 0]]);
  assert.equal(icon.n, 3);
  assert.equal(icon.values.length, 13);
  const size = group(s, "menuBarIconSize");
  assert.deepEqual(size.values, [["small", 2], ["standard", 0], ["large", 0]]);
  assert.equal(size.n, 2);
  assert.deepEqual(group(s, "menuBarIconShowsArtwork").values, [["false", 2], ["true", 1]]);
});

test("统计页带「设置取值」卡", async () => {
  const page = await (await worker.fetch(new Request("http://local/"), env)).text();
  assert.ok(page.includes("设置取值"));
});
