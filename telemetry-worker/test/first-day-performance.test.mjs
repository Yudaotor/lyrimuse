// 直接 import index.js,用 node:sqlite 当 D1,验装机当天小结(/v1/first-day)和每天性能分档的入库与 /v1/stats 的口径。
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
const summary = (installID, extra = {}) => ({
  v: 1, install_id: installID, day: today, app_version: "1.16.0", trigger: "30m", onboarding_step: "background",
  onboarding_completed: false, player_detected: true, played: false, lyrics_shown: false, lyrics_window: false,
  permissions: { automation: "denied", "full-disk": "skipped" }, ...extra,
});
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=30", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();
const row = (id) => { const r = db.prepare(`SELECT * FROM first_day WHERE install_id = ?`).get(id); return r ? { ...r } : null; };

test("首日小结:按名单收,同一个安装 ID 只收第一份", async () => {
  const id = randomUUID();
  assert.equal((await post("/v1/first-day", summary(id))).status, 200);
  assert.equal((await post("/v1/first-day", summary(id, { trigger: "quit", played: true }))).status, 200);
  const r = row(id);
  assert.equal(r.trigger, "30m");
  assert.equal(r.played, 0);
  assert.equal(r.player_detected, 1);
  assert.equal(r.onboarding_step, "background");
  assert.deepEqual([r.automation, r.full_disk, r.accessibility], ["denied", "skipped", null]);
  assert.equal(db.prepare(`SELECT COUNT(*) AS n FROM installs WHERE install_id = ?`).get(id).n, 0, "不碰 installs 表");
});

test("首日小结:名单外的值存空,格式不对回 400", async () => {
  const id = randomUUID();
  assert.equal((await post("/v1/first-day", summary(id, { onboarding_step: "secret", played: "yes",
    permissions: { automation: "maybe", accessibility: "granted" } }))).status, 200);
  const r = row(id);
  assert.deepEqual([r.onboarding_step, r.played, r.automation, r.accessibility], [null, null, null, "granted"]);
  assert.equal((await post("/v1/first-day", summary(randomUUID(), { trigger: "boot" }))).status, 400);
  assert.equal((await post("/v1/first-day", summary("not-a-uuid"))).status, 400);
  assert.equal((await post("/v1/first-day", summary(randomUUID(), { day: dayAgo(40) }))).status, 400);
  assert.equal((await post("/v1/first-day", summary(randomUUID(), { day: "2026-02-30" }))).status, 400);
  assert.equal((await post("/v1/first-day", summary(randomUUID(), { v: 2 }))).status, 400);
  assert.equal((await post("/v1/first-day", summary(randomUUID(), { day: dayAgo(20), trigger: "later" }))).status, 200,
               "发不出去留到后来再发的照收");
});

test("首日小结:/v1/stats 按后来有没有再来分组", async () => {
  db.exec("DELETE FROM first_day");
  const back = randomUUID(), gone = randomUUID(), fresh = randomUUID();
  await post("/v1/first-day", summary(back, { day: dayAgo(5), onboarding_step: "done", onboarding_completed: true, played: true,
                                               lyrics_shown: true, permissions: { automation: "granted" } }));
  await beat(back, dayAgo(5));
  await beat(back, dayAgo(1));
  await post("/v1/first-day", summary(gone, { day: dayAgo(4), trigger: "quit" }));
  await beat(gone, dayAgo(4));
  await post("/v1/first-day", summary(fresh, { onboarding_step: undefined, player_detected: false }));
  const f = (await stats()).first_day;
  assert.deepEqual([f.all.n, f.returned.n, f.one_day.n, f.recent.n], [3, 1, 1, 1]);
  const step = (g, s) => g.step.find(([k]) => k === s)[1];
  assert.equal(step(f.returned, "done"), 1);
  assert.equal(step(f.one_day, "background"), 1);
  assert.equal(step(f.recent, "(none)"), 1);
  assert.deepEqual(f.all.step.map(([k]) => k), ["welcome", "players", "browser", "background", "display", "notch-style", "done", "(none)"]);
  const flag = (g, k) => g.flags.find(([x]) => x === k)[1];
  assert.deepEqual([flag(f.all, "player_detected"), flag(f.all, "played"), flag(f.all, "onboarding_completed")], [2, 1, 1]);
  assert.deepEqual(f.all.permissions.automation, [["granted", 1], ["denied", 2], ["asked", 0], ["skipped", 0]]);
  assert.deepEqual(f.all.permissions["full-disk"], [["granted", 0], ["denied", 0], ["asked", 0], ["skipped", 2]]);
  assert.deepEqual(f.one_day.trigger, [["30m", 0], ["quit", 1], ["later", 0]]);
});

