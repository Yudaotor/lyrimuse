// 直接 import index.js,用 node:sqlite 当 D1,验引擎读的功能设置(features.json)并进 settings_changed / setting_values 的收法,
// 以及「写入歌曲文件」这个动作的计数。见 14 章决策 247。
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
const beat = (installID, features, activity = []) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day: dayBefore(0), env: { app_version: "9.9.9" }, features, activity }),
}), env);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const storedFeatures = (installID) => JSON.parse(db.prepare(`SELECT features FROM heartbeats WHERE install_id = ?`).all(installID)[0].features);
const storedActions = (installID) => JSON.parse(db.prepare(`SELECT actions FROM activity WHERE install_id = ?`).all(installID)[0].actions);

test("功能设置的属性名进 settings_changed;取值只收名单里的,代理地址、文件夹路径这类自由文本不收", async () => {
  const id = randomUUID();
  assert.equal((await beat(id, {
    settings_changed: ["lyricsAutoWriteback", "lyricsDir", "networkProxyServer", "lastfmMatchArtist", "menuBarIconStyle"],
    setting_values: {
      lastfmMatchMode: "custom", lastfmScrobblePoint: "75", lyricsSweepGapSecs: "2", networkProxy: "manual",
      lyricsTranslationLanguage: "ja", weeklyDigestSource: "inherit", dailyDigestSource: "listenbrainz",
      // 名单外的取值、名单外的设置都丢掉。
      yearlyDigestSource: "spotify", lyricsSweepGapSecs_: "2", networkProxyServer: "127.0.0.1:7890", lyricsDir: "/Users/x/Lyrics",
      lyricsSourceMode: "priority", lyricsAutoWriteback: "true",
    },
  })).status, 200);
  const f = storedFeatures(id);
  assert.deepEqual(f.settings_changed,
                   ["lastfmMatchArtist", "lyricsAutoWriteback", "lyricsDir", "menuBarIconStyle", "networkProxyServer"]);
  assert.deepEqual(f.setting_values, {
    lastfmMatchMode: "custom", lastfmScrobblePoint: "75", lyricsSweepGapSecs: "2", weeklyDigestSource: "inherit",
    dailyDigestSource: "listenbrainz", lyricsTranslationLanguage: "ja", networkProxy: "manual",
  });
  assert.equal(JSON.stringify(f).includes("/Users/x"), false);
  assert.equal(JSON.stringify(f).includes("7890"), false);
});

test("统计: 功能设置的取值按名单列全,改过的设置按台数计", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM activity; DELETE FROM ingest_quota;");
  await beat(randomUUID(), { settings_changed: ["lyricsAutoWriteback"], setting_values: { networkProxy: "off", lastfmMatchMode: "smart" } });
  await beat(randomUUID(), { settings_changed: ["lyricsAutoWriteback", "networkProxyServer"], setting_values: { networkProxy: "manual" } });
  const s = await stats();
  const group = (setting) => s.setting_values.settings.find((g) => g.setting === setting);
  assert.deepEqual(group("networkProxy").values, [["manual", 1], ["off", 1], ["auto", 0]]);
  assert.equal(group("lastfmMatchMode").n, 1);
  assert.equal(group("lyricsTranslationLanguage").values.length, 21);
  assert.deepEqual(s.breakdown.settings_changed.find(([k]) => k === "lyricsAutoWriteback"), ["lyricsAutoWriteback", 2]);
});

test("动作: 写入歌曲文件按次数收、按台数统计,陌生动作丢掉;统计页有中文名", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM activity; DELETE FROM ingest_quota;");
  const a = randomUUID(), b = randomUUID();
  await beat(a, {}, [{ day: dayBefore(1), actions: { lyrics_writeback: 3, share_card: 1, file_deleted: 9 } }]);
  await beat(b, {}, [{ day: dayBefore(1), actions: { lyrics_writeback: 1 } }]);
  assert.deepEqual(storedActions(a), { share_card: 1, lyrics_writeback: 3 });
  const s = await stats();
  assert.deepEqual(s.actions.find((x) => x.action === "lyrics_writeback"), { action: "lyrics_writeback", total: 4, installs: 2 });
  assert.equal(s.actions.some((x) => x.action === "file_deleted"), false);
  const page = await (await worker.fetch(new Request("http://local/"), env)).text();
  assert.ok(page.includes('lyrics_writeback: "写入歌曲文件"'));
});

test("统计: engineServiceEnabled 不进改过的设置排行,单列成歌词引擎服务开没开;D1 原样存", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM activity; DELETE FROM ingest_quota;");
  const on = randomUUID();
  await beat(on, { install_method: "direct", settings_changed: ["engineServiceEnabled", "showInDock"] });
  await beat(randomUUID(), { install_method: "homebrew", settings_changed: ["engineServiceEnabled"] });
  await beat(randomUUID(), { install_method: "direct", settings_changed: ["showInDock"] });
  await beat(randomUUID(), {});
  assert.deepEqual(storedFeatures(on).settings_changed, ["engineServiceEnabled", "showInDock"]);
  const s = await stats();
  assert.deepEqual(s.breakdown.settings_changed, [["showInDock", 2]]);
  assert.deepEqual(Object.fromEntries(s.breakdown.engine_service), { on: 2, off: 1, "(unknown)": 1 });
  const page = await (await worker.fetch(new Request("http://local/"), env)).text();
  assert.ok(page.includes('engine_service: "歌词引擎服务'));
});
