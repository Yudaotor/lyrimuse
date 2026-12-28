// 直接 import index.js,用 node:sqlite 当 D1,验每天活动里歌词写回的效果计数(writeback)的入库与 /v1/stats 的口径。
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
const dayAgo = (n) => new Date(Date.now() - n * 86400e3).toISOString().slice(0, 10);
const today = dayAgo(0), yesterday = dayAgo(1);
let ipSeq = 0;
const post = (path, body) => worker.fetch(new Request("http://local" + path, {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq % 250}` },
  body: JSON.stringify(body),
}), env);
const beat = (installID, day, activity = [], app_version = "1.16.0", arch = "arm64") =>
  post("/v1/heartbeat", { v: 1, install_id: installID, day, env: { app_version, arch }, features: {}, activity });
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=30", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const stored = (who) => db.prepare(`SELECT writeback FROM activity WHERE install_id = ?`).get(who).writeback;

test("歌词写回:新字段可选,旧格式心跳照收;只收名单里的方式和键", async () => {
  const id = randomUUID(), old = randomUUID(), empty = randomUUID();
  const res = await beat(id, today, [{ day: yesterday, hangs: 0, writeback: {
    auto: { written: 3, "skipped:foreign": 2, "skipped:cloud_location": 1, "failed:backup_failed": 1, plain_text: 1,
            "skipped:/Users/me/Music/a.mp3": 1, "failed:made_up": 4, overwritten: 0, written_extra: 2 },
    manual: { overwritten: 1, "failed:unknown": 1 },
    batch: { written: 9 },
  } }]);
  assert.equal(res.status, 200);
  assert.deepEqual(JSON.parse(stored(id)), {
    auto: { written: 3, plain_text: 1, "skipped:cloud_location": 1, "skipped:foreign": 2, "failed:backup_failed": 1 },
    manual: { overwritten: 1, "failed:unknown": 1 },
  });
  assert.equal((await beat(old, today, [{ day: yesterday, hangs: 0 }])).status, 200, "旧版 App 不带这个字段照收");
  assert.equal(stored(old), null, "旧版 App 没报存空");
  await beat(empty, today, [{ day: yesterday, hangs: 0, writeback: {} }]);
  assert.equal(stored(empty), "{}", "报了但当天没写过存空对象,跟没报分得开");
  const bad = randomUUID();
  await beat(bad, today, [{ day: yesterday, hangs: 0, writeback: ["written"] }]);
  assert.equal(stored(bad), "{}", "形状不对的存空对象");
});

test("歌词写回:/v1/stats 按方式汇总次数、台数、每个键几台", async () => {
  db.exec("DELETE FROM activity; DELETE FROM heartbeats");
  const a = randomUUID(), b = randomUUID(), c = randomUUID();
  await beat(a, today, [{ day: yesterday, hangs: 0, writeback: { auto: { written: 4, "skipped:foreign": 1 } } },
                        { day: dayAgo(2), hangs: 0, writeback: { auto: { written: 2 }, manual: { "failed:io": 1 } } }]);
  await beat(b, today, [{ day: yesterday, hangs: 0, writeback: { auto: { "skipped:foreign": 3 }, manual: { written: 1, plain_text: 1 } } }]);
  await beat(c, today, [{ day: yesterday, hangs: 0 }]);
  const w = (await stats()).writeback;
  assert.equal(w.reports, 3, "旧版 App 没报的机器日不算");
  assert.deepEqual([w.modes.auto.days, w.modes.auto.installs], [3, 2]);
  assert.deepEqual(w.modes.auto.counts, { written: 6, "skipped:foreign": 4 });
  assert.deepEqual(w.modes.auto.installs_by_key, { written: 1, "skipped:foreign": 2 });
  assert.deepEqual([w.modes.manual.days, w.modes.manual.installs], [2, 2]);
  assert.deepEqual(w.modes.manual.counts, { "failed:io": 1, written: 1, plain_text: 1 });
});

test("歌词写回:格式不支持、标签写不了按后缀分的那一层照收,名单外的丢掉,原来的次数不变", async () => {
  const id = randomUUID();
  const auto = { "skipped:unsupported_format": 4, "skipped:unsupported_format:m4p": 2, "skipped:unsupported_format:other": 1,
                 "skipped:unsupported_format:none": 1, "failed:unsupported_tag": 1, "failed:unsupported_tag:mp3": 1 };
  const res = await beat(id, today, [{ day: yesterday, hangs: 0, writeback: {
    auto: { ...auto, "skipped:unsupported_format:我的歌": 3, "skipped:unsupported_format:/Users/me/a.m4p": 1,
            "skipped:foreign:mp3": 2, "skipped:unsupported_format:M4P": 5, "written:mp3": 1 } } }]);
  assert.equal(res.status, 200);
  assert.deepEqual(JSON.parse(stored(id)), { auto });
});

test("歌词写回:/v1/stats 的 formats 按后缀给次数和台数,不混进 counts;没报后缀的旧版只有总数", async () => {
  db.exec("DELETE FROM activity; DELETE FROM heartbeats");
  const a = randomUUID(), b = randomUUID(), old = randomUUID();
  const wb = (auto) => [{ day: yesterday, hangs: 0, writeback: { auto } }];
  await beat(a, today, [...wb({ "skipped:unsupported_format": 3, "skipped:unsupported_format:m4p": 3, written: 1 }),
                        { day: dayAgo(2), hangs: 0, writeback: { auto: { "skipped:unsupported_format": 1, "skipped:unsupported_format:m4p": 1 } } }]);
  await beat(b, today, wb({ "skipped:unsupported_format": 2, "skipped:unsupported_format:m4p": 1, "skipped:unsupported_format:ape": 1,
                            "skipped:unsupported_tag": 1, "skipped:unsupported_tag:mp3": 1 }));
  await beat(old, today, wb({ "skipped:unsupported_format": 72 }));
  const { auto, manual } = (await stats()).writeback.modes;
  assert.deepEqual(auto.counts, { "skipped:unsupported_format": 78, written: 1, "skipped:unsupported_tag": 1 });
  assert.deepEqual(auto.installs_by_key, { "skipped:unsupported_format": 3, written: 1, "skipped:unsupported_tag": 1 });
  assert.deepEqual(auto.formats, {
    "skipped:unsupported_format": { m4p: { count: 5, installs: 2 }, ape: { count: 1, installs: 1 } },
    "skipped:unsupported_tag": { mp3: { count: 1, installs: 1 } },
  });
  assert.deepEqual(manual.formats, {});
});