test("首日小结:放了几首、几首没找到歌词按分档收,权限收「问过没结论」;旧版不报的照收、不进这两项", async () => {
  db.exec("DELETE FROM first_day");
  const add = async (extra) => { const id = randomUUID(); assert.equal((await post("/v1/first-day", summary(id, extra))).status, 200); return row(id); };
  const full = await add({ songs_played: "5-9", songs_not_found: "2-4", permissions: { automation: "asked", accessibility: "asked" } });
  assert.deepEqual([full.songs_played, full.songs_not_found, full.automation, full.accessibility], ["5-9", "2-4", "asked", "asked"]);
  await add({ songs_played: "1", songs_not_found: "0" });
  await add({ songs_played: "0", songs_not_found: "0" });
  const old = await add({});
  assert.deepEqual([old.songs_played, old.songs_not_found, old.automation], [null, null, "denied"]);
  const bad = await add({ songs_played: 7, songs_not_found: "2-3" });
  assert.deepEqual([bad.songs_played, bad.songs_not_found], [null, null], "名单外的存空");
  const f = (await stats()).first_day.all;
  assert.equal(f.n, 5);
  assert.deepEqual(f.songs_played, [["0", 1], ["1", 1], ["2-4", 0], ["5-9", 1], ["10-29", 0], ["30+", 0]]);
  assert.deepEqual(f.songs_not_found, [["0", 1], ["1", 0], ["2-4", 1], ["5-9", 0], ["10-29", 0], ["30+", 0]], "一首没放的不算进「没找到 0 首」");
  assert.deepEqual(f.permissions.automation, [["granted", 0], ["denied", 4], ["asked", 1], ["skipped", 0]]);
});

test("性能分档:新字段可选,旧格式心跳照收;按名单存", async () => {
  const id = randomUUID(), old = randomUUID();
  const res = await beat(id, today, [{ day: yesterday, hangs: 1, performance: { app_memory: "200-400", app_cpu: "30-60", engine_memory: "<100",
                                                                                 engine_cpu: "lots", extra: "x" },
                                       hang_details: [{ duration: "5-10s", since_launch: "<1m", windows: [], thermal: "nominal", stack: [],
                                                        app_memory: "400-800" }] }]);
  assert.equal(res.status, 200);
  assert.equal((await beat(old, today, [{ day: yesterday, hangs: 1, hang_details: [{ duration: "5-10s", since_launch: "<1m", windows: [],
                                                                                      thermal: "nominal", stack: [] }] }])).status, 200);
  const perf = (who) => db.prepare(`SELECT performance FROM activity WHERE install_id = ?`).get(who).performance;
  assert.deepEqual(JSON.parse(perf(id)), { app_memory: "200-400", app_cpu: "30-60", engine_memory: "<100" });
  assert.equal(perf(old), null);
  const mem = (who) => db.prepare(`SELECT app_memory FROM hang_events WHERE install_id = ?`).get(who).app_memory;
  assert.equal(mem(id), "400-800");
  assert.equal(mem(old), null);
  const none = randomUUID();
  await beat(none, today, [{ day: yesterday, hangs: 0, performance: { app_memory: "huge" } }]);
  assert.equal(perf(none), null, "一项都不在名单里存空");
  const median = randomUUID();
  await beat(median, today, [{ day: yesterday, hangs: 0, performance: { app_memory: "200-400", app_memory_median: "100-200",
                                                                       engine_memory_median: "<100", app_cpu_median: "30-60" } }]);
  assert.deepEqual(JSON.parse(perf(median)), { app_memory: "200-400", app_memory_median: "100-200", engine_memory_median: "<100" },
                   "平时常驻的两项按内存分档收,名单外的键丢掉");
  const windows = randomUUID();
  await beat(windows, today, [{ day: yesterday, hangs: 0, performance: { app_cpu: "30-60", lyrics_window_time: "1-3h", settings_window_time: "none" } }]);
  assert.deepEqual(JSON.parse(perf(windows)), { app_cpu: "30-60", lyrics_window_time: "1-3h", settings_window_time: "none" }, "窗口可见时长:没开过也存");
  const raw = randomUUID();
  await beat(raw, today, [{ day: yesterday, hangs: 0, performance: { app_cpu: "30-60", lyrics_window_time: 5400, settings_window_time: "2h" } }]);
  assert.deepEqual(JSON.parse(perf(raw)), { app_cpu: "30-60" }, "窗口可见时长:不是名单里的档位丢掉");
});

