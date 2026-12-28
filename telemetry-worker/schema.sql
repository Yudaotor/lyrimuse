-- Lyrimuse 匿名遥测的 D1 表。不存 IP;country 是 Cloudflare 按 IP 给的两字母国家/地区码,
-- system_region 是 App 报的系统设置里的地区(旧版本为空)。
CREATE TABLE IF NOT EXISTS installs (
  install_id TEXT PRIMARY KEY,
  first_day  TEXT NOT NULL,
  last_day   TEXT NOT NULL,
  origin     TEXT  -- new / existing,App 判不出或旧版本不发时为空
);

CREATE TABLE IF NOT EXISTS heartbeats (
  day             TEXT NOT NULL,
  install_id      TEXT NOT NULL,
  received_at     INTEGER NOT NULL,
  app_version     TEXT,
  build           TEXT,
  os_version      TEXT,
  arch            TEXT,
  ui_language     TEXT,
  system_language TEXT,
  country         TEXT,
  features        TEXT,
  system_region   TEXT,
  hw_model        TEXT,  -- 机型标识(hw.model,如 Mac17,3),旧版 App 不报为空;旧库:ALTER TABLE heartbeats ADD COLUMN hw_model TEXT
  notch           TEXT,  -- 内建屏刘海几何 {"safe_top": 32, "aux_left": 646, …, "windows": [...]},见 index.js 的 cleanNotch;
                         -- 没有刘海或旧版 App 为空。旧库:ALTER TABLE heartbeats ADD COLUMN notch TEXT
  PRIMARY KEY (day, install_id)
);
CREATE INDEX IF NOT EXISTS heartbeats_day ON heartbeats(day);

CREATE TABLE IF NOT EXISTS activity (
  day            TEXT NOT NULL,
  install_id     TEXT NOT NULL,
  players_played TEXT,
  hangs          INTEGER NOT NULL DEFAULT 0,
  actions        TEXT,  -- {"lyrics_window": 2, …},见 index.js 的 ACTIONS
  lyrics         TEXT,  -- {"word": 12, "none": 1, …},见 index.js 的 LYRICS_RESULTS
  languages      TEXT,  -- {"zh": 8, "en": 3, …},见 index.js 的 SONG_LANGUAGES
  layout_limits  TEXT,  -- [{"window": "onboarding", "class": "SwiftUI.AppKitWindow", "pass": "layout", "count": 3}],见 index.js 的 cleanLayoutLimits;
                        -- 旧库:ALTER TABLE activity ADD COLUMN layout_limits TEXT
  throttled_hangs INTEGER,  -- hangs 里停顿期间主线程被系统压着(锁屏、App Nap)的次数,旧版 App 不报为空;
                            -- 旧库:ALTER TABLE activity ADD COLUMN throttled_hangs INTEGER
  lyric_sources  TEXT,  -- {"netease:line": 47, "qq:word": 12, …},逐字 / 逐行 / 纯文本的歌显示的那份各来自哪个源,见 index.js 的 lyricSourceCounts;
                        -- 旧版 App 不报为空。旧库:ALTER TABLE activity ADD COLUMN lyric_sources TEXT
  performance    TEXT,  -- {"app_memory": "200-400", "app_cpu": "30-60", "engine_memory": "<100", "engine_cpu": "<30", "lyrics_window_time": "1-3h", …},当天的性能分档,
                        -- 见 index.js 的 PERF_FIELDS;旧版 App 不报为空。旧库:ALTER TABLE activity ADD COLUMN performance TEXT
  lyrics_offsets TEXT,  -- {"kugou_music": {"songs": 40, "manual:earlier:0.3-1": 3, "auto:later:lt0.3": 1, "player_base:earlier:1-3": 1}},
                        -- 各播放器上歌词时间轴偏移的分档,见 index.js 的 OFFSET_KEYS;旧版 App 不报为空。
                        -- 旧库:ALTER TABLE activity ADD COLUMN lyrics_offsets TEXT
  writeback      TEXT,  -- {"auto": {"written": 3, "skipped:foreign": 1}, "manual": {"failed:io": 1}},歌词写回的结论与原因的次数,
                        -- 见 index.js 的 WRITEBACK_KEYS、WRITEBACK_FORMAT_KEYS;旧版 App 不报为空。旧库:ALTER TABLE activity ADD COLUMN writeback TEXT
  PRIMARY KEY (day, install_id)
);

