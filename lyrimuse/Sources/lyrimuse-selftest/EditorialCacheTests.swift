import Foundation
import LyrimuseCore

// 简介结论落盘(lyrimuse-editorial-cache.json,18 章决策 54):期限、过期、坏文件、读盘期间取到的、上限,以及各张结论表都走落盘。
// Last.fm 兜底没问成时歇一阵再问(`LastfmEditorialInfo.RetryGate`,05 章决策 203)。
// 由 main.swift 的注册表按组调用。

private typealias C = EditorialNotesDiskCache
private typealias G = LastfmEditorialInfo.RetryGate

private struct Page: Codable, Equatable { let text: String? }
private struct Want { var v: String?; var at: Date; var missing: Bool }

@MainActor
func runEditorialCacheTests() {
    let t0 = Date(timeIntervalSince1970: 2_000_000_000)
    let day: TimeInterval = 86_400

    // ---- 有正文的 30 天、明确没有的 7 天;值在、正文没有的按明确没有算 ----
    do {
        let c = C()
        expectEqual(c.lookup("zh|a|1", as: Page.self, now: t0) == nil, true, "简介落盘: 没记过是 nil")
        c.store("zh|a|1", Page(text: "hi"), now: t0)
        c.store("zh|a|2", Page?.none, now: t0)
        c.store("zh|a|3", Page(text: nil), missing: true, now: t0)
        expectEqual(c.lookup("zh|a|1", as: Page.self, now: t0), .some(Page(text: "hi")), "简介落盘: 取到的值")
        expectEqual(c.lookup("zh|a|2", as: Page.self, now: t0), .some(nil), "简介落盘: 明确没有")
        expectEqual(c.lookup("zh|a|3", as: Page.self, now: t0), .some(Page(text: nil)), "简介落盘: 值在、正文没有的照样读回值")
        let week = t0.addingTimeInterval(7 * day)
        expectEqual(c.lookup("zh|a|1", as: Page.self, now: week), .some(Page(text: "hi")), "简介落盘: 有正文的 7 天还在")
        expectEqual(c.lookup("zh|a|2", as: Page.self, now: week) == nil, true, "简介落盘: 明确没有的 7 天后再问")
        expectEqual(c.lookup("zh|a|3", as: Page.self, now: week) == nil, true, "简介落盘: 正文没有的按明确没有的期限")
        expectEqual(c.lookup("zh|a|1", as: Page.self, now: t0.addingTimeInterval(30 * day)) == nil, true,
                    "简介落盘: 有正文的 30 天后再问")
        expectEqual(c.lookup("zh|a|1", as: [Int].self, now: t0) == nil, true, "简介落盘: 值解不开当没记过")
    }

    // ---- 写盘、读盘:过期的丢掉,坏文件和别的版本当空的 ----
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-editorial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("lyrimuse-editorial-cache.json")
        expectEqual(C.read(url, now: t0).isEmptyForTest, true, "简介落盘: 文件不在当空的")
        let c = C()
        expectEqual(c.snapshotForSave(now: t0) == nil, true, "简介落盘: 没改过不写")
        c.store("zh|a|old", "x", now: t0.addingTimeInterval(-31 * day))
        c.store("zh|a|new", "y", now: t0)
        c.store("zh|a|none", String?.none, now: t0)
        guard let data = c.snapshotForSave(now: t0) else {
            expectEqual(false, true, "简介落盘: 改过要写")
            return
        }
        expectEqual(c.dirty, false, "简介落盘: 写完不再脏")
        c.markDirty()
        expectEqual(c.dirty, true, "简介落盘: 写盘失败可以重标脏")
        expectEqual(c.takeSnapshot(now: t0)?.encoded() != nil, true, "简介落盘: 重标脏后下一次照样整份取快照、编码")
        expectEqual(c.count, 2, "简介落盘: 写盘时去掉过期的")
        expectEqual(C.write(data, to: url), true, "简介落盘: 写盘(目录不在要建)")
        let back = C(C.read(url, now: t0))
        expectEqual(back.lookup("zh|a|new", as: String.self, now: t0), .some("y"), "简介落盘: 读回取到的")
        expectEqual(back.lookup("zh|a|none", as: String.self, now: t0), .some(nil), "简介落盘: 读回明确没有")
        expectEqual(C(C.read(url, now: t0.addingTimeInterval(8 * day))).count, 1, "简介落盘: 读盘时去掉过期的")
        try? Data("{not json".utf8).write(to: url)
        expectEqual(C.read(url, now: t0).isEmptyForTest, true, "简介落盘: 解不开当空的")
        try? Data(#"{"version":99,"entries":{"zh|a|new":{"v":"\"y\"","at":2000000000}}}"#.utf8).write(to: url)
        expectEqual(C.read(url, now: t0).isEmptyForTest, true, "简介落盘: 别的版本当空的")
    }

    // ---- 读盘期间刚取到的留着;超过上限丢最早取到的 ----
    do {
        let disk = C()
        disk.store("zh|a|1", "disk", now: t0)
        disk.store("zh|a|2", "disk", now: t0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-editorial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cache.json")
        if let data = disk.snapshotForSave(now: t0) { C.write(data, to: url) }
        let live = C()
        live.store("zh|a|1", "fresh", now: t0)
        live.merge(C.read(url, now: t0))
        expectEqual(live.lookup("zh|a|1", as: String.self, now: t0), .some("fresh"), "简介落盘: 读盘期间取到的不被盘上旧的盖掉")
        expectEqual(live.lookup("zh|a|2", as: String.self, now: t0), .some("disk"), "简介落盘: 盘上别的并进来")

        let big = C()
        for i in 0...C.maxEntries {
            big.store("k\(i)", i, now: t0.addingTimeInterval(TimeInterval(i)))
        }
        _ = big.snapshotForSave(now: t0.addingTimeInterval(TimeInterval(C.maxEntries)))
        expectEqual(big.count, C.maxEntries, "简介落盘: 超过上限丢掉多出来的")
        expectEqual(big.lookup("k0", as: Int.self, now: t0) == nil, true, "简介落盘: 丢的是最早取到的")
    }

    // ---- 映射表存法跟普通字典逐步对照:记、改、过期、存盘、重读,查到的和文件里的都一样 ----
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-editorial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cache.json")
        var rng = SeededGenerator(seed: 54)
        var want: [String: Want] = [:]
        var c = C()
        var now = t0
        let texts = ["", "引号\" 反斜杠\\ 换行\n", "emoji 🎧", "é", String(repeating: "长", count: 3000), "</script>\u{2028}"]
        var differs = 0, fileDiffers = 0, mostUnsettled = 0
        func alive(_ w: Want) -> Bool { now.timeIntervalSince(w.at) < (w.missing ? 7 : 30) * day }
        for round in 0..<12 {
            for _ in 0..<150 {
                let key = "zh|页|\(Int.random(in: 0..<900, using: &rng))"
                let v = Int.random(in: 0..<4, using: &rng) == 0 ? nil : texts.randomElement(using: &rng)! + "\(round)"
                let missing = v == nil || Int.random(in: 0..<5, using: &rng) == 0
                c.store(key, v, missing: missing, now: now)
                want[key] = Want(v: v, at: now, missing: missing)
            }
            guard let data = c.snapshotForSave(now: now) else { differs += 1; continue }
            mostUnsettled = max(mostUnsettled, c.unsettledCount)
            C.write(data, to: url)
            let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let entries = file?["entries"] as? [String: [String: Any]] ?? [:]
            let live = want.filter { alive($0.value) }
            if file?["version"] as? Int != 1 || Set(entries.keys) != Set(live.keys) { fileDiffers += 1 }
            for (k, w) in live where entries[k]?["at"] as? Double != w.at.timeIntervalSince1970
                || (entries[k]?["m"] as? Bool ?? false) != (w.missing && w.v != nil) || (entries[k]?["v"] == nil) != (w.v == nil) {
                fileDiffers += 1
            }
            if round % 4 == 3 { c = C(C.read(url, now: now)) }
            now = now.addingTimeInterval(3 * day)
            for i in 0..<900 {
                let key = "zh|页|\(i)"
                let got = c.lookup(key, as: String.self, now: now)
                let expected: String?? = want[key].flatMap { alive($0) ? .some($0.v) : nil }
                if got != expected { differs += 1 }
            }
        }
        expectEqual([differs, fileDiffers], [0, 0], "简介落盘: 映射表存法跟普通字典逐步对照,查到的和写出的文件都一样")
        expectEqual(mostUnsettled <= 64, true, "简介落盘: 新记的攒多了并进映射表")
    }

    // ---- 取快照之后又记下的,换上排好的那份时留着 ----
    do {
        let c = C()
        for i in 0..<100 { c.store("k\(i)", "old", now: t0) }
        guard let snapshot = c.takeSnapshot(now: t0), let settled = snapshot.settled() else {
            expectEqual(false, true, "简介落盘: 一百条新记的要重排")
            return
        }
        c.store("k1", "new", now: t0)
        c.store("k100", "new", now: t0)
        c.adopt(settled, from: snapshot)
        expectEqual([c.count, c.unsettledCount], [101, 2], "简介落盘: 换上之后只剩取快照之后记的没并")
        expectEqual([c.lookup("k0", as: String.self, now: t0), c.lookup("k1", as: String.self, now: t0),
                     c.lookup("k100", as: String.self, now: t0)], [.some("old"), .some("new"), .some("new")],
                    "简介落盘: 取快照之后记下的不被换掉")
        expectEqual(c.dirty, true, "简介落盘: 取快照之后记下的下一次还要写")
    }

    // ---- Last.fm 兜底没问成:key 被拒时所有键歇一小时,别的失败只歇这个键 10 分钟,问成了清掉 ----
    do {
        // 歌词窗口开着放一首:换歌那一拍、消费方来要、引擎写缓存(设备封面 3 / 8 / 16 秒、补全、本地文件跟随……)各重查一次,
        // 每次重查都问歌曲、专辑、歌手三张卡。
        let refreshes: [TimeInterval] = [0, 1, 3, 8, 16, 30, 45, 60, 120, 300, 600, 900, 1800, 3000, 3599]
        let keys = ["track|a|t", "album|a|al", "artist|a"]
        var gate = G()
        var asked: [String: Int] = [:]
        for s in refreshes {
            // 三张卡同一拍一起发,回来时才记失败。
            let due = keys.filter { gate.mayAsk($0, now: t0.addingTimeInterval(s)) }
            for key in due { asked[key, default: 0] += 1 }
            for key in due { gate.noteFailure(key, keyRejected: true, now: t0.addingTimeInterval(s + 0.3)) }
        }
        expectEqual(asked, ["track|a|t": 1, "album|a|al": 1, "artist|a": 1], "Last.fm 兜底 403(要 Pro): 一小时里重查 15 次,每张卡只问一次")
        expectEqual([gate.mayAsk("track|b|other", now: t0.addingTimeInterval(1800)), gate.mayAsk("track|a|t", now: t0.addingTimeInterval(3600.3)),
                     gate.mayAsk("album|a|al", now: t0.addingTimeInterval(3600.3))], [false, true, true],
                    "Last.fm 兜底 403: 换了歌照样歇,歇满 recheck 再问")
        expectEqual(LastfmKeyPolicy.recheck, 3600, "Last.fm 兜底 403: 歇的时长同引擎只读请求")

        var net = G()
        net.noteFailure("track|a|t", keyRejected: false, now: t0)
        expectEqual([net.mayAsk("track|a|t", now: t0.addingTimeInterval(599)), net.mayAsk("album|a|al", now: t0.addingTimeInterval(1)),
                     net.mayAsk("track|a|t", now: t0.addingTimeInterval(G.failureRetry))], [false, true, true],
                    "Last.fm 兜底 网络失败: 只歇这一个键 10 分钟")
        net.noteFailure("album|a|al", keyRejected: true, now: t0.addingTimeInterval(10))
        net.noteAnswered("album|a|al")
        expectEqual([net.mayAsk("artist|a", now: t0.addingTimeInterval(11)), net.mayAsk("track|a|t", now: t0.addingTimeInterval(11))],
                    [true, false], "Last.fm 兜底: 问成了撤掉整体歇着,别的键自己的记录留着")
    }

    // ---- 源码契约:简介的各张结论表都走落盘,键带界面语言 ----
    do {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let store = FileIO.readString(ui.appendingPathComponent("EditorialNotes.swift")) ?? ""
        let disk = FileIO.readString(ui.appendingPathComponent("EditorialNotesDisk.swift")) ?? ""
        for name in ["albumPages", "artistCards", "lastfmCards", "sodaIntros", "youtubeMusicAlbums", "youtubeMusicArtistTexts",
                     "qqSongTexts", "neteaseSongs", "neteaseCards", "neteaseAlbumTexts"] {
            expectEqual(store.contains("private let \(name) = EditorialMemo<"), true, "简介落盘: \(name) 走落盘")
        }
        expectEqual(disk.contains("\"\\(L10n.current)|\\(namespace)|\\(key)\""), true, "简介落盘: 落盘的键带界面语言")
        expectEqual(store.contains("        EditorialDisk.load()\n"), true, "简介落盘: 简介开始用时读盘")
        expectEqual(disk.contains("guard let snapshot = cache.takeSnapshot() else { return }"), true, "简介落盘: 主线程只取快照")
        expectEqual(disk.contains("let ok = snapshot.encoded().map { EditorialNotesDiskCache.write($0, to: url) } ?? false"), true,
                    "简介落盘: 整份编码在写盘队列上做")
        expectEqual(disk.contains("guard merged else {"), true, "简介落盘: 盘上那份没并进来时不写,免得盖掉旧文件")
        let card = sourceBody("private func lastfmCard(key: String", in: store)
        expectEqual([sourceHas(card, "guard !lastfmInFlight.contains(key) else { return }\nguard lastfmRetry.mayAsk(key, now: Date()) else {"),
                     sourceHas(card, "guard stats.credentialUser != nil else { return }\nself.lastfmRetry.noteFailure(key, keyRejected: stats.keyRejected, now: Date())"),
                     sourceHas(card, "self.lastfmRetry.noteAnswered(key)\nlet card = text.isEmpty ? nil : make(text)\nself.lastfmCards[key] = .some(card)"),
                     card.components(separatedBy: "LastfmStatsService.shared").count - 1 == 1],
                    [true, true, true, true],
                    "Last.fm 兜底 接线: 问之前看歇没歇、发出去没问成才记(没连账号不记)、问成了清掉再落盘")
    }
}

private extension EditorialNotesDiskCache.Contents {
    var isEmptyForTest: Bool { EditorialNotesDiskCache(self).count == 0 }
}
