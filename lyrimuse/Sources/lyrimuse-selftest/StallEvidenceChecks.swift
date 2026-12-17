import LyrimuseCore
import Foundation

// 卡顿证据:主线程卡顿采样留往期(MainThreadStallArchive)、换歌落定的日志(TrackChangeSettle)。
// 由 runOpsDiagnosticsTests 调用。

private typealias A = MainThreadStallArchive
private typealias R = TrackChangeSettle.Reading
private typealias S = TrackChangeSettle

@MainActor
func stallEvidenceChecks() {
    print("\n== 卡顿采样留往期 ==")
    let latest = "lyrimuse-main-thread-stall.txt"
    let utc = TimeZone(identifier: "UTC")!
    let t0 = Date(timeIntervalSince1970: 1_795_000_000)
    expectEqual(A.archiveName(latestName: latest, modified: t0, timeZone: utc), "lyrimuse-main-thread-stall-20261118-110640.txt",
                "采样往期: 名字 = 主干-年月日-时分秒.txt(按修改时间)")
    expectEqual(A.isArchiveName("lyrimuse-main-thread-stall-20261118-110640.txt", latestName: latest), true, "采样往期: 认得出往期名")
    expectEqual(["lyrimuse-main-thread-stall.txt", "lyrimuse-main-thread-stall.txt.sampling",
                 "lyrimuse-main-thread-stall-2026101-075320.txt", "lyrimuse-main-thread-stall-20261018x075320.txt",
                 "lyrimuse-main-thread-stall-20261018-07532a.txt", "lyrimuse-main-thread-stall-20261018-075320.log",
                 "lyrimuse.log"].map { A.isArchiveName($0, latestName: latest) },
                Array(repeating: false, count: 7), "采样往期: 最新那份、临时文件、位数不对、别的扩展名都不认")
    let nine = (1...9).map { "lyrimuse-main-thread-stall-2026101\($0)-120000.txt" }
    expectEqual(A.namesToDelete(nine.reversed() + [latest, "lyrimuse.log"], latestName: latest, keep: 7), Array(nine.prefix(2)),
                "采样往期: 超过份数删最旧的,只删认得出的往期名")
    expectEqual(A.namesToDelete(Array(nine.prefix(7)), latestName: latest, keep: 7), [], "采样往期: 没超份数不删")
    expectEqual(A.keepArchives >= 5 && A.keepArchives <= 10, true, "采样往期: 留 5~10 份")

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("lyrimuse-stall-archive-\(getpid())-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    expectEqual(A.archiveLatest(directory: dir, latestName: latest), nil, "采样往期: 还没有最新那份时不改名")
    var archived: [String?] = []
    for i in 0..<10 {
        let url = dir.appendingPathComponent(latest)
        try? "sample \(i)".write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(Double(i) * 60)], ofItemAtPath: url.path)
        archived.append(A.archiveLatest(directory: dir, latestName: latest, keep: 7, timeZone: utc))
    }
    let left = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    expectEqual(archived.compactMap { $0 }.count, 10, "采样往期(文件): 每次都把最新那份改名留下")
    expectEqual(left.count, 7, "采样往期(文件): 十次之后只剩 7 份往期,最新那份已挪走")
    expectEqual(left.first, "lyrimuse-main-thread-stall-20261118-110940.txt", "采样往期(文件): 删掉的是最旧的三份")
    expectEqual(left.last.flatMap { try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }, "sample 9",
                "采样往期(文件): 改名不动内容")

    let exportCutoff = t0.addingTimeInterval(3 * 60)
    expectEqual(A.namesForExport([(latest, t0.addingTimeInterval(900)), ("lyrimuse.log", t0.addingTimeInterval(900)),
                                  ("lyrimuse-main-thread-stall-20261118-110640.txt", t0),
                                  ("lyrimuse-main-thread-stall-20261118-111240.txt", t0.addingTimeInterval(360)),
                                  ("lyrimuse-main-thread-stall-20261118-111540.txt", t0.addingTimeInterval(540))],
                                 latestName: latest, since: exportCutoff),
                ["lyrimuse-main-thread-stall-20261118-111540.txt", "lyrimuse-main-thread-stall-20261118-111240.txt"],
                "采样往期(导出): 只挑认得出的往期名、过了期限的不带、从新到旧")
    expectEqual(A.namesForExport(directory: dir, latestName: latest, since: t0.addingTimeInterval(7 * 60)),
                ["lyrimuse-main-thread-stall-20261118-111540.txt", "lyrimuse-main-thread-stall-20261118-111440.txt",
                 "lyrimuse-main-thread-stall-20261118-111340.txt"],
                "采样往期(导出,文件): 按修改时间挑目录里的往期")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let watchdog = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Diagnostics/MainThreadWatchdog.swift"),
                                encoding: .utf8)) ?? ""
    let commit = sourceBody("case .commit(let hang):", in: watchdog)
    expectEqual(sourceHas(commit, "MainThreadStallArchive.archiveLatest(directory: LogFiles.mainThreadStall.deletingLastPathComponent(), latestName: LogFiles.mainThreadStall.lastPathComponent) guard rename(pending, path) == 0"),
                true, "采样往期(契约): 留下新采样之前先把原来那份改名,再挪新的过去")
    let exporter = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/DiagnosticsExporter.swift"),
                                encoding: .utf8)) ?? ""
    expectEqual(sourceHas(sourceBody("private static func writeDiagnosticsBundle(", in: exporter),
                          "files.append(contentsOf: recentMainThreadStallSamples())")
                && sourceHas(sourceBody("private static func recentMainThreadStallSamples(", in: exporter),
                             "MainThreadStallArchive.namesForExport(directory: directory, latestName: latest.lastPathComponent, since: cutoff)"),
                true, "采样往期(契约): 诊断导出带上最新那份和期限内的往期")

    let build = (try? String(contentsOf: sources.deletingLastPathComponent().appendingPathComponent("build.sh"), encoding: .utf8)) ?? ""
    let installed = build.range(of: "echo \"==> installed → $FINAL_APP_DIR\"")
    let archive = build.range(of: "./scripts/dsym-archive.sh add \"$DSYM_DIR\"")
    let noRestart = build.range(of: "if [ \"$NO_RESTART\" = 1 ]; then\n  echo \"==> built (restart skipped)\"")
    expectEqual(installed != nil && archive != nil && noRestart != nil
                && installed!.upperBound < archive!.lowerBound && archive!.upperBound < noRestart!.lowerBound
                && sourceHas(build, "|| echo \"!! dSYM 没能留存(装机不受影响)\" >&2"), true,
                "dSYM 留存(契约): build.sh 换进 /Applications 之后另存这次的 dSYM,--no-restart 也存,存不成不让装机失败")

    print("\n== 换歌落定 ==")
    var t = S.Tracker(start: R(at: 100, mainCPU: 1_000_000, pageins: 100))
    expectEqual(t.answered(sent: R(at: 100, mainCPU: 1_000_000, pageins: 100), answeredAt: 100.8), nil, "换歌落定: 慢回应不算落定")
    expectEqual(t.answered(sent: R(at: 100.9, mainCPU: 1_600_000, pageins: 400), answeredAt: 100.91), nil, "换歌落定: 一个快回应还不够")
    expectEqual(t.answered(sent: R(at: 101.01, mainCPU: 1_610_000, pageins: 410), answeredAt: 101.02), nil, "换歌落定: 两个快回应还不够")
    expectEqual(t.answered(sent: R(at: 101.12, mainCPU: 1_620_000, pageins: 420), answeredAt: 101.13),
                S.Report(outcome: .settled, seconds: 0.9000000000000057, mainCPUMilliseconds: 600, pageins: 300, longestWaitMilliseconds: 800),
                "换歌落定: 连着三个快回应、CPU 不忙,落定时刻取第一个,CPU / 换页算到那一刻")

    var busy = S.Tracker(start: R(at: 0, mainCPU: 0, pageins: 0))
    var busyReports: [S.Report?] = []
    for i in 0..<5 {
        busyReports.append(busy.answered(sent: R(at: Double(i) * 0.1, mainCPU: UInt64(i) * 90_000, pageins: 0),
                                         answeredAt: Double(i) * 0.1 + 0.01))
    }
    expectEqual(busyReports.allSatisfy { $0 == nil }, true, "换歌落定: 回应快但主线程忙着算(CPU 九成)不算落定")
    expectEqual(busy.answered(sent: R(at: 0.5, mainCPU: 360_000, pageins: 0), answeredAt: 0.51), nil, "换歌落定: 忙完第一拍还不够")
    expectEqual(busy.answered(sent: R(at: 0.6, mainCPU: 361_000, pageins: 0), answeredAt: 0.61)?.seconds, 0.4,
                "换歌落定: 三拍里 CPU 降下来才算,落定时刻取这一串的第一拍")

    var reset = S.Tracker(start: R(at: 0, mainCPU: nil, pageins: nil))
    _ = reset.answered(sent: R(at: 0, mainCPU: nil, pageins: nil), answeredAt: 0.01)
    _ = reset.answered(sent: R(at: 0.1, mainCPU: nil, pageins: nil), answeredAt: 0.11)
    expectEqual(reset.answered(sent: R(at: 0.2, mainCPU: nil, pageins: nil), answeredAt: 0.5), nil, "换歌落定: 中间一个慢回应打断这一串")
    expectEqual(reset.quietRun.isEmpty, true, "换歌落定: 打断后从头数")
    expectEqual(reset.answered(sent: R(at: 0.6, mainCPU: nil, pageins: nil), answeredAt: 0.61), nil, "换歌落定: 重新数第一拍")
    _ = reset.answered(sent: R(at: 0.7, mainCPU: nil, pageins: nil), answeredAt: 0.71)
    let noCPU = reset.answered(sent: R(at: 0.8, mainCPU: nil, pageins: nil), answeredAt: 0.81)
    expectEqual(noCPU?.outcome, .settled, "换歌落定: 读不到 CPU 时只看回应快慢")
    expectEqual(noCPU?.mainCPUMilliseconds, nil, "换歌落定: 读不到 CPU 不报")
    expectEqual(noCPU?.longestWaitMilliseconds, 300, "换歌落定: 最久等待记的是那个慢回应")

    var slow = S.Tracker(start: R(at: 0, mainCPU: 0, pageins: 0))
    expectEqual(slow.answered(sent: R(at: 5, mainCPU: 1000, pageins: 0), answeredAt: 19.9), nil, "换歌落定: 不到上限接着等")
    expectEqual(slow.answered(sent: R(at: 20, mainCPU: 2_000_000, pageins: 50), answeredAt: 21)?.outcome, .timedOut,
                "换歌落定: 到上限还没落定报超时")
    let sup = S.Tracker(start: R(at: 10, mainCPU: 0, pageins: 0)).superseded(now: R(at: 10.5, mainCPU: 120_000, pageins: 7))
    expectEqual(sup, S.Report(outcome: .superseded, seconds: 0.5, mainCPUMilliseconds: 120, pageins: 7, longestWaitMilliseconds: 0),
                "换歌落定: 落定前又换歌,报到那一刻为止")
    expectEqual(S.Report(outcome: .settled, seconds: 1.234, mainCPUMilliseconds: 430, pageins: 702, longestWaitMilliseconds: 830)
                    .logText(pressure: "warning"),
                "main thread settled after 1.23s (main thread CPU 430 ms, 702 page-ins, longest wait 830 ms, memory pressure warning)",
                "换歌落定: 日志行")
    expectEqual(S.Report(outcome: .settled, seconds: 1, mainCPUMilliseconds: 5, pageins: nil, longestWaitMilliseconds: 8)
                    .logText(pressure: nil, screen: "screen locked, display asleep"),
                "main thread settled after 1.00s (main thread CPU 5 ms, longest wait 8 ms, screen locked, display asleep)",
                "换歌落定: 锁屏 / 熄屏时带上标记")
    expectEqual(S.Report(outcome: .timedOut, seconds: 20.4, mainCPUMilliseconds: nil, pageins: nil, longestWaitMilliseconds: 20000)
                    .logText(pressure: nil),
                "main thread not settled within 20s (longest wait 20000 ms)", "换歌落定: 超时、读不到的不写")

    let playback = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"),
                                encoding: .utf8)) ?? ""
    expectEqual(sourceHas(playback, "logger.notice(\"track changed: \\(snapshot.artist ?? \"\", privacy: .public) - \\(snapshot.title ?? \"\", privacy: .public)\") TrackChangeSettle.shared.trackChanged()"),
                true, "换歌落定(契约): 换歌日志那一处开始测")
    expectEqual(appCodeOccurrences(of: "TrackChangeSettle.shared.trackChanged()"), ["LyrimuseCore/Local/LocalPlaybackSource.swift"],
                "换歌落定(契约): 只在换歌那一处开始测")
    let settle = (try? String(contentsOf: sources.appendingPathComponent("LyrimuseCore/Diagnostics/TrackChangeSettle.swift"),
                              encoding: .utf8)) ?? ""
    expectEqual(sourceHas(sourceBody("public func trackChanged()", in: settle), "guard enabled, Thread.isMainThread else { return }"),
                true, "换歌落定(契约): 只在 App 身份、主线程上起测")
}