CREATE TABLE IF NOT EXISTS crashes (
  install_id            TEXT NOT NULL,
  report_id             TEXT NOT NULL,
  received_at           INTEGER NOT NULL,
  day                   TEXT NOT NULL,
  process               TEXT,
  app_version           TEXT,
  os_version            TEXT,
  occurred_at           TEXT,
  exception_type        TEXT,
  exception_signal      TEXT,
  termination_namespace TEXT,
  termination_indicator TEXT,
  termination_reasons   TEXT,
  frames                TEXT,
  exception_frames      TEXT,
  signature             TEXT,
  env                   TEXT,
  binary_uuid           TEXT,     -- 崩溃进程主程序的 Mach-O UUID(大写),比官方发版包清单分官方 / 自编构建;旧版 App 为空。
                                  -- 旧库:ALTER TABLE crashes ADD COLUMN binary_uuid TEXT
  simulated             INTEGER,  -- 调试深链 debug/crash 故意造的为 1,统计不算;真崩溃、旧版 App 为空。
                                  -- 旧库:ALTER TABLE crashes ADD COLUMN simulated INTEGER
  open_windows          TEXT,     -- 崩溃时开着的窗口种类 ["notch","settings"],取值见 index.js 的 CRASH_WINDOWS;一扇没开为 [],
                                  -- 没有记录、旧版 App 为空。旧库:ALTER TABLE crashes ADD COLUMN open_windows TEXT
  settings_page         TEXT,     -- 崩溃时设置窗口停在哪一页(同 hang_events.settings_page);设置窗口关着、旧版 App 为空。
                                  -- 旧库:ALTER TABLE crashes ADD COLUMN settings_page TEXT
  PRIMARY KEY (install_id, report_id)
);
CREATE INDEX IF NOT EXISTS crashes_day ON crashes(day);

-- 主线程卡顿的概况(心跳活动里的 hang_details,每台每天最多 3 + 1 条);取值见 index.js 的 HANG_* 名单。
-- app_version / os_version / arch 取带它来的那条心跳的。
CREATE TABLE IF NOT EXISTS hang_events (
  day          TEXT NOT NULL,
  install_id   TEXT NOT NULL,
  seq          INTEGER NOT NULL,
  received_at  INTEGER NOT NULL,
  app_version  TEXT,
  os_version   TEXT,
  arch         TEXT,
  duration     TEXT,
  since_launch TEXT,
  since_wake   TEXT,
  player       TEXT,
  windows      TEXT,
  thermal      TEXT,
  stack        TEXT,
  signature    TEXT,
  throttled    TEXT,  -- ["locked", "low_priority"] 的子集(JSON),停顿期间主线程被系统压着;没被压着、旧版 App 为空。
                      -- 旧库:ALTER TABLE hang_events ADD COLUMN throttled TEXT
  memory_pressure TEXT,  -- normal / warning / critical:停顿期间看到的最紧的系统内存压力;旧版 App、读不到为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN memory_pressure TEXT
  pageins      INTEGER,  -- 停顿期间 App 进程的换页次数(page-in);旧版 App、读不到为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN pageins INTEGER
  main_cpu_ms  INTEGER,  -- 停顿期间主线程用掉的 CPU 时间(毫秒);旧版 App、读不到为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN main_cpu_ms INTEGER
  simulated    INTEGER,  -- 调试深链 / 启动参数故意造的停顿为 1,统计不算;真卡顿、旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN simulated INTEGER
  settings_page TEXT,    -- 卡住时设置窗口停在哪一页(lyrics/display、account/lastfm/stats 这类);设置窗口关着、旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN settings_page TEXT
  binary_uuid  TEXT,     -- 记卡顿那个进程主程序的 Mach-O UUID(大写),比官方发版包清单分官方 / 自编构建;旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN binary_uuid TEXT
  app_memory   TEXT,     -- 报卡顿那一刻 App 的内存分档(index.js 的 PERF_MEMORY);旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN app_memory TEXT
  other_threads TEXT,    -- 没恢复的卡顿同一份采样里别的线程:[{"name": 队列名 / 线程名或空, "share": 样本占比, "stack": [帧]}](JSON,
                         -- 最多 MAX_HANG_THREADS 条);恢复了的、旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN other_threads TEXT
  since_unlock TEXT,     -- 卡住时离上一次解锁多久(index.js 的 HANG_ELAPSED);启动以来没解锁过、旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN since_unlock TEXT
  display_asleep INTEGER,  -- 卡住时屏幕熄着为 1;亮着、旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN display_asleep INTEGER
  settings_layouts INTEGER,  -- 停顿期间设置页列布局跑了几次;设置窗口关着且没排过、旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN settings_layouts INTEGER
  main_thread_state TEXT,  -- 停顿期间主线程多半处在哪种运行状态(index.js 的 HANG_THREAD_STATES);旧版 App、读不到为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN main_thread_state TEXT
  main_thread_priority INTEGER,  -- 停顿期间看到的主线程最低优先级(平常 31～47,后台档 4);旧版 App、读不到为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN main_thread_priority INTEGER
  watchdog_late_ms INTEGER,  -- 停顿期间看门狗自己最晚的一拍晚了多少毫秒;旧版 App 为空。
                         -- 旧库:ALTER TABLE hang_events ADD COLUMN watchdog_late_ms INTEGER
  PRIMARY KEY (day, install_id, seq)
);
CREATE INDEX IF NOT EXISTS hang_events_day ON hang_events(day);

