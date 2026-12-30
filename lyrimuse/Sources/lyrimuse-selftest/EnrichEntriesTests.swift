import Foundation
import LyrimuseCore

/// 条目的紧凑存法(`EnrichEntries` / `MappedTable` / `EnrichRecord`):跟逐条解出来的对象、普通字典比,一项不差。
func runEnrichEntriesTests() {
    /// 按声明逐字段摊开(父对象、可选、数组、字典都走到底),跟字段加减自动同步。
    func flat(_ v: Any, _ path: String, _ out: inout [String: String]) {
        let m = Mirror(reflecting: v)
        if m.displayStyle == .optional {
            if let inner = m.children.first { flat(inner.value, path, &out) } else { out[path] = "nil" }
        } else if let d = v as? [String: String] {
            for (k, s) in d { out["\(path)[\(k)]"] = s }
            out[path + ".count"] = "\(d.count)"
        } else if let d = v as? [String: PlayerLyricsVersion] {
            for (k, s) in d { flat(s, "\(path)[\(k)]", &out) }
        } else if m.children.isEmpty || v is String {
            out[path] = "\(v)"
        } else {
            for (i, c) in m.children.enumerated() { flat(c.value, path + "." + (c.label ?? "\(i)"), &out) }
        }
    }
    func fields(_ e: EnrichCacheEntry?) -> [String: String] {
        var out: [String: String] = [:]
        if let e { flat(e, "", &out) }
        return out
    }
    func entry(_ json: String) -> EnrichCacheEntry {
        try! JSONDecoder().decode(EnrichCacheEntry.self, from: Data(json.utf8))
    }

    // ---- 逐字段往返 ----
    do {
        let credit = #"{"by":"b","page":"p","submitter":"s","submitter_id":"i","id":7,"query":"q","etag":"e","checked_at":99}"#
        let strings = ["lyrics_tr", "lyrics_roma", "lyrics_yrc", "lyrics_bg", "lyrics_kana", "lyrics_kana_user", "lyrics_roma_user", "lyrics_source",
                       "lyrics_source_url", "lyrics_origin", "cover_source", "cover_url", "motion_cover_url", "spotify_canvas_url",
                       "motion_preview_url", "cover_album", "apple_music_url", "qq_music_url", "netease_url", "qq_album_mid", "qq_singer_mid",
                       "soda_url", "kugou_url", "kuwo_url", "streetvoice_url", "soda_album_id", "soda_artist_id", "kkbox_album_id", "kkbox_artist_id",
                       "amazon_album_asin", "amazon_artist_asin", "spotify_album_id", "spotify_artist_id", "youtube_music_album_id",
                       "youtube_music_artist_id", "spotify_track_id", "song", "lyrics_entity_origin", "kkbox_url", "amazon_url",
                       "youtube_music_url", "public_cover_url", "public_cover_for", "youtube_music_album", "song_language", "inferred_artist",
                       "inferred_album", "plain_lyrics", "plain_lyrics_source", "manual_pick_sha"].map { "\"\($0)\":\"\($0) 值é\"" }
        let common = (strings + [
            #""lyrics_songwriters":["甲","乙"]"#, #""isrcs":["A","B"]"#, #""isrc_levels":{"A":"x","B":""}"#, #""lyrics_sources_skipped":["k"]"#,
            #""player_song_ids":{"p":"1"}"#, #""player_album_ids":{"p":"2"}"#, #""player_covers":{"p":"3","q":"4"}"#,
            #""player_lyrics":{"com.a":{"main_fp":"f","source":"s","lyrics":"l","yrc":"y","tr":"t","tr_lang":"zh","bg":"b","shift_ms":-250,"#
                + #""origin":"net","credit":\#(credit)}}"#,
            #""lyrics_credit":\#(credit)"#, #""plain_lyrics_credit":\#(credit)"#, #""reported":{"x":{"title":"歌 (#6)"}}"#,
            #""instrumental":false,"motion_cover_identity_verified":true,"youtube_music_mv":false,"player_spoken":true,"manual_lyrics":true"#,
            #""ts":1766000000,"song_share":3,"lyrics_fill_count":2,"lyrics_score":-5,"duration_secs":201.25,"resolved_duration_secs":0.1"#,
        ]).joined(separator: ",")
        let samples = [
            entry("{\(common),\"lyrics\":\"[00:01.00]词\",\"motion_cover_for\":\"别的\",\"lyrics_decision\":{\"song_duration_secs\":200}}"),
            entry("{\(common),\"body_crc\":4294967295,\"body_fields\":1,\"motion_cover_for\":\"cover_url 值é\","
                + "\"lyrics_decision\":{\"song_duration_secs\":200,\"sources_reached\":true}}"),
            entry("{}"),
            entry(#"{"lyrics":"","isrcs":[],"player_covers":{},"cover_url":"","instrumental":true,"ts":-1}"#),
        ]
        expectEqual(samples.isEmpty, false, "紧凑条目: 造出每个字段都有值的样本")
        var filled = Set<String>(), all = Set<String>()
        for (i, e) in samples.enumerated() {
            let entries = EnrichEntries(["k": e])
            let before = fields(e), after = fields(entries["k"])
            expectEqual(before.filter { after[$0.key] != $0.value }.keys.sorted(), [], "紧凑条目: 样本 \(i) 编了再解,每个字段都一样")
            expectEqual(before.count, after.count, "紧凑条目: 样本 \(i) 解出来不多不少")
            for (k, v) in before {
                let top = k.split(whereSeparator: { ".[".contains($0) }).prefix(k.hasPrefix(".rare") ? 2 : 1).joined(separator: ".")
                all.insert(top)
                if v != "nil" { filled.insert(top) }
            }
        }
        let missing = all.subtracting(filled).filter { k in !filled.contains { $0.hasPrefix(k + ".") } }
        expectEqual(missing.sorted(), [], "紧凑条目: 每个字段都至少在一个样本里有值(加了字段要往上面的 JSON 里补)")
    }

    // ---- 映射表跟字典一致 ----
    do {
        var want: [String: String] = [:]
        for i in 0..<5000 { want["歌手\(i % 300)|第 \(i) 首|\(i % 7)"] = String(repeating: "值\(i)", count: i % 40) }
        want[""] = "空键"
        want["caf\u{e9}"] = "组合"
        let table = StringTable(want)
        expectEqual(table.isMapped, true, "映射表: 够大就放进映射文件,不占内存")
        expectEqual(table.dictionary, want, "映射表: 摊开跟原字典一样")
        expectEqual(want.allSatisfy { table[$0.key] == $0.value }, true, "映射表: 每个键都查得到")
        expectEqual([table["没有的"], table["歌手1|第 1 首|2"]], [nil, nil], "映射表: 没有的键给 nil")
        expectEqual(table["cafe\u{301}"], "组合", "映射表: 键按 Unicode 规范等价认(跟字典一致)")
        expectEqual([StringTable([:]).count, StringTable(["a": "b"]).count], [0, 1], "映射表: 空的、只有一条的")
        expectEqual(StringTable(["a": "b"]).isMapped, false, "映射表: 很小的直接放内存")

        let nowhere = StringTable(want, directory: "/nonexistent-\(getpid())")
        expectEqual([nowhere.isMapped, nowhere.dictionary == want], [false, true], "映射表: 临时文件建不了就放内存,内容一样")
        // 写到一半写不下去(磁盘满的样子):限住单个文件大小
        var old = rlimit()
        getrlimit(RLIMIT_FSIZE, &old)
        let previous = signal(SIGXFSZ, SIG_IGN)
        var small = old
        small.rlim_cur = 300 << 10
        setrlimit(RLIMIT_FSIZE, &small)
        let cut = StringTable(want)
        setrlimit(RLIMIT_FSIZE, &old)
        signal(SIGXFSZ, previous)
        expectEqual([cut.isMapped, cut.dictionary == want], [false, true], "映射表: 写到一半写不下去就整份退回内存,内容一样")

        var memo = MemoTable(want)
        memo["新的"] = "1"
        expectEqual([memo["新的"], memo["caf\u{e9}"]], ["1", "组合"], "记忆表: 新算的和攒下的都查得到")
        for i in 0..<400 { memo["补\(i)"] = "\(i)" }
        let settled = memo.settled()
        expectEqual([settled.count, memo.count], [want.count + 401, want.count + 401], "记忆表: 并进表里一条不少")
        expectEqual(settled.dictionary == memo.dictionary, true, "记忆表: 并进表里内容一样")
        expectEqual(settled.settled(keep: { $0.hasPrefix("补") }).count, 400, "记忆表: 只留还认的键")
    }

    // ---- 一轮轮增量刷新跟整份解码一样 ----
    do {
        var rows: [String: Int] = [:]
        for i in 0..<1500 { rows["歌手\(i % 50)|歌\(i)|"] = i }
        func json() -> Data {
            Data(("{" + rows.sorted { $0.key < $1.key }.map { "\"\($0.key)\":{\"ts\":\($0.value),\"cover_url\":\"\($0.value)\"}" }
                .joined(separator: ",") + "}").utf8)
        }
        func content(_ e: EnrichEntries) -> [String: String] { Dictionary(uniqueKeysWithValues: e.map { ($0.key, $0.value.coverURL ?? "") }) }
        var current = EnrichIndexDiff.full(json())!.entries
        var merged = false, sameEveryRound = true
        for round in 0..<12 {
            for i in 0..<60 { rows["歌手\((round * 7 + i) % 50)|歌\((round * 131 + i * 17) % 1500)|"] = round * 1000 + i }
            for i in 0..<5 { rows["歌手\(round)|新\(round)-\(i)|"] = i }
            for k in rows.keys.sorted().prefix(3) { rows[k] = nil }
            guard let next = EnrichIndexDiff.incremental(json(), entries: current)?.entries else { sameEveryRound = false; break }
            merged = merged || next.deltaCount < current.deltaCount
            current = next
            sameEveryRound = sameEveryRound && content(current) == rows.mapValues(String.init) && current.count == rows.count
                && Set(current.keys) == Set(rows.keys) && current.fingerprints == EnrichIndexDiff.fingerprints(of: json())
        }
        expectEqual(sameEveryRound, true, "紧凑条目: 连着增量刷新 12 轮(改、增、删),每轮都跟整份解码一样")
        expectEqual(merged, true, "紧凑条目: 改动攒多了会并回一张表")
        let same = EnrichIndexDiff.incremental(json(), entries: current)
        expectEqual([same?.changedKeys?.count, same?.entries.deltaCount], [0, current.deltaCount], "紧凑条目: 内容没变就原样沿用")
    }
}