test("性能分档:窗口可见时长 × App CPU 的机器日数,整体和按芯片", async () => {
  db.exec("DELETE FROM activity; DELETE FROM heartbeats; DELETE FROM hang_events");
  const add = async (arch, performance) => {
    const id = randomUUID();
    await beat(id, yesterday, [], "1.16.0", arch);
    await beat(id, today, [{ day: yesterday, hangs: 0, performance }], "1.16.0", arch);
  };
  await add("arm64", { app_cpu: "480-960", lyrics_window_time: "6h+", settings_window_time: "none" });
  await add("arm64", { app_cpu: "480-960", lyrics_window_time: "6h+", settings_window_time: "<10m" });
  await add("x86_64", { app_cpu: "<30", lyrics_window_time: "none", settings_window_time: "none" });
  await add("arm64", { lyrics_window_time: "1-3h", settings_window_time: "none" });
  await add("arm64", { app_cpu: "960+" });
  const p = (await stats()).performance;
  const cells = (rows) => rows.flatMap(([b, counts]) => counts.map((n, i) => [b, p.app_cpu[i][0], n])).filter(([, , n]) => n);
  assert.deepEqual(p.cpu_by_window.lyrics_window_time.map(([b, counts]) => [b, counts.length]),
                   ["none", "<10m", "10m-1h", "1-3h", "3-6h", "6h+"].map((b) => [b, 7]), "六档时长 × 七档 CPU,0 也列");
  assert.deepEqual(cells(p.cpu_by_window.lyrics_window_time), [["none", "<30", 1], ["6h+", "480-960", 2]], "两项都报了的机器日才计");
  assert.deepEqual(cells(p.cpu_by_window.settings_window_time), [["none", "<30", 1], ["none", "480-960", 1], ["<10m", "480-960", 1]]);
  const arch = (name) => p.by_arch.find((v) => v.arch === name).cpu_by_window;
  assert.deepEqual(cells(arch("arm64").lyrics_window_time), [["6h+", "480-960", 2]]);
  assert.deepEqual(cells(arch("x86_64").lyrics_window_time), [["none", "<30", 1]]);
  assert.deepEqual(p.lyrics_window_time, [["none", 1], ["<10m", 0], ["10m-1h", 0], ["1-3h", 1], ["3-6h", 0], ["6h+", 2]], "单独的分布照样列");
  assert.equal("cpu_by_window" in p.by_version[0], false, "按版本不拆交叉表");
});

