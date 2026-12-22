// 直接 import index.js,用 node:sqlite 当 D1,验崩溃的主程序 UUID 与模拟崩溃入库和 /v1/stats 的口径。
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import worker from "../src/index.js";
import { compareVersions } from "../src/versions.js";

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
let seq = 0;
const send = (installID, extra = {}) => worker.fetch(new Request("http://local/v1/crash", {
  method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `198.51.100.${++seq}` },
  body: JSON.stringify({ v: 1, install_id: installID, report_id: (++seq).toString(16).padStart(16, "0"), process: "engine",
                         app_version: "9.9.9", exception_type: "EXC_CRASH", termination_namespace: "CODESIGNING",
                         termination_indicator: "Launch Constraint Violation", termination_reasons: [], frames: [],
                         exception_frames: [], env: { app_version: "9.9.9" }, ...extra }),
}), env);
const stored = (installID) => db.prepare(`SELECT binary_uuid, simulated FROM crashes WHERE install_id = ? ORDER BY report_id`)
  .all(installID).map((r) => [r.binary_uuid, r.simulated]);
const stats = async () => (await worker.fetch(new Request("http://local/v1/stats?days=7", {
  headers: { authorization: "Bearer " + env.ADMIN_TOKEN },
}), env)).json();

const OFFICIAL = "38D3508C-5ED1-3A13-D93A-718DA96F39CA";

test("主程序 UUID 统一成大写入库,写法不对、全 0、不是字符串的存空;旧版 App 不带也收", async () => {
  const id = randomUUID();
  for (const extra of [{ binary_uuid: OFFICIAL.toLowerCase() }, { binary_uuid: "not-a-uuid" },
                       { binary_uuid: "00000000-0000-0000-0000-000000000000" }, { binary_uuid: 42 }, {}]) {
    assert.equal((await send(id, extra)).status, 200);
  }
  assert.deepEqual(stored(id), [[OFFICIAL, null], [null, null], [null, null], [null, null], [null, null]]);
});

test("模拟崩溃照存(simulated = 1),统计不算;同一归并键下列出各 UUID 的次数和没带的次数", async () => {
  const id = randomUUID();
  const forked = "AFC41902-2B06-3B5D-BBBC-9665720E25D6";
  const reason = { termination_indicator: "Launch Constraint Violation (uuid test)" };
  assert.equal((await send(id, { ...reason, binary_uuid: OFFICIAL })).status, 200);
  assert.equal((await send(id, { ...reason, binary_uuid: OFFICIAL })).status, 200);
  assert.equal((await send(id, { ...reason, binary_uuid: forked })).status, 200);
  assert.equal((await send(id, reason)).status, 200);
  assert.equal((await send(id, { ...reason, binary_uuid: forked, simulated: true })).status, 200);
  assert.equal((await send(id, { ...reason, binary_uuid: forked, simulated: "yes" })).status, 200);
  assert.deepEqual(stored(id).map((r) => r[1]), [null, null, null, null, 1, null]);
  const group = (await stats()).crashes.find((c) => c.signature === "engine EXC_CRASH :: Launch Constraint Violation (uuid test)");
  assert.equal(group.n, 5, "模拟的那份不算");
  assert.deepEqual(group.binary_uuids, [[OFFICIAL, 2], [forked, 2]]);
  assert.equal(group.no_uuid, 1);
});

test("开着的窗口和设置页按名单收:未知值丢掉、去重排序;不带的存空,一扇没开存 [];统计按归并键列次数", async () => {
  const id = randomUUID();
  const app = { process: "app", termination_indicator: "windows test" };
  for (const extra of [{ open_windows: ["settings", "notch", "settings", "/Users/me/歌.mp3", 7], settings_page: "appearance/notch" },
                       { open_windows: ["settings"], settings_page: "/Users/me" }, { open_windows: [] }, {},
                       { open_windows: "settings", settings_page: ["about"] }, { open_windows: ["某首歌"] }]) {
    assert.equal((await send(id, { ...app, ...extra })).status, 200);
  }
  const rows = db.prepare(`SELECT open_windows, settings_page FROM crashes WHERE install_id = ? ORDER BY report_id`).all(id)
    .map((r) => [r.open_windows, r.settings_page]);
  assert.deepEqual(rows, [['["notch","settings"]', "appearance/notch"], ['["settings"]', null], ["[]", null], [null, null], [null, null], ["[]", null]]);
  const group = (await stats()).crashes.find((c) => c.termination_indicator === "windows test");
  assert.equal(group.n, 6);
  assert.deepEqual(Object.fromEntries(group.open_windows), { settings: 2, notch: 1, "(none)": 2, "(not reported)": 2 });
  assert.deepEqual(Object.fromEntries(group.settings_page), { "appearance/notch": 1, "(settings closed)": 2, "(not reported)": 3 });
});

test("版本排序:测试版排在同号正式版之前、按序号从小到大;正式版之间按数字段", async () => {
  const ordered = ["1.9.0", "1.12.0", "1.15.0", "1.15.1", "1.16.0-alpha.1", "1.16.0-beta.1", "1.16.0-beta.2", "1.16.0-beta.10", "1.16.0", "1.16.1", "2.0.0"];
  assert.deepEqual([...ordered].reverse().sort(compareVersions), ordered);
  for (const a of ordered) for (const b of ordered) {
    assert.equal(Math.sign(compareVersions(a, b)), Math.sign(ordered.indexOf(a) - ordered.indexOf(b)), `${a} 对 ${b}`);
  }
  const id = randomUUID();
  for (const v of ["1.16.0", "1.16.0-beta.2", "1.16.0-beta.1"]) {
    assert.equal((await send(id, { termination_indicator: "order test", app_version: v, env: { app_version: v } })).status, 200);
  }
  const group = (await stats()).crashes.find((c) => c.termination_indicator === "order test");
  assert.deepEqual([group.min_version, group.max_version], ["1.16.0-beta.1", "1.16.0"]);
});

test("崩溃表最多列 50 类,截掉的类数随表返回;次数相同的最近一次在前", async () => {
  for (let i = 0; i < 55; i++) {
    assert.equal((await send(randomUUID(), { termination_indicator: `omit test ${i}` })).status, 200);
  }
  await new Promise((r) => setTimeout(r, 5));
  assert.equal((await send(randomUUID(), { termination_indicator: "omit test newest" })).status, 200);
  const groups = db.prepare(`SELECT COUNT(DISTINCT signature) AS n FROM crashes WHERE simulated IS NOT 1`).all()[0].n;
  const s = await stats();
  assert.equal(s.crashes.length, 50);
  assert.equal(s.crashes_omitted, groups - 50);
  assert.ok(s.crashes.some((c) => c.signature === "engine EXC_CRASH :: omit test newest"));
});
