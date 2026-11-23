// 直接 import index.js,用 node:sqlite 当 D1,验歌词来源(lyric_sources)本机 / 联网那一笔的收法与 /v1/stats 的口径。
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
const beat = (installID, activity, day = dayBefore(0)) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day, env: { app_version: "9.9.9" }, features: {}, activity }),
}), env);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const stored = (installID) => db.prepare(`SELECT lyric_sources FROM activity WHERE install_id = ?`).all(installID)[0]?.lyric_sources;

test("收「源:档:local|net」,别的尾巴、名单外的源丢掉;旧版只发两段键照收", async () => {
  const id = randomUUID(), old = randomUUID();
  assert.equal((await beat(id, [{ day: dayBefore(1), lyric_sources: {
    "kugou:word": 5, "kugou:word:local": 3, "kugou:word:net": 2, "kugou:word:cache": 1, "qq:line": 2, "qq:line:net": 2,
    "musixmatch:line:net": 4, "kugou:instrumental:local": 1,
  } }])).status, 200);
  assert.deepEqual(JSON.parse(stored(id)), { "kugou:word": 5, "kugou:word:local": 3, "kugou:word:net": 2, "qq:line": 2, "qq:line:net": 2 });
  assert.equal((await beat(old, [{ day: dayBefore(1), lyric_sources: { "kugou:word": 4 } }])).status, 200);
  assert.deepEqual(JSON.parse(stored(old)), { "kugou:word": 4 });
});

test("/v1/stats 每个源多 local / net,旧版的只算进总数", async () => {
  const s = await stats();
  const kugou = s.lyric_sources.sources.find((r) => r.source === "kugou");
  assert.deepEqual([kugou.word, kugou.songs, kugou.local, kugou.net, kugou.installs], [9, 9, 3, 2, 2]);
  const qq = s.lyric_sources.sources.find((r) => r.source === "qq");
  assert.deepEqual([qq.songs, qq.local, qq.net], [2, 0, 2]);
  assert.equal(s.lyric_sources.reports, 2);
});
