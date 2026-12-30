// 直接 import index.js,用 node:sqlite 当 D1,验卡顿概况入库与 /v1/stats 的口径。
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
const today = new Date().toISOString().slice(0, 10);
const yesterday = new Date(Date.now() - 86400e3).toISOString().slice(0, 10);
const hang = (extra = {}) => ({ duration: "5-10s", since_launch: "<1m", windows: [], thermal: "nominal", stack: [], ...extra });
let ipSeq = 0;
const beat = (installID, hangs, details) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `198.51.100.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day: today, env: { app_version: "9.9.9" }, features: {},
                         activity: [{ day: yesterday, hangs, hang_details: details }] }),
}), env);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const stored = (installID) => db.prepare(`SELECT seq, simulated FROM hang_events WHERE install_id = ? ORDER BY seq`).all(installID)
  .map((r) => r.simulated);

test("模拟的卡顿概况照存、统计不算;不计进次数的模拟概况也收得进来", async () => {
  const mixed = randomUUID(), onlySimulated = randomUUID(), notTrue = randomUUID();
  assert.equal((await beat(mixed, 1, [hang(), hang({ simulated: true, duration: "10-30s" })])).status, 200);
  assert.equal((await beat(onlySimulated, 0, [hang({ simulated: true })])).status, 200);
  assert.equal((await beat(notTrue, 1, [hang({ simulated: "yes" }), hang({ simulated: true })])).status, 200);
  assert.deepEqual(stored(mixed), [null, 1]);
  assert.deepEqual(stored(onlySimulated), [1]);
  assert.deepEqual(stored(notTrue), [null, 1]);
  const s = await stats();
  for (const view of [s.hangs, s.hangs_all]) {
    assert.equal(view.total, 2);
    assert.equal(view.detailed, 2);
    assert.deepEqual(view.context.duration, [["5-10s", 2]]);
  }
});

test("没带模拟标记的概况照旧不超过当天报的卡顿次数", async () => {
  const id = randomUUID();
  assert.equal((await beat(id, 1, [hang(), hang(), hang()])).status, 200);
  assert.deepEqual(stored(id), [null]);
});

test("设置页按名单收,名单外的记空;统计按页分,设置窗口没开、开着没报页的各一档", async () => {
  const id = randomUUID();
  const settings = { windows: ["settings"] };
  assert.equal((await beat(id, 3, [hang({ ...settings, settings_page: "account/lastfm/stats" }),
                                   hang({ ...settings, settings_page: "/Users/me/Music" }), hang(settings)])).status, 200);
  assert.deepEqual(db.prepare(`SELECT settings_page FROM hang_events WHERE install_id = ? ORDER BY seq`).all(id).map((r) => r.settings_page),
                   ["account/lastfm/stats", null, null]);
  const s = await stats();
  const page = Object.fromEntries(s.hangs.context.settings_page);
  assert.equal(page["account/lastfm/stats"], 1);
  assert.equal(page["(not reported)"], 2);
  assert.ok(page["(settings closed)"] > 0);
  assert.equal(Object.values(page).reduce((n, v) => n + v, 0), s.hangs.detailed);
  const hotspot = s.hangs.hotspots.find((h) => h.settings_page.some(([k]) => k === "account/lastfm/stats"));
  assert.ok(hotspot);
});

test("设置页布局次数按整数收、超出上限和不是整数的记空,统计分档;设置窗口没开、开着没报的各一档", async () => {
  const id = randomUUID();
  const settings = { windows: ["settings"], settings_page: "appearance/notch" };
  assert.equal((await beat(id, 4, [hang({ ...settings, settings_layouts: 1 }), hang({ ...settings, settings_layouts: 1000000 }),
                                   hang({ ...settings, settings_layouts: 1000001 }), hang({ ...settings, settings_layouts: "many" })])).status, 200);
  assert.deepEqual(db.prepare(`SELECT settings_layouts FROM hang_events WHERE install_id = ? ORDER BY seq`).all(id).map((r) => r.settings_layouts),
                   [1, 1000000, null, null]);
  const s = await stats();
  const layouts = Object.fromEntries(s.hangs.context.settings_layouts);
  assert.equal(layouts["1"], 1);
  assert.equal(layouts["1000+"], 1);
  assert.ok(layouts["(not reported)"] >= 2);
  assert.ok(layouts["(settings closed)"] > 0);
  assert.equal(Object.values(layouts).reduce((n, v) => n + v, 0), s.hangs.detailed);
  assert.ok(s.hangs.hotspots.some((h) => h.settings_layouts.some(([k]) => k === "1000+")));
});

test("主线程运行状态按名单收,优先级、看门狗晚醒按整数和范围收,不合格和旧版 App 不带的记空;统计分档", async () => {
  const id = randomUUID();
  assert.equal((await beat(id, 4, [
    hang({ main_thread_state: "waiting", main_thread_priority: 31, watchdog_late_ms: 120 }),
    hang({ main_thread_state: "running", main_thread_priority: 127, watchdog_late_ms: 3600000 }),
    hang({ main_thread_state: "/Users/me", main_thread_priority: 128, watchdog_late_ms: -1 }),
    hang({}),
  ])).status, 200);
  const rows = db.prepare(`SELECT main_thread_state, main_thread_priority, watchdog_late_ms FROM hang_events WHERE install_id = ? ORDER BY seq`).all(id);
  assert.deepEqual(rows.map((r) => [r.main_thread_state, r.main_thread_priority, r.watchdog_late_ms]),
                   [["waiting", 31, 120], ["running", 127, 3600000], [null, null, null], [null, null, null]]);
  const s = await stats();
  const { main_thread_state: state, main_thread_priority: priority, watchdog_late: late } = s.hangs.context;
  assert.equal(Object.fromEntries(state).waiting, 1);
  assert.equal(Object.fromEntries(state).running, 1);
  assert.equal(Object.fromEntries(priority)["31-47"], 1);
  assert.equal(Object.fromEntries(priority)["48+"], 1);
  assert.equal(Object.fromEntries(late)["<1s"], 1);
  assert.equal(Object.fromEntries(late)["5s+"], 1);
  for (const list of [state, priority, late]) assert.equal(list.reduce((n, [, v]) => n + v, 0), s.hangs.detailed);
  assert.ok(s.hangs.hotspots.some((h) => h.main_thread_state.some(([k]) => k === "waiting")));
});

test("卡在哪的表次数相同按最近一次排,截掉的类数随表返回", async () => {
  for (let i = 0; i < 55; i++) {
    assert.equal((await beat(randomUUID(), 1, [hang({ stack: [{ image: "lyrimuse", offset: 900000 + i }] })])).status, 200);
  }
  await new Promise((r) => setTimeout(r, 5));
  assert.equal((await beat(randomUUID(), 1, [hang({ stack: [{ image: "lyrimuse", offset: 999999 }] })])).status, 200);
  const groups = db.prepare(`SELECT COUNT(DISTINCT signature) AS n FROM hang_events WHERE simulated IS NOT 1`).all()[0].n;
  const s = await stats();
  assert.equal(s.hangs_all.hotspots.length, 50);
  assert.equal(s.hangs_all.hotspots_omitted, groups - 50);
  assert.ok(s.hangs_all.hotspots.some((h) => h.signature === "lyrimuse+999999"), "最新冒出来的 1 次类排得进表");
  const ones = s.hangs_all.hotspots.filter((h) => h.n === 1).map((h) => h.last_at);
  assert.deepEqual(ones, [...ones].sort((a, b) => b - a));
  // hangs_all 另带全量清单:每类一条,只有签名、次数、版本范围;前 50 条跟表同序同值,被截掉的也在
  const cat = s.hangs_all.catalog;
  assert.equal(cat.length, groups);
  assert.equal(new Set(cat.map((c) => c.signature)).size, groups);
  for (const c of cat) assert.deepEqual(Object.keys(c).sort(), ["max_version", "min_version", "n", "signature"]);
  assert.deepEqual(cat.slice(0, 50), s.hangs_all.hotspots.map(({ signature, n, min_version, max_version }) => ({ signature, n, min_version, max_version })));
  assert.equal(cat.reduce((n, c) => n + c.n, 0), s.hangs_all.detailed);
  assert.equal(s.hangs.catalog, undefined, "默认口径不带清单");
});

test("卡顿概况收主程序 UUID 和记卡顿时的版本:按类列出 UUID 各几次,旧版 App 不带时 UUID 记空、版本退回心跳的", async () => {
  const OFFICIAL = "028DD9AD-3CB8-39B3-A9E1-ECDF809B6916", forked = "11111111-2222-3333-4444-555555555555";
  const at = { stack: [{ image: "lyrimuse", offset: 777001 }] };
  const id = randomUUID(), legacy = randomUUID(), simulated = randomUUID();
  assert.equal((await beat(id, 3, [hang({ ...at, binary_uuid: OFFICIAL.toLowerCase(), app_version: "1.13.0" }),
                                   hang({ ...at, binary_uuid: forked, app_version: "1.15.0" }),
                                   hang({ ...at, binary_uuid: "not-a-uuid" })])).status, 200);
  assert.equal((await beat(legacy, 1, [hang(at)])).status, 200);
  assert.equal((await beat(simulated, 0, [hang({ ...at, binary_uuid: forked, simulated: true })])).status, 200);
  const rows = db.prepare(`SELECT install_id, binary_uuid, app_version FROM hang_events WHERE install_id IN (?, ?) ORDER BY install_id = ?, seq`)
    .all(id, legacy, legacy).map((r) => [r.binary_uuid, r.app_version]);
  assert.deepEqual(rows, [[OFFICIAL, "1.13.0"], [forked, "1.15.0"], [null, "9.9.9"], [null, "9.9.9"]]);
  const s = await stats();
  for (const view of [s.hangs, s.hangs_all]) {
    const spot = view.hotspots.find((h) => h.signature === "lyrimuse+777001");
    assert.ok(spot);
    assert.equal(spot.n, 4, "模拟的那条不算");
    assert.deepEqual(spot.binary_uuids, [[OFFICIAL, 1], [forked, 1]]);
    assert.equal(spot.no_uuid, 2);
    assert.equal(spot.min_version, "1.13.0");
    assert.equal(spot.max_version, "9.9.9");
  }
  const old = s.hangs.hotspots.find((h) => h.signature === "(no stack)");
  assert.ok(old && Array.isArray(old.binary_uuids) && old.no_uuid === old.n, "旧版 App 的卡顿类:UUID 表为空,全部算没带");
});

const beatOn = (installID, day, app, activity = []) => worker.fetch(new Request("http://local/v1/heartbeat", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `198.51.100.${++ipSeq}` },
  body: JSON.stringify({ v: 1, install_id: installID, day, env: app, features: {}, activity }),
}), env);

test("有卡顿的机器日:分母是后来又来过心跳的机器日,次数每台每天封顶,按版本、芯片分,旧版不分节流的单独计", async () => {
  const arm = { app_version: "8.0.0", arch: "arm64" }, intel = { app_version: "8.0.0", arch: "x86_64" }, old = { app_version: "7.0.0", arch: "arm64" };
  const busy = randomUUID(), quiet = randomUUID(), gone = randomUUID(), legacy = randomUUID();
  for (const [id, e] of [[busy, arm], [quiet, intel], [gone, arm], [legacy, old]]) assert.equal((await beatOn(id, yesterday, e)).status, 200);
  assert.equal((await beatOn(busy, today, arm, [{ day: yesterday, hangs: 9, throttled_hangs: 4 }])).status, 200);
  assert.equal((await beatOn(quiet, today, intel)).status, 200);
  assert.equal((await beatOn(legacy, today, old, [{ day: yesterday, hangs: 2 }])).status, 200);
  const s = await stats();
  const v8 = s.hang_days.by_version.find((r) => r.version === "8.0.0");
  const v7 = s.hang_days.by_version.find((r) => r.version === "7.0.0");
  assert.equal(s.hang_days.cap, 3);
  assert.deepEqual({ days: v8.days, reported: v8.reported, unsplit: v8.unsplit, hang_days: v8.hang_days, throttled_days: v8.throttled_days,
                     any_days: v8.any_days, hangs: v8.hangs, throttled: v8.throttled, hangs_all: v8.hangs_all, machines: v8.machines,
                     hang_machines: v8.hang_machines, throttled_machines: v8.throttled_machines, any_machines: v8.any_machines },
                   { days: 2, reported: 1, unsplit: 0, hang_days: 1, throttled_days: 1, any_days: 1, hangs: 3, throttled: 3, hangs_all: 3,
                     machines: 2, hang_machines: 1, throttled_machines: 1, any_machines: 1 });
  assert.deepEqual(v8.arch.map((r) => [r.arch, r.days, r.hang_days]), [["arm64", 1, 1], ["x86_64", 1, 0]]);
  assert.deepEqual([v7.days, v7.unsplit, v7.hang_days, v7.throttled_days, v7.hangs], [1, 1, 1, 0, 2]);
  assert.ok(s.hang_days.by_version.indexOf(v8) < s.hang_days.by_version.indexOf(v7));
  const intelRow = s.hang_days.by_arch.find((r) => r.arch === "x86_64");
  assert.ok(intelRow.days >= 1 && intelRow.hang_days === 0);
});

test("没恢复的卡顿收别的线程的栈:名字按名单收、条数和帧数截断;恢复了的不收;统计热点带最近一条", async () => {
  const id = randomUUID();
  const frame = (offset) => ({ image: "lyrimuse", offset });
  const lockStack = [{ image: "AppKit", symbol: "-[NSViewHierarchyLock lockForReading]" }, ...[1, 2, 3, 4, 5, 6, 7].map(frame)];
  const threads = [
    { name: "com.apple.NSEventThread", share: 100, stack: lockStack },
    { name: "/Users/me/secret", share: 150, stack: [frame(9)] },
    { name: "me.yudaotor.lyrimuse.automation-permission", share: 40, stack: [] },
    { name: "a", share: 1, stack: [frame(10)] },
    { name: "b", share: 2, stack: [frame(11)] },
    { name: "c", share: 3, stack: [frame(12)] },
  ];
  const stuck = { duration: "unrecovered", stack: [{ image: "AppKit", symbol: "-[NSViewHierarchyLock _lockForWriting:]" }] };
  assert.equal((await beat(id, 2, [hang({ ...stuck, other_threads: threads }), hang({ other_threads: threads })])).status, 200);
  const rows = db.prepare(`SELECT duration, other_threads FROM hang_events WHERE install_id = ? ORDER BY seq`).all(id);
  assert.equal(rows[1].other_threads, null);
  const kept = JSON.parse(rows[0].other_threads);
  assert.deepEqual(kept.map((t) => [t.name, t.share, t.stack.length]),
                   [["com.apple.NSEventThread", 100, 6], [null, null, 1], ["a", 1, 1]]);
  assert.equal(kept[0].stack[0].symbol, "-[NSViewHierarchyLock lockForReading]");
  const plain = randomUUID();
  assert.equal((await beat(plain, 1, [hang({ ...stuck, other_threads: "nope" })])).status, 200);
  assert.equal(db.prepare(`SELECT other_threads FROM hang_events WHERE install_id = ?`).get(plain).other_threads, null);
  const s = await stats();
  const hotspot = s.hangs.hotspots.find((h) => h.stack.some((f) => f.symbol === "-[NSViewHierarchyLock _lockForWriting:]"));
  assert.equal(hotspot.n, 2);
  assert.deepEqual(hotspot.other_threads.map((t) => t.name), ["com.apple.NSEventThread", null, "a"]);
});

test("解锁后多久按分档收,熄屏只认 true;旧版 App 不带记空,统计各算一份", async () => {
  const id = randomUUID();
  const stack = [{ image: "QuartzCore", offset: 77 }];
  assert.equal((await beat(id, 3, [hang({ stack, since_unlock: "<1m", display_asleep: true }),
                                   hang({ stack, since_unlock: "soon", display_asleep: 1 }), hang({ stack })])).status, 200);
  const rows = db.prepare(`SELECT since_unlock, display_asleep FROM hang_events WHERE install_id = ? ORDER BY seq`).all(id);
  assert.deepEqual(rows.map((r) => [r.since_unlock, r.display_asleep]), [["<1m", 1], [null, null], [null, null]]);
  const { hangs } = await stats();
  assert.equal(hangs.context.display_asleep, 1);
  const hotspot = hangs.hotspots.find((h) => h.signature.includes("QuartzCore"));
  assert.deepEqual([hotspot.display_asleep, Object.fromEntries(hotspot.since_unlock)], [1, { "(not reported)": 2, "<1m": 1 }]);
});
