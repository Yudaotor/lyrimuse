# telemetry-worker

Receives Lyrimuse's anonymous usage data ("Share Anonymous Usage Data" in Settings › About › Diagnostics & Data, on by default). It runs on Cloudflare Workers with a D1 database at `telemetry.yudaotor.me`.

| Endpoint | What |
|---|---|
| `POST /v1/heartbeat` | At most one per machine per day: random install ID, app and macOS version, chip, languages, which features are on, which built-in players played music and how many hangs on previous days, how many songs got each lyrics tier and which lyric source each word-synced, line-synced or plain-text one came from |
| `POST /v1/first-day` | Once per install, only from a fresh install: a summary of its first day (how far the setup guide got, whether a player was detected, a song played and lyrics shown, whether the lyrics window was opened, whether each permission the guide asked for was granted, denied, asked for without an answer, or skipped, and how many songs played and had no lyrics, as ranges) |
| `POST /v1/crash` | One summary per crash report: exception, termination reason, top frames of the crashed thread and, for an uncaught exception, of the backtrace where it was thrown (paths already removed by the app) |
| `GET /v1/stats` | Aggregates; needs `Authorization: Bearer <ADMIN_TOKEN>`. `days=1..180`; `include_excluded=1` also counts the installs in `excluded_installs` (our own machines) |
| `GET /v1/stats/bundle` | Same aggregates for several windows in one request (`days=7,30,90,180`), as `{windows, windows_all}` (without / with `excluded_installs`); each table is read once, because the D1 free tier bills rows read. On the Workers free plan a large database pushes this past the CPU limit (error 1102), so the SecondBrain panel mirrors D1 locally, runs this same code against the mirror every hour, and only falls back to this endpoint. The mirror relies on every heartbeat write refreshing `heartbeats.received_at`, and on `installs`, `activity` and `hang_events` only changing together with a heartbeat |
| `GET /` | Dashboard that reads `/v1/stats` with the token |

Only whitelisted fields are stored; strings and lists are truncated. No IP addresses are stored, only the country code Cloudflare derives from the request.

Request bodies over 64 KB (counted in bytes) get `413`. Dates must be real calendar days (`2026-13-01` or `2026-11-31` get `400`); activity days up to 30 days before the heartbeat's day are kept. Per source IP (an IPv6 address counts by its /56 prefix, so rotating addresses inside one network doesn't reset the count; an IPv4-mapped IPv6 address counts as its IPv4 address), at most 5 heartbeats a minute, 20 new install IDs a day and 30 crash reports a minute are accepted; past that heartbeats get `429` and crash reports `503` (the app retries both later). The counters live in the `ingest_quota` table, keyed by a keyed HMAC of the IP and the time window (the IP itself is never stored), and rows older than two windows are deleted as new ones are written. A crash report without its own app version is stored with the version of the app that sent it. The app never sends song titles, artists, local paths, account names or credentials (see `lyrimuse/Sources/LyrimuseCore/Telemetry/Telemetry.swift`).

## Deploy

```sh
npx wrangler d1 create lyrimuse-telemetry          # first time only; put the id into wrangler.toml
npx wrangler d1 execute lyrimuse-telemetry --remote --file schema.sql
npx wrangler@4 deploy
npx wrangler secret put ADMIN_TOKEN
```

Deploy with wrangler 4: wrangler 3 drops the `[[ratelimits]]` binding.

A database created before the `exception_frames` column existed needs it added once, before deploying the worker that writes it:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE crashes ADD COLUMN exception_frames TEXT"
```

Same for `installs.origin` (new install vs. upgraded from an older version):

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE installs ADD COLUMN origin TEXT"
```

And for the later columns: `activity.actions`, `activity.lyrics`, `activity.languages` and `heartbeats.system_region` (the region set in macOS settings):

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN actions TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN lyrics TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN languages TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE heartbeats ADD COLUMN system_region TEXT"
```

The `hang_events` table (per-hang summaries carried in each day's activity) is created by `schema.sql`; on an existing database run the file again before deploying (every statement is `IF NOT EXISTS`):

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --file schema.sql
```

