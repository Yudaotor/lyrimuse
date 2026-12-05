// 直接 import index.js,用 node:sqlite 当 D1,验每天活动里按播放器记的歌词时间轴偏移(lyrics_offsets)的入库与 /v1/stats 的口径。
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
const stored = (who) => db.prepare(`SELECT lyrics_offsets FROM activity WHERE install_id = ?`).get(who).lyrics_offsets;

test("歌词偏移:新字段可选,旧格式心跳照收;只收名单里的键和合法的播放器", async () => {
  const id = randomUUID(), old = randomUUID(), empty = randomUUID();
  const res = await beat(id, today, [{ day: yesterday, hangs: 0, lyrics_offsets: {
    kugou_music: { songs: 40, "manual:earlier:0.3-1": 3, "auto:later:lt0.3": 1, "player_base:earlier:1-3": 1, "manual:sideways:1-3": 2,
                   "manual:earlier:5-9": 1, secret: 9, "auto:earlier:gt3": 0 },
    "com.google.Chrome": { songs: 12, "global_base:later:gt3": 1 },
    "bad player": { songs: 3 },
    spotify: { title: 1 },
  } }]);
  assert.equal(res.status, 200);
  assert.deepEqual(JSON.parse(stored(id)), {
    "com.google.Chrome": { songs: 12, "global_base:later:gt3": 1 },
    kugou_music: { songs: 40, "manual:earlier:0.3-1": 3, "auto:later:lt0.3": 1, "player_base:earlier:1-3": 1 },
  });
  assert.equal((await beat(old, today, [{ day: yesterday, hangs: 0 }])).status, 200, "旧版 App 不带这个字段照收");
  assert.equal(stored(old), null, "旧版 App 没报存空");
  await beat(empty, today, [{ day: yesterday, hangs: 0, lyrics_offsets: {} }]);
  assert.equal(stored(empty), "{}", "报了但没放带时间轴的歌存空对象,跟没报分得开");
  const many = randomUUID();
  await beat(many, today, [{ day: yesterday, hangs: 0,
                             lyrics_offsets: Object.fromEntries(["p1", "p2", "p3", "p4", "p5", "p6", "p7", "p8"].map((p) => [p, { songs: 1 }])) }]);
  assert.equal(Object.keys(JSON.parse(stored(many))).length, 6, "每天最多收 MAX_OFFSET_PLAYERS 个播放器");
});

test("歌词偏移:/v1/stats 按播放器汇总首数、台数、手调过的台数", async () => {
  db.exec("DELETE FROM activity; DELETE FROM heartbeats");
  const a = randomUUID(), b = randomUUID(), c = randomUUID();
  await beat(a, today, [{ day: yesterday, hangs: 0, lyrics_offsets: { kugou_music: { songs: 30, "manual:earlier:0.3-1": 4 } } },
                        { day: dayAgo(2), hangs: 0, lyrics_offsets: { kugou_music: { songs: 10, "auto:earlier:0.3-1": 2 } } }]);
  await beat(b, today, [{ day: yesterday, hangs: 0, lyrics_offsets: { kugou_music: { songs: 5 }, spotify: { songs: 50, "manual:later:lt0.3": 1,
                                                                                                          "global_base:later:0.3-1": 1 } } }]);
  await beat(c, today, [{ day: yesterday, hangs: 0 }]);
  const o = (await stats()).lyrics_offsets;
  assert.equal(o.reports, 3, "旧版 App 没报的机器日不算");
  assert.deepEqual(o.players.map((p) => p.player), ["spotify", "kugou_music"], "按首数从多到少");
  const kugou = o.players.find((p) => p.player === "kugou_music");
  assert.deepEqual([kugou.days, kugou.installs, kugou.songs, kugou.adjusted_installs], [3, 2, 45, 1]);
  assert.deepEqual(kugou.counts, { songs: 45, "manual:earlier:0.3-1": 4, "auto:earlier:0.3-1": 2 });
  const spotify = o.players.find((p) => p.player === "spotify");
  assert.deepEqual([spotify.days, spotify.installs, spotify.adjusted_installs, spotify.counts["global_base:later:0.3-1"]], [1, 1, 1, 1]);
});
