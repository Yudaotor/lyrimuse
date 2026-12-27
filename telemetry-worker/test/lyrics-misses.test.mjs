// 直接 import index.js,用 node:sqlite 当 D1,验没找到歌词的原因(lyrics 里的 none:*)和关掉的歌词源(lyrics_sources_off)的收法与 /v1/stats 的口径。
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
const beat = (installID, activity, features = {}, day = dayBefore(0)) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day, env: { app_version: "9.9.9" }, features, activity }),
}), env);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const storedLyrics = (id) => JSON.parse(db.prepare(`SELECT lyrics FROM activity WHERE install_id = ?`).all(id)[0].lyrics);
const storedFeatures = (id) => JSON.parse(db.prepare(`SELECT features FROM heartbeats WHERE install_id = ?`).all(id)[0].features);

test("收 none 的三种原因,别的后缀丢掉;旧版只发 none 照收", async () => {
  const id = randomUUID(), old = randomUUID();
  assert.equal((await beat(id, [{ day: dayBefore(1), lyrics: {
    word: 5, none: 4, "none:no_reply": 1, "none:listed": 1, "none:not_found": 1, "none:bogus": 7, "word:listed": 2,
  } }], { lyrics_sources_off: ["unison", "vibe", "musixmatch", "plugin:x", 3, "vibe"] })).status, 200);
  assert.deepEqual(storedLyrics(id), { word: 5, none: 4, "none:no_reply": 1, "none:listed": 1, "none:not_found": 1 });
  assert.equal((await beat(old, [{ day: dayBefore(1), lyrics: { word: 2, none: 6 } }], { lyrics_sources_enabled: 16 })).status, 200);
  assert.deepEqual(storedLyrics(old), { word: 2, none: 6 });
  assert.equal((await beat(randomUUID(), [], { lyrics_sources_off: [] })).status, 200);
  const off = storedFeatures(id);
  assert.deepEqual([off.lyrics_sources_off, off.lyrics_sources_enabled], [["vibe", "unison"], null], "只收内置源的名字");
  const before = storedFeatures(old);
  assert.deepEqual(["lyrics_sources_off" in before, before.lyrics_sources_enabled], [false, 16], "旧版的个数照收,不冒充「一个都没关」");
});

test("/v1/stats:旧键口径不变,原因只数报了的那些天,关掉的源按台数", async () => {
  const s = await stats();
  assert.deepEqual(s.lyrics.map((r) => [r.result, r.songs]), [["word", 7], ["line", 0], ["plain", 0], ["instrumental", 0], ["none", 10]]);
  assert.deepEqual(s.lyrics_daily, [{ day: dayBefore(1), installs: 2, word: 7, line: 0, plain: 0, instrumental: 0, none: 10 }]);
  assert.deepEqual(s.lyrics_misses, { reports: 1, songs: 4, reasons: [
    { reason: "no_reply", songs: 1 }, { reason: "listed", songs: 1 }, { reason: "not_found", songs: 1 }] });
  assert.deepEqual([s.lyrics_sources_off.reports, s.lyrics_sources_off.installs], [2, 1]);
  assert.deepEqual([...s.lyrics_sources_off.sources].sort(), [["unison", 1], ["vibe", 1]]);
});