Hangs during which the main thread was held back by the system (screen locked, or App Nap dropping it to background priority) carry a `throttled` flag. `/v1/stats` leaves them out of `hangs` and counts them in `hangs_all`. Both list at most 50 hotspot groups (`hotspots_omitted` says how many more); `hangs_all` also carries `catalog`, every group as `{signature, n, min_version, max_version}` without stacks or context, so dashboards can count all of them. The two columns for them, added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN throttled_hangs INTEGER"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN throttled TEXT"
```

`/v1/stats` also returns `hang_days`: the share of machine-days with a hang, overall and per app version, per chip architecture and per version split by architecture, so one machine that hangs hundreds of times a day can't skew a version's numbers. A machine-day is a day with a heartbeat from a machine that sent a heartbeat again later (a day's activity arrives with the next heartbeat, so a machine's last day isn't in yet); a day without an activity row counts as no hang. Version and architecture come from that day's heartbeat. Counts are capped at `HANG_DAY_CAP` (3) hangs per machine per day. Throttled and unthrottled hangs are counted apart; `unsplit` counts the days from older apps that don't tell them apart, whose hangs all land on the unthrottled side.

Each hang summary also carries the tightest system memory pressure seen during the stall (`normal` / `warning` / `critical`) and how many pages the app had to read back in (page-ins) meanwhile, so a hang where the main thread waited on paging can be told apart from slow code. Older apps don't send them; both columns stay empty. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN memory_pressure TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN pageins INTEGER"
```

Each hang summary also carries how much CPU time the main thread used during the stall (`main_cpu_ms`, milliseconds): close to the stall's length means it was busy computing, close to zero means it was waiting (on WindowServer, a lock, a reply) or not getting the CPU. Older apps don't send it; the column stays empty. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN main_cpu_ms INTEGER"
```

Stalls started on purpose from a debug link (`debug/main-thread-stall`) or the `--debug-launch-stall` launch argument carry `simulated: true` in their hang summary. The app doesn't count them in the day's `hangs`; the Worker still stores the summary (`hang_events.simulated = 1`) but `/v1/stats` leaves it out. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN simulated INTEGER"
```

When the Settings window is open, a hang summary also says which page it was on (`settings_page`): the `lyrimuse://settings/<path>` path, plus the section on pages that have one (`lyrics/display`, `account/lastfm/stats`). Values outside `HANG_SETTINGS_PAGES` (the same list as Core `TelemetryHang.settingsPages`) are stored as empty, as are older apps. `/v1/stats` adds a `settings_page` distribution to the hang context and each hotspot; hangs with Settings closed count as `(settings closed)`, Settings open without a page (older apps) as `(not reported)`. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN settings_page TEXT"
```

A hang summary also says how many times the Settings page column was laid out during the stall (`settings_layouts`, capped at `MAX_HANG_SETTINGS_LAYOUTS`): one or two means a single expensive layout, hundreds means layout going round in circles. Left out when Settings was closed and nothing was laid out; older apps don't send it. `/v1/stats` adds a `settings_layouts` distribution (`0`, `1`, `2`, `3-9`, `10-99`, `100-999`, `1000+`, `(settings closed)`, `(not reported)`) to the hang context and each hotspot. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN settings_layouts INTEGER"
```