-- 不进统计的安装(作者自己的机器、测试机):/v1/stats 的每条查询都跳过它们,原始数据照存;删掉一行即恢复统计。
-- 新装机器装机当天的小结(/v1/first-day),每个安装 ID 一行、只收第一份。是否类的列 1 / 0,没报为空;
-- 权限三列是 granted / denied / asked / skipped,引导那一页没要这一项为空。名单见 index.js 的 FIRST_DAY_*。
CREATE TABLE IF NOT EXISTS first_day (
  install_id           TEXT PRIMARY KEY,
  day                  TEXT NOT NULL,     -- 装机那天(App 的本地自然日)
  received_at          INTEGER NOT NULL,
  app_version          TEXT,
  trigger              TEXT,              -- 30m / quit / later
  onboarding_step      TEXT,              -- 引导走到的最远一步;没开过引导为空
  onboarding_completed INTEGER,
  player_detected      INTEGER,
  played               INTEGER,
  lyrics_shown         INTEGER,
  lyrics_window        INTEGER,
  automation           TEXT,
  full_disk            TEXT,
  accessibility        TEXT,
  songs_played         TEXT,              -- 放了几首(歌词落定的)的分档,旧版 App 为空;旧库:ALTER TABLE first_day ADD COLUMN songs_played TEXT
  songs_not_found      TEXT               -- 其中几首没找到歌词的分档,同上;旧库:ALTER TABLE first_day ADD COLUMN songs_not_found TEXT
);
CREATE INDEX IF NOT EXISTS first_day_day ON first_day(day);

CREATE TABLE IF NOT EXISTS excluded_installs (
  install_id TEXT PRIMARY KEY,
  note       TEXT,
  added_day  TEXT NOT NULL
);

-- 按来源 IP 的限额计数(index.js 的 quota()):kind 是哪种限额(heartbeat / new_install / crash),win 是第几个时间窗
-- (按分钟或按天),ip_key 是 IP 的带密钥 HMAC 前 16 位十六进制,不存 IP 本身;两个时间窗以前的行随写随删。
CREATE TABLE IF NOT EXISTS ingest_quota (
  kind   TEXT NOT NULL,
  win    INTEGER NOT NULL,
  ip_key TEXT NOT NULL,
  n      INTEGER NOT NULL,
  PRIMARY KEY (kind, win, ip_key)
);
