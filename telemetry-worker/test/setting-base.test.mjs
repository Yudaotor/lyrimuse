// 多选一设置取值的精简存法(src/setting-base.js):每行都能还原成 App 报的那份,新旧格式混着统计跟全按旧格式算出来的一样;底表只加不改。
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash, randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import worker from "../src/index.js";
import { SETTING_BASES, packSettingValues, unpackSettingValues } from "../src/setting-base.js";

const db = new DatabaseSync(":memory:");
db.exec(readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
const stmt = (sql, args = []) => ({
  bind: (...b) => stmt(sql, b),
  all: async () => ({ results: db.prepare(sql).all(...args).map((r) => ({ ...r })), success: true, meta: {} }),
  first: async () => { const r = db.prepare(sql).all(...args)[0]; return r ? { ...r } : null; },
  run: async () => { db.prepare(sql).run(...args); return { success: true, meta: {} }; },
  exec: () => ({ results: db.prepare(sql).all(...args).map((r) => ({ ...r })) }),
});
const DB = { prepare: (sql) => stmt(sql), batch: async (list) => list.map((s) => s.exec()) };
const env = { DB, ADMIN_TOKEN: "local-test-token", INGEST_LIMITER: { limit: async () => ({ success: true }) } };
const today = new Date().toISOString().slice(0, 10);
let ipSeq = 0;
const beat = async (setting_values, id = randomUUID()) => {
  const res = await worker.fetch(new Request("http://local/v1/heartbeat", {
    method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
    body: JSON.stringify({ v: 1, install_id: id, day: today, env: { app_version: "9.9.9" }, features: { setting_values }, activity: [] }),
  }), env);
  assert.equal(res.status, 200);
  return JSON.parse(db.prepare(`SELECT features FROM heartbeats WHERE install_id = ?`).get(id).features);
};
const stats = async () => (await (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json()).setting_values;
const ids = Object.keys(SETTING_BASES).map(Number);
const latest = SETTING_BASES[ids.at(-1)];
const without = (o, ...keys) => Object.fromEntries(Object.entries(o).filter(([k]) => !keys.includes(k)));

// 每份底表(设置名排序后的 JSON)的 sha256 前 16 位。已经在这里的不许改:库里的行按号查底表,改了旧行就读错。
const DIGESTS = {
  1: "198eea729551c9b8",
  2: "c9717474b0b1c3b5",
  3: "81a233bf5f95087e",
};

test("底表:编号连续,登记过的一个字不改,新加的要登记摘要", () => {
  assert.deepEqual(ids, ids.map((_, i) => i + 1));
  const digest = (base) => createHash("sha256").update(JSON.stringify(Object.entries(base).sort(([a], [b]) => (a < b ? -1 : 1)))).digest("hex").slice(0, 16);
  assert.deepEqual(Object.fromEntries(ids.map((id) => [id, digest(SETTING_BASES[id])])), DIGESTS);
});

test("底表:最新一号列全名单里的设置,默认值都在各自的取值名单里", async () => {
  const { settings } = await stats();
  assert.deepEqual(Object.keys(latest).sort(), settings.map((g) => g.setting).sort(), "SETTING_CHOICES 加了设置,SETTING_BASES 要加一号");
  for (const g of settings) assert.ok(g.values.some(([v]) => v === latest[g.setting]), g.setting);
});

test("入库:全默认的只剩底表号;改过的、那一版没有的各存一项,都能还原", async () => {
  assert.deepEqual(packSettingValues(latest), { setting_values: {}, setting_base: ids.at(-1) });
  const changed = { ...latest, menuBarIconStyle: "vinyl", networkProxy: "off" };
  const f = await beat(changed);
  assert.deepEqual([f.setting_values, f.setting_base], [{ menuBarIconStyle: "vinyl", networkProxy: "off" }, ids.at(-1)]);
  assert.deepEqual(unpackSettingValues(f), changed);
  // 1.15.1 的 App 没有后加的三项:用 1 号底表,不当成默认值。
  const old = await beat(SETTING_BASES[1]);
  assert.deepEqual([old.setting_values, old.setting_base], [{}, 1]);
  assert.equal("listenBrainzWriteMode" in unpackSettingValues(old), false);
  // 更早的一版还少一项:存成 null,还原时去掉。
  const older = without(SETTING_BASES[1], "notchLyricsColor");
  const o = await beat(older);
  assert.deepEqual([o.setting_values, o.setting_base], [{ notchLyricsColor: null }, 1]);
  assert.deepEqual(unpackSettingValues(o), older);
});

test("入库:没报的不带底表号;只有几项的整份照存", async () => {
  const none = await beat(undefined);
  assert.deepEqual(["setting_values" in none, "setting_base" in none, unpackSettingValues(none)], [false, false, null]);
  const few = await beat({ networkProxy: "auto" });
  assert.deepEqual([few.setting_values, "setting_base" in few], [{ networkProxy: "auto" }, false]);
});

test("统计:新旧两种存法混在一起,跟全按整份存算出来的一样", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM ingest_quota;");
  const reports = [latest, latest, SETTING_BASES[1], without(SETTING_BASES[1], "notchLyricsColor", "perWordReadingPosition"),
    { ...latest, menuBarIconShowsArtwork: "true" }, { ...latest, menuBarIconShowsArtwork: "true", menuBarIconStyle: "vinyl" },
    { ...SETTING_BASES[1], menuBarIconStyle: "vinyl", lyricsSweepGapSecs: "10" }, { networkProxy: "off" }, {}, undefined];
  for (const r of reports) await beat(r);
  const slim = await stats();
  const rewrite = (pick) => {
    for (const r of db.prepare("SELECT install_id, features FROM heartbeats ORDER BY install_id").all().filter(pick)) {
      const { setting_base, ...f } = JSON.parse(r.features);
      if (setting_base) f.setting_values = unpackSettingValues({ ...f, setting_base });
      db.prepare("UPDATE heartbeats SET features = ? WHERE install_id = ?").run(JSON.stringify(f), r.install_id);
    }
  };
  rewrite((_, i) => i % 2 === 0);
  assert.deepEqual(await stats(), slim, "一半旧格式");
  rewrite(() => true);
  assert.deepEqual(await stats(), slim, "全是旧格式");
  assert.equal(slim.reports, 9);
  const group = (setting) => slim.settings.find((g) => g.setting === setting);
  const count = (setting, value) => group(setting).values.find(([v]) => v === value)[1];
  assert.deepEqual([group("listenBrainzWriteMode").n, count("listenBrainzWriteMode", "smart")], [4, 4], "那一版没有的设置不算成默认值");
  assert.equal(group("notchLyricsColor").n, 6);
  assert.deepEqual([count("menuBarIconStyle", "artwork"), count("menuBarIconStyle", "vinyl"), count("menuBarIconStyle", "classic")], [2, 1, 4]);
  assert.deepEqual([count("networkProxy", "off"), count("networkProxy", "auto")], [1, 7]);
});