A hang summary also says what the main thread was doing as far as the kernel is concerned, to tell apart hangs that used almost no CPU and carry no `throttled` flag. `main_thread_state` is the run state seen most often during the stall (`HANG_THREAD_STATES`): `waiting` means it was blocked on a lock, a reply or an event; `running` means it was running or queued for a CPU, so `running` with `main_cpu_ms` near zero means it never got one. `main_thread_priority` is the lowest scheduling priority seen (0–127; normally 31–47, 4 is the background tier). `watchdog_late_ms` is how late the watchdog's own latest tick was: up to a few hundred milliseconds is timer slack, several seconds means the whole process wasn't running. Older apps send none of them. `/v1/stats` adds `main_thread_state`, `main_thread_priority` (`0-4`, `5-30`, `31-47`, `48+`) and `watchdog_late` (`<1s`, `1-5s`, `5s+`) distributions to the hang context and each hotspot. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN main_thread_state TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN main_thread_priority INTEGER"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN watchdog_late_ms INTEGER"
```

Songs that got no lyrics (`none` in `activity.lyrics`) are also counted by reason in the same JSON: `none:no_reply` (no lyric source gave a normal response), `none:listed` (a source lists the song but has no lyrics) and `none:not_found` (sources responded, none has the song). `none` stays the total; songs whose reason can't be told, and older app versions, only report `none`, so never add the `none:*` keys to a song total. `/v1/stats` returns them as `lyrics_misses`, limited to the machine-days that reported a reason. No table change.

`features.lyrics_sources_off` lists the built-in lyric sources a machine has turned off (fixed names only, in list order; `[]` when none is off). `/v1/stats` returns it as `lyrics_sources_off`. It replaces `lyrics_sources_enabled` (a count), which only older app versions still send and the Worker still accepts.

`activity.lyric_sources` counts, per day, which lyric source the shown lyrics came from for each word-synced, line-synced or plain-text song (keys like `netease:line`, sources and tiers from a fixed list). `/v1/stats` returns it as `lyric_sources`. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN lyric_sources TEXT"
```

Each crash report carries the UUID of the crashed process's main binary (`binary_uuid`, read from the `.ips`; present even for launch-time kills such as a launch constraint violation), so a crash from an official release build can be told apart from a self-built or forked build sharing the bundle id. `/v1/stats` lists each crash group's UUIDs with counts (`binary_uuids`, plus `no_uuid` for older apps). Crashes triggered on purpose with `debug/crash` carry `simulated: true`; they are stored (`crashes.simulated = 1`) but `/v1/stats` leaves them out. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE crashes ADD COLUMN binary_uuid TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE crashes ADD COLUMN simulated INTEGER"
```

App crashes also carry which kinds of Lyrimuse windows were open (`open_windows`, values from the fixed `CRASH_WINDOWS` list, `[]` when none was open) and, with Settings open, the page it was on (`settings_page`, same list as hangs). The app keeps this in a small per-process note while it runs and matches it to the crash report on the next launch by process ID and start time; older apps and crashes without a matching note leave both out. Values outside the lists are dropped. `/v1/stats` lists both with counts for each crash group. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE crashes ADD COLUMN open_windows TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE crashes ADD COLUMN settings_page TEXT"
```

Each hang summary carries the UUID of the main binary of the process that recorded it (`binary_uuid`), fixed when the hang is recorded like its `app_version`, so a hang recorded by an older build and sent after an update still names that build. `/v1/stats` lists each hang hotspot's UUIDs the same way as crashes (`binary_uuids`, `no_uuid`). Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN binary_uuid TEXT"
```

Each heartbeat's feature snapshot also carries the state of software updates (`update`): whether automatic checks and automatic download-and-install are on, how long a downloaded update has been waiting (`none`, `<1d` … `30d+`), the result of the last update check (`never`, `unknown`, `up_to_date`, `os_too_old`, `available`, or `error_network` / `error_signature` / `error_install` / `error_other`), where the app runs from (`applications`, `user_applications`, `translocated`, `volume`, `other`; never the path) and how long it has been running. Values outside the lists (`UPDATE_*`, the same lists as Core `TelemetryUpdateStatus`) are stored as null; older apps don't send the key. It lives in the `features` JSON, so no column is added. `/v1/stats` returns `update_status`: per app version, the distribution of each field plus a `stage` per machine (where an update that hasn't happened is stuck), counted from each machine's latest heartbeat in the window.

Each day's activity also carries performance ranges (`performance`): the peak memory (`phys_footprint`) of the app and of the lyrics engine that day (`<100`, `100-200`, `200-400`, `400-800`, `800+` MB) and how many CPU seconds each used per hour it was running, sleep excluded (`<30`, `30-60`, `60-120`, `120-240`, `240-480`, `480-960`, `960+`; left out when the process ran less than 10 minutes that day), and how long the lyrics window (full-size or mini) and the Settings window were visible to the user that day (`lyrics_window_time` / `settings_window_time`: `none`, `<10m`, `10m-1h`, `1-3h`, `3-6h`, `6h+`; not counted while the window is minimized, all but fully covered by other windows or on another Space, or while the screen is locked or asleep; `none` is sent too, and the keys are left out on the day an app that doesn't track them was updated). Each hang summary also carries the app's memory range at the moment of the hang (`app_memory`). Only these ranges are sent, never the raw numbers. Values outside `PERF_MEMORY` / `PERF_CPU` / `PERF_WINDOW` (the same lists as Core `TelemetryPerformance` and `TelemetryWindowTime`) are dropped; older apps don't send them and both columns stay empty. `/v1/stats` returns `performance` (machine-days per range for each of them, overall, per app version and per chip; `days` counts the machine-days that reported it; activity carries no version, so a day whose heartbeat came from an app that doesn't send these ranges counts for the version of the next heartbeat, a day between two different versions that both send them is listed as `(upgrade day)`, and a day that can't be placed, such as one from a self-built copy with an old version number, as `(unknown)`; `cpu_by_window`, overall and per chip, crosses each window's time range with the app's CPU range: one row per time range, holding machine-days in `PERF_CPU` order) and adds an `app_memory` distribution to the hang context and each hotspot. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN performance TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN app_memory TEXT"
```