test("性能分档:/v1/stats 按机器日数各档,整体、按版本、按芯片", async () => {
  db.exec("DELETE FROM activity; DELETE FROM heartbeats; DELETE FROM hang_events");
  const a = randomUUID(), b = randomUUID(), c = randomUUID();
  await beat(a, yesterday, [], "1.16.0", "arm64");
  await beat(a, today, [{ day: yesterday, hangs: 0, performance: { app_memory: "200-400", app_cpu: "30-60", app_memory_median: "100-200" } }],
             "1.16.0", "arm64");
  await beat(b, yesterday, [], "1.16.0", "x86_64");
  await beat(b, today, [{ day: yesterday, hangs: 1, performance: { app_memory: "800+", engine_cpu: "960+" },
                          hang_details: [{ duration: "5-10s", since_launch: "<1m", windows: [], thermal: "nominal", stack: [], app_memory: "800+" }] }],
             "1.16.0", "x86_64");
  await beat(c, yesterday, [], "1.15.0", "arm64");
  await beat(c, today, [{ day: yesterday, hangs: 0 }], "1.15.0", "arm64");
  const s = await stats();
  const p = s.performance;
  assert.equal(p.days, 2, "旧版 App 没报的机器日不算");
  assert.deepEqual(p.app_memory, [["<100", 0], ["100-200", 0], ["200-400", 1], ["400-800", 0], ["800+", 1]]);
  assert.deepEqual(p.app_cpu.find(([k]) => k === "30-60"), ["30-60", 1]);
  assert.deepEqual(p.app_memory_median, [["<100", 0], ["100-200", 1], ["200-400", 0], ["400-800", 0], ["800+", 0]], "平时常驻按同一套分档列");
  assert.deepEqual(p.engine_cpu.find(([k]) => k === "960+"), ["960+", 1]);
  assert.deepEqual(p.by_version.map((v) => [v.version, v.days]), [["1.16.0", 2]]);
  assert.deepEqual(p.by_arch.map((v) => [v.arch, v.days]).sort(), [["arm64", 1], ["x86_64", 1]]);
  assert.deepEqual(s.hangs.context.app_memory, [["800+", 1]]);
  assert.deepEqual(s.hangs.hotspots[0].app_memory, [["800+", 1]]);
});

test("性能分档按版本归:活动不带版本,升级当天不算到旧版头上,各版之和等于总数", async () => {
  const day = (n) => new Date(Date.now() - n * 86400e3).toISOString().slice(0, 10);
  const perf = (n, app_memory) => ({ day: day(n), hangs: 0, performance: { app_memory } });
  const byVersion = async (days = 30) => {
    const p = (await stats(days)).performance;
    assert.equal(p.by_version.reduce((n, v) => n + v.days, 0), p.days, "各版之和等于总数");
    return p.by_version.map((v) => [v.version, v.days, v.app_memory.filter(([, n]) => n).map(([k]) => k).join()]);
  };
  const run = async (steps) => {
    db.exec("DELETE FROM activity; DELETE FROM heartbeats; DELETE FROM installs");
    const id = randomUUID();
    for (const [n, version, activity] of steps) assert.equal((await beat(id, day(n), activity, version, "arm64")).status, 200);
    return byVersion();
  };
  assert.deepEqual(await run([[2, "1.16.0", []], [1, "1.16.0", [perf(2, "<100")]], [0, "1.16.0", [perf(1, "<100")]]]),
                   [["1.16.0", 2, "<100"]], "没升级的机器照旧");
  assert.deepEqual(await run([[2, "1.15.1", []], [1, "1.16.0-beta.1", [perf(2, "800+")]], [0, "1.16.0-beta.1", [perf(1, "<100")]]]),
                   [["1.16.0-beta.1", 2, "<100,800+"]], "旧版不报,升级当天归下一条心跳的版本");
  assert.deepEqual(await run([[2, "1.15.1", []], [0, "1.16.0", [perf(2, "800+")]]]),
                   [["1.16.0", 1, "800+"]], "隔了几天才再来也按下一条心跳");
  assert.deepEqual(await run([[2, "1.16.0", []], [1, "1.17.0", [perf(2, "800+")]], [0, "1.17.0", [perf(1, "<100")]]]),
                   [["1.17.0", 1, "<100"], ["(upgrade day)", 1, "800+"]], "两版都报,升级当天单独一行");
  assert.deepEqual(await run([[2, "1.15.1", []], [1, "1.15.1", [perf(2, "<100")]], [0, "1.16.0-beta.1", [perf(1, "200-400")]]]),
                   [["1.16.0-beta.1", 1, "200-400"], ["(unknown)", 1, "<100"]], "版本号没改的自编包归未知");
  // 活动总是跟着后一天的心跳来,没有下一条只会是库里缺了行:报得了的归当天的版本,报不了的归未知。
  const lone = async (version) => {
    await run([[1, version, []], [0, version, [perf(1, "<100")]]]);
    db.prepare("DELETE FROM heartbeats WHERE day = ?").run(day(0));
    return byVersion();
  };
  assert.deepEqual(await lone("1.15.1"), [["(unknown)", 1, "<100"]]);
  assert.deepEqual(await lone("1.16.0"), [["1.16.0", 1, "<100"]]);
});
