// 直接 import index.js,用 node:sqlite 当 D1,验软件更新现状(update)的收法与 /v1/stats 的 update_status 口径。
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
const update = (o = {}) => ({ auto_check: true, auto_download: true, pending: "none", last_check: "up_to_date",
                              location: "applications", uptime: "<1h", ...o });
const beatVersion = (installID, version, features, day = dayBefore(0)) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day, env: { app_version: version }, features, activity: [] }),
}), env);
const pairs = (list) => Object.fromEntries(list);

test("update 只收布尔开关和名单里的档位,不认的记 null、陌生键丢掉;旧版不发时不带这个键", async () => {
  const id = randomUUID(), old = randomUUID(), junk = randomUUID();
  assert.equal((await beat(id, { update: update({ pending: "3-7d", last_check: "error_network", path: "/Users/x/Applications/Lyrimuse.app" }) })).status, 200);
  assert.deepEqual(storedFeatures(id).update, { auto_check: true, auto_download: true, pending: "3-7d", last_check: "error_network",
                                                location: "applications", uptime: "<1h", source: null, source_setting: null, download_source: null });
  assert.equal((await beat(old, { settings_changed: [] })).status, 200);
  assert.equal("update" in storedFeatures(old), false);
  assert.equal((await beat(junk, { update: { auto_check: "yes", auto_download: 1, pending: "2d", last_check: "SUError 3001",
                                             location: "/Applications", uptime: 12 } })).status, 200);
  assert.deepEqual(storedFeatures(junk).update, { auto_check: null, auto_download: null, pending: null, last_check: null,
                                                  location: null, uptime: null, source: null, source_setting: null, download_source: null });
  for (const bad of [null, "on", ["none"]]) {
    const other = randomUUID();
    assert.equal((await beat(other, { update: bad })).status, 200);
    assert.deepEqual(storedFeatures(other).update, { auto_check: null, auto_download: null, pending: null, last_check: null,
                                                     location: null, uptime: null, source: null, source_setting: null, download_source: null });
  }
});

test("统计按每台最近一次上报、按版本分开;每台归到一步,先判先得;没报的旧版不算", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM ingest_quota;");
  const ids = Array.from({ length: 10 }, () => randomUUID());
  // ids[0] 昨天还在 1.15.0 等着装,今天已经是 1.16.0、已是最新:只算今天那条。
  await beatVersion(ids[0], "1.15.0", { update: update({ pending: "1-3d", last_check: "available" }) }, dayBefore(1));
  await beatVersion(ids[0], "1.16.0", { update: update() });
  await beatVersion(ids[1], "1.15.0", { update: update({ location: "translocated", pending: "7-30d", auto_check: false }) });
  await beatVersion(ids[2], "1.15.0", { update: update({ pending: "30d+", last_check: "error_install", uptime: "30d+" }) });
  await beatVersion(ids[3], "1.15.0", { update: update({ auto_check: false, last_check: "error_network" }) });
  await beatVersion(ids[4], "1.15.0", { update: update({ last_check: "error_signature" }) });
  await beatVersion(ids[5], "1.15.0", { update: update({ last_check: "available", auto_download: false }) });
  await beatVersion(ids[6], "1.15.0", { update: update({ last_check: "available" }) });
  await beatVersion(ids[7], "1.15.0", { update: update({ last_check: "os_too_old", location: "volume" }) });
  await beatVersion(ids[8], "1.15.0", { update: update({ last_check: "never" }) });
  await beatVersion(ids[9], "1.14.0", { settings_changed: [] });
  const s = await stats();
  assert.equal(s.machines, 10);
  assert.equal(s.update_status.reports, 9);
  assert.deepEqual(s.update_status.versions.map((v) => [v.app_version, v.n]), [["1.16.0", 1], ["1.15.0", 8]]);
  const [latest, old] = s.update_status.versions;
  assert.equal(pairs(latest.stage).up_to_date, 1);
  assert.deepEqual(old.stage.map(([k]) => k), ["location", "waiting_install", "auto_check_off", "check_error", "download_off",
                                               "not_downloaded", "os_too_old", "up_to_date", "not_checked"]);
  assert.deepEqual(pairs(old.stage), { location: 2, waiting_install: 1, auto_check_off: 1, check_error: 1, download_off: 1,
                                       not_downloaded: 1, os_too_old: 0, up_to_date: 0, not_checked: 1 });
  assert.deepEqual(old.auto_check, [[true, 6], [false, 2]]);
  assert.deepEqual(pairs(old.last_check), { never: 1, unknown: 0, up_to_date: 1, os_too_old: 1, available: 2, error_network: 1,
                                            error_signature: 1, error_install: 1, error_other: 0, error_appcast: 0, error_download: 0 });
  assert.deepEqual(pairs(old.pending), { none: 6, "<1d": 0, "1-3d": 0, "3-7d": 0, "7-30d": 1, "30d+": 1 });
  assert.deepEqual(pairs(old.location), { applications: 6, user_applications: 0, translocated: 1, volume: 1, other: 0 });
  assert.deepEqual(pairs(old.uptime), { "<1h": 7, "1-24h": 0, "1-3d": 0, "3-7d": 0, "7-30d": 0, "30d+": 1 });
});

test("update 收更新源三项(读的源、设的档、下载用的源)和取 appcast / 下载两种失败;取 appcast 失败照样归到检查出错那一步", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM ingest_quota;");
  const id = randomUUID(), bad = randomUUID();
  await beatVersion(id, "1.16.0", { update: update({ last_check: "error_appcast", source: "github_fallback", source_setting: "auto",
                                                    download_source: "mirror_fallback" }) });
  assert.deepEqual(storedFeatures(id).update, { auto_check: true, auto_download: true, pending: "none", last_check: "error_appcast",
                                                location: "applications", uptime: "<1h", source: "github_fallback", source_setting: "auto",
                                                download_source: "mirror_fallback" });
  await beatVersion(bad, "1.16.0", { update: update({ last_check: "error_download", source: "r2", source_setting: "china",
                                                     download_source: "github_retry" }) });
  const u = storedFeatures(bad).update;
  assert.deepEqual([u.last_check, u.source, u.source_setting, u.download_source], ["error_download", null, null, null]);
  const [v] = (await stats()).update_status.versions;
  assert.equal(pairs(v.stage).check_error, 2);
  assert.deepEqual(pairs(v.source), { none: 0, mirror: 0, github: 0, mirror_fallback: 0, github_fallback: 1 });
  assert.deepEqual(pairs(v.source_setting), { auto: 1, mirror: 0, github: 0 });
  assert.deepEqual(pairs(v.download_source), { none: 0, mirror: 0, github: 0, mirror_fallback: 1, github_fallback: 0 });
  assert.deepEqual([pairs(v.last_check).error_appcast, pairs(v.last_check).error_download], [1, 1]);
});