A hang summary that never recovered (`duration` is `unrecovered`) also carries the stacks of other threads from the same `sample` run (`other_threads`, at most `MAX_HANG_THREADS`, 4): each has a name (the dispatch queue label or thread name, only if it matches `HANG_THREAD_NAME_RE`, otherwise null), the share of samples it was seen in (0–100) and up to `MAX_HANG_FRAMES` frames picked like the main thread's (image + offset, symbolicated later). Idle threads and the watchdog's own queues are left out; threads that touch AppKit's view hierarchy lock come first. Recovered hangs don't carry it; a summary that isn't `unrecovered` has it dropped. Stored as JSON in `hang_events.other_threads`; `/v1/stats` adds the latest non-empty `other_threads` to each hang hotspot. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN other_threads TEXT"
```

Each hang summary also says how long after the last screen unlock it happened (`since_unlock`, the same ranges as `since_wake`; left out if the screen hasn't been unlocked since launch) and whether the display was asleep at that moment (`display_asleep`, only sent when true). `/v1/stats` counts both overall and per hotspot (`display_asleep` is a plain count). Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN since_unlock TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE hang_events ADD COLUMN display_asleep INTEGER"
```

A fresh install (not an upgrade) also sends one first-day summary to `POST /v1/first-day`: 30 minutes after the setup guide ends (finished or closed), when the app quits, or at the first check after the install day is over, whichever comes first; if it can't be sent, the app retries later (the Worker accepts install days up to `FIRST_DAY_MAX_DAYS_BACK`, 30, days back). It holds the furthest setup step reached (`FIRST_DAY_STEPS`), whether the guide was completed, whether a player was detected, a song played, lyrics shown and the lyrics window opened, and for each permission the guide asked for (`automation`, `full-disk`, `accessibility`) whether it was `granted`, `denied` (refused in the system prompt), `asked` (opened, still neither given nor refused) or `skipped`; 1.16.0-beta.1 has no `asked` and reports those as `denied`. It also holds two ranges (`FIRST_DAY_SONGS`: `0`, `1`, `2-4`, `5-9`, `10-29`, `30+`): `songs_played`, the songs whose lyrics lookup had settled by the time the summary was frozen, and `songs_not_found`, how many of those had no lyrics. Both count the same way as the daily `lyrics` tiers; older versions leave them out. The `first_day` table keeps one row per install ID; later copies are ignored, and the summary doesn't touch `installs`. At most 5 a minute per source IP. `/v1/stats` returns `first_day` grouped by whether the machine came back: `returned` (a heartbeat after the install day), `one_day` (none within `FIRST_DAY_SETTLE_DAYS`, 2, days) and `recent` (installed too recently to tell), each with the step reached, the yes/no flags, the permission states, the two song ranges (`songs_not_found` only counts machines that played at least one song) and how the summary was sent. The table comes from `schema.sql`; on an existing database run the file again before deploying (every statement is `IF NOT EXISTS`). A `first_day` table created before the two song columns existed needs them added once, before deploying the worker that writes them:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE first_day ADD COLUMN songs_played TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE first_day ADD COLUMN songs_not_found TEXT"
```

Each heartbeat reports the current choice of every fixed-choice setting (`setting_values`, about 2.5 KB). The Worker stores only the ones that differ from a table of defaults and records which table it used (`features.setting_base`): a setting left out equals the table, `null` means that app version didn't report it, and a row without `setting_base` is stored in full (all rows from before this, and very short ones). Each row can be turned back into exactly what the app sent (`unpackSettingValues` in `src/setting-base.js`), whatever the app version, and `/v1/stats` counts the left-out defaults back in, so old and new rows mix freely. The tables in `SETTING_BASES` are append-only: stored rows point at them by number. When a fixed-choice setting is added or a default changes, add a new number at the end. Forgetting to only costs a few bytes per row, and the tests catch it.

Three settings that are plain numbers, the Notch Lyrics width, expanded width and font size (`notchContentWidth`, `notchExpandedContentWidth`, `notchFontSize`), are in `setting_values` too, but only as a range such as `253-299`. The factory value and the widths the built-in presets set have a range of their own. App 1.16.0 and earlier don't send these three, so their rows match table 2 and aren't counted as the default. `activity.actions` counts how many times a day the user expanded Notch Lyrics (`notch_expanded`) and how many of those were by touch (`notch_expanded_touch`); openings the app does by itself aren't counted, and opening it again within 2 seconds is the same one.

Each day's activity also carries lyrics timing offsets per player (`lyrics_offsets`, player → key → songs): `songs` is how many songs that day showed time-synced lyrics in that player, and the other keys are `<kind>:<direction>:<size>`. Kinds: `manual` (the user changed that song's offset that day and it ended somewhere other than where it started), `auto` (a saved offset was applied and not changed), `radio` (the per-station offset while playing radio), `player_base` / `global_base` (the base offset that player used: its own setting or the "All players" one; at most one per player per day). Directions are `earlier` (lyrics shown earlier, a positive offset) and `later`; sizes are `lt0.3`, `0.3-1`, `1-3`, `gt3` seconds. Each song counts once a day with its final value; zero is not counted. Keys outside `OFFSET_KEYS` (the same list as Core `TelemetryLyricsOffset`, checked by selftest) are dropped, and at most `MAX_OFFSET_PLAYERS` players are kept. `/v1/stats` returns `lyrics_offsets`: the machine-days that reported it and, per player, machine-days, machines, songs, machines with a manual adjustment and the summed counts. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN lyrics_offsets TEXT"
```

