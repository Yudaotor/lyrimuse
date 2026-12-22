// 直接 import index.js,用 node:sqlite 当 D1,验统计读数据的方式(14 章决策 322):窗口内的心跳只取四列、整行只取每台最近一条;
// 心跳与同一天的活动挂上后卡顿仍按那天心跳的版本归;合并接口里起点早于全部数据的窗口共用一份、跟单份接口一致。
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import worker from "../src/index.js";

const db = new DatabaseSync(":memory:");
db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
const queries = [];
const stmt = (sql, args = []) => ({
  bind: (...b) => stmt(sql, b),
  all: async () => { queries.push(sql); return { results: db.prepare(sql).all(...args).map((r) => ({ ...r })), success: true, meta: {} }; },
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
const dayAgo = (n) => new Date(Date.now() - n * 86400e3).toISOString().slice(0, 10);
const today = dayAgo(0), twoDaysAgo = dayAgo(2);
let ipSeq = 0;
const post = (path, body) => worker.fetch(new Request("http://local" + path, {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq % 250}` },
  body: JSON.stringify(body),
}), env);
const beat = (installID, day, app_version, features, activity = []) =>
  post("/v1/heartbeat", { v: 1, install_id: installID, day, env: { app_version, arch: "arm64" }, features, activity });
const get = async (path) => (await worker.fetch(new Request("http://local" + path, {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();

const a = randomUUID(), b = randomUUID(), c = randomUUID();
test.before(async () => {
  assert.equal((await beat(a, twoDaysAgo, "1.14.0", { surfaces: ["overlay"] })).status, 200);
  assert.equal((await beat(a, today, "1.16.0", { surfaces: ["notch"] }, [{
    day: twoDaysAgo, hangs: 2, performance: { app_memory: "200-400" },
    lyric_sources: { "netease:line": 3, "netease:line:net": 2, "qq:word": 1 },
  }])).status, 200);
  assert.equal((await beat(b, twoDaysAgo, "1.15.0", { surfaces: ["overlay"] })).status, 200);
  // 补报的活动可以比库里所有心跳都早:合并接口判「窗口筛不掉任何行」时要算上它。
  assert.equal((await beat(c, today, "1.13.0", {}, [{ day: dayAgo(20), hangs: 1 }])).status, 200);
});

test("统计只按每台最近一条心跳的设置算;窗口内的心跳不整行读(不取 features)", async () => {
  queries.length = 0;
  const s = await get("/v1/stats?days=30");
  assert.deepEqual(Object.fromEntries(s.breakdown.app_version), { "1.16.0": 1, "1.15.0": 1, "1.13.0": 1 });
  assert.deepEqual(Object.fromEntries(s.breakdown.surfaces), { notch: 1, overlay: 1 });
  assert.equal(s.machines, 3);
  assert.equal(s.totals.active_window, 3);
  assert.deepEqual(s.daily_active, [{ day: twoDaysAgo, n: 2 }, { day: today, n: 2 }]);
  const beatReads = queries.filter((q) => /FROM\s+heartbeats\b/.test(q) && !/JOIN/.test(q));
  assert.ok(beatReads.length > 0);
  for (const q of beatReads) assert.doesNotMatch(q, /\*|features/, q);
});

test("卡顿按那天心跳的版本归,升级当天的性能分档归报得了它的那一版,歌词来源按源、档位、来处拆开数", async () => {
  const s = await get("/v1/stats?days=30");
  const v114 = s.hang_days.by_version.find((r) => r.version === "1.14.0");
  assert.equal(v114.days, 1);
  assert.equal(v114.hang_days, 1);
  assert.equal(v114.hangs, 2);
  assert.deepEqual(s.hang_days.by_version.map((r) => r.version), ["1.14.0"]);
  assert.equal(s.performance.days, 1);
  assert.deepEqual(s.performance.by_version.map((r) => [r.version, r.days]), [["1.16.0", 1]]);
  const netease = s.lyric_sources.sources.find((r) => r.source === "netease");
  assert.equal(netease.line, 3);
  assert.equal(netease.net, 2);
  assert.equal(netease.songs, 3);
  assert.equal(s.lyric_sources.sources.find((r) => r.source === "qq").word, 1);
  assert.equal(s.lyric_sources.reports, 1);
});

test("合并接口每份跟单份接口一样,起点早于全部数据的几个窗口只换 window_days / since", async () => {
  const bundle = await get("/v1/stats/bundle?days=7,30,90,180");
  for (const days of [7, 30, 90, 180]) {
    for (const [view, q] of [["windows", ""], ["windows_all", "&include_excluded=1"]]) {
      assert.deepEqual(bundle[view][String(days)], await get(`/v1/stats?days=${days}${q}`), `${view} ${days}`);
    }
  }
  assert.equal(bundle.windows["90"].window_days, 90);
  assert.equal(bundle.windows["180"].window_days, 180);
  assert.notEqual(bundle.windows["90"].since, bundle.windows["180"].since);
});
