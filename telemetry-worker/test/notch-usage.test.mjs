// 灵动岛的宽度、字号分档(setting_values)和展开次数(activity.actions),见 14 章决策 406。
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import worker from "../src/index.js";
import { SETTING_BASES, unpackSettingValues } from "../src/setting-base.js";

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
const dayBefore = (n) => new Date(Date.now() - n * 86400e3).toISOString().slice(0, 10);
let ipSeq = 0;
const beat = async (setting_values, actions) => {
  const id = randomUUID();
  const res = await worker.fetch(new Request("http://local/v1/heartbeat", {
    method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `203.0.113.${++ipSeq}` },
    body: JSON.stringify({ v: 1, install_id: id, day: dayBefore(0), env: { app_version: "9.9.9" }, features: { setting_values },
                           activity: actions ? [{ day: dayBefore(1), actions }] : [] }),
  }), env);
  assert.equal(res.status, 200);
  return {
    features: JSON.parse(db.prepare(`SELECT features FROM heartbeats WHERE install_id = ?`).get(id).features),
    actions: JSON.parse(db.prepare(`SELECT actions FROM activity WHERE install_id = ?`).get(id)?.actions ?? "null"),
  };
};
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();

const WIDTHS = ["notchContentWidth", "notchExpandedContentWidth", "notchFontSize"];
const release = SETTING_BASES[2]; // 1.16.0 报的那一份,没有宽度和字号
const current = SETTING_BASES[3];

test("宽度字号:全默认的不占地方,改过的只存那一档;1.16.0 没报的不当成默认值", async () => {
  const untouched = await beat(current);
  assert.deepEqual([untouched.features.setting_values, untouched.features.setting_base], [{}, 3]);
  const preset = await beat({ ...current, notchContentWidth: "200", notchExpandedContentWidth: "582", notchFontSize: "14-15" });
  assert.deepEqual([preset.features.setting_values, preset.features.setting_base],
                   [{ notchContentWidth: "200", notchExpandedContentWidth: "582", notchFontSize: "14-15" }, 3]);
  const old = await beat(release);
  assert.deepEqual([old.features.setting_values, old.features.setting_base], [{}, 2]);
  assert.deepEqual(WIDTHS.filter((k) => k in unpackSettingValues(old.features)), []);
  // 改过几项的 1.16.0 照样认回 2 号底表。
  const oldChanged = await beat({ ...release, notchLeftEar: "title", notchRightEar: "lyrics" });
  assert.deepEqual([oldChanged.features.setting_values, oldChanged.features.setting_base], [{ notchLeftEar: "title", notchRightEar: "lyrics" }, 2]);
});

test("宽度字号:只收档位,确切数值和名单外的写法丢掉", async () => {
  const { features } = await beat({ notchContentWidth: "263", notchExpandedContentWidth: 582, notchFontSize: "13" });
  assert.deepEqual(features.setting_values, { notchFontSize: "13" });
});

test("展开次数:两项各自按次数收,旧版不带的不受影响", async () => {
  assert.deepEqual((await beat(current, { notch_expanded: 12, notch_expanded_touch: 3, notch_button: 5 })).actions,
                   { notch_expanded: 12, notch_expanded_touch: 3 });
  assert.deepEqual((await beat(release, { lyrics_window: 2 })).actions, { lyrics_window: 2 });
});

test("统计:没报的旧版不进这几项的台数,出厂值、预设的 582、自己拖的分得开", async () => {
  db.exec("DELETE FROM heartbeats; DELETE FROM installs; DELETE FROM activity; DELETE FROM ingest_quota;");
  await beat(current, { notch_expanded: 4 });
  await beat({ ...current, notchExpandedContentWidth: "582" }, { notch_expanded: 7, notch_expanded_touch: 2 });
  await beat({ ...current, notchExpandedContentWidth: "483-581", notchFontSize: "11-12" });
  await beat(release, { lyrics_window: 1 });
  await beat(undefined);
  const s = await stats();
  assert.equal(s.setting_values.reports, 4);
  const group = (setting) => s.setting_values.settings.find((g) => g.setting === setting);
  assert.deepEqual(WIDTHS.map((k) => group(k).n), [3, 3, 3]);
  assert.deepEqual(group("notchExpandedContentWidth").values.filter(([, n]) => n).sort(), [["482", 1], ["483-581", 1], ["582", 1]]);
  assert.deepEqual(group("notchFontSize").values.filter(([, n]) => n), [["13", 2], ["11-12", 1]]);
  assert.equal(group("notchLeftEar").n, 4);
  const action = (name) => s.actions.find((a) => a.action === name);
  assert.deepEqual([action("notch_expanded"), action("notch_expanded_touch")],
                   [{ action: "notch_expanded", total: 11, installs: 2 }, { action: "notch_expanded_touch", total: 2, installs: 1 }]);
  const page = await (await worker.fetch(new Request("http://local/"), env)).text();
  assert.ok(page.includes('notch_expanded: "展开灵动岛"'));
});