Each day's activity also carries what happened when lyrics were written into song files (`writeback`, mode → key → count): `auto` is the Labs switch "Write to Song Files Automatically" (counted by the engine), `manual` is "Write to Song File…" in the Lyrics Manager. Keys are `written`, `overwritten` (lyrics written by another app were replaced after a backup; not also counted as `written`), `plain_text` (of those two, how many wrote text only, for Apple Music), or `skipped:<reason>` / `failed:<reason>`, where the reason is one of the engine's writeback error codes plus `foreign` (the file has lyrics from another app and overwriting is off), `up_to_date` (the file already has these lyrics) and `unknown` (no code came back). No paths, titles or lyrics. For `unsupported_format` and `unsupported_tag` the app also sends `<outcome>:<reason>:<extension>` (such as `skipped:unsupported_format:m4p`) next to the plain key, which keeps its full count; extensions come from the fixed list `WRITEBACK_FORMATS`, with `other` for anything not on it and `none` for files without one, and app versions from before this don't send them. Keys outside `WRITEBACK_KEYS` and `WRITEBACK_FORMAT_KEYS` (the same lists as Core `TelemetryLyricsWriteback`, checked by selftest) are dropped. `/v1/stats` returns `writeback`: the machine-days that reported it and, per mode, machine-days, machines, the summed counts, how many machines hit each key, and `formats` (outcome and reason → extension → count and machines, not included in the counts). Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE activity ADD COLUMN writeback TEXT"
```

Each heartbeat also carries, at the top level (not in `env`, so crash reports don't carry it), the Mac model identifier (`hw_model`, from `hw.model`, e.g. `Mac17,3`; must match `HW_MODEL_RE`) and, only when the built-in display has a camera housing, its geometry (`notch`): the top safe-area inset, the widths of the two auxiliary top areas, the display's `touchCapabilities` raw value (null on systems without it), the camera-housing width and height the app works out, and up to `MAX_NOTCH_WINDOWS` (8) windows near the housing that sit above normal windows (layer, width, height, top edge, whether on screen). A window's `process` is kept only when it is in `NOTCH_PROCESSES` (Apple's own processes, plus `apple-other` for other executables on the system volume, the same list as Core `TelemetryNotch.processNames`); otherwise it is dropped. No window titles, no third-party app names. Values are whole points. Older apps send neither and both columns stay empty. `/v1/stats` adds `hw_model` to `breakdown` and returns `notch_by_model`: per model, machines, how many reported a housing, each geometry combination and the windows near it, counted from each machine's latest heartbeat in the window. Added once before deploying:

```sh
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE heartbeats ADD COLUMN hw_model TEXT"
npx wrangler d1 execute lyrimuse-telemetry --remote --command "ALTER TABLE heartbeats ADD COLUMN notch TEXT"
```

The per-IP limits need the `ingest_quota` table; on an existing database run `schema.sql` again before deploying (every statement is `IF NOT EXISTS`).

## Tests

```sh
npm test    # node --test: the IP prefix key, and the per-IP limits against index.js with node:sqlite standing in for D1
```

---

接收 Lyrimuse 的匿名使用数据（设置 › 关于 › 诊断与数据「发送匿名使用数据」，默认开），跑在 Cloudflare Workers + D1 上，域名 `telemetry.yudaotor.me`。只存白名单字段，不存 IP，只存 Cloudflare 按 IP 给的国家 / 地区码；App 另报系统设置里的地区（`system_region`）。请求体超过 64 KB（按字节）回 413；日期要是真实存在的公历日期；活动最多收心跳那天之前 30 天的。按来源 IP 限额（IPv6 按前 56 位算一个来源，同一段里换源地址不重新计；IPv4 映射的 IPv6 按里面的 IPv4 算）：心跳每分钟 5 条、新安装 ID 每天 20 个、崩溃每分钟 30 份，超了心跳回 429、崩溃回 503，App 都会下次再发；计数在 `ingest_quota` 表，键是 IP 加时间窗的带密钥 HMAC，不存 IP 本身，旧时间窗的行随写随删。App 不发歌名、歌手、本机路径、账号名和凭据。心跳的功能快照另带软件更新的现状（`update`：两个开关、已下好的更新等了多久、上次检查的结果、App 放在哪一类位置、这次运行了多久，都是名单里的档位，名单外的存 null），存在 `features` 里、不加列；多选一设置的取值（`setting_values`）入库时只存跟底表不一样的项，`features.setting_base` 记用的哪一号底表（没写 = 跟底表一样，`null` = 那一版没报，没有 `setting_base` = 整份照存），统计时补算回来，底表只加不改（`src/setting-base.js`）；灵动岛的宽度、展开宽度、字号也在里面，只报落在哪一档（如 `253-299`），出厂值和内置预设的宽度各自单独一档，1.16.0 及更早的 App 不报这三项、不算进台数；`activity.actions` 另记每天展开灵动岛几次（`notch_expanded`）和其中手指点开几次（`notch_expanded_touch`），自己弹出的不记，收回两秒内又展开算同一次；`/v1/stats` 的 `update_status` 按版本给出各项分布和每台停在哪一步（`stage`）。每天的活动另带性能分档（`performance`：App 和歌词引擎当天的内存峰值、每醒着运行一小时的 CPU 秒数，歌词窗口和设置窗口当天对用户可见多久，只有分档、没有原始读数；`cpu_by_window` 是窗口可见时长 × App CPU 的机器日数，整体和按芯片各一份），卡顿概况另带那一刻 App 的内存分档（`app_memory`），对应 `activity.performance`、`hang_events.app_memory` 两列；活动不带版本，按版本看性能分档时，升级当天旧版还不报这一项的归下一条心跳的版本，两版都报的单列 `(upgrade day)`，定不了的归 `(unknown)`；没恢复的卡顿概况另带同一份采样里别的线程的栈（`other_threads`：最多 4 条，每条是队列名 / 线程名、样本占比和最多 6 帧，只有镜像加偏移），存 `hang_events.other_threads`，`/v1/stats` 每个卡顿热点带最近一条；卡顿概况还带离上一次解锁多久（`since_unlock`，分档同 `since_wake`，启动以来没解锁过就不带）和那一刻屏幕是不是熄着（`display_asleep`，熄着才带），对应 `hang_events` 两列；另带停顿期间主线程的运行状态（`main_thread_state`，`waiting` 在等、`running` 在跑或排着队轮不到 CPU）、最低优先级（`main_thread_priority`）和看门狗自己最晚的一拍晚了多少毫秒（`watchdog_late_ms`），对应 `hang_events` 三列，用来分开没有节流标记、几乎没用 CPU 的卡顿；新装机器另发一份装机当天小结（`/v1/first-day`，引导走到哪一步、有没有检测到播放器 / 放过歌 / 显示过歌词 / 开过歌词窗口、放了几首和几首没找到歌词的分档、各项权限给了 / 拒了 / 问过没结论 / 跳过），存 `first_day` 表、每个安装 ID 只收第一份，`/v1/stats` 的 `first_day` 按后来有没有再来分组。每天的活动另带各播放器上歌词时间轴偏移的分档（`lyrics_offsets`：每个播放器当天显示过带时间轴歌词的首数，每首歌最后的偏移按手调 / 沿用之前的校准 / 电台分类、按方向和幅度分档，加上这个播放器用的基准偏移那一档；键名单是 `OFFSET_KEYS`，名单外的丢掉），存 `activity.lyrics_offsets`，`/v1/stats` 的 `lyrics_offsets` 按播放器汇总。每天的活动另带歌词写回的结论与原因（`writeback`：`auto` 是实验室「自动写入歌曲文件」、由引擎记，`manual` 是歌词管理里手动写入；键是 `written` / `overwritten` / `plain_text` 或 `skipped:原因` / `failed:原因`，原因是引擎写回的错误码加 `foreign` / `up_to_date` / `unknown`，名单是 `WRITEBACK_KEYS`；`unsupported_format`、`unsupported_tag` 另按文件后缀分一层，键 `结论:原因:后缀`，原来的键照报全部次数，后缀是固定名单 `WRITEBACK_FORMATS`，名单外记 `other`、没有后缀记 `none`，旧版 App 不报；不带路径、歌名、歌词），存 `activity.writeback`，`/v1/stats` 的 `writeback` 按方式汇总，后缀那一层单独放在 `formats`、不进 `counts`。心跳顶层另带机型标识（`hw_model`，取 `hw.model`，如 `Mac17,3`）和内建屏有刘海时的几何（`notch`：顶部安全区、左右两块辅助区宽、`touchCapabilities` 原始值、算出的刘海宽高、刘海附近层级高于普通窗口的最多 8 扇窗口的层级 / 宽高 / 上沿 / 是否在屏上；窗口的进程名只收 `NOTCH_PROCESSES` 里的苹果自带进程，名单外的不存名字；不带窗口标题、不带第三方 App），不放进 `env`、所以崩溃不带；存 `heartbeats.hw_model`、`heartbeats.notch` 两列，`/v1/stats` 的 `breakdown.hw_model` 按机型分台数，`notch_by_model` 按机型列刘海尺寸组合和附近的窗口。部署步骤同上（用 wrangler 4 部署）；上面列的这几列之前建的库，部署前先按对应的 `ALTER TABLE` 各补一次，`ingest_quota` 表重跑一遍 `schema.sql` 建出来。单测：`npm test`（node 自带的测试，D1 用 `node:sqlite` 代）。
