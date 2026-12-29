import AppKit
import Foundation
import os
import LyrimuseCore

private final class Counter: @unchecked Sendable { var n = 0 }

private final class Flags: @unchecked Sendable { var readOnMain: Bool?; var applied: [Int] = [] }

private final class Seen: @unchecked Sendable { var finished: [Int] = [] }

private final class Threads: @unchecked Sendable {
    let lock = NSLock()
    var onMain: [Bool] = []
    func add(_ v: Bool) { lock.lock(); onMain.append(v); lock.unlock() }
}

private final class Runs: @unchecked Sendable { var order: [Int] = []; var inScope: [Bool] = []; var onMain: [Bool] = [] }

private final class NestedLoopBox: @unchecked Sendable { var direct: Bool?; var viaNextTurn: Bool?; var viaRun: Bool?; var result: Int? }

// 行为:Core Text 在后台读的那份跟 NSFontManager 的逐项一致(族名、顺序、本地化名)。
private final class SystemFontsBox: @unchecked Sendable { var snapshot: SystemFontFamilies.Snapshot?; var onMain: Bool? }

// 主线程上的同步 I/O、异常守卫、运行环境(14 章决策 194「同类第二轮」、15 章决策 104 / 110)。
// 行为测 Core 里的复用件,App 目标里的接线按源码契约钉住:读取器只在后台那一处被读,旧写法回来这里就红。
func runMainThreadIOTests() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let repo = sources.deletingLastPathComponent().deletingLastPathComponent()
    func app(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + rel), encoding: .utf8)) ?? "" }
    func core(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/" + rel), encoding: .utf8)) ?? "" }
    func repoText(_ rel: String) -> String { (try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-mainthread-io-\(getpid())-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    /// 主线程上转 run loop,直到 `done` 为真或超时。
    func spin(until done: () -> Bool, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    do {
        print("\n== 主线程 I/O:mtime 与按 mtime 缓存的状态文件 ==")
        let url = tmp.appendingPathComponent("status.json")
        expectEqual(FileIO.modificationDate(url), nil, "mtime: 文件不在是 nil")
        try? Data("1".utf8).write(to: url)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        try? FileManager.default.setAttributes([.modificationDate: first], ofItemAtPath: url.path)
        expectEqual(FileIO.modificationDate(url), first, "mtime: 读到文件的修改时间")
        let second = first.addingTimeInterval(60)
        try? FileManager.default.setAttributes([.modificationDate: second], ofItemAtPath: url.path)
        expectEqual(FileIO.modificationDate(url), second, "mtime: 同一个 URL 再问一次读到新值(不吃 URL 对象的资源值缓存)")

        let parses = Counter()
        let file = MTimeCachedFile(url: url) { data -> String? in
            parses.n += 1
            return String(data: data, encoding: .utf8)
        }
        expectEqual(file.read(), "1", "按 mtime 缓存: 第一次读解")
        expectEqual(file.read(), "1", "按 mtime 缓存: 没变再读")
        expectEqual(parses.n, 1, "按 mtime 缓存: 没变不重解")
        try? Data("2".utf8).write(to: url)
        try? FileManager.default.setAttributes([.modificationDate: second.addingTimeInterval(60)], ofItemAtPath: url.path)
        expectEqual(file.read(), "2", "按 mtime 缓存: mtime 变了重读")
        try? FileManager.default.removeItem(at: url)
        expectEqual(file.read(), nil, "按 mtime 缓存: 文件删了是 nil")
    }

    do {
        print("\n== 主线程 I/O:FileIO.modificationDate / fileStat 跟 attributesOfItem 逐位相同(14 章决策 327) ==")
        let fm = FileManager.default
        let dir = tmp.appendingPathComponent("stat")
        let target = dir.appendingPathComponent("target.json"), link = dir.appendingPathComponent("link.json")
        let dangling = dir.appendingPathComponent("dangling.json"), sealed = dir.appendingPathComponent("sealed")
        try? fm.createDirectory(at: sealed, withIntermediateDirectories: true)
        try? Data("12345".utf8).write(to: target)
        try? Data().write(to: sealed.appendingPathComponent("inner"))
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000.123456789)], ofItemAtPath: target.path)
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        try? fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: dir.appendingPathComponent("gone").path)
        chmod(sealed.path, 0)
        defer { chmod(sealed.path, 0o755) }
        func viaAttributes(_ u: URL) -> [String] {
            guard let a = try? fm.attributesOfItem(atPath: u.path) else { return ["nil"] }
            return ["\((a[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate.bitPattern ?? 0)",
                    "\((a[.size] as? NSNumber)?.intValue ?? -1)", "\(a[.type] as? FileAttributeType == .typeRegular)"]
        }
        func viaFileStat(_ u: URL) -> [String] {
            guard let s = FileIO.fileStat(u) else { return ["nil"] }
            return ["\(s.modified.timeIntervalSinceReferenceDate.bitPattern)", "\(s.size)", "\(s.isRegularFile)"]
        }
        func viaModificationDate(_ u: URL) -> String {
            FileIO.modificationDate(u).map { "\($0.timeIntervalSinceReferenceDate.bitPattern)" } ?? "nil"
        }
        for (name, u) in [("普通文件", target), ("软链接", link), ("悬空软链接", dangling), ("不存在", dir.appendingPathComponent("none")),
                          ("目录", sealed), ("读不到", sealed.appendingPathComponent("inner"))] {
            let expected = viaAttributes(u)
            expectEqual(viaFileStat(u), expected, "stat 对照: \(name) 的 fileStat 三项同 attributesOfItem")
            expectEqual(viaModificationDate(u), expected[0], "stat 对照: \(name) 的 modificationDate 同 attributesOfItem")
        }
        expectEqual([FileIO.fileStat(link)?.isRegularFile, FileIO.fileStat(target)?.isRegularFile], [false, true],
                    "stat 对照: 不跟软链接,指向普通文件的软链接本身不算普通文件")
        expectEqual(FileIO.modificationDate(link) != FileIO.modificationDate(target) && FileIO.fileStat(link)?.size != 5, true,
                    "stat 对照: 软链接取的是链接自己的修改时间和大小")
        expectEqual(FileIO.fileStat(dir.appendingPathComponent("none")) == nil && FileIO.fileStat(sealed.appendingPathComponent("inner")) == nil,
                    true, "stat 对照: 不存在、读不到都是 nil")
        // 真实文件的纳秒级 mtime:引擎服务的二进制指纹按毫秒持久化,末位差了会被当成换过二进制。
        let walker = fm.enumerator(at: sources, includingPropertiesForKeys: nil)
        var checked = 0, mismatched: [String] = []
        while let u = walker?.nextObject() as? URL, checked < 400 {
            checked += 1
            let expected = viaAttributes(u)
            if viaFileStat(u) != expected || viaModificationDate(u) != expected[0] { mismatched.append(u.lastPathComponent) }
        }
        expectEqual(checked > 100 ? mismatched : ["只扫到 \(checked) 个"], [], "stat 对照: 源码树里的真实文件逐位相同")
    }

    do {
        print("\n== 主线程 I/O:单飞的后台读 ==")
        MainActor.assumeIsolated {
            let reads = SingleFlightBackgroundRead<Int>()
            let gate = DispatchSemaphore(value: 0)
            let flags = Flags()
            let started = reads.start(read: {
                flags.readOnMain = Thread.isMainThread
                gate.wait()
                return 1
            }) { flags.applied.append($0) }
            let second = reads.start(read: { 2 }) { flags.applied.append($0) }
            expectEqual([started, second, reads.isInFlight], [true, false, true], "单飞: 上一次没回来时不再派")
            gate.signal()
            spin(until: { !reads.isInFlight })
            expectEqual(flags.applied, [1], "单飞: 回主线程交结果")
            expectEqual(flags.readOnMain, false, "单飞: 读在后台线程上")

            reads.start(read: {
                gate.wait()
                return 3
            }) { flags.applied.append($0) }
            reads.invalidate()
            gate.signal()
            spin(until: { !reads.isInFlight })
            expectEqual(flags.applied, [1], "单飞: 作废之后回来的那次不采用")
            expectEqual(reads.start(read: { 4 }) { flags.applied.append($0) }, true, "单飞: 作废的那次回来后能再派")
            spin(until: { !reads.isInFlight })
            expectEqual(flags.applied, [1, 4], "单飞: 再派的照常采用")
        }
    }

    do {
        print("\n== 主线程 I/O:冷启动的整份歌词缓存在后台解,主线程只等头一回(02 章决策 304) ==")
        MainActor.assumeIsolated {
            let seen = Seen()
            let gate = DispatchSemaphore(value: 0), asked = DispatchSemaphore(value: 0)
            let slow = BoundedWaitBackgroundWork<Int>(work: {
                gate.wait()
                return 7
            }) { seen.finished.append($0) }
            // 活在两次都问完后才放行,最迟 30 秒自己放行:头一回等到做完、或第二回又等 60 秒的话,拿到的是 7 不是 nil。
            DispatchQueue.global().async {
                _ = asked.wait(timeout: .now() + 30)
                gate.signal()
            }
            let firstResult = slow.result(firstWait: 0.05)
            let secondResult = slow.result(firstWait: 60)
            asked.signal()
            expectEqual([firstResult, secondResult], [nil, nil], "后台活: 没做完时拿不到结果,头一回最多等 firstWait,之后不再等")
            spin(until: { !seen.finished.isEmpty })
            expectEqual([seen.finished, [slow.result(firstWait: 0) ?? -1]], [[7], [7]], "后台活: 做完回主线程交一次,之后问得到结果")
            expectEqual(slow.ranOnMain, false, "后台活: 活在后台线程上跑")
            let fast = BoundedWaitBackgroundWork<Int>(work: { 8 }) { seen.finished.append($0) }
            expectEqual(fast.result(firstWait: 3), 8, "后台活: 头一回问时等得到就当场拿到(首帧照旧有词)")
            spin(until: { seen.finished.count == 2 })
            expectEqual(seen.finished, [7, 8], "后台活: 主线程已经等到过,做完照样回主线程交一次")
        }
        let reader = core("Local/EnrichCacheReader.swift")
        expectEqual(reader.contains("decodeSynchronously"), false, "冷启动解码(契约): 主线程同步整份解码那条路不在了")
        let wholeDecode = "FileIO.decodeJSON([String: EnrichCacheEntry].self"
        let start = sourceBody("private static func startColdDecode() -> ColdDecode? {", in: reader)
        let work = start.components(separatedBy: "BoundedWaitBackgroundWork<ColdDecoded>(work: {").dropFirst().first ?? ""
        expectEqual(sourceCount(reader, wholeDecode) == 1 && sourceCount(work, wholeDecode) == 1, true,
                    "冷启动解码(契约): 整份解码只有一处,在后台那一段里(封面预备跟着它,不另解一份)")
        expectEqual(sourceHas(sourceBody("private static func finishColdDecode(", in: reader), "defer { buildMissingIndexes() }"), true,
                    "冷启动解码(契约): 解码结果先交,索引随后在后台建")
        expectEqual(sourceHas(sourceBody("public static func refreshIfNeeded()", in: reader),
                              "if cachedEntries == nil && !releasedUnderMemoryPressure {\ndecodeColdStart()")
                    && sourceHas(sourceBody("private static func decodeColdStart()", in: reader),
                                 "run.work.result(firstWait: coldDecodeFirstWait)"),
                    true, "冷启动解码(契约): 每拍轮询的冷启动那一支走后台解码,主线程只等头一回")
        expectEqual(EnrichCacheReader.coldDecodeFirstWait + MainActor.assumeIsolated { EnrichCacheReader.lookupIndexFirstWait } < MainThreadWatchdog.sampleAfter,
                    true, "冷启动解码: 主线程等解码、等宽松索引的上限加起来不够看门狗起采,都等满也不算卡顿")
        expectEqual(sourceHas(sourceBody("public static func computeLocalAliasTables() async -> LocalAliasTables? {", in: reader),
                              "await aliasRecompute.value(ready: { cachedAliasTables }, generation: { aliasTablesGeneration }, compute: deriveAliasTables)"),
                    true, "别名表(契约): 同一时刻只算一份")
        MainActor.assumeIsolated { checkSharedRecompute() }
        let aliases = sourceBody("private static func deriveAliasTables() async -> LocalAliasTables? {", in: reader)
        let aliasesBackground = aliases.components(separatedBy: "await Task.detached(priority: .utility) {")
        expectEqual(aliasesBackground.count == 2 && !aliasesBackground[0].contains("ArtistIdentityCaches.load(")
                    && aliasesBackground[1].contains("caches: ArtistIdentityCaches.load()"), true,
                    "别名表(契约): 三份 MusicBrainz 歌手缓存在后台那一段里读,主线程只看 stamp")
    }

    do {
        print("\n== 主线程 I/O:播放状态写盘 ==")
        let threads = Threads()
        let url = tmp.appendingPathComponent("playback.json")
        let writer = PlaybackStateFileWriter(url: url) { threads.add($0) }
        for i in 1...30 { writer.write(Data("seq \(i)".utf8)) }
        writer.flush()
        expectEqual((try? String(contentsOf: url, encoding: .utf8)) ?? "", "seq 30", "播放状态写盘: 按交来的顺序写,最后一份留在盘上")
        threads.lock.lock()
        let onMain = threads.onMain
        threads.lock.unlock()
        expectEqual(onMain.count, 30, "播放状态写盘: flush 返回时交来的都写完了")
        expectEqual(onMain.contains(true), false, "播放状态写盘: 不在主线程上写")
        let file = core("Local/PlaybackStateFile.swift")
        let publisher = sourceBody("public final class PlaybackStatePublisher", in: file)
        expectEqual(sourceHas(sourceBody("private func write(_ content: PlaybackStateFile.Content, now: Date)", in: publisher),
                              "fileWriter?.write(data)")
                    && !publisher.contains("data.write(to: PlaybackStateFile.url"), true,
                    "播放状态写盘(契约): 发布器把编码好的记录交给写盘队列,自己不写文件")
        expectEqual(sourceHas(sourceBody("public func markExiting()", in: publisher), "write(.exiting, now: Date())\nfileWriter?.flush()"), true,
                    "播放状态写盘(契约): 退出时等「App 要走了」那份写完")
    }

    do {
        print("\n== 主线程 I/O:歌词缓存的盘上状态在后台取好(14 章决策 252) ==")
        MainActor.assumeIsolated {
            let hint = EnrichCacheReader.diskHint
            let disk = DispatchQueue.global(qos: .utility).sync { EnrichCacheReader.readDiskState(hint: hint) }
            @MainActor func mainReads() -> Int { ((EnrichCacheReader.debugState["diskReads"] as? [String: Int]) ?? [:])["main"] ?? -1 }
            let before = mainReads()
            let first = EnrichCacheReader.withDiskState(disk) {
                (EnrichCacheReader.decodedContentVersion, EnrichCacheReader.fileModificationDate)
            }
            let second = EnrichCacheReader.withDiskState(disk) {
                (EnrichCacheReader.decodedContentVersion, EnrichCacheReader.fileModificationDate)
            }
            expectEqual(first.0 == second.0 && first.1 == second.1, true, "盘上状态: 同一份取好的状态,段里读到的版本和 mtime 一样")
            expectEqual(mainReads(), before, "盘上状态: 段里不在主线程读单条快照 / 待落盘条目")
        }
        let reader = core("Local/EnrichCacheReader.swift")
        expectEqual(sourceHas(reader, "public nonisolated static func readDiskState(hint: DiskHint) -> DiskState {"), true,
                    "盘上状态(契约): 取状态的函数不隔离在主线程上,能在后台队列调")
        for sig in ["private static func freshPlayingEntry() ->", "private static func playingSnapshot(forExactKey key: String) ->",
                    "private static func freshPendingEntries() ->"] {
            let body = sourceBody(sig, in: reader)
            expectEqual(!body.isEmpty && sourceHas(body, "guard scopedDisk == nil, let file = read")
                        && !sourceHas(body, "FileIO.read(") && !sourceHas(body, "mtime(of:"), true,
                        "盘上状态(契约): \(sig) 在段里只用后台取好的,不 stat、不 open")
        }
        let source = sourceBody("private static func currentSource() ->", in: reader)
        expectEqual(sourceHas(source, "let main = diskMTime(cacheURL)") && sourceHas(source, "let idx = diskMTime(indexURL)")
                    && !sourceHas(source, "mtime(of:"), true, "盘上状态(契约): 主缓存、索引的 mtime 走 diskMTime")
        expectEqual(sourceHas(sourceBody("private static func indexIsMainCache() -> Bool", in: reader),
                              "let inodes = scopedDisk.map { ($0.index.inode, $0.cache.inode) }"), true,
                    "盘上状态(契约): 索引和主缓存是不是同一个文件,段里用取好的 inode")
        let poll = sourceBody("private func poll() {", in: core("Local/LocalPlaybackSource.swift"))
        expectEqual(sourceCount(poll, "EnrichCacheReader.readDiskState(hint: diskHint)"), 2,
                    "播放轮询(契约): 真播放和模拟播放两条路都在 pollQueue 上取缓存状态")
        if let enter = poll.range(of: "diskScope = EnrichCacheReader.enterDiskState(disk)"),
           let apply = poll.range(of: "self.apply(self.holdingPausedSeek(snapshot") {
            expectEqual(enter.lowerBound < apply.lowerBound, true, "播放轮询(契约): apply 之前交进取好的状态")
        } else {
            expectEqual(true, false, "播放轮询(契约): 找不到 enterDiskState / apply(snapshot)")
        }
        expectEqual(sourceHas(poll, "defer { self.finishPoll() if let diskScope { EnrichCacheReader.leaveDiskState(diskScope) } }"), true,
                    "播放轮询(契约): 收尾(含 finishPoll)之后才退出,任何一条 return 都退得出来")
        let stats = sourceBody("func refreshLocalCachesOnAdvance()", in: app("Settings/LastfmStatsService.swift"))
        expectEqual(sourceHas(stats, "cacheDiskReads.start(read: { EnrichCacheReader.readDiskState(hint: hint) })")
                    && sourceHas(stats, "EnrichCacheReader.withDiskState(disk) {")
                    && !sourceHas(stats.components(separatedBy: "cacheDiskReads.start").first ?? "", "EnrichCacheReader.decodedContentVersion"), true,
                    "Last.fm 统计(契约): 5 秒那一拍先在后台取缓存状态,回主线程在段里比版本")
        let watcher = app("LyricsManager/LyricsImportLibrary.swift")
        let scan = sourceBody("private func scan() async {", in: watcher)
        expectEqual(sourceHas(scan, "await Task.detached(priority: .utility) { Self.inspect(folder: folder, lyricsDir: lyricsDir, stateURL: stateURL) }.value")
                    && sourceHas(scan, "await Task.detached(priority: .utility) { FileIO.write(data, to: stateURL) }.value")
                    && sourceHas(scan, "Task.detached(priority: .utility) { LyricsBatchImport.discard(staging) }")
                    && !sourceHas(scan, "FileIO.read(") && !sourceHas(scan, "fileExists(") && !sourceHas(scan, "overlapsLyricsFolder(folder)"), true,
                    "监视文件夹(契约): 查文件夹、读写状态文件、删暂存都在后台")
        expectEqual(sourceHas(sourceBody("nonisolated private static func inspect(", in: watcher),
                              "guard FileManager.default.fileExists(atPath: folder.path) else { return .missing }"), true,
                    "监视文件夹(契约): 文件夹在不在在后台查")
    }

    do {
        print("\n== 主线程 I/O:换歌后的封面补查先在后台取缓存状态(14 章决策 292) ==")
        MainActor.assumeIsolated {
            let runs = Runs()
            @MainActor func mainReads() -> Int { ((EnrichCacheReader.debugState["diskReads"] as? [String: Int]) ?? [:])["main"] ?? -1 }
            let before = mainReads()
            for i in 1...5 {
                EnrichCacheReader.withBackgroundDiskState {
                    runs.order.append(i)
                    runs.inScope.append(EnrichCacheReader.isInDiskState)
                    runs.onMain.append(Thread.isMainThread)
                    _ = EnrichCacheReader.decodedContentVersion
                }
            }
            expectEqual(runs.order.isEmpty, true, "后台取状态: 调用当场不跑,主线程不等取状态")
            spin(until: { runs.order.count == 5 })
            expectEqual(runs.order, [1, 2, 3, 4, 5], "后台取状态: 按调用顺序回主线程跑")
            expectEqual(runs.inScope.allSatisfy { $0 } && runs.onMain.allSatisfy { $0 }, true, "后台取状态: 在主线程、在取好的状态段里跑")
            expectEqual(EnrichCacheReader.isInDiskState, false, "后台取状态: 跑完退出段")
            expectEqual(mainReads(), before, "后台取状态: 段里不在主线程读单条快照 / 待落盘条目")
        }
        let reader = core("Local/EnrichCacheReader.swift")
        let entry = sourceBody("public static func withBackgroundDiskState(", in: reader)
        expectEqual(sourceHas(entry, "backgroundDiskQueue.async { let state = readDiskState(hint: hint) DispatchQueue.main.async {")
                    && sourceHas(entry, "withDiskState(state, body)"), true,
                    "后台取状态(契约): 在串行后台队列上取状态,回主线程进段")
        let coordinator = app("PlaybackCoordinator.swift")
        expectEqual(sourceCount(coordinator, "EnrichCacheReader.withBackgroundDiskState {"), 5,
                    "封面补查(契约): 换歌、占位图、缓存换代、高清图换了、Spotify 原图这五条防抖后的补查都先在后台取状态")
        expectEqual(sourceHas(coordinator, ".sink { [weak self] _, _, _, _ in EnrichCacheReader.withBackgroundDiskState { [weak self] in self?.refreshInferredIdentity() self?.refreshHighResCover()")
                    && sourceHas(coordinator, ".sink { [weak self] _ in EnrichCacheReader.withBackgroundDiskState { [weak self] in self?.refreshInferredIdentity() self?.refreshHighResCover(onlyIfMissing: true)"),
                    true, "封面补查(契约): 换歌、缓存换代那两条在后台取好的状态段里查")
    }

    do {
        print("\n== 主线程 I/O:状态观察器只在后台读 ==")
        let lb = app("Settings/ListenBrainzSubmitStatusWatcher.swift")
        let relay = app("Settings/RelayPushStatusWatcher.swift")
        expectEqual(appCodeOccurrences(of: "ListenBrainzSubmitStatus.parse") == ["lyrimuse/Settings/ListenBrainzSubmitStatusWatcher.swift"]
                    && sourceHas(lb, "MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzSubmitStatus.fileName)")
                    && sourceHas(lb, "MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzRetryQueue.fileName)")
                    && sourceHas(lb, "MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzReceipts.fileName)")
                    && sourceHas(sourceBody("func refresh()", in: lb), "reads.start(read: { (file.read(), retryFile.read() ?? [], receiptsFile.read()) })"), true,
                    "ListenBrainz 状态(契约): 状态文件和待重发队列只在观察器的后台读里读")
        expectEqual(sourceHas(app("Settings/ListenBrainzAuthNotifier.swift"), "watcher.$fileInfo.combineLatest(watcher.$loaded) .filter { $0.1 }"), true,
                    "ListenBrainz 状态(契约): 通知等第一次读落下再看,读到之前的 nil 不撤通知")
        expectEqual(appCodeOccurrences(of: "RelayPushStatus.parse") == ["lyrimuse/Settings/RelayPushStatusWatcher.swift"]
                    && sourceHas(sourceBody("func refresh()", in: relay), "reads.start(read: { file.read() })"), true,
                    "网页推送状态(契约): 只在观察器的后台读里读文件")
        let monitor = app("Settings/LyricsWordFormatSwitchMonitor.swift")
        expectEqual(appCodeOccurrences(of: "LyricsWordFormatSwitch.current") == ["lyrimuse/Settings/LyricsWordFormatSwitchMonitor.swift"]
                    && sourceHas(sourceBody("private func poll()", in: monitor), "reads.start(read: { LyricsWordFormatSwitch.current })")
                    && sourceHas(sourceBody("private func stop()", in: monitor), "reads.invalidate()"), true,
                    "逐字格式切换(契约): 状态文件在后台读,停下时作废还在飞的那次")
        expectEqual(sourceHas(app("Settings/DebugDeepLinks.swift"),
                              "if state == \"poll\" {\nLyricsWordFormatSwitchMonitor.shared.requested("), true,
                    "逐字格式切换(契约): debug/word-format-switch?state=poll 走真实轮询")
        let backfill = app("Settings/ScrobbleBackfillService.swift")
        expectEqual(sourceHas(sourceBody("func runBackfill(", in: backfill),
                              "await Task.detached(priority: .utility) { FileIO.decodeJSON(Progress.self, from: progressURL) }.value"), true,
                    "补提交进度(契约): 进度文件在后台读解")
        expectEqual(appCodeOccurrences(of: "attributesOfItem"),
                    ["LyrimuseCore/Util/HomeFolderAccess.swift", "LyrimuseCore/Util/StorageMigration.swift"],
                    "mtime(守卫): 只取修改时间、大小、类型的走 FileIO.modificationDate / FileIO.fileStat,不用每次查属主属组名的 attributesOfItem;"
                        + "只剩要属主名(主目录权限体检)和权限位(存储迁移)的两处(14 章决策 327)")
        let enrichReader = core("Local/EnrichCacheReader.swift")
        expectEqual(!sourceHas(enrichReader, "FileManager.default.attributesOfItem")
                    && sourceHas(sourceBody("private nonisolated static func mtime(of url: URL) -> Date?", in: enrichReader), "FileIO.modificationDate(url)")
                    && sourceHas(sourceBody("private nonisolated static func fileStat(_ url: URL) -> DiskState.Stat", in: enrichReader),
                                 "DiskState.Stat(mtime: mtime(of: url), inode: inode(of: url))"), true,
                    "mtime(契约): 歌词缓存几份文件的 mtime 都走 FileIO.modificationDate、inode 走 lstat,不用每次查属主属组名的 attributesOfItem")
    }

    do {
        print("\n== 主线程 I/O:Last.fm 统计 ==")
        let stats = app("Settings/LastfmStatsService.swift")
        let initBody = sourceBody("private init() {", in: stats)
        expectEqual(sourceHas(initBody, "loadPersistedState()") && !sourceHas(initBody, "loadSnapshot()") && !sourceHas(initBody, "loadRecentPageCache()"), true,
                    "Last.fm 统计(契约): 启动时不在主线程上读快照和翻页缓存")
        let load = sourceBody("private func loadPersistedState()", in: stats)
        expectEqual(sourceHas(load, "Task.detached(priority: .utility)") && sourceHas(load, "Self.readSnapshot(snapshotURL)")
                    && sourceHas(load, "Self.readRecentPageCache(pagesURL)"), true,
                    "Last.fm 统计(契约): 快照和翻页缓存在后台读解")
        let finish = sourceBody("private func finishPersistedLoad(", in: stats)
        let order = ["applySnapshot(snapshot)", "applyRecentPageCache(pages)", "pollFeedFile()"].map { finish.range(of: $0)?.lowerBound }
        expectEqual(order.allSatisfy { $0 != nil } && order[0]! < order[1]! && order[1]! < order[2]!, true,
                    "Last.fm 统计(契约): 先快照、再翻页缓存、最后才读 feed")
        expectEqual(sourceHas(sourceBody("private func applySnapshot(_ snap: StatsSnapshot)", in: stats),
                              "guard fetchedAt.isEmpty, overview == nil, recent.isEmpty else {"), true,
                    "Last.fm 统计(契约): 快照晚于线上数据到达时不拿旧的去盖")
        let poll = sourceBody("private func pollFeedFile()", in: stats)
        expectEqual(sourceHas(poll, "guard persistedStateLoaded, credentials != nil else { return }")
                    && sourceHas(poll, "feedReads.start(read: { Self.readFeed(url, ifChangedFrom: known) })")
                    && !sourceHas(poll, "FileIO.read("), true,
                    "Last.fm 统计(契约): feed 的 stat、读、解在后台,主线程只 ingest")
        expectEqual(sourceHas(sourceBody("func resetAll()", in: stats), "feedReads.invalidate()"), true,
                    "Last.fm 统计(契约): 换账号时作废还在飞的 feed 读")
    }

    do {
        print("\n== 主线程 I/O:钥匙串、登录项、iCloud、目录检查、壁纸 ==")
        let delegate = app("AppDelegate.swift")
        let willFinish = sourceBody("func applicationWillFinishLaunching(_ notification: Notification)", in: delegate)
        expectEqual(sourceHas(willFinish, "terminateOlderInstances()"), true, "钥匙串(契约): 找得到启动那段")
        expectEqual(sourceHas(willFinish, "Task.detached(priority: .userInitiated) { _ = CredentialVaultStore.shared.load() }"), true,
                    "钥匙串(契约): 启动最早处在后台预读保险箱")
        let watcher = app("Settings/KeychainUnlockWatcher.swift")
        expectEqual(sourceHas(sourceBody("static func tick()", in: watcher), "checks.start(read: { unlockedSinceHint() })")
                    && !sourceHas(sourceBody("static func tick()", in: watcher), "KeychainLock.check")
                    && sourceHas(sourceBody("nonisolated static func unlockedSinceHint()", in: watcher), "_ = CredentialVaultStore.shared.load()"), true,
                    "钥匙串(契约): 解锁监视在后台查锁、读保险箱,主线程只重载")

        let login = app("Settings/LoginItemManager.swift")
        expectEqual(appCodeOccurrences(of: "SMAppService.mainApp.status").allSatisfy { $0 == "lyrimuse/Settings/LoginItemManager.swift" }
                    && !sourceHas(login, "var status: SMAppService.Status"), true,
                    "登录项(契约): 系统状态只在 LoginItemManager 里问,不再有同步的 status 属性")
        for signature in ["func refreshStatus(", "func setEnabled(_ enabled: Bool)", "func syncAtLaunch(decide:"] {
            expectEqual(sourceHas(sourceBody(signature, in: login), "Self.queue.async {"), true, "登录项(契约): \(signature) 在后台队列上问系统")
        }
        expectEqual(sourceHas(app("MenuBar/MenuBarStatusMenu.swift"), "LoginItemManager.shared.refreshStatus { settings.syncLaunchAtLoginFromSystem() }"), true,
                    "登录项(契约): 开菜单用上次结论、后台对账")
        let settingsView = app("SettingsView.swift")
        expectEqual(sourceHas(sourceBody("private func refreshLoginItemState()", in: settingsView), "LoginItemManager.shared.refreshStatus {"), true,
                    "登录项(契约): 设置页两件事用同一次后台问到的结论")
        let exporter = app("Settings/DiagnosticsExporter.swift")
        let engineFacts = sourceBody("private static func engineFactsOffMain()", in: exporter)
        expectEqual(sourceHas(engineFacts, "Task.detached(priority: .userInitiated) {")
                    && sourceHas(engineFacts, "EngineServiceManager.backgroundItemStatusDescription")
                    && !sourceHas(sourceBody("private static func stateLines(", in: exporter), "EngineServiceManager.backgroundItemStatus"), true,
                    "后台项目(契约): 诊断导出在后台问「允许在后台」的登记状态,主线程上的状态段只用传进来的结论")

        expectEqual(sourceHas(settingsView, ".disabled(!ICloudConfigStore.isAvailable"), false,
                    "iCloud(契约): 按钮的可用性读 @State,不在 body 里 stat")
        expectEqual(sourceHas(delegate, "Task.detached(priority: .utility) { ICloudConfigStore.ensureFolderIconIfPresent() }"), true,
                    "iCloud(契约): 启动时贴文件夹图标在后台")
        expectEqual(appCodeOccurrences(of: "latestSnapshot()"),
                    Array(repeating: "lyrimuse/Settings/ICloudConfigStore.swift", count: 2),
                    "iCloud(契约): 找最新备份(列各云盘目录)只有定义和后台包装两处,界面上都走 latestSnapshotOffMain")
        expectEqual(sourceHas(sourceBody("static func latestSnapshotOffMain()", in: app("Settings/ICloudConfigStore.swift")),
                              "await Task.detached(priority: .userInitiated) { latestSnapshot() }.value")
                        && sourceHas(sourceBody("static func offerIfNeeded(", in: app("Settings/ICloudConfigImportPrompt.swift")),
                                     "guard let snapshot = await ICloudConfigStore.latestSnapshotOffMain() else {"),
                    true, "iCloud(契约): 新机器首启问要不要导入时,在后台列备份目录")
        expectEqual(sourceHas(sourceBody("private func refreshEngineFolderFindings()", in: settingsView),
                              "await Task.detached(priority: .utility) { HomeFolderAccess.check() }.value"), true,
                    "目录检查(契约): 设置页心跳里的 HomeFolderAccess 在后台查")
        let luma = app("UI/DesktopWallpaperLuma.swift")
        expectEqual(sourceHas(sourceBody("func luma(for screen: NSScreen?)", in: luma), "desktopImageURL"), false,
                    "壁纸亮度(契约): 壁纸地址也走 5 秒缓存")
        // `desktopImageURL(for:)` 会 stat 壁纸文件:全 App 只许在这三处后台队列里调。
        expectEqual(appCodeOccurrences(of: "NSWorkspace.shared.desktopImageURL(for:"),
                    ["lyrimuse/UI/DesktopWallpaperLuma.swift", "lyrimuse/UI/OverlayDesktopSurface.swift",
                     "lyrimuse/UI/OverlayDesktopSurface.swift"],
                    "壁纸地址(契约): 取壁纸地址只有壁纸亮度、两张壁纸样图三处")
        expectEqual(sourceHas(sourceBody("Self.queue.async {", in: sourceBody("private func lookUpWallpaperURL(", in: luma)),
                              "let url = NSWorkspace.shared.desktopImageURL(for: screen)")
                        && !sourceHas(sourceBody("private func wallpaperURL(for screen: NSScreen, now: Date)", in: luma), "desktopImageURL"),
                    true, "壁纸亮度(契约): 壁纸地址在后台队列上取,主线程只查地址缓存")
        let lumaQueued = sourceBody("Self.queue.async {", in: sourceBody("private func refresh(_ url: URL, known: Entry?)", in: luma))
        func count(_ text: String, _ needle: String) -> Int { text.components(separatedBy: needle).count - 1 }
        expectEqual([count(luma, "FileIO.modificationDate("), count(lumaQueued, "FileIO.modificationDate("),
                     count(luma, "averageLuma(of: "), count(lumaQueued, "averageLuma(of: "),
                     count(luma, "CGImageSourceCreateWithURL"),
                     count(sourceBody("nonisolated static func averageLuma(of url: URL)", in: luma), "CGImageSourceCreateWithURL"),
                     count(app("UI/LyricsWindowView.swift"), "averageLuma(")],
                    [1, 1, 1, 1, 1, 1, 0],
                    "壁纸亮度(契约): 查修改时间和解码壁纸只在后台队列上做,主线程只查缓存")
        let surface = app("UI/OverlayDesktopSurface.swift")
        let images = sourceBody("final class DesktopWallpaperImages: ObservableObject {", in: surface)
        let sampleQueued = sourceBody("Self.queue.async {", in: sourceBody("func loadSample()", in: images))
        let topBandQueued = sourceBody("Self.queue.async {", in: sourceBody("func loadTopBand()", in: images))
        expectEqual(sourceHas(sampleQueued, "let url = NSWorkspace.shared.desktopImageURL(for: screen)\nlet thumb = url.flatMap(DesktopWallpaperSample.thumbnail(url:))")
                    && sourceHas(topBandQueued, "let url = NSWorkspace.shared.desktopImageURL(for: screen)\nlet band = url.flatMap { DesktopWallpaperTopBand.render(url: $0,")
                    && !sourceHas(sourceBody("struct OverlayDesktopSurface: View {", in: surface), "thumbnail(url:")
                    && !sourceHas(sourceBody("var desktopSurface: some View", in: app("UI/SectionPreviewBars.swift")), "render(url:"), true,
                    "壁纸样图(契约): 设置页预览垫的两张壁纸图连同取壁纸地址都在后台,body 只拿读好的")
        // 建 CoreImage 上下文会在主线程上等 GPU,还把几十 MB 图形内存带进进程(03 章决策 77)。只有用户主动点开的分享图和二维码能用。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var coreImageUsers: Set<String> = []
        for dir in ["lyrimuse", "LyrimuseCore"] {
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift", let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                if sourceBytes(text, contain: "CIContext(") { coreImageUsers.insert(file.lastPathComponent) }
            }
        }
        expectEqual(coreImageUsers.sorted(), ["LyricShareWindow.swift", "WebLyricsSettingsCard.swift"],
                    "CoreImage(契约): 平时跑着的路径(封面背景、均色、指纹、描边)都不建 CIContext")

        let didFinish = sourceBody("func applicationDidFinishLaunching(_ notification: Notification)", in: delegate)
        let watchdog = didFinish.range(of: "MainThreadWatchdog.shared.start()")?.lowerBound
        let loginSync = didFinish.range(of: "LoginItemManager.shared.syncAtLaunch")?.lowerBound
        let icon = didFinish.range(of: "ensureFolderIconIfPresent")?.lowerBound
        expectEqual(watchdog != nil && loginSync != nil && icon != nil && watchdog! < loginSync! && watchdog! < icon!, true,
                    "看门狗(契约): 启动的头一件就开始探测")
    }

    do {
        print("\n== 异常守卫 ==")
        let layout = DisplayCycleLimit.reasonPrefix + "Layout Window pass, but it has already had more Layout Window passes than there are views in the window."
        expectEqual([SwallowedExceptionGuard.shouldRecord(reason: "boom", inTask: true),
                     SwallowedExceptionGuard.shouldRecord(reason: "boom", inTask: false),
                     SwallowedExceptionGuard.shouldRecord(reason: nil, inTask: true),
                     SwallowedExceptionGuard.shouldRecord(reason: layout, inTask: true)],
                    [true, false, true, false], "异常守卫: 只记任务里抛的、不是布局超限的")
        let install = sourceBody("public static func install()", in: core("Diagnostics/SwallowedExceptionGuard.swift"))
        expectEqual(sourceHas(install, "SwallowedExceptionGuard.shouldRecord(reason: exception.reason, inTask: withUnsafeCurrentTask { $0 != nil })"), true,
                    "异常守卫(契约): 预处理器按 shouldRecord 记")
        expectEqual(sourceHas(install, "CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.beforeWaiting.rawValue"), true,
                    "异常守卫(契约): 进入 run loop 时也查(主队列一直有待办时不休眠)")
        let hotkeys = app("Settings/GlobalHotkeys.swift")
        expectEqual(sourceHas(sourceBody("private static func pauseWhileMenuTracking()", in: hotkeys), "MainActor.assumeIsolated"), false,
                    "全局快捷键(契约): 菜单通知回调不直接 assumeIsolated")
        expectEqual(sourceHas(sourceBody("nonisolated static func onMainThread(", in: hotkeys), "if Thread.isMainThread {"), true,
                    "全局快捷键(契约): 先判主线程,不在就派回主队列")
    }

    do {
        print("\n== 异常守卫:窗口帧越界断言记下窗口种类和尺寸(15 章决策 130) ==")
        let reason = "Invalid parameter not satisfying: CGRectContainsRect(CGRectMake((CGFloat)INT_MIN, (CGFloat)INT_MIN, "
            + "(CGFloat)INT_MAX - (CGFloat)INT_MIN, (CGFloat)INT_MAX - (CGFloat)INT_MIN), frame). "
            + "self=<SwiftUI.AppKitWindow: 0x7a588e8600> frame={{nan, 274}, {inf, 450}}"
        let event = WindowFrameLimit.parse(name: "NSInternalInconsistencyException", reason: reason)
        expectEqual(event, WindowFrameLimit.Event(windowClass: "SwiftUI.AppKitWindow", windowAddress: 0x7a588e8600,
                                                  frame: "{{nan, 274}, {inf, 450}}"),
                    "帧越界: 认出断言,取出类名、地址和要设的帧")
        expectEqual([WindowFrameLimit.parse(name: "NSGenericException", reason: reason) == nil,
                     WindowFrameLimit.parse(name: "NSInternalInconsistencyException", reason: "Invalid parameter not satisfying: x") == nil,
                     WindowFrameLimit.parse(name: "NSInternalInconsistencyException", reason: nil) == nil],
                    [true, true, true], "帧越界: 别的异常、别的断言不认")
        let line = "window frame limit: window=lyrics-window class=SwiftUI.AppKitWindow frame={{nan, 274}, {inf, 450}} current={{100, 200}, {640, 480}}"
        expectEqual(event.map { WindowFrameLimit.noteLine($0, identifier: "lyrics-window", currentFrame: "{{100, 200}, {640, 480}}") }, line,
                    "帧越界: 说明一行写窗口种类、类名、要设的帧和当前的帧")
        expectEqual(event.map { WindowFrameLimit.noteLine($0, identifier: "歌名 <x>", currentFrame: "标题 {{1, 2}, {3, 4}}") },
                    "window frame limit: window=x class=SwiftUI.AppKitWindow frame={{nan, 274}, {inf, 450}} current={{1, 2}, {3, 4}}",
                    "帧越界: 标识符和帧只留 ASCII 名字字符和数字")

        // 预处理器那一步:真窗口按地址找到、经 KVC 读标识符和帧,写进按进程号命名的说明文件。
        let notes = tmp.appendingPathComponent("crash-notes")
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 320, height: 240), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("lyrics-window")
        let address = String(UInt(bitPattern: Unmanaged.passUnretained(window).toOpaque()), radix: 16)
        WindowFrameLimit.notesDirectory = notes
        WindowFrameLimit.noteThrown(name: "NSInternalInconsistencyException",
                                    reason: reason.replacingOccurrences(of: "0x7a588e8600", with: "0x" + address))
        WindowFrameLimit.notesDirectory = nil
        let written = try? String(contentsOf: WindowFrameLimit.noteURL(pid: Int(getpid()), in: notes), encoding: .utf8)
        expectEqual(written, "window frame limit: window=lyrics-window class=SwiftUI.AppKitWindow frame={{nan, 274}, {inf, 450}} "
                        + "current=\(NSStringFromRect(window.frame))",
                    "帧越界: 抛的当场按地址找到那扇窗口,记下场景标识符和当前帧")
        window.close()

        func ips(pid: Int, throwSite: String) -> Data {
            let body: [String: Any] = [
                "procName": "lyrimuse", "pid": pid, "exception": ["type": "EXC_CRASH", "signal": "SIGABRT"],
                "termination": ["namespace": "SIGNAL", "indicator": "Abort trap: 6"],
                "usedImages": [["name": "AppKit"], ["name": "Foundation"]],
                "lastExceptionBacktrace": [["symbol": "__exceptionPreprocess"], ["symbol": "objc_exception_throw"],
                                           ["imageIndex": 1, "symbol": "-[NSMutableDictionary(NSMutableDictionary) initWithContentsOfFile:]"],
                                           ["imageIndex": 0, "symbol": throwSite]],
            ]
            let header = Data("{\"app_name\":\"lyrimuse\",\"bug_type\":\"309\"}\n".utf8)
            return header + ((try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        }
        WindowFrameLimit.write(line, pid: 4242, in: notes)
        var crashed = CrashReportSummary.parse(fileName: "lyrimuse-a.ips", data: ips(pid: 4242, throwSite: WindowFrameLimit.throwSiteSymbol))
            ?? CrashReportSummary(fileName: "unparsed")
        expectEqual(crashed.pid, 4242, "帧越界: 崩溃报告摘要读出进程号")
        expectEqual(WindowFrameLimit.attachNote(to: &crashed, in: notes, reportModified: Date()), true, "帧越界: 同一进程号的说明补进那份报告")
        expectEqual(crashed.terminationReasons, [line], "帧越界: 补在 terminationReasons 里")
        let env = TelemetryEnvironment(appVersion: "1", build: "1", osVersion: "26.1", arch: "arm64", uiLanguage: "en", systemLanguage: "en")
        expectEqual(TelemetryCrash(summary: crashed, reportID: "r", executableName: "lyrimuse", installID: "i", env: env).terminationReasons,
                    [line], "帧越界: 遥测的 termination_reasons 带上窗口和尺寸")
        func attaches(pid: Int, throwSite: String, modified: Date) -> Bool {
            guard var summary = CrashReportSummary.parse(fileName: "lyrimuse-b.ips", data: ips(pid: pid, throwSite: throwSite)) else { return true }
            return WindowFrameLimit.attachNote(to: &summary, in: notes, reportModified: modified)
        }
        expectEqual([attaches(pid: 4242, throwSite: "-[NSView layout]", modified: Date()),
                     attaches(pid: 4243, throwSite: WindowFrameLimit.throwSiteSymbol, modified: Date()),
                     attaches(pid: 4242, throwSite: WindowFrameLimit.throwSiteSymbol, modified: Date().addingTimeInterval(3600))],
                    [false, false, false], "帧越界: 别的崩溃、别的进程号、时间对不上的报告不补")
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-WindowFrameLimit.noteMaxAge - 60)],
                                               ofItemAtPath: WindowFrameLimit.noteURL(pid: 4242, in: notes).path)
        WindowFrameLimit.pruneNotes(in: notes)
        expectEqual([FileManager.default.fileExists(atPath: WindowFrameLimit.noteURL(pid: 4242, in: notes).path),
                     FileManager.default.fileExists(atPath: WindowFrameLimit.noteURL(pid: Int(getpid()), in: notes).path)],
                    [false, true], "帧越界: 过期的说明文件删掉,新的留着")

        let install = sourceBody("public static func install()", in: core("Diagnostics/SwallowedExceptionGuard.swift"))
        expectEqual(sourceHas(install, "WindowFrameLimit.noteThrown(name: exception.name.rawValue, reason: exception.reason)"), true,
                    "帧越界(契约): 异常预处理器里认这句断言")
        expectEqual(sourceHas(sourceBody("public static func noteThrown(", in: core("Telemetry/WindowFrameLimit.swift")), "MainActor"), false,
                    "帧越界(契约): 预处理器里那一步不带主线程隔离")
        expectEqual(sourceHas(sourceBody("func applicationWillFinishLaunching(_ notification: Notification)", in: app("AppDelegate.swift")),
                              "WindowFrameLimit.notesDirectory = LogFiles.crashNotes"), true,
                    "帧越界(契约): App 启动时设好说明文件目录")
        let scan = app("Settings/DiagnosticsExporter.swift")
        expectEqual(sourceHas(scan, "SimulatedCrash.attach(to: &annotated, in: LogFiles.crashNotes, reportModified: modified)\n"
                                  + "WindowFrameLimit.attachNote(to: &annotated, in: LogFiles.crashNotes, reportModified: modified)\n"
                                  + "CrashOpenWindows.attach(to: &annotated, in: LogFiles.crashNotes)\n"
                                  + "scan.reports.append((annotated, modified))")
                        && sourceHas(scan, "WindowFrameLimit.pruneNotes(in: LogFiles.crashNotes)"), true,
                    "帧越界(契约): 扫崩溃报告时标上模拟崩溃、补上说明和开着的窗口(诊断导出和遥测共用)")
    }

    do {
        print("\n== 主线程 I/O:动态封面 / Spotify Canvas 缓存超预算清理在后台(03 章决策 73) ==")
        let dir = tmp.appendingPathComponent("prune")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for (i, name) in ["a.mp4", "b.mp4", "c.mp4", "d.mp4"].enumerated() {
            let url = dir.appendingPathComponent(name)
            try? Data(count: 100).write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(Double(i))], ofItemAtPath: url.path)
        }
        try? Data(count: 10).write(to: dir.appendingPathComponent("x.mp4.tmp"))
        let queue = DispatchQueue(label: "selftest.cache-prune")
        let pruner = CacheBudgetPruner(label: "selftest", directory: dir, budgetBytes: 250, extensions: ["mp4"],
                                       orphanExtensions: ["tmp"], queue: queue)
        func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
        queue.suspend()
        pruner.request()
        pruner.request()
        pruner.request()
        expectEqual(names(), ["a.mp4", "b.mp4", "c.mp4", "d.mp4", "x.mp4.tmp"], "缓存清理: request 当场返回,不在调用方线程上列目录、删文件")
        queue.resume()
        pruner.waitUntilIdle()
        expectEqual([names(), ["\(pruner.runs)"]], [["c.mp4", "d.mp4"], ["1"]],
                    "缓存清理: 排着时来的几次合成一次,删最旧的到预算以内、孤儿临时文件一起删")
        try? Data(count: 100).write(to: dir.appendingPathComponent("e.mp4"))
        pruner.request()
        pruner.waitUntilIdle()
        expectEqual([names(), ["\(pruner.runs)"]], [["d.mp4", "e.mp4"], ["2"]], "缓存清理: 跑完之后再来的请求照样跑")

        let motion = app("MotionCoverStore.swift")
        let canvas = app("SpotifyCanvasStore.swift")
        expectEqual([sourceHas(motion, "func pruneIfNeeded"), sourceHas(canvas, "func pruneIfNeeded"),
                     sourceHas(motion, "MainActor.run { self.pruneIfNeeded() }")], [false, false, false],
                    "缓存清理(契约): 两个 store 不再有主线程上的 pruneIfNeeded")
        expectEqual([sourceCount(motion, "pruner.request()"), sourceCount(canvas, "self.pruner.request()"),
                     sourceCount(motion, "private nonisolated let pruner = CacheBudgetPruner("),
                     sourceCount(canvas, "private nonisolated let pruner = CacheBudgetPruner(")], [2, 1, 1, 1],
                    "缓存清理(契约): 下完一份就请求后台清理")
        expectEqual([sourceCount(canvas, "contentsOfDirectory"), sourceCount(motion, "contentsOfDirectory"),
                     sourceCount(sourceBody("private nonisolated static func measure(", in: motion), "contentsOfDirectory")
                        + sourceCount(sourceBody("func removeAllCached(keeping: URL?) async -> Int64", in: motion), "contentsOfDirectory")],
                    [0, 2, 2], "缓存清理(契约): store 里列缓存目录的只剩后台的统计和清空两处")
    }

    do {
        print("\n== 运行环境:App 所在卷被卸载、最低系统版本 ==")
        expectEqual([AppLocation.watchesVolume(at: "/"), AppLocation.watchesVolume(at: "/Volumes/Lyrimuse"),
                     AppLocation.watchesVolume(at: "/Volumes/Lyrimuse/")], [false, true, true], "卷卸载: 根卷不盯,别的卷盯")
        let volume = URL(fileURLWithPath: "/Volumes/Lyrimuse")
        expectEqual([AppLocation.isSameVolume(URL(fileURLWithPath: "/Volumes/Lyrimuse/"), volume),
                     AppLocation.isSameVolume(URL(fileURLWithPath: "/Volumes/Lyrimuse 1"), volume),
                     AppLocation.isSameVolume(nil, volume)], [true, false, false], "卷卸载: 按挂载点认是不是 App 所在的卷")
        let prompt = app("Settings/AppLocationPrompt.swift")
        let launch = sourceBody("@MainActor static func runAtLaunch()", in: prompt)
        let watchAt = launch.range(of: "AppVolumeUnmountWatcher.start(bundle: bundle)")?.lowerBound
        let askAt = launch.range(of: "ask(location: location")?.lowerBound
        expectEqual(sourceCount(launch, "AppVolumeUnmountWatcher.start(") == 1 && watchAt != nil && askAt != nil
                    && watchAt! < askAt! && sourceHas(launch, "quitForUnmount()"), true,
                    "卷卸载(契约): 弹「移到应用程序文件夹」提示之前就开始盯,提示开着时推出映像也退出")
        let watcher = sourceBody("enum AppVolumeUnmountWatcher", in: prompt)
        expectEqual(sourceHas(watcher, "forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main"), true,
                    "卷卸载(契约): 盯的是 willUnmount(真卸之前),交给主队列(提示的模态循环里也派发得到)")
        let quit = sourceBody("@MainActor private static func quitForUnmount()", in: prompt)
        expectEqual(sourceHas(quit, "await EngineServiceManager.stopForMaintenance()") && sourceHas(quit, "AppExit.request(.appVolumeUnmounting)"), true,
                    "卷卸载(契约): 停引擎再走正常退出")
        expectEqual(sourceHas(quit, "guard askingSettled else {") && sourceHas(sourceBody("guard askingSettled else {", in: quit), "AppExit.request(.appVolumeUnmounting) return")
                    && !sourceHas(sourceBody("guard askingSettled else {", in: quit), "EngineServiceManager"), true,
                    "卷卸载(契约): 提示还开着时直接走正常退出、不停别的实例装的引擎")
        let shouldTerminate = sourceBody("func applicationShouldTerminate(_ sender: NSApplication)", in: app("AppDelegate.swift"))
        expectEqual(sourceHas(sourceBody("guard askingSettled else {", in: quit), "quittingWhileAsking = true AppExit.request(.appVolumeUnmounting)")
                    && sourceHas(shouldTerminate, "if !AppLocationPrompt.quittingWhileAsking { PlaybackStatePublisher.shared.markExiting() }")
                    && sourceCount(shouldTerminate, "markExiting()") == 1, true,
                    "卷卸载(契约): 提示还开着时退出不写「App 要走了」的播放状态(那份状态文件是别的实例的)")

        let build = repoText("lyrimuse/build.sh")
        expectEqual(sourceHas(build, "clang -dynamiclib -fobjc-arc -O2 -arch \"$arch\" -mmacosx-version-min=14.0"), true,
                    "最低系统版本(契约): nowplaying-clients 的 dylib 按 14.0 编")
        let package = repoText("lyrimuse/package.sh")
        expectEqual(sourceHas(package, "../scripts/check-release-binaries.sh \"$app\""), true,
                    "发版闸门(契约): 打包前查弱导入与 minos")
        expectEqual(sourceHas(package, "LYRIMUSE_MEDIA_CONTROL_PREFIX=\"$(./scripts/fetch-media-control.sh arm64_sonoma \"$STAGE/media-control\")\""), true,
                    "发版闸门(契约): 本机打包也取钉住的 arm64_sonoma bottle,不用本机 brew 那份")
        let fetch = repoText("lyrimuse/scripts/fetch-media-control.sh")
        expectEqual(sourceHas(repoText(".github/workflows/release.yml"), "bash lyrimuse/scripts/fetch-media-control.sh arm64_sonoma")
                        && sourceHas(build, "./scripts/fetch-media-control.sh \"$MC_TAG\"")
                        && !build.contains("media-control/blobs/sha256")
                        && sourceHas(fetch, "arm64_sonoma) sha=") && sourceHas(fetch, "sonoma) sha="), true,
                    "发版闸门(契约): media-control 的版本与 bottle sha256 只钉在 fetch-media-control.sh")
        expectEqual(sourceHas(fetch, "if [ \"$got\" != \"$sha\" ]; then"), true,
                    "发版闸门(契约): 下载的 bottle 校验 sha256,不符拒绝")
        let gate = repoText("scripts/check-release-binaries.sh")
        expectEqual(["\"QuartzCore/_CADynamicRangeHigh\"", "\"AppKit/_OBJC_CLASS_\\$_NSGlassEffectView\"",
                     "\"AppKit/_OBJC_METACLASS_\\$_NSGlassEffectView\"", "\"CoreAudio/_AudioHardwareCreateProcessTap\"",
                     "\"CoreAudio/_AudioHardwareDestroyProcessTap\"", "Contents/Resources/nowplaying-clients/libnowplaying-clients.dylib"]
                        .allSatisfy { gate.contains($0) }, true,
                    "发版闸门(契约): 弱导入白名单(含音浪的 process tap)、minos 查到 dylib")
        expectEqual(sourceHas(repoText("scripts/commit-checks.sh"),
                              "scripts/check-release-binaries.sh --weak-imports \"$(cd lyrimuse && swift build --show-bin-path)/lyrimuse\""), true,
                    "发版闸门(契约): 提交校验编完就查弱导入白名单,不等打包")
        let minos = sourceBody("check_minos() {", in: gate)
        expectEqual(sourceHas(minos, "if ! build=\"$(vtool -show-build \"$file\" 2>&1)\"; then") && sourceHas(minos, "if [ -z \"$minos_list\" ]; then")
                        && !minos.contains("< <(vtool"), true,
                    "发版闸门(契约): vtool 读不出或没有 minos 算不过,不放进进程替换里吞掉")
        expectEqual(["MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter\"", "lib/media-control/MediaRemoteAdapterTestClient\"",
                     "for rel in \"${own_binaries[@]}\" \"${bundled_binaries[@]}\"; do"].allSatisfy { gate.contains($0) }
                        && !gate.contains("warn-only") && !package.contains("warn-only"), true,
                    "发版闸门(契约): minos 查到 media-control 的两个 Mach-O,超了一律拒绝")
        let manifest = repoText("lyrimuse/Package.swift")
        expectEqual(sourceHas(manifest, ".unsafeFlags([\"-Xlinker\", \"-exported_symbol\", \"-Xlinker\", \"__mh_execute_header\"], .when(configuration: .release))")
                        && sourceHas(manifest, "resources: [.process(\"Resources\")], linkerSettings: exportsOnlyMachHeader")
                        && sourceHas(manifest, "path: \"Sources/lyrics-romanize\", linkerSettings: exportsOnlyMachHeader"), true,
                    "发版闸门(契约): 正式版的主程序和 lyrics-romanize 链接时只导出文件头那一个符号")
        let exports = sourceBody("check_exports() {", in: gate)
        expectEqual(sourceHas(exports, "if [ \"$bytes\" -gt \"$max_exports_bytes\" ]; then") && gate.contains("max_exports_bytes=4096")
                        && sourceHas(gate, "for rel in \"Contents/MacOS/lyrimuse\" \"Contents/Resources/lyrics-translate\" \"Contents/Resources/lyrics-romanize\"; do check_exports \"$rel\""), true,
                    "发版闸门(契约): 打包时查三个 Swift 可执行文件的导出表大小,超了拒绝")
    }

    do {
        print("\n== 主线程 I/O:触控栏判 ControlStrip 只问内核进程表 ==")
        let me = getpid()
        let myPath = ControlStripProcess.executablePath(of: me) ?? ""
        expectEqual(myPath.isEmpty, false, "ControlStrip 进程: 读得到自己的可执行文件路径")
        expectEqual(ControlStripProcess.executablePath(of: -1), nil, "ControlStrip 进程: 不合法的进程号读不到路径")
        // selftest 的可执行文件名比内核留的进程名长:按路径最后一段截到 16 字节才挑得出候选。
        let comm = String(decoding: (myPath as NSString).lastPathComponent.utf8.prefix(16), as: UTF8.self)
        expectEqual(ControlStripProcess.pids(command: comm)?.contains(me), true, "ControlStrip 进程: 按进程名在内核表里找到自己")
        expectEqual(ControlStripProcess.probe(executablePath: myPath, known: me), .running(me), "ControlStrip 进程: 认得上次的进程号")
        let viaScan = ControlStripProcess.probe(executablePath: myPath, known: nil)
        if case let .running(pid) = viaScan {
            expectEqual(ControlStripProcess.executablePath(of: pid), myPath, "ControlStrip 进程: 没有上次的进程号时翻表找到同一个可执行文件")
        } else {
            expectEqual(String(describing: viaScan), "running", "ControlStrip 进程: 没有上次的进程号时翻表找到")
        }
        if case let .running(pid) = ControlStripProcess.probe(executablePath: myPath, known: 1) {
            expectEqual(ControlStripProcess.executablePath(of: pid), myPath, "ControlStrip 进程: 上次的进程号换了人就翻表")
        } else {
            expectEqual(false, true, "ControlStrip 进程: 上次的进程号换了人就翻表")
        }
        expectEqual(ControlStripProcess.probe(executablePath: "/nonexistent/\(UUID().uuidString)/ControlStrip", known: me), .notRunning,
                    "ControlStrip 进程: 没有这个可执行文件的进程就是没在跑")
        expectEqual(ControlStripProcess.executablePath, "/System/Library/CoreServices/ControlStrip.app/Contents/MacOS/ControlStrip",
                    "ControlStrip 进程: 认的是系统那一份")

        let availability = app("TouchBar/TouchBarAvailability.swift")
        expectEqual(sourceHas(availability, "runningApplications.contains") || sourceHas(availability, ".bundleIdentifier")
                        || sourceHas(availability, "NSRunningApplication"), false,
                    "触控栏判定(契约): 不读运行中 App 表里的属性(每读一次同步问 launchservicesd)")
        expectEqual(sourceHas(sourceBody("func start()", in: availability),
                              "NSWorkspace.shared.observe(\\.runningApplications) { _, _ in\nDispatchQueue.main.async { TouchBarAvailability.shared.probeControlStrip() }"),
                    true, "触控栏判定(契约): 运行中 App 表一变只派一次后台查")
        let probe = sourceBody("private func probeControlStrip()", in: availability)
        expectEqual(sourceHas(probe, "probes.start(read: { ControlStripProcess.probe(known: known) }")
                        && sourceHas(probe, "if !issued { probeAgain = true }")
                        && sourceHas(sourceBody("private func controlStripProbed(", in: availability),
                                     "if probeAgain {\nprobeAgain = false\nprobeControlStrip()"), true,
                    "触控栏判定(契约): 内核进程表在后台查、一次一个,派不出去的那次等回来再补查")
        expectEqual(sourceHas(sourceBody("private func controlStripProbed(", in: availability), "case .unknown:\nreturn"), true,
                    "触控栏判定(契约): 进程表读不出来时沿用上一次的结论")
    }

    do {
        print("\n== 主线程 I/O:按 bundle id 找进程先用记下的进程号,装没装只问登记位置 ==")
        let me = getpid()
        let fake = "me.yudaotor.selftest.process-cache.\(me)"
        expectEqual(PlayerProcess.pid(exactBundleID: fake), nil, "进程缓存: 没记过、LaunchServices 也不认的 bundle id 找不到")
        PlayerProcess.remember(me, bundleID: fake)
        expectEqual(PlayerProcess.pid(exactBundleID: fake), me, "进程缓存: 记下的进程还活着、路径没变就直接用,不问 LaunchServices")
        expectEqual(PlayerProcess.isRunning(bundleID: fake, includingAliases: false, excludingPID: me), false,
                    "进程缓存: 要剔掉的正是记下的那个就不算")
        expectEqual(PlayerProcess.pid(exactBundleID: fake), nil, "进程缓存: 剔掉过的记录随之忘掉")
        let myPath = ControlStripProcess.executablePath(of: me) ?? ""
        let entry = (pid: me, path: myPath)
        expectEqual([PlayerProcess.verifiedPID(entry, excludingPID: nil, executablePath: { _ in myPath }),
                     PlayerProcess.verifiedPID(entry, excludingPID: nil, executablePath: { _ in "/elsewhere/other" }),
                     PlayerProcess.verifiedPID(entry, excludingPID: nil, executablePath: { _ in nil }),
                     PlayerProcess.verifiedPID(entry, excludingPID: me, executablePath: { _ in myPath })],
                    [me, nil, nil, nil], "进程缓存: 路径对得上才用;进程号换了程序、进程不在、要剔掉的都不用")
        let process = core("Local/PlayerProcess.swift")
        expectEqual(sourceHas(sourceBody("private static func firstPID(", in: process),
                              "for id in ids {\nif let pid = knownPID(bundleID: id, excludingPID: gone) { return pid }\nlet apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)"),
                    true, "进程缓存(契约): 先核记下的进程号,对不上才问 LaunchServices,本体优先的次序不变")

        // 一轮共用一份进程表:没用到不翻,判多少个 App 都只翻一遍;下一轮重新翻,刚启动的认得出来。
        let bundles = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-table-\(me)")
        defer { try? FileManager.default.removeItem(at: bundles) }
        let players = (1...7).map { n -> (url: URL, executable: String) in
            let url = bundles.appendingPathComponent("Player\(n).app")
            let macOS = url.appendingPathComponent("Contents/MacOS")
            try? FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
            try? Data().write(to: macOS.appendingPathComponent("Player\(n)"))
            let info = ["CFBundleExecutable": "Player\(n)", "CFBundleIdentifier": "me.yudaotor.selftest.player\(n)", "CFBundlePackageType": "APPL"]
            try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: url.appendingPathComponent("Contents/Info.plist"))
            return (url, macOS.appendingPathComponent("Player\(n)").resolvingSymlinksInPath().path)
        }
        var scans = 0
        var processes: [(pid: pid_t, path: String)] = [(501, "/usr/bin/other"), (502, players[2].executable), (503, players[2].executable + "-helper")]
        func round() -> [[pid_t]] {
            let table = PlayerProcess.ProcessTable { scans += 1; return processes }
            return players.map { PlayerProcess.appPIDs(bundleURL: $0.url, in: table) }
        }
        _ = PlayerProcess.ProcessTable { scans += 1; return processes }
        expectEqual(scans, 0, "进程表: 建了没用到就不翻")
        expectEqual(round(), [[], [], [502], [], [], [], []], "进程表: 七个播放器各认各的主程序,同目录的助手程序不算")
        expectEqual(scans, 1, "进程表: 一轮判七个播放器只翻一遍")
        processes.append((504, players[5].executable))
        expectEqual([round()[5], [pid_t(scans)]], [[504], [2]], "进程表: 刚启动的播放器下一轮就认得出来,每轮重新翻一遍")
        // 真的走 isRunning:装着、没在跑的系统 App 每个都要翻进程表。
        let idle = ["com.apple.Chess", "com.apple.grapher", "com.apple.FontBook", "com.apple.ScriptEditor2", "com.apple.Dictionary"].filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil && NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
        var systemScans = 0
        let systemTable = PlayerProcess.ProcessTable { systemScans += 1; return PlayerProcess.allProcesses() }
        expectEqual(idle.map { PlayerProcess.isRunning(bundleID: $0, includingAliases: false, table: systemTable) }, idle.map { _ in false },
                    "进程表: 没在跑的系统 App 判为没在跑")
        expectEqual(systemScans, idle.isEmpty ? 0 : 1, "进程表: isRunning 挨个判 \(idle.count) 个没在跑的 App 只翻一遍")
        expectEqual(PlayerProcess.allProcesses().contains { $0.pid == me && $0.path == myPath }, true, "进程表: 列得出自己的进程号和路径")
        var asked = 0
        func running() -> Bool { asked += 1; return true }
        let grants: [AutomationAlert.Grant?] = [.authorized, .denied, nil]
        expectEqual([grants.map { PlayerHealth.automationIsMissing($0, isRunning: running()) }, [asked == 0]], [[false, true, false], [true]],
                    "健康检查: 权限已有结论或查询超时,不去判在不在跑")

        let note = Notification(name: NSWorkspace.didLaunchApplicationNotification, object: nil,
                                userInfo: ["NSApplicationBundleIdentifier": "com.example.player", "NSApplicationProcessIdentifier": NSNumber(value: 4321)])
        expectEqual([WorkspaceAppNote.bundleID(note), WorkspaceAppNote.pid(note).map(String.init)], ["com.example.player", "4321"],
                    "起停通知: bundle id、进程号读通知自带的字段")
        if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
            let bare = Notification(name: NSWorkspace.didLaunchApplicationNotification, object: nil,
                                    userInfo: [NSWorkspace.applicationUserInfoKey: dock])
            expectEqual([WorkspaceAppNote.bundleID(bare), WorkspaceAppNote.pid(bare).map(String.init)],
                        ["com.apple.dock", String(dock.processIdentifier)], "起停通知: 没带字段时退回 NSRunningApplication")
        }
        let quitWatcher = sourceBody("func start()", in: app("Settings/PlayerQuitWatcher.swift"))
        let centerLyrics = sourceBody("private func start()", in: app("MenuBar/MenuBarCenterLyrics.swift"))
        let discord = sourceBody("nonisolated private static func isDiscordDesktop(", in: app("Settings/DiscordPresenceController.swift"))
        expectEqual([quitWatcher, centerLyrics, discord].map { sourceHas($0, "as? NSRunningApplication") },
                    [false, false, false], "起停通知(契约): 跟随退出、菜单栏居中歌词、Discord 不读通知里 NSRunningApplication 的属性")
        expectEqual(sourceHas(quitWatcher, "WorkspaceAppNote.bundleID(note)") && sourceHas(centerLyrics, "WorkspaceAppNote.pid(note)")
                        && sourceHas(discord, "WorkspaceAppNote.bundleID(notification)"), true, "起停通知(契约): 三处都走 WorkspaceAppNote")
        // 换前台 App 的通知只带 App 对象,它的进程号要到后台读。
        let focused = app("TouchBar/FocusedTextInputMonitor.swift")
        expectEqual([sourceCount(focused, ".processIdentifier"), sourceCount(focused, "worker.watch(pid: app?.processIdentifier) }")], [2, 2],
                    "换前台 App(契约): 「输入时收起」只在自己的线程上读进程号")
        let dismiss = sourceBody("private func installDismissWatchers(for window: MenuBarPanelWindow)", in: app("MenuBar/MenuBarPanel.swift"))
        expectEqual(sourceCount(dismiss, "rocessIdentifier") == 1
                        && sourceHas(dismiss, "await Task.detached(priority: .userInitiated) { app?.processIdentifier == getpid() }.value\nguard !isSelf, let self, let window, self.panel === window else { return }"), true,
                    "换前台 App(契约): 菜单栏面板在后台读进程号,读回来时面板换过一扇就不收")
        let discordController = app("Settings/DiscordPresenceController.swift")
        let discordProbe = sourceBody("private func probeDesktopWaiting()", in: discordController)
        expectEqual(sourceHas(discordController, "nonisolated private static func desktopWaiting() -> DiscordPresence.Waiting")
                        && sourceHas(discordProbe, "Task.detached(priority: .utility)") && sourceHas(discordProbe, "let waiting = Self.desktopWaiting()")
                        && sourceHas(discordController, "desktopWaiting())") == false, true,
                    "Discord 装没装 / 开没开(契约): 在后台问 LaunchServices,主线程上不直接问")
        let discordProbed = sourceBody("private func desktopWaitingProbed(", in: discordController)
        expectEqual(sourceHas(discordProbed, "guard revision == desktopWaitingRevision else { return }")
                        && sourceHas(sourceBody("private func discordLaunched()", in: discordController), "desktopWaitingRevision += 1"), true,
                    "Discord 装没装 / 开没开(契约): 期间收到 Discord 启动通知时,晚到的旧结论丢掉")
        expectEqual(["private func retryTick()", "private func discordTerminated()"].map {
                        sourceHas(sourceBody($0, in: discordController), "if case .waiting = status { probeDesktopWaiting() }") },
                    [true, true], "Discord 装没装 / 开没开(契约): 每拍重对、Discord 退出后都派后台查询")

        let aliases = core("Local/PlayerBundleAliases.swift")
        let installed = sourceBody("public static func isInstalled(", in: aliases)
        expectEqual(sourceHas(installed, "urlForApplication(withBundleIdentifier:") && !sourceHas(installed, "applicationURL(")
                        && !sourceHas(installed, "runningApplications"), true,
                    "装没装(契约): 只问登记位置,不先翻在跑的那份")
        expectEqual(sourceHas(sourceBody("public static func installedPlayers()", in: core("Local/PlayerPickerLayout.swift")),
                              "PlayerBundleAliases.isInstalled(player)"), true, "装没装(契约): 选播放器网格走同一个判断")
        expectEqual(PlayerBundleAliases.isInstalled(.appleMusic), true, "装没装: 系统自带的 Apple Music 算装了")
        expectEqual(sourceHas(sourceBody("public static func automationBundleID(", in: aliases),
                              "guard ids.count > 1 else { return ids.first ?? player.bundleIdentifier }"), true,
                    "自动化对象(契约): 没有别的版本时不问在不在跑、装没装")
        expectEqual(PlayerBundleAliases.automationBundleID(for: .spotify), PlaybackPlayer.spotify.bundleIdentifier,
                    "自动化对象: 只有本体的就是本体")

        expectEqual(sourceHas(app("Settings/PlayerHealthMonitor.swift"), "nonisolated static func automationMissing("), true,
                    "设置侧栏健康(契约): 每拍的自动化查询(挑版本、判在跑)不在主线程上跑")
        let missingBody = sourceBody("nonisolated static func automationMissing(", in: app("Settings/PlayerHealthMonitor.swift"))
        let browser = sourceBody("private func refreshBrowserLiveStatus()", in: app("SettingsView.swift"))
        let permissionRefresh = sourceBody("func refresh(_ players: [PlaybackPlayer])",
                                           in: app("Settings/PlayerAutomationPermissions.swift"))
        let discordWaiting = sourceBody("nonisolated private static func desktopWaiting()", in: discordController)
        func sharesTable(_ body: String, loop: String, _ use: String) -> Bool {
            guard let made = body.range(of: "let table = PlayerProcess.ProcessTable()"), let start = body.range(of: loop),
                  body.components(separatedBy: "ProcessTable()").count == 2 else { return false }
            return made.lowerBound < start.lowerBound && sourceHas(body, use)
        }
        expectEqual([sharesTable(missingBody, loop: "for player in targets", "isRunning: MusicAutomationPermission.isRunning(bundleID: bundleID, table: table)"),
                     sharesTable(browser, loop: "for id in pairedIDs", "MusicAutomationPermission.isRunning(bundleID: id, table: table)"),
                     sharesTable(permissionRefresh, loop: "for player in players", "let runningBefore = MusicAutomationPermission.isRunning(bundleID: bundleID, table: table)"),
                     sharesTable(discordWaiting, loop: "desktopBundleIDs.contains", "PlayerProcess.isRunning(bundleID: $0, table: table)")],
                    [true, true, true, true], "进程表(契约): 一轮里挨个判在不在跑的几处,进循环之前建一份进程表共用")
        expectEqual(sourceHas(browser, "Task.detached(priority: .utility)") && sourceHas(browser, "running: MusicAutomationPermission.isRunning(bundleID: id, table: table),")
                        && !sourceHas(browser, "let running = Dictionary("), true,
                    "浏览器实时状态(契约): 判在不在跑挪进后台那一段")
        let pear = sourceBody("public func canControl()", in: core("Local/PearDesktopAPI.swift"))
        expectEqual(sourceHas(pear, "PlayerProcess.pid(exactBundleID: PlaybackPlayer.pearDesktop.bundleIdentifier)")
                        && sourceHas(pear, "now - last.at < Self.runningCheckTTL") && !sourceHas(pear, "runningApplications"), true,
                    "Pear 能不能控制(契约): 判开着走进程缓存、结论记一会儿,榜单每行重画不再问 LaunchServices")
    }

    do {
        print("\n== 嵌套事件循环:模态框不起在主队列块和主 actor 的 Task 里 ==")
        /// 就地转一段嵌套 run loop(同 `runModal` 的模态循环),返回这期间主队列上另投的块有没有跑到。跑到就返回,跑不到才等满。
        func nestedLoopDrainsMainQueue(within seconds: TimeInterval) -> Bool {
            var ran = false
            DispatchQueue.main.async { ran = true }
            let end = Date().addingTimeInterval(seconds)
            while !ran, Date() < end { _ = RunLoop.main.run(mode: .default, before: end) }
            return ran
        }
        let box = NestedLoopBox()
        DispatchQueue.main.async {
            box.direct = nestedLoopDrainsMainQueue(within: 0.1)
            NestedLoopLaunch.nextTurn { box.viaNextTurn = nestedLoopDrainsMainQueue(within: 5) }
        }
        spin(until: { box.viaNextTurn != nil })
        expectEqual(box.direct, false, "嵌套循环(对照): 直接起在主队列块里,开着期间主队列停摆")
        expectEqual(box.viaNextTurn, true, "嵌套循环: 主队列块里交给 NestedLoopLaunch.nextTurn,起的时候主队列照常执行")
        Task { @MainActor in
            box.result = await NestedLoopLaunch.run { () -> Int in
                box.viaRun = nestedLoopDrainsMainQueue(within: 5)
                return 7
            }
        }
        spin(until: { box.result != nil })
        expectEqual(box.viaRun, true, "嵌套循环: 主 actor 的 Task 里 await NestedLoopLaunch.run,起的时候主队列照常执行")
        expectEqual(box.result, 7, "嵌套循环: NestedLoopLaunch.run 交回 body 的返回值")

        let glassMenu = sourceBody("struct SettingsGlassMenuEntries: View", in: app("Settings/SettingsDesignSystem.swift"))
        expectEqual(sourceHas(glassMenu, "dismiss() NestedLoopLaunch.nextTurn(action)") && !sourceHas(glassMenu, "DispatchQueue.main"), true,
                    "玻璃浮层菜单(契约): 动作的下一拍走 NestedLoopLaunch,不走主队列块(「从应用程序中选择…」「更换备份文件夹…」都从这里弹面板)")
        let pendingImport = sourceBody("private func takePendingImport()", in: app("LyricsManager/LyricsSearchSheet.swift"))
        expectEqual(sourceHas(pendingImport, "NestedLoopLaunch.nextTurn { chooseImportFiles() }") && !sourceHas(pendingImport, "DispatchQueue.main"), true,
                    "搜索歌词取走导入请求(契约): 选文件面板的下一拍走 NestedLoopLaunch")
        let conflict = sourceBody("static func present(_ kind: Kind, over window: NSWindow?)", in: app("Settings/ShortcutConflict.swift"))
        expectEqual(sourceHas(conflict, "NestedLoopLaunch.nextTurn {") && !sourceHas(conflict, "DispatchQueue.main"), true,
                    "快捷键冲突提示(契约): 没有窗口时的 runModal 不起在主队列块里")
        expectEqual(sourceHas(app("Settings/ICloudConfigImportPrompt.swift"), "private static func showNotice(_ text: String) async {"), true,
                    "iCloud 导入提示(契约): 导入后的说明框在 Task 里 await 着弹")

        // 全仓扫:主队列块、主 actor 的 Task 里不许直接 runModal(交给 NestedLoopLaunch 的那一段不算)。只认直接写在块里的,
        // 块里调的函数再 runModal 的(玻璃菜单、取走导入请求)由上面几条钉住。
        /// 从 `index` 起、同一行上第一个 `{` 到配对的 `}`;那一行上没有 `{`(`async(execute: work)` 这种)返回 nil。
        func closureBody(after index: String.Index, in text: String) -> Range<String.Index>? {
            guard let open = text[index...].firstIndex(where: { $0 == "{" || $0 == "\n" }), text[open] == "{" else { return nil }
            var depth = 0
            var i = open
            while i < text.endIndex {
                if text[i] == "{" { depth += 1 } else if text[i] == "}" {
                    depth -= 1
                    if depth == 0 { return open..<text.index(after: i) }
                }
                i = text.index(after: i)
            }
            return nil
        }
        func blankingLaunchedBlocks(_ body: String) -> String {
            var text = body
            var from = text.startIndex
            while let hit = text.range(of: "NestedLoopLaunch.", range: from..<text.endIndex) {
                guard let block = closureBody(after: hit.upperBound, in: text) else {
                    from = hit.upperBound
                    continue
                }
                let offset = text.distance(from: text.startIndex, to: hit.upperBound)
                text.replaceSubrange(block, with: "{}")
                from = text.index(text.startIndex, offsetBy: offset)
            }
            return text
        }
        let openers = ["DispatchQueue.main.async", "OperationQueue.main.addOperation", "Task {", "Task(priority:"]
        var modalInQueueBlock: [String] = []
        var scannedRunModal = 0
        let appRoot = sources.appendingPathComponent("lyrimuse")
        for case let rel as String in FileManager.default.enumerator(atPath: appRoot.path) ?? FileManager.DirectoryEnumerator()
        where rel.hasSuffix(".swift") {
            guard let raw = try? String(contentsOfFile: appRoot.appendingPathComponent(rel).path, encoding: .utf8),
                  sourceBytes(raw, contain: ".runModal()") else { continue }
            let code = raw.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : String($0) }
                .joined(separator: "\n")
            scannedRunModal += code.components(separatedBy: ".runModal()").count - 1
            for opener in openers {
                var from = code.startIndex
                while let hit = code.range(of: opener, range: from..<code.endIndex) {
                    from = hit.upperBound
                    guard let block = closureBody(after: hit.lowerBound, in: code) else { continue }
                    if blankingLaunchedBlocks(String(code[block])).contains(".runModal()") {
                        let line = code[..<hit.lowerBound].filter { $0 == "\n" }.count + 1
                        modalInQueueBlock.append("\(rel):\(line) \(opener)")
                    }
                }
            }
        }
        expectEqual(scannedRunModal >= 20, true, "嵌套循环(契约): 扫到了 App 里的 runModal(\(scannedRunModal) 处)")
        expectEqual(modalInQueueBlock, [], "嵌套循环(契约): 主队列块 / Task 里没有直接起的 runModal")
    }

    do {
        print("\n== 主线程 I/O:CoreAudio 不在主线程上调(15 章决策 113) ==")
        let calls = ["AudioObjectGetPropertyData(", "AudioObjectSetPropertyData(", "AudioObjectHasProperty(",
                     "AudioObjectIsPropertySettable(", "AudioObjectAddPropertyListenerBlock(", "AudioObjectRemovePropertyListenerBlock("]
        func callCount(_ text: String) -> Int { calls.reduce(0) { $0 + sourceCount(text, $1) } }
        let onQueue = "dispatchPrecondition(condition: .onQueue(queue))"

        let volume = app("Settings/VolumeMonitor.swift")
        expectEqual(callCount(sourceBody("final class VolumeMonitor {", in: volume)), 0,
                    "系统音量(契约): 主线程那一侧(VolumeMonitor)不直接调 CoreAudio")
        let ioFuncs = ["static func adjust(by delta: Float, at now: Date) {", "static func read() -> State {",
                       "static func set(volume value: Float) {", "static func set(muted: Bool) {",
                       "private static func setMuted(_ muted: Bool, on device: AudioObjectID) {",
                       "static func defaultOutputDevice() -> AudioObjectID? {",
                       "static func volumeAddress(for device: AudioObjectID) -> AudioObjectPropertyAddress? {",
                       "static func muteAddress(for device: AudioObjectID) -> AudioObjectPropertyAddress? {",
                       "private func startOnQueue(onChange: @escaping (Float, Bool) -> Void) {", "private func stopOnQueue() {",
                       "private func rebindToDefaultDevice() {", "private func detachVolumeListener() {",
                       "private func handleVolumeChanged() {", "private func readVolume() -> Float? {", "private func readMuted() -> Bool? {"]
        let ioBodies = ioFuncs.map { sourceBody($0, in: volume) }
        expectEqual(ioFuncs.filter { !sourceHas(sourceBody($0, in: volume), onQueue) }, [],
                    "系统音量(契约): 碰 CoreAudio 的函数开头都断言在音量队列上")
        expectEqual(ioBodies.reduce(0) { $0 + callCount($1) }, callCount(volume),
                    "系统音量(契约): 文件里每一处 CoreAudio 调用都落在这些带队列断言的函数里")
        expectEqual([sourceHas(sourceBody("static func adjustSystemVolume(by delta: Float) {", in: volume),
                               "let at = Date()\nSystemVolumeIO.queue.async { SystemVolumeIO.adjust(by: delta, at: at) }"),
                     sourceHas(sourceBody("static func readSystemVolume(", in: volume),
                               "SystemVolumeIO.queue.async {\nlet state = SystemVolumeIO.read()\nDispatchQueue.main.async { MainActor.assumeIsolated { completion(state) } }"),
                     sourceHas(sourceBody("static func setSystemVolume(_ value: Float) {", in: volume),
                               "SystemVolumeIO.queue.async { SystemVolumeIO.set(volume: value) }"),
                     sourceHas(sourceBody("static func setSystemMuted(_ muted: Bool) {", in: volume),
                               "SystemVolumeIO.queue.async { SystemVolumeIO.set(muted: muted) }")],
                    [true, true, true, true],
                    "系统音量(契约): 调、读、设、静音都排到同一条串行队列上,调用时刻在主线程上取(一次滑动的累加按它判)")
        expectEqual(sourceHas(sourceBody("private func startListening() {", in: volume),
                              "DispatchQueue.main.async {\nMainActor.assumeIsolated { self?.deliver(volume: volume, muted: muted) }"), true,
                    "系统音量(契约): 监听读到变化后只带结果回主线程")
        let panel = app("MenuBar/MenuBarPanelVolume.swift")
        expectEqual([sourceHas(sourceBody("func refresh() {", in: panel),
                               "VolumeMonitor.readSystemVolume { [weak self] state in\nguard let self, generation == self.readGeneration else { return }"),
                     sourceHas(sourceBody("func set(_ value: Float) {", in: panel), "readGeneration += 1\nVolumeMonitor.setSystemVolume(value)"),
                     sourceHas(sourceBody("func toggleMute() {", in: panel), "readGeneration += 1\nVolumeMonitor.setSystemMuted(!muted)")],
                    [true, true, true], "面板音量格(契约): 读回来才更新;自己写了之后,写之前派出的那次读不盖掉刚写的值")
        expectEqual(appCodeOccurrences(of: "SystemVolumeIO.read()"), ["lyrimuse/Settings/VolumeMonitor.swift"],
                    "系统音量(契约): 只有排在队列上的那一处读")

        let audio = app("AudioOutputDevices.swift")
        let outputInit = sourceBody("private init() {", in: audio)
        expectEqual(sourceHas(outputInit, "Self.queue.async { [weak self] in") && sourceHas(outputInit, "&addr, Self.queue, listener)")
                        && sourceHas(outputInit, "self?.readAndPublish()"), true,
                    "输出设备(契约): 挂监听、第一次读都在输出设备队列上,监听回调也派到那条队列")
        expectEqual(sourceHas(sourceBody("nonisolated private func readAndPublish(", in: audio),
                              "dispatchPrecondition(condition: .onQueue(Self.queue))\nlet list = AudioOutputDeviceManager.outputDevices()"), true,
                    "输出设备(契约): 枚举设备只在队列上")
        expectEqual(sourceHas(audio, "func select(_ id: AudioDeviceID, completion: @escaping @MainActor (Bool) -> Void = { _ in }) {\n"
                                  + "Self.queue.async { [weak self] in\nlet ok = AudioOutputDeviceManager.setDefaultOutput(id)"), true,
                    "输出设备(契约): 切默认输出在队列上,结论回主线程交")
        expectEqual(["AudioOutputDeviceManager.outputDevices()", "AudioOutputDeviceManager.defaultOutputDeviceID()",
                     "AudioOutputDeviceManager.setDefaultOutput("].map(appCodeOccurrences(of:)),
                    Array(repeating: ["lyrimuse/AudioOutputDevices.swift"], count: 3),
                    "输出设备(契约): 枚举、读默认输出、切默认输出各只有队列上那一处")
        expectEqual(sourceHas(sourceBody("private func publish(", in: audio),
                              "if current != defaultID { defaultID = current }\nif external != isExternal { isExternal = external }\nloaded = true")
                        && sourceHas(audio, "guard monitor.loaded, let id, let device = monitor.devices.first(where: { $0.id == id }) else { return }"),
                    true, "输出设备横幅(契约): 第一次读完的那次发布还没 loaded,不当成换了设备")

        let route = core("Local/AudioOutputRoute.swift")
        let observe = sourceBody("public static func startObserving(", in: route)
        expectEqual(sourceHas(observe, "observeQueue.async {") && sourceHas(observe, "&addr, observeQueue) { _, _ in\nonChange(current())")
                        && !sourceHas(observe, "DispatchQueue.main"), true,
                    "输出链路(契约): 挂监听、变化后读新设备都在后台队列上,读好的设备交给回调")
        expectEqual(sourceHas(observe, "onChange(current())\n}\nonChange(current())\n}"), true,
                    "输出链路(契约): 装上监听后先在后台读一次此刻的设备交给回调,调用方的第一份设备也从这里来")
        let playback = core("Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(playback, "AudioOutputRoute.startObserving { [weak self] route in\nDispatchQueue.main.async { MainActor.assumeIsolated { self?.outputRouteChanged(to: route) } }")
                        && !sourceHas(sourceBody("private func outputRouteChanged(to route: AudioOutputRoute.Current?) {", in: playback), "outputRoute()"),
                    true, "输出链路(契约): 换了设备时主线程只拿读好的设备,不自己再问 CoreAudio")
        expectEqual(sourceHas(sourceBody("private init() {", in: playback), "outputRoute()"), false,
                    "输出链路(契约): 线上实例建出来时不在主线程上读输出设备,等 startObserving 在后台送第一份")
        let leadTable = sourceBody("private lazy var probeLeadByDevice: [String: Double] = {", in: playback)
        expectEqual(sourceHas(leadTable, "let route = currentOutputRoute {") && !sourceHas(leadTable, "outputRoute()"), true,
                    "输出链路(契约): 领先量表迁移旧单值键时用读好的设备,不在主线程上现问 CoreAudio")

        // 全仓的 CoreAudio 属性监听都不派到主队列上。
        var registrations: [String] = []
        for dir in ["lyrimuse", "LyrimuseCore"] {
            let base = sources.appendingPathComponent(dir)
            for case let rel as String in FileManager.default.enumerator(atPath: base.path) ?? FileManager.DirectoryEnumerator()
            where rel.hasSuffix(".swift") {
                guard let text = try? String(contentsOf: base.appendingPathComponent(rel), encoding: .utf8),
                      sourceBytes(text, contain: "AudioObjectAddPropertyListenerBlock(") else { continue }
                var rest = Substring(text)
                while let hit = rest.range(of: "AudioObjectAddPropertyListenerBlock(") {
                    let tail = rest[hit.upperBound...]
                    let end = [tail.range(of: ")\n")?.lowerBound, tail.range(of: ") {")?.lowerBound].compactMap { $0 }.min() ?? tail.endIndex
                    registrations.append("\(dir)/\(rel): \(tail[..<end])")
                    rest = tail
                }
            }
        }
        expectEqual(registrations.count >= 4, true, "CoreAudio 监听(契约): 扫到了全仓的监听注册")
        expectEqual(registrations.filter { $0.contains(".main") }, [],
                    "CoreAudio 监听(契约): 没有派到主队列上的属性监听(回调里同步读 CoreAudio 会卡住主线程)")
    }

    do {
        print("\n== 主线程 I/O:暂停那一拍不在主线程上问 CoreAudio(15 章决策 136) ==")
        MainActor.assumeIsolated { pauseOutputProbeChecks() }
        let playback = core("Local/LocalPlaybackSource.swift")
        let learn = sourceBody("private func learnOutputFlagReliability() {", in: playback)
        expectEqual([sourceHas(learn, "probe.runInBackground {\n"
                                   + "guard generations.withLock({ $0 == generation }), let sample = probe.sample() else { return }\n"
                                   + "probe.deliverOnMain { MainActor.assumeIsolated { apply(sample) } }"),
                     sourceHas(learn, "ProcessAudioOutput."), sourceHas(learn, "LXMusicOpenAPI."), sourceHas(learn, "PlayerProcess.")],
                    [true, false, false, false],
                    "暂停送声探测(契约): 问 CoreAudio、读洛雪配置、看播放器在不在跑都在后台那一段里,主线程这边不调")
        expectEqual([sourceHas(sourceBody("private func applyPauseOutputSample(", in: playback),
                               "guard pauseOutputProbeGeneration.withLock({ $0 == generation }) else { return }"),
                     sourceHas(sourceBody("private func handlePlayerInfoChanged(", in: playback),
                               "if resumeSignal {\npauseOutputProbeGeneration.withLock { $0 &+= 1 }")],
                    [true, true], "暂停送声探测(契约): 结果回主线程先核代次;续播信号作废还没回来的那次")
        let probe = core("Local/PauseOutputProbe.swift")
        expectEqual([sourceHas(probe, "runInBackground: { work in queue.async(execute: work) },"),
                     sourceHas(probe, "deliverOnMain: { work in DispatchQueue.main.async(execute: work) },"),
                     sourceHas(probe, #"public static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.pause-output-probe""#),
                     sourceHas(sourceBody("public static var live: PlaybackPositionEnvironment {",
                                          in: core("Local/PlaybackPositionEnvironment.swift")), "pauseOutputProbe: .live)")],
                    [true, true, true, true], "暂停送声探测(契约): 线上实例排在自己的串行队列上,结果用 main.async 交回")
        expectEqual([ProcessAudioOutput.outputtingBundleIDs(among: []),
                     ProcessAudioOutput.outputtingBundleIDs(among: ["me.yudaotor.lyrimuse.no-such-app"]) ?? []],
                    [[], []] as [Set<String>?], "暂停送声探测: 空集合不问、表里没有的进程不算在送声")

    }

    do {
        print("\n== 主线程 I/O:续播那一拍,洛雪、foobar2000 都没在跑时不问 CoreAudio(15 章决策 182) ==")
        let lx = PlaybackPlayer.lxMusic.bundleIdentifier
        let foobar = LocalPlaybackSource.coldStartAudioProcesses.map(\.player).first { $0 != lx } ?? ""
        let runningNow = OSAllocatedUnfairLock<Set<String>>(initialState: [])
        let presence = ColdStartPlayerPresence(isPlayerRunning: { id in runningNow.withLock { $0.contains(id) } })
        var seen: [Bool?] = [presence.running]
        for set in [Set<String>(), [lx], [foobar], ["com.apple.Music"]] {
            runningNow.withLock { $0 = set }
            presence.refresh()
            seen.append(presence.running)
        }
        expectEqual(seen, [nil, false, true, true, false],
                    "冷恢复播放器在不在跑: 还没问过是 nil;洛雪或 foobar2000 任一在跑为 true,只有别的播放器为 false")
        let playback = core("Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(sourceBody("private func handlePlayerInfoChanged(", in: playback),
                              "if lxColdStart == nil, env.pauseOutputProbe.coldStartPlayersRunning() != false,\n"
                              + "let device = ProcessAudioOutput.defaultOutputDeviceState(), !device.running {"), true,
                    "冷恢复播放器在不在跑(契约): 续播分支先读后台记下的值,确定都没在跑才跳过问 CoreAudio(还没问到时照问)")
        let probe = core("Local/PauseOutputProbe.swift")
        let start = sourceBody("public func start() {", in: probe)
        expectEqual([sourceHas(sourceBody("public static var live: PauseOutputProbe {", in: probe),
                               "coldStartPlayersRunning: { presence.running })"),
                     sourceHas(start, "PauseOutputProbe.queue.async { self?.refresh() }"),
                     sourceHas(start, "PauseOutputProbe.queue.async { [weak self] in self?.refresh() }"),
                     sourceHas(start, "WorkspaceAppNote."), sourceHas(start, "NSRunningApplication")],
                    [true, true, true, false, false],
                    "冷恢复播放器在不在跑(契约): 线上实例启动时和每次 App 起停都在后台重问,通知里不读是哪个 App")
    }

    do {
        print("\n== 主线程 I/O:原生全屏的 Space 表在后台读(04 章决策 134) ==")
        let monitor = app("UI/FullScreenSpaceMonitor.swift")
        let refresh = sourceBody("private func refresh() {", in: monitor)
        expectEqual([sourceHas(refresh, "Self.spaceQueue.async { [weak self] in"),
                     sourceHas(refresh, "DispatchQueue.main.async {\nMainActor.assumeIsolated { self?.applySpaces(displays) }"),
                     sourceHas(refresh, "publish()"), sourceHas(refresh, "spaceDisplays =")],
                    [true, true, false, false],
                    "原生全屏(契约): 私有函数在后台队列上问,主线程只收解析好的结果")
        expectEqual(sourceHas(monitor, #"private static let spaceQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.fullscreen-spaces", qos: .userInitiated)"#),
                    true, "原生全屏(契约): 读 Space 表用自己的高优先级队列,不排在无边框那条的窗口清单后面")
    }

    do {
        print("\n== 主线程 I/O:灵动岛自家图标在后台读(05 章决策 154) ==")
        let icon = app("UI/NotchIdleAppIcon.swift")
        let own = sourceBody("final class NotchOwnAppIcon: ObservableObject {", in: icon)
        expectEqual(sourceHas(own, "read.start(priority: .userInitiated, read: {\nif let artwork { return NotchIdleAppIcon.rasterize(artwork, pixelSide: key.pixelSide) }\nreturn AppIconResolver.bundledOwnIcon().flatMap { NotchIdleAppIcon.rasterize($0, pixelSide: key.pixelSide) }\n}) { [weak self] image in\nself?.finish(key, image)\n}"), true,
                    "灵动岛自家图标(契约): 包里的图标在后台读、光栅化,回主线程才放进缓存")
        expectEqual(sourceHas(sourceBody("private func load(_ key: Key, artwork: FestivalArtwork?) {", in: own),
                              "guard key.pixelSide > 0, reads[key] == nil else { return }"), true,
                    "灵动岛自家图标(契约): 每份位图只派一次后台读,读不出来不反复派")
        expectEqual(sourceHas(sourceBody("nonisolated static func bundledOwnIcon() -> NSImage? {", in: app("Settings/AppIconResolver.swift")),
                              "Bundle.main.url(forResource: \"AppIcon\", withExtension: \"icns\")")
                        && sourceHas(repoText("lyrimuse/build.sh"), "cp AppIcon.icns \"$APP_DIR/Contents/Resources/AppIcon.icns\""), true,
                    "灵动岛自家图标(契约): 读的是 build.sh 拷进包里的那份 AppIcon.icns")
        expectEqual(sourceHas(sourceBody("func idleAppIcon(alignment: Alignment) -> some View {", in: app("UI/NotchLyricsView+TopRow.swift")),
                              "NotchOwnAppIconImage(pixelSide: Int((side * scale).rounded()), scale: scale)"), true,
                    "灵动岛自家图标(契约): 没有曲目时左耳那枚走后台读的图标")
    }

    do {
        print("\n== 主线程 I/O:App 图标全走后台读的缓存(14 章决策 211) ==")
        let resolverFile = app("Settings/AppIconResolver.swift")
        let cache = sourceBody("final class AppIconCache: ObservableObject {", in: resolverFile)
        // 取图标的两个系统接口:进程里第一次取、按没画过的尺寸第一次画,都要同步等 iconservicesagent。
        expectEqual(appCodeOccurrences(of: "applicationIconName"), [], "App 图标(契约): App 代码里不读 NSImage.applicationIconName")
        // 节日程序坞图标要写它;写不经过 iconservicesagent,读照旧禁止。
        expectEqual(appCodeOccurrences(of: "applicationIconImage"), ["lyrimuse/Settings/FestivalDockIconController.swift"],
                    "App 图标(契约): NSApplication.applicationIconImage 只在 FestivalDockIconController 里出现一次")
        expectEqual(sourceHas(sourceBody("private func set(_ image: NSImage?) {", in: app("Settings/FestivalDockIconController.swift")),
                              "NSApp.applicationIconImage = image\n"), true,
                    "App 图标(契约): 那一处是写,不是读")
        expectEqual(Set(appCodeOccurrences(of: "icon(forFile:")), ["lyrimuse/Settings/AppIconResolver.swift"],
                    "App 图标(契约): NSWorkspace.icon(forFile:) 只在 AppIconResolver 里取")
        let installed = sourceBody("nonisolated static func loadInstalledIcon(bundleID: String) -> InstalledIconRead {", in: resolverFile)
        expectEqual(sourceHas(installed, "rasterizedRepresentations(of: NSWorkspace.shared.icon(forFile: url.path), maxPixels: 256)"), true,
                    "App 图标(契约): 系统给的图标在读它的那条后台线程上逐张画成位图,主线程画它不再找 iconservicesagent")
        expectEqual(sourceHas(sourceBody("static func icon(forBundleID bundleID: String) -> NSImage? {", in: resolverFile),
                              "AppIconCache.shared.icon(forBundleID: bundleID)")
                        && !sourceHas(sourceBody("static func icon(forBundleID bundleID: String) -> NSImage? {", in: resolverFile), "NSWorkspace"), true,
                    "App 图标(契约): AppIconResolver.icon(forBundleID:) 只读缓存")
        expectEqual(sourceHas(sourceBody("private func load(_ bundleID: String, priority: Operation.QueuePriority) {", in: cache),
                              "enqueue(key: bundleID, priority: priority, read: { AppIconResolver.loadInstalledIcon(bundleID: bundleID) }) { cache, read in\ncache.stage(bundleID, read)"), true,
                    "App 图标(契约): 播放器图标在后台读,回主线程才放进缓存")
        let stage = sourceBody("private func stage(_ bundleID: String, _ read: AppIconResolver.InstalledIconRead) {", in: cache)
        expectEqual(sourceHas(stage, "stagedIcons[bundleID] = image") && !sourceHas(stage, "icons[bundleID] = image")
                        && sourceHas(stage, "guard !flushScheduled else { return }")
                        && sourceHas(stage, "DispatchQueue.main.asyncAfter(deadline: .now() + Self.publishDelay)"), true,
                    "App 图标(契约): 陆续读好的攒一会儿合成一次发布(每发布一次观察它的大页整页重算)")
        expectEqual(sourceHas(stage, "let alreadyMissing = missingSince[bundleID] != nil\nmissingSince[bundleID] = Date()\nif alreadyMissing { return }"), true,
                    "App 图标(契约): 没装的重查还是没装只更新时间、不发布(只有占位图变成没装那一次才发布)")
        let publish = sourceBody("private func publishStaged() {", in: cache)
        expectEqual(sourceHas(publish, "guard !stagedIcons.isEmpty else {\nobjectWillChange.send()\nreturn\n}")
                        && sourceHas(publish, "icons.merge(stagedIcons) { _, staged in staged }"), true,
                    "App 图标(契约): 只判出没装的那一批也发布一次(不然那一格一直画着占位图)")
        expectEqual(sourceHas(sourceBody("func lookup(bundleID: String) -> Lookup {", in: cache),
                              "if let hit = icons[bundleID] ?? stagedIcons[bundleID] { return .ready(hit) }"), true,
                    "App 图标(契约): 攒着还没发布的也算读好了,不重派")
        expectEqual(sourceHas(sourceBody("private func loadOwnIcon(priority: Operation.QueuePriority) {", in: cache),
                              "enqueue(key: Self.ownKey, priority: priority, read: {\nAppIconResolver.bundledOwnIcon().map { AppIconResolver.rasterizedRepresentations(of: $0, maxPixels: 512) }"), true,
                    "App 图标(契约): Lyrimuse 自己的图标从包里的 icns 在后台读")
        let enqueue = sourceBody("private func enqueue<Value>(key: String, priority: Operation.QueuePriority,", in: cache)
        expectEqual(sourceHas(enqueue, "let operation = BlockOperation {\nlet image = LoadedIcon(image: read())\nDispatchQueue.main.async {")
                        && sourceHas(enqueue, "Self.loadQueue.addOperation(operation)")
                        && sourceHas(cache, "queue.maxConcurrentOperationCount = 2")
                        && !sourceHas(cache, "Task.detached") && !sourceHas(cache, "SingleFlightBackgroundRead"), true,
                    "App 图标(契约): 在自己最多 2 个并发的队列上读,不占 Swift 并发的协作线程(同步等 iconservicesagent 会把它们占满)")
        expectEqual(sourceHas(cache, "queue.qualityOfService = .userInitiated"), true,
                    "App 图标(契约): 读图标的队列是 userInitiated(utility 档在机器忙时等 iconservicesagent 一两分钟)")
        let ownGetter = sourceBody("var ownIcon: NSImage {", in: cache)
        expectEqual(sourceHas(ownGetter, "if let own { return own }\nloadOwnIcon(priority: .veryHigh)\nreturn Self.pendingPlaceholder"), true,
                    "App 图标(契约): 自家图标还没读好时给占位,不在主线程上现读")
        expectEqual(sourceHas(sourceBody("struct LyrimuseAppIconImage: View {", in: resolverFile),
                              "@ObservedObject private var cache = AppIconCache.shared"), true,
                    "App 图标(契约): 画自家图标的视图观察缓存,读好时重画")
        // 哪几处节日里跟着换由 festival-dock-icon 组守。
        expectEqual(appCodeOccurrences(of: "LyrimuseAppIconImage()").count, 9,
                    "App 图标(契约): 引导、分享图、Discord 与通知预览那 8 处,加 LyrimuseFestivalAppIcon 平时画的那一处,自家图标都走缓存")
        expectEqual(sourceHas(sourceBody("static func bitmap(of source: NSImage, cacheKey: String, pixelSide: Int) -> CGImage? {",
                                         in: app("UI/NotchIdleAppIcon.swift")),
                              "guard pixelSide > 0, source !== AppIconCache.pendingPlaceholder else { return nil }"), true,
                    "App 图标(契约): 灵动岛的位图缓存不收占位图(收了读好之后也一直是空的)")
        expectEqual(sourceHas(app("AppDelegate.swift"),
                              "let bundleIDs = AppIconCache.prefetchBundleIDs()\nawait AppIconCache.shared.prefetch(bundleIDs: bundleIDs)"), true,
                    "App 图标(契约): 启动后在后台预热")
        // 读图标的视图都要观察缓存:后台读好时不重画,那一格会一直空着。
        let observe = "@ObservedObject private var appIcons = AppIconCache.shared"
        let readers: [(file: String, type: String)] = [
            ("OnboardingView.swift", "struct OnboardingView: View {"),
            ("SettingsView.swift", "private struct LyricsSettingsTab: View {"),
            ("SettingsView.swift", "private struct PlayerSettingsTab: View {"),
            ("LyricsManager/SongVersionsSheet.swift", "struct SongVersionsSheet: View {"),
            ("Settings/PlayerLinkageRow.swift", "private struct TrustedPlayerIconView: View {"),
            ("Settings/PlayerChoiceCard.swift", "struct PlayerIconView: View {"),
            ("Settings/DiscordPresencePreview.swift", "struct DiscordPresencePreview: View {"),
            ("MenuBar/MenuBarPanel.swift", "private struct MenuBarPanelView: View {"),
            ("MenuBar/MenuBarPanelIdleCard.swift", "struct PanelIdleNowPlaying<Transport: View, Action: View>: View {"),
            ("UI/MiniIdleStandby.swift", "struct MiniIdleStandby: View {"),
            ("UI/NotchEarExtras.swift", "struct NotchEarPlayerIcon: View {"),
            ("UI/NotchSoundPanelWindow.swift", "private struct NotchSoundPanelContent: View {"),
            ("UI/NotchLyricsView.swift", "struct NotchIdleEarIconHost<Fallback: View>: View {"),
            ("UI/LyricShareWindow.swift", "struct LyricShareWindow: View {"),
        ]
        for reader in readers {
            expectEqual(sourceHas(sourceBody(reader.type, in: app(reader.file)), observe), true,
                        "App 图标(契约): \(reader.type) 观察 AppIconCache")
        }
        let readerFiles = Set(readers.map { "lyrimuse/" + $0.file } + ["lyrimuse/Settings/AppIconResolver.swift"])
        let callers = Set(appCodeOccurrences(of: "AppIconResolver.icon(forBundleID:") + appCodeOccurrences(of: ".resolvedPlayerIcon")
                          + appCodeOccurrences(of: "discordApplicationIcon(model"))
        expectEqual(callers.subtracting(readerFiles).sorted(), ["lyrimuse/PlaybackCoordinator.swift"],
                    "App 图标(契约): 取播放器图标的视图都在上面的观察名单里")
        // 外层观察缓存不够:读写在子视图存着的 `@ViewBuilder` 闭包里、闭包只捕获了没变的值时,SwiftUI 不重算那一格,
        // 读好的图标换不上,一直是透明占位图。这种地方走自己观察缓存的 `InstalledAppIcon`。
        let leaf = sourceBody("struct InstalledAppIcon<Icon: View, Fallback: View>: View {", in: resolverFile)
        expectEqual(sourceHas(leaf, "@ObservedObject private var cache = AppIconCache.shared")
                        && sourceHas(leaf, "var body: some View {\nif let image = AppIconResolver.icon(forBundleID: bundleID) {\nicon(image)\n} else {\nfallback()"), true,
                    "App 图标(契约): InstalledAppIcon 自己观察缓存、在自己的 body 里读")
        let tileIcon = sourceBody("private static func appIconView(bundleID: String, size: CGFloat,", in: app("SettingsView.swift"))
        expectEqual(sourceHas(tileIcon, "InstalledAppIcon(bundleID: bundleID)") && !sourceHas(tileIcon, "AppIconResolver.icon(forBundleID:"), true,
                    "App 图标(契约): 设置页「其他 App」格子、浏览器头像走 InstalledAppIcon")
        let idleChip = sourceBody("private func idleActionButton(prominent: Bool = false) -> some View {", in: app("MenuBar/MenuBarPanel.swift"))
        expectEqual(sourceHas(idleChip, "InstalledAppIcon(bundleID: player.bundleIdentifier)")
                        && !sourceHas(idleChip, "AppIconResolver.icon(forBundleID:"), true,
                    "App 图标(契约): 面板「打开」键上的播放器图标走 InstalledAppIcon")
        // 存着 `@ViewBuilder` 闭包的方块格和面板按键:闭包里不直接读播放器图标。
        var closureReads: [String] = []
        for container in ["CompactTileLabel(", "ChipButton("] {
            for file in Set(appCodeOccurrences(of: container)) {
                let text = app(String(file.dropFirst("lyrimuse/".count)))
                for chunk in text.components(separatedBy: container).dropFirst() {
                    let body = sourceBody(container, in: container + chunk)
                    if ["AppIconResolver.icon(forBundleID:", ".resolvedPlayerIcon", "discordApplicationIcon("].contains(where: { sourceHas(body, $0) }) {
                        closureReads.append("\(file) \(container)")
                    }
                }
            }
        }
        expectEqual(closureReads, [], "App 图标(契约): CompactTileLabel / ChipButton 的闭包里不直接读播放器图标(用 InstalledAppIcon)")
    }

    do {
        print("\n== App 图标:换了图标不用重启就跟着换(14 章决策 324) ==")
        // 造一个 .app,像 App 自带的「换图标」那样用 NSWorkspace.setIcon 设 / 去掉 Finder 自定义图标。
        let appURL = tmp.appendingPathComponent("IconProbe.app")
        try? FileManager.default.createDirectory(at: appURL.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plist: NSDictionary = ["CFBundleIdentifier": "me.yudaotor.lyrimuse.selftest.icon-probe", "CFBundlePackageType": "APPL"]
        _ = plist.write(to: plistURL, atomically: true)
        func centerColor() -> (r: CGFloat, g: CGFloat, b: CGFloat) {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { return (-1, -1, -1) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSWorkspace.shared.icon(forFile: appURL.path).draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
            NSGraphicsContext.restoreGraphicsState()
            guard let c = rep.colorAt(x: 16, y: 16)?.usingColorSpace(.deviceRGB) else { return (-1, -1, -1) }
            return (c.redComponent, c.greenComponent, c.blueComponent)
        }
        let solidRed = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let key = "probe"
        let before = AppIconSourceStamp.current(appPath: appURL.path)
        expectEqual(AppIconSourceStamp.changed([key: before]), [], "App 图标换了(行为): 什么都没动,戳不变、不重读")
        let plain = centerColor()
        expectEqual(NSWorkspace.shared.setIcon(solidRed, forFile: appURL.path, options: []), true, "App 图标换了(行为): 设上自定义图标")
        expectEqual(AppIconSourceStamp.changed([key: before]), [key], "App 图标换了(行为): 设了自定义图标,戳变了")
        let red = centerColor()
        expectEqual(red.r > 0.9 && red.g < 0.1 && red.b < 0.1 && !(plain.r > 0.9 && plain.g < 0.1), true,
                    "App 图标换了(行为): 同一个进程里再取就是新图标,不用重启(换前 \(plain),换后 \(red))")
        let custom = AppIconSourceStamp.current(appPath: appURL.path)
        expectEqual(NSWorkspace.shared.setIcon(nil, forFile: appURL.path, options: []), true, "App 图标换了(行为): 去掉自定义图标")
        expectEqual(AppIconSourceStamp.changed([key: custom]), [key], "App 图标换了(行为): 去掉自定义图标,戳变了")
        let restored = centerColor()
        expectEqual(abs(restored.r - plain.r) < 0.05 && abs(restored.g - plain.g) < 0.05, true,
                    "App 图标换了(行为): 去掉之后再取是原来的图标")
        let cleared = AppIconSourceStamp.current(appPath: appURL.path)
        _ = plist.write(to: plistURL, atomically: true)
        expectEqual(AppIconSourceStamp.changed([key: cleared]), [key], "App 图标换了(行为): 包里的 Info.plist 换了(原地更新),戳变了")
        let updated = AppIconSourceStamp.current(appPath: appURL.path)
        try? FileManager.default.removeItem(at: appURL)
        expectEqual(AppIconSourceStamp.changed([key: updated]), [key], "App 图标换了(行为): .app 不在了,戳变了")

        let resolverFile = app("Settings/AppIconResolver.swift")
        let cache = sourceBody("final class AppIconCache: ObservableObject {", in: resolverFile)
        let installed = sourceBody("nonisolated static func loadInstalledIcon(bundleID: String) -> InstalledIconRead {", in: resolverFile)
        expectEqual(sourceHas(installed, "let source = AppIconSourceStamp.current(appPath: url.path)\nlet image = fullBleedLegacyIcon(appURL: url)"), true,
                    "App 图标换了(契约): 取图标之前先记下 .app 的戳(取的过程中又换了,下一轮还能判出来)")
        expectEqual(sourceHas(sourceBody("private func stage(_ bundleID: String, _ read: AppIconResolver.InstalledIconRead) {", in: cache),
                              "sources[bundleID] = read.source"), true,
                    "App 图标换了(契约): 读好的图标记下来源戳")
        expectEqual(sourceHas(sourceBody("private init() {", in: cache),
                              "forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main\n) { _ in\nMainActor.assumeIsolated { AppIconCache.shared.revalidateSources() }"), true,
                    "App 图标换了(契约): 有 App 切到前台时比一遍戳")
        let revalidate = sourceBody("func revalidateSources() {", in: cache)
        expectEqual(sourceHas(revalidate, "let operation = BlockOperation {\nlet changed = AppIconSourceStamp.changed(recorded)")
                        && sourceHas(revalidate, "Self.loadQueue.addOperation(operation)")
                        && sourceHas(revalidate, "guard !revalidating else {\nrevalidateAgain = true\nreturn\n}")
                        && !sourceHas(cache, "Timer"), true,
                    "App 图标换了(契约): 比戳在后台队列上、一次只跑一轮,不定时轮询")
        let reload = sourceBody("private func reloadChanged(_ changed: [String]) {", in: cache)
        expectEqual(sourceHas(reload, "sources[bundleID] = nil\nload(bundleID, priority: .normal)") && !sourceHas(reload, "icons["), true,
                    "App 图标换了(契约): 戳变了的重读,读好之前照旧显示旧图(不先拿掉,那一格不闪)")
        expectEqual(sourceHas(sourceBody("static func bitmap(of source: NSImage, cacheKey: String, pixelSide: Int) -> CGImage? {",
                                         in: app("UI/NotchIdleAppIcon.swift")),
                              "if let hit = cache[key], hit.source === source { return hit.bitmap }"), true,
                    "App 图标换了(契约): 灵动岛按 bundle id 存的位图,源图换了就重画")
    }

    do {
        print("\n== 主线程 I/O:字体选单的系统字体列表在后台读(04 章决策 105) ==")
        let box = SystemFontsBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.onMain = Thread.isMainThread
            box.snapshot = SystemFontFamilies.read()
            done.signal()
        }
        done.wait()
        let manager = NSFontManager.shared
        let families = manager.availableFontFamilies.filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        var localized: [String: String] = [:]
        for family in families {
            let name = manager.localizedName(forFamily: family, face: nil)
            if name != family { localized[family] = name }
        }
        expectEqual(box.onMain, false, "字体选单: 列表在后台线程上读")
        expectEqual(box.snapshot?.families.contains("Helvetica"), true, "字体选单: 读到系统字体")
        expectEqual(box.snapshot?.families, families, "字体选单: 族名和顺序跟 NSFontManager.availableFontFamilies 一致")
        expectEqual(box.snapshot?.localizedNames, localized, "字体选单: 本地化名跟 NSFontManager.localizedName(forFamily:) 一致")

        // 契约:App 代码里不在主线程上列字体族、取本地化名。
        expectEqual(appCodeOccurrences(of: "availableFontFamilies") + appCodeOccurrences(of: "localizedName(forFamily:")
                        + appCodeOccurrences(of: "CTFontDescriptorCopyLocalizedAttribute("), ["LyrimuseCore/Local/SystemFontFamilies.swift"],
                    "字体选单(契约): 列字体族、取本地化名只在 SystemFontFamilies 里")
        expectEqual(appCodeOccurrences(of: "SystemFontFamilies.read()"), ["lyrimuse/UI/FontFamilyPicker.swift"],
                    "字体选单(契约): 只有字体选单读系统字体列表")
        let pickerFile = app("UI/FontFamilyPicker.swift")
        let load = sourceBody("func load() {", in: sourceBody("final class FontFamilyCatalog: ObservableObject {", in: pickerFile))
        expectEqual(sourceHas(load, "guard snapshot == nil, !loading else { return }\nloading = true")
                        && sourceHas(load, "DispatchQueue.global(qos: .userInitiated).async {\nlet snapshot = SystemFontFamilies.read()\nDispatchQueue.main.async {")
                        && sourceHas(load, "catalog.snapshot = snapshot") && sourceCount(load, "catalog.snapshot =") == 1, true,
                    "字体选单(契约): 在后台读一次,读好回主线程整份发布")
        expectEqual(sourceHas(sourceBody("struct FontFamilyPicker: View {", in: pickerFile), ".onAppear { catalog.load() }"), true,
                    "字体选单(契约): 按钮出现就开始读")
        expectEqual(sourceHas(pickerFile, "catalog.snapshot?.families ?? (Self.isSubLineSentinel(selection, followsMain: followsMain) ? [] : [selection])"), true,
                    "字体选单(契约): 没读好时系统字体区只列选中的那款(读音 / 译文的跟随正文、系统字体两个记号不算)")
    }

    do {
        print("\n== 主线程 I/O:设置搜索的各语言译文表在后台读(14 章决策 217) ==")
        // 契约:App 代码里整份读 Localizable.strings 只在设置搜索的后台读取那一处;主线程上要用时只等它读完。
        expectEqual(appCodeOccurrences(of: "/Localizable.strings\""), ["lyrimuse/Settings/SettingsSearch.swift"],
                    "设置搜索(契约): App 里只有设置搜索整份读语言包的 Localizable.strings")
        let searchFile = app("Settings/SettingsSearch.swift")
        let translations = sourceBody("final class SettingsSearchTranslations: @unchecked Sendable {", in: searchFile)
        let read = sourceBody("private static func read() -> [String: [String: String]] {", in: translations)
        expectEqual(sourceHas(read, "NSDictionary(contentsOfFile: dir + \"/Localizable.strings\")")
                        && sourceHas(read, "for language in UILanguage.packs {"), true,
                    "设置搜索(契约): 读语言表的只有 SettingsSearchTranslations.read")
        expectEqual(sourceCount(searchFile, "read()") == 2
                        && sourceHas(sourceBody("func start() {", in: translations),
                                     "DispatchQueue.global(qos: .userInitiated).async {\nlet read = Self.read()"), true,
                    "设置搜索(契约): 语言表只在后台队列上读一次")
        let wait = sourceBody("func wait() -> [String: [String: String]] {", in: translations)
        expectEqual(sourceHas(wait, "start()") && sourceHas(wait, "while tables == nil { condition.wait() }"), true,
                    "设置搜索(契约): 主线程要用时没读完就等后台读完,不自己读")
        let index = sourceBody("final class SettingsSearchIndex {", in: searchFile)
        expectEqual(sourceHas(index, "let tables = translations.wait()") && !sourceHas(index, "Localizable.strings")
                        && !sourceHas(index, "contentsOfFile"), true,
                    "设置搜索(契约): 搜索索引拿后台读好的译文表建")
        expectEqual(sourceHas(app("SettingsView.swift"), "guard closedContent.windowAppeared() else { return }\n"
                                  + "AuxiliaryWindowActivation.windowDidAppear(\"settings\")\nplayerHealth.start()\n"
                                  + "SettingsSearchIndex.shared.prefetch()"), true,
                    "设置搜索(契约): 设置窗口一出现就开始读")
    }
}

private final class Rig: @unchecked Sendable {
    var running: Set<String> = []
    var lxToDefault = true
    var outputting: Set<String> = []
    var device: PauseOutputProbe.Device? = PauseOutputProbe.Device(id: 7, running: false)
    var asked: [Set<String>] = []
    var deviceReads = 0
    var lxConfigReads = 0
    var background: [@Sendable () -> Void] = []
    var delivered: [@Sendable () -> Void] = []
}

/// 暂停那一拍的送声探测(15 章决策 136):主线程上只排一次后台探测、不问 CoreAudio;洛雪、foobar2000 都没在跑时不问;
/// 晚到的旧结果不盖掉新状态。后台队列和回主线程都换成手动排空的队列,同步断言。
@MainActor
private func pauseOutputProbeChecks() {
    let foobar = PlaybackPlayer.foobar2000.bundleIdentifier
    let lx = PlaybackPlayer.lxMusic.bundleIdentifier
    let lxHelper = "cn.toside.music.desktop.helper"
    let t0 = Date(timeIntervalSince1970: 1_795_000_000)
    let defaults = InMemoryUserDefaults.make()!

    func make() -> (Rig, LocalPlaybackSource) {
        let rig = Rig()
        let probe = PauseOutputProbe(
            isPlayerRunning: { rig.running.contains($0) },
            lxOutputsToDefault: { rig.lxConfigReads += 1; return rig.lxToDefault },
            outputtingProcesses: { rig.asked.append($0); return rig.outputting.intersection($0) },
            defaultOutputDevice: { rig.deviceReads += 1; return rig.device },
            runInBackground: { rig.background.append($0) },
            deliverOnMain: { rig.delivered.append($0) })
        let env = PlaybackPositionEnvironment(
            defaults: defaults, readPositionBias: { nil }, writePositionBias: { _ in }, outputRoute: { nil },
            browserProbeTrackChanged: { _, _ in }, browserProbeKick: { _, _, _ in }, browserProbeConsume: { _, _, _ in nil },
            browserProbeReopenAfterResume: { _ in }, spotifyProbeTrackChanged: { _, _ in }, spotifyProbeConsume: { _, _, _ in nil },
            spotifyProbeRequestConfirmation: { _ in }, latestAnchorPublishedWhilePaused: { false }, pauseOutputProbe: probe)
        return (rig, LocalPlaybackSource.makeForPositionReplay(environment: env))
    }
    func runBackground(_ rig: Rig) { if !rig.background.isEmpty { rig.background.removeFirst()() } }
    func deliver(_ rig: Rig) { if !rig.delivered.isEmpty { rig.delivered.removeFirst()() } }

    // 暂停那一拍主线程上只排一次后台探测;排空之前一次 CoreAudio 都没问,送声进程按「没学到」(空)算。
    do {
        let (rig, source) = make()
        rig.running = [foobar]
        rig.outputting = [foobar]
        source.replayPauseSignal(at: t0)
        expectEqual([rig.asked.count, rig.deviceReads, rig.background.count, source.replayPauseOutputProcesses.count],
                    [0, 0, 1, 0], "暂停送声探测: 暂停那一拍主线程上不问 CoreAudio,只排一次后台探测")
        runBackground(rig)
        expectEqual([rig.asked.count, rig.deviceReads, rig.delivered.count, source.replayPauseOutputProcesses.count],
                    [1, 1, 1, 0], "暂停送声探测: 后台问完,结果回主线程之前不写状态")
        deliver(rig)
        expectEqual(source.replayPauseOutputProcesses, [foobar], "暂停送声探测: 结果回到主线程才记下送声进程")
        expectEqual(source.replayOutputFlagBrokenDevices, [7], "暂停送声探测: 设备报没在转、foobar2000 还在送声,记成不可信")
    }

    // 洛雪、foobar2000 都没在跑时不问;在跑的那几个进程只枚举一遍进程对象表;洛雪不在跑不读它的配置。
    do {
        let (rig, source) = make()
        source.replayPauseSignal(at: t0)
        runBackground(rig)
        expectEqual([rig.asked.count, rig.deviceReads, rig.lxConfigReads, rig.delivered.count], [0, 0, 0, 0],
                    "暂停送声探测: 洛雪、foobar2000 都没在跑时不问 CoreAudio、不读洛雪配置")
        rig.running = [foobar]
        source.replayPauseSignal(at: t0.addingTimeInterval(10))
        runBackground(rig)
        expectEqual(rig.asked, [[foobar]], "暂停送声探测: 只有 foobar2000 在跑时只问它")
        expectEqual([rig.deviceReads, rig.lxConfigReads], [1, 0], "暂停送声探测: 洛雪没在跑时不读它的配置")
        rig.running = [foobar, lx]
        rig.outputting = [lxHelper]
        source.replayPauseSignal(at: t0.addingTimeInterval(20))
        runBackground(rig)
        deliver(rig)
        deliver(rig)
        expectEqual([rig.asked.count, rig.lxConfigReads], [2, 1], "暂停送声探测: 两个都在跑时进程对象表也只问一次")
        expectEqual(rig.asked.last, [foobar, lxHelper], "暂停送声探测: 洛雪看的是它的 helper 进程")
        expectEqual(source.replayPauseOutputProcesses, [lxHelper], "暂停送声探测: 洛雪在送声")
        rig.running = [lx]
        rig.lxToDefault = false
        source.replayPauseSignal(at: t0.addingTimeInterval(30))
        runBackground(rig)
        deliver(rig)
        expectEqual([rig.asked.count, rig.deviceReads], [2, 3],
                    "暂停送声探测: 洛雪选了别的输出设备时不问它送没送声,默认设备照读")
        expectEqual(source.replayPauseOutputProcesses, [], "暂停送声探测: 洛雪选了别的输出设备时不记它")
    }

    // 晚到的旧结果不盖掉新状态:后台还没排到就来了新信号,那次不再问;问完、回主线程之前来了新信号,结果丢掉。
    do {
        let (rig, source) = make()
        rig.running = [foobar]
        rig.outputting = [foobar]
        source.replayPauseSignal(at: t0)
        runBackground(rig)
        source.replayResumeSignal(at: t0.addingTimeInterval(1))
        deliver(rig)
        expectEqual([source.replayPauseOutputProcesses.count, source.replayOutputFlagBrokenDevices.count], [0, 0],
                    "暂停送声探测: 续播信号之后才回来的暂停结果丢掉")
        source.replayPauseSignal(at: t0.addingTimeInterval(5))
        source.replayPauseSignal(at: t0.addingTimeInterval(6))
        runBackground(rig)
        expectEqual([rig.asked.count, rig.delivered.count], [1, 0], "暂停送声探测: 排到时已不是最新那次暂停,不问 CoreAudio")
        rig.outputting = []
        rig.device = PauseOutputProbe.Device(id: 7, running: true)
        runBackground(rig)
        source.replayPauseSignal(at: t0.addingTimeInterval(8))
        rig.outputting = [foobar]
        rig.device = PauseOutputProbe.Device(id: 7, running: false)
        runBackground(rig)
        expectEqual(rig.delivered.count, 2, "暂停送声探测: 两次结果都排着等回主线程")
        deliver(rig)
        expectEqual([source.replayPauseOutputProcesses.count, source.replayOutputFlagBrokenDevices.count], [0, 0],
                    "暂停送声探测: 旧那次暂停的结果晚到,丢掉")
        deliver(rig)
        expectEqual([source.replayPauseOutputProcesses, Set(source.replayOutputFlagBrokenDevices.map(String.init))],
                    [[foobar], ["7"]], "暂停送声探测: 最新那次暂停的结果照写")
    }
}
