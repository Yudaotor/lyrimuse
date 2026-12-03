import Foundation
import LyrimuseCore

// 自定义歌词来源的自动检查更新(14 章「自定义歌词来源」):开关怎么存、哪个来源什么时候该查(一天一次、开关、错开,都用
// 给定的时刻算,不等真实时间)、查完的结论怎么记和怎么读回、记录文件跟着来源目录走,以及 App 里几处接线的源码契约。

@MainActor
func runLyricPluginAutoUpdateTests() {
    lyricPluginAutoUpdateSetting()
    lyricPluginAutoUpdateDue()
    lyricPluginAutoUpdateNext()
    lyricPluginUpdateRecordBookkeeping()
    lyricPluginUpdateRecordFile()
    lyricPluginAutoUpdateWiring()
}

private let autoUpdateRepoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

private func autoUpdateRepoText(_ path: String) -> String {
    (try? String(contentsOfFile: autoUpdateRepoRoot.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
}

private func autoUpdateSetting(_ json: String) -> LyricPluginsSetting {
    (try? JSONDecoder().decode(LyricPluginsSetting.self, from: Data(json.utf8))) ?? LyricPluginsSetting()
}

private func autoUpdateJSON(_ setting: LyricPluginsSetting) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return (try? encoder.encode(setting)).map { String(decoding: $0, as: UTF8.self) } ?? ""
}

// MARK: - 开关

private func lyricPluginAutoUpdateSetting() {
    expectEqual(LyricPluginsSetting().autoUpdateCheck, true, "自动检查开关: 默认开")
    expectEqual(autoUpdateSetting(#"{"enabled":true,"plugins":["com.example.a"]}"#).autoUpdateCheck, true, "自动检查开关: 没写这个键就是开")
    expectEqual(autoUpdateSetting(#"{"enabled":true,"auto_update_check":false}"#).autoUpdateCheck, false, "自动检查开关: 写了 false 才是关")
    expectEqual(autoUpdateSetting(#"{"enabled":true,"auto_update_check":true}"#).autoUpdateCheck, true, "自动检查开关: 写了 true 是开")
    for odd in [#""no""#, "0", "null", "[]"] {
        expectEqual(autoUpdateSetting(#"{"auto_update_check":\#(odd)}"#).autoUpdateCheck, true, "自动检查开关: 不是布尔的写法(\(odd))按默认开")
    }

    var setting = autoUpdateSetting(#"{"future":{"x":1},"independent":["com.example.a"],"plugins":["com.example.a"]}"#)
    let before = autoUpdateJSON(setting)
    setting.autoUpdateCheck = false
    expectEqual(autoUpdateJSON(setting), #"{"auto_update_check":false,"future":{"x":1},"independent":["com.example.a"],"plugins":["com.example.a"]}"#,
                "自动检查开关: 关掉只多写这一个键,别的子键原样")
    expectEqual(setting.isOn("com.example.a") && setting.isIndependent("com.example.a"), true, "自动检查开关: 不动名单和独立来源")
    setting.autoUpdateCheck = true
    expectEqual(autoUpdateJSON(setting), before, "自动检查开关: 再打开就把这个键去掉,跟没碰过一样")
    setting.autoUpdateCheck = true
    expectEqual(autoUpdateJSON(setting), before, "自动检查开关: 本来开着再设成开不留痕迹")

    var bare = LyricPluginsSetting()
    expectEqual(bare.isEmpty, true, "自动检查开关: 什么都没有的设置是空的")
    bare.autoUpdateCheck = false
    expectEqual(autoUpdateJSON(bare), #"{"auto_update_check":false}"#, "自动检查开关: 没用过自定义歌词来源时关掉也记得住")
    expectEqual(bare.isEmpty || bare.anyOn, false, "自动检查开关: 只有这一个键时没有来源开着")
    bare.autoUpdateCheck = true
    expectEqual(bare.isEmpty, true, "自动检查开关: 改回默认后一个子键都不剩")
    expectEqual(autoUpdateSetting(#"{"plugins":[]}"#).isEmpty, false, "自动检查开关: 还有别的子键时不算空")
    var leftover = autoUpdateSetting(#"{"enabled":true,"auto_update_check":false}"#)
    leftover.autoUpdateCheck = true
    expectEqual(leftover.isEmpty, true, "自动检查开关: 改回默认时旧的 enabled 键一并去掉,不剩子键")
    expectEqual(autoUpdateSetting(#""junk""#).isEmpty, false, "自动检查开关: 不是对象的写法不算空(原样留着)")

    // 引擎不读这个键:它是 App 自己的开关。
    let engine = autoUpdateRepoText("lyrimuse-engine/features.go")
    expectEqual(sourceBody("func resolveLyricPlugins(raw json.RawMessage) lyricPluginSettings {", in: engine).contains("auto_update_check"), false,
                "自动检查开关: 引擎解 lyric_plugins 时不看它")
    let store = autoUpdateRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    expectEqual(sourceHas(store, "var autoUpdateCheck: Bool { FeatureSettingsStore.shared.lyricPlugins?.autoUpdateCheck ?? true }"), true,
                "自动检查开关: 设置文件里没有 lyric_plugins 时也是开")
    expectEqual(sourceHas(sourceBody("func setAutoUpdateCheck(_ on: Bool) {", in: store), "features.lyricPlugins = setting.isEmpty ? nil : setting"), true,
                "自动检查开关: 改回默认后不留一个空的 lyric_plugins")
}

// MARK: - 该不该查

private typealias Source = LyricPluginUpdateSchedule.Source

private let autoUpdateNow = Date(timeIntervalSince1970: 1_800_000_000)

private func autoUpdateSource(_ id: String = "com.example.a", on: Bool = true, address: String? = "https://lyrics.example.com/source.js",
                              ago: TimeInterval? = nil) -> Source {
    Source(id: id, isOn: on, address: address, attemptedAt: ago.map { autoUpdateNow.addingTimeInterval(-$0) })
}

private func lyricPluginAutoUpdateDue() {
    typealias Schedule = LyricPluginUpdateSchedule
    func due(_ source: Source, auto: Bool = true) -> Bool {
        Schedule.isDue(source, now: autoUpdateNow, autoCheck: auto)
    }
    expectEqual(Schedule.interval, 24 * 60 * 60, "一天一次: 间隔是 24 小时")
    expectEqual(due(autoUpdateSource()), true, "一天一次: 没查过的该查")
    expectEqual(due(autoUpdateSource(ago: Schedule.interval)), true, "一天一次: 满 24 小时该查")
    expectEqual(due(autoUpdateSource(ago: Schedule.interval + 3600)), true, "一天一次: 超过 24 小时该查")
    expectEqual(due(autoUpdateSource(ago: Schedule.interval - 1)), false, "一天一次: 差一秒不到 24 小时不查")
    expectEqual(due(autoUpdateSource(ago: 60)), false, "一天一次: 一分钟前查过不查")
    expectEqual(due(autoUpdateSource(ago: 0)), false, "一天一次: 刚查过不查")
    expectEqual(due(autoUpdateSource(ago: -3600)), true, "一天一次: 记着的时刻比现在还晚(时钟往回拨过)当没查过")

    expectEqual(due(autoUpdateSource(), auto: false), false, "开关: 自动检查更新关着不查")
    expectEqual(due(autoUpdateSource(ago: Schedule.interval * 30), auto: false), false, "开关: 关着时多久没查都不查")
    expectEqual(due(autoUpdateSource(on: false)), false, "开关: 来源自己停用着不查")
    expectEqual(due(autoUpdateSource(on: false, ago: Schedule.interval * 30)), false, "开关: 停用着时多久没查都不查")
    expectEqual(due(autoUpdateSource(address: nil)), false, "开关: 没有更新地址的不查")
    expectEqual(due(autoUpdateSource(on: false), auto: false), false, "开关: 都关着不查")

    // 失败不连着重试:动手去查的那一刻就记了账,查没查成都要等满一天。
    let attempted = LyricPluginUpdateRecord.attempting(previous: nil, now: autoUpdateNow.addingTimeInterval(-300))
    let failed = LyricPluginUpdateRecord.finished(.failed(.unreachable), previous: attempted, installedSHA256: "aa", now: autoUpdateNow.addingTimeInterval(-290))
    for (name, record) in [("刚动手、还没结果", attempted), ("没连上", failed)] {
        let source = Source(id: "com.example.a", isOn: true, address: "https://lyrics.example.com/source.js", attemptedAt: record.attemptedDate)
        expectEqual(due(source), false, "失败不重试: \(name)之后同一天不再查")
        expectEqual(Schedule.isDue(source, now: autoUpdateNow.addingTimeInterval(Schedule.interval - 301), autoCheck: true), false,
                    "失败不重试: \(name)之后不满一天不查")
        expectEqual(Schedule.isDue(source, now: autoUpdateNow.addingTimeInterval(Schedule.interval), autoCheck: true), true,
                    "失败不重试: \(name)之后第二天再查")
    }
}

private func lyricPluginAutoUpdateNext() {
    typealias Schedule = LyricPluginUpdateSchedule
    let launched = autoUpdateNow.addingTimeInterval(-3600)
    func next(_ sources: [Source], auto: Bool = true, launchedAt: Date = launched, lastRunAt: Date? = nil) -> String? {
        Schedule.next(sources, now: autoUpdateNow, autoCheck: auto, launchedAt: launchedAt, lastRunAt: lastRunAt)
    }
    let a = autoUpdateSource("com.example.a"), b = autoUpdateSource("com.example.b", ago: Schedule.interval * 3)
    let c = autoUpdateSource("com.example.c", ago: Schedule.interval * 2), fresh = autoUpdateSource("com.example.fresh", ago: 3600)

    expectEqual(next([]), nil, "错开: 没有来源")
    expectEqual(next([fresh]), nil, "错开: 没有该查的")
    expectEqual(next([fresh, c, b]), "com.example.b", "错开: 一次只查一个,先查最久没查的")
    expectEqual(next([b, c, a]), "com.example.a", "错开: 没查过的排最前")
    expectEqual(next([autoUpdateSource("com.example.z"), autoUpdateSource("com.example.m")]), "com.example.m", "错开: 同样久的按 id")
    expectEqual(next([autoUpdateSource("com.example.off", on: false), autoUpdateSource("com.example.local", address: nil), c]), "com.example.c",
                "错开: 停用的、没有更新地址的不占这一次")
    expectEqual(next([a, b], auto: false), nil, "错开: 自动检查更新关着一个都不查")
    expectEqual(next([autoUpdateSource("com.example.a", on: false), autoUpdateSource("com.example.b", on: false, ago: Schedule.interval * 3)]), nil,
                "错开: 来源全都停用着一个都不查")

    // 启动后先等一会儿,不在启动那一刻发。
    expectEqual(Schedule.launchDelay >= 60, true, "错开: 启动后至少等一分钟")
    expectEqual(next([a], launchedAt: autoUpdateNow), nil, "错开: 刚启动不查")
    expectEqual(next([a], launchedAt: autoUpdateNow.addingTimeInterval(-(Schedule.launchDelay - 1))), nil, "错开: 启动延迟差一秒没到不查")
    expectEqual(next([a], launchedAt: autoUpdateNow.addingTimeInterval(-Schedule.launchDelay)), "com.example.a", "错开: 启动延迟到了才查")

    // 两个来源之间隔开。
    expectEqual(Schedule.spacing >= 60, true, "错开: 两个来源之间至少隔一分钟")
    expectEqual(next([a, b], lastRunAt: autoUpdateNow.addingTimeInterval(-1)), nil, "错开: 上一个刚查完,这一个先等")
    expectEqual(next([a, b], lastRunAt: autoUpdateNow.addingTimeInterval(-(Schedule.spacing - 1))), nil, "错开: 间隔差一秒没到不查")
    expectEqual(next([a, b], lastRunAt: autoUpdateNow.addingTimeInterval(-Schedule.spacing)), "com.example.a", "错开: 间隔到了查下一个")
    expectEqual(next([a], lastRunAt: autoUpdateNow.addingTimeInterval(3600)), "com.example.a", "错开: 上一次的时刻比现在还晚时不卡住")
    // 十个来源都该查:每次只出一个,查过的那个记了账就轮到下一个。
    var many = (0..<10).map { autoUpdateSource("com.example.s\($0)") }
    var order: [String] = []
    for _ in 0..<12 {
        guard let id = next(many) else { break }
        order.append(id)
        many = many.map { $0.id == id ? Source(id: $0.id, isOn: true, address: $0.address, attemptedAt: autoUpdateNow) : $0 }
    }
    expectEqual(order, (0..<10).map { "com.example.s\($0)" }, "错开: 十个来源一轮各查一次,不重复")

    // 启动延迟和间隔可以另给(调试深链调短间隔时):给了就照给的卡,不给还是那两个常数。
    func paced(_ sources: [Source], launchedAt: Date = launched, lastRunAt: Date? = nil, delay: TimeInterval, spacing: TimeInterval) -> String? {
        Schedule.next(sources, now: autoUpdateNow, autoCheck: true, launchedAt: launchedAt, lastRunAt: lastRunAt,
                      launchDelay: delay, spacing: spacing)
    }
    expectEqual(paced([a], launchedAt: autoUpdateNow, delay: 0, spacing: 20), "com.example.a", "另给的节奏: 启动延迟给 0 时刚启动也查")
    expectEqual(paced([a], launchedAt: autoUpdateNow.addingTimeInterval(-9), delay: 10, spacing: 20), nil, "另给的节奏: 启动延迟照给的卡")
    expectEqual(paced([a, b], lastRunAt: autoUpdateNow.addingTimeInterval(-19), delay: 0, spacing: 20), nil, "另给的节奏: 间隔差一秒没到不查")
    expectEqual(paced([a, b], lastRunAt: autoUpdateNow.addingTimeInterval(-20), delay: 0, spacing: 20), "com.example.a", "另给的节奏: 间隔到了查下一个")
    expectEqual(next([a, b], lastRunAt: autoUpdateNow.addingTimeInterval(-20)), nil, "另给的节奏: 不给时还是平时的间隔")

    // 表的容差和交给日程的间隔。
    expectEqual(Schedule.timerTolerance(Schedule.spacing), 30, "表: 平时的容差 30 秒")
    expectEqual(Schedule.timerTolerance(20), 4, "表: 短周期的容差是周期的五分之一")
    expectEqual(Schedule.timerSpacing(Schedule.spacing), Schedule.spacing - 30, "表: 交给日程的间隔是周期减容差")
    expectEqual(Schedule.timerSpacing(20), 16, "表: 短周期同样减容差")
    expectEqual(Schedule.debugSpacingRange, 5...3600, "表: 调试间隔的范围")
    // 表每个周期响一次,每次晚 0~容差 不等:三个来源三次响完,一次不空。按周期原数卡的话,晚响之后那一次会被挡掉。
    for period in [Schedule.spacing, 20] {
        let tolerance = Schedule.timerTolerance(period)
        for lateness in [[tolerance, 0, tolerance, 0], [0, tolerance, 0, 0], [tolerance, tolerance / 2, 0, 0], [0, 0, 0, 0]] {
            func run(spacing: TimeInterval) -> [String?] {
                var sources = [autoUpdateSource("com.example.s0"), autoUpdateSource("com.example.s1"), autoUpdateSource("com.example.s2")]
                var last: Date?
                var picked: [String?] = []
                for (k, late) in lateness.enumerated() {
                    let at = autoUpdateNow.addingTimeInterval(Double(k) * period + late)
                    let id = Schedule.next(sources, now: at, autoCheck: true, launchedAt: launched, lastRunAt: last,
                                           launchDelay: 0, spacing: spacing)
                    picked.append(id)
                    guard let id else { continue }
                    last = at
                    sources = sources.map { $0.id == id ? Source(id: $0.id, isOn: true, address: $0.address, attemptedAt: at) : $0 }
                }
                return picked
            }
            expectEqual(run(spacing: Schedule.timerSpacing(period)), ["com.example.s0", "com.example.s1", "com.example.s2", nil],
                        "表: 周期 \(Int(period)) 秒、各次晚 \(lateness) 秒,三个来源三次响完、每个一次")
        }
        expectEqual(Schedule.next([a, b], now: autoUpdateNow, autoCheck: true, launchedAt: launched,
                                  lastRunAt: autoUpdateNow.addingTimeInterval(-(period - tolerance)), launchDelay: 0, spacing: period), nil,
                    "表: 按周期原数卡,晚响之后准点的那一次过不了(所以要减容差)")
    }
}

// MARK: - 记账

private func lyricPluginUpdateRecordBookkeeping() {
    typealias Record = LyricPluginUpdateRecord
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), t1 = t0.addingTimeInterval(90_000), t2 = t1.addingTimeInterval(90_000)
    let installed = "aa11", newer = "bb22"
    func finish(_ finding: LyricPluginUpdateFinding, after previous: Record? = nil, installed sha: String? = installed, at: Date = t0) -> Record {
        Record.finished(finding, previous: previous, installedSHA256: sha, now: at)
    }

    // 动手之前先记一笔:只动时刻。
    let first = Record.attempting(previous: nil, now: t0)
    expectEqual(first.attemptedAt, 1_800_000_000, "记账: 动手去查的时刻")
    expectEqual(first.result == nil && first.checkedAt == nil && first.available == nil, true, "记账: 还没查完时没有结论")
    expectEqual(first.finding(installedSHA256: installed), nil, "记账: 没有结论时读不出结论")
    let found = finish(.available(version: "1.3.0", sha256: newer))
    let again = Record.attempting(previous: found, now: t1)
    expectEqual(again.attemptedDate, t1, "记账: 再动手时时刻前进")
    var expected = found
    expected.attemptedAt = again.attemptedAt
    expectEqual(again, expected, "记账: 再动手时上一次的结论原样留着")

    // 各种结论。
    expectEqual(found.result, .available, "记账: 有新版")
    expectEqual(found.checkedDate, t0, "记账: 查完的时刻")
    expectEqual(found.available, Record.Available(version: "1.3.0", sha256: newer, installedSHA256: installed), "记账: 新版本号、新校验值和当时装着的那份")
    expectEqual(found.pendingUpdate(installedSHA256: installed)?.version, "1.3.0", "记账: 有新版等着装")
    expectEqual(found.pendingUpdate(installedSHA256: "AA11")?.version, "1.3.0", "记账: 校验值不分大小写")
    expectEqual(found.finding(installedSHA256: installed), .available(version: "1.3.0", sha256: newer), "记账: 结论读得回来")
    expectEqual(finish(.upToDate).finding(installedSHA256: installed), .upToDate, "记账: 已是最新")
    for reason in LyricPluginSigning.Reason.allCases {
        let record = finish(.rejected(reason))
        expectEqual(record.finding(installedSHA256: installed), .rejected(reason), "记账: 签名过不去(\(reason.rawValue))读得回来")
        expectEqual(record.pendingUpdate(installedSHA256: installed), nil, "记账: 签名过不去(\(reason.rawValue))的不算有新版")
    }
    for finding in [LyricPluginUpdateFinding.invalid, .differentSource, .couldNotCheck, .upToDate] {
        expectEqual(finish(finding).finding(installedSHA256: installed), finding, "记账: \(finding) 读得回来")
        expectEqual(finish(finding).pendingUpdate(installedSHA256: installed), nil, "记账: \(finding) 不算有新版")
    }
    for failure in [LyricPluginFetchFailure.notHTTPS, .malformed, .redirectedElsewhere, .tooLarge, .unreachable, .status(404), .status(503)] {
        expectEqual(finish(.failed(failure)).finding(installedSHA256: installed), .failed(failure), "记账: 没取到(\(failure))读得回来")
    }
    let recorded = String(decoding: (try? finish(.failed(.status(404))).encoded()) ?? Data(), as: UTF8.self)
    expectEqual(recorded.contains("example") || recorded.contains("http"), false, "记账: 记录里没有地址")

    // 已知的新版:没取到的那几次留着,查到别的结论就清掉。
    let offline = finish(.failed(.unreachable), after: found, at: t1)
    expectEqual(offline.result, .failed, "已知的新版: 这一次没取到照实记")
    expectEqual(offline.pendingUpdate(installedSHA256: installed)?.version, "1.3.0", "已知的新版: 断网那一次不把它清掉")
    expectEqual(finish(.couldNotCheck, after: offline, at: t2).pendingUpdate(installedSHA256: installed)?.sha256, newer, "已知的新版: 核对没跑起来也留着")
    expectEqual(finish(.failed(.unreachable), after: nil).pendingUpdate(installedSHA256: installed), nil, "已知的新版: 本来没有的不会凭空出现")
    for finding in [LyricPluginUpdateFinding.upToDate, .rejected(.keyChanged), .invalid, .differentSource] {
        expectEqual(finish(finding, after: found, at: t1).pendingUpdate(installedSHA256: installed), nil, "已知的新版: 查到 \(finding) 就清掉")
    }
    expectEqual(finish(.available(version: "1.4.0", sha256: "cc33"), after: found, at: t1).pendingUpdate(installedSHA256: installed)?.version, "1.4.0",
                "已知的新版: 又查到更新的就换成它")

    // 装过别的内容之后,记着的结论和新版都不作数。
    expectEqual(found.pendingUpdate(installedSHA256: newer), nil, "作废: 更新装上之后不再提示有新版")
    expectEqual(found.finding(installedSHA256: newer), nil, "作废: 更新装上之后旧结论不再显示")
    expectEqual(found.describes(installedSHA256: installed), true, "作废: 没换内容时结论说的就是这一份")
    for missing in [nil, ""] as [String?] {
        expectEqual(found.pendingUpdate(installedSHA256: missing), nil, "作废: 读不出装着的校验值时不提示")
        expectEqual(found.finding(installedSHA256: missing), nil, "作废: 读不出装着的校验值时不显示结论")
    }
    expectEqual(finish(.available(version: "1.3.0", sha256: newer), installed: nil).pendingUpdate(installedSHA256: ""), nil,
                "作废: 查的时候就读不出装着的校验值,不提示")

    // 检查更新装上的:跟商店 noteInstalledFromUpdateCheck 同一种写法改记录,新装的这份读得出「已是最新」,两个时刻都不动。
    let checking = Record.attempting(previous: found, now: t1)
    let checkedNewer = finish(.available(version: "1.3.0", sha256: newer), after: checking, at: t1.addingTimeInterval(4))
    var afterUpdate = Record.finished(.upToDate, previous: checkedNewer, installedSHA256: newer, now: checkedNewer.checkedDate ?? t2)
    afterUpdate.attemptedAt = checkedNewer.attemptedAt
    expectEqual(checkedNewer.finding(installedSHA256: newer), nil, "装上更新: 不改写记录时新装的这份读不出结论(详情只剩时刻)")
    expectEqual(afterUpdate.finding(installedSHA256: newer), .upToDate, "装上更新: 新装的这份读得出已是最新")
    expectEqual(afterUpdate.pendingUpdate(installedSHA256: newer), nil, "装上更新: 不再提示有新版")
    expectEqual(afterUpdate.checkedDate, checkedNewer.checkedDate, "装上更新: 时刻沿用取到它的那次检查")
    expectEqual(afterUpdate.attemptedDate, checkedNewer.attemptedDate, "装上更新: 一天一次的闸不清零")

    // 落盘的样子:读回来一样;老版本、坏文件读不出来就当没有。
    let data = (try? offline.encoded()) ?? Data()
    expectEqual(Record.decode(data), offline, "落盘: 写出去读回来一样")
    expectEqual(Record.decode(Data("{}".utf8)), nil, "落盘: 缺了动手时刻的不认")
    expectEqual(Record.decode(Data("not json".utf8)), nil, "落盘: 坏文件不认")
    expectEqual(Record.decode(Data(#"{"attemptedAt":5,"result":"someday"}"#.utf8)), nil, "落盘: 不认识的结论整份不认")
    expectEqual(Record.decode(Data(#"{"attemptedAt":5,"future":1}"#.utf8))?.attemptedAt, 5, "落盘: 多出来的键不碍事")
}

private func lyricPluginUpdateRecordFile() {
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-update-record-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: work) }
    let plugins = LyricPluginDirectory(root: work.appendingPathComponent("plugins"))
    let id = "com.example.recorded"
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func manifest(_ version: String) -> LyricPluginManifest {
        var m = LyricPluginManifest(id: id, name: "Recorded", version: version, hosts: ["https://lyrics.example.com"], provides: ["line"])
        m.updateURL = "https://lyrics.example.com/source.js"
        return m
    }
    func validation(_ script: Data, _ version: String) -> LyricPluginValidation {
        LyricPluginValidation(ok: true, sha256: LyricPluginUpdate.sha256(script), bytes: script.count, manifest: manifest(version))
    }
    let v1 = Data("// one".utf8), v2 = Data("// two".utf8)
    let record = LyricPluginUpdateRecord.finished(.available(version: "2.0.0", sha256: LyricPluginUpdate.sha256(v2)), previous: nil,
                                                 installedSHA256: LyricPluginUpdate.sha256(v1), now: now)

    expectEqual(plugins.updateRecord(id), nil, "记录文件: 来源没装时没有记录")
    expectEqual(plugins.setUpdateRecord(record, for: id), false, "记录文件: 来源的目录不在时不写")
    expectEqual(fm.fileExists(atPath: plugins.directory(id).path), false, "记录文件: 不会为了记录把已移除的来源目录建回来")
    // 不合规的 id 指到来源目录外面一个真有的文件夹:不往里写,里面放着记录文件也不读。
    let outside = work.appendingPathComponent("escape")
    try? fm.createDirectory(at: plugins.root, withIntermediateDirectories: true)
    try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
    expectEqual(plugins.setUpdateRecord(record, for: "../escape"), false, "记录文件: 不合规的 id 不写")
    expectEqual(fm.fileExists(atPath: outside.appendingPathComponent(LyricPluginDirectory.updateCheckName).path), false,
                "记录文件: 不合规的 id 写不到来源目录外面")
    try? record.encoded().write(to: outside.appendingPathComponent(LyricPluginDirectory.updateCheckName))
    expectEqual(plugins.updateRecord("../escape"), nil, "记录文件: 不合规的 id 不读")

    _ = try? plugins.install(script: v1, validation: validation(v1, "1.0.0"))
    expectEqual(plugins.updateRecord(id), nil, "记录文件: 刚装上、没查过时没有记录")
    expectEqual(plugins.setUpdateRecord(record, for: id), true, "记录文件: 装着的来源写得进去")
    expectEqual(plugins.updateRecord(id), record, "记录文件: 读回来一样")
    let file = plugins.directory(id).appendingPathComponent(LyricPluginDirectory.updateCheckName)
    expectEqual(LyricPluginDirectory.updateCheckName, "update-check.json", "记录文件: 文件名")
    expectEqual(fm.fileExists(atPath: file.path), true, "记录文件: 在来源自己的目录里")
    let metaBefore = try? Data(contentsOf: plugins.directory(id).appendingPathComponent(LyricPluginDirectory.metaName))
    _ = plugins.setUpdateRecord(.attempting(previous: record, now: now.addingTimeInterval(60)), for: id)
    expectEqual(try? Data(contentsOf: plugins.directory(id).appendingPathComponent(LyricPluginDirectory.metaName)), metaBefore,
                "记录文件: 记账不动 meta.json(它的内容算进引擎的插件指纹)")
    expectEqual(plugins.plugin(id).flatMap { plugins.updateRecord(id)?.pendingUpdate(installedSHA256: $0.meta?.sha256) }?.version, "2.0.0",
                "记录文件: 对着装着的那份读得出有新版")

    // 更新装上:记录跟着带过来(一天一次的闸不清零),但提示作废。
    _ = try? plugins.install(script: v2, validation: validation(v2, "2.0.0"))
    expectEqual(plugins.updateRecord(id)?.attemptedAt, Int64(now.timeIntervalSince1970) + 60, "记录文件: 更新之后动手时刻还在")
    expectEqual(plugins.plugin(id).flatMap { plugins.updateRecord(id)?.pendingUpdate(installedSHA256: $0.meta?.sha256) }, nil,
                "记录文件: 更新装上之后不再提示有新版")
    try? Data("garbage".utf8).write(to: file)
    expectEqual(plugins.updateRecord(id), nil, "记录文件: 坏文件当没有")

    // 移除来源:记录一起没。
    try? plugins.remove(id)
    expectEqual(fm.fileExists(atPath: file.path), false, "记录文件: 移除来源时一起删")
    expectEqual(plugins.updateRecord(id), nil, "记录文件: 移除之后没有记录")
    let engine = autoUpdateRepoText("lyrimuse-engine/pluginstore.go")
    expectEqual(engine.contains("update-check"), false, "记录文件: 引擎不读它")
}

// MARK: - App 接线

private func lyricPluginAutoUpdateWiring() {
    let page = autoUpdateRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let store = autoUpdateRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let checker = autoUpdateRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginUpdateChecker.swift")
    let debug = autoUpdateRepoText("lyrimuse/Sources/lyrimuse/Settings/DebugDeepLinks.swift")
    let delegate = autoUpdateRepoText("lyrimuse/Sources/lyrimuse/AppDelegate.swift")

    // 启动时开表;表一响只问日程,一次查一个。
    expectEqual(sourceHas(delegate, "LyricPluginUpdateChecker.shared.start()"), true, "自动检查: App 启动时开始")
    expectEqual(sourceHas(checker, "private var period: TimeInterval { debugSpacing ?? LyricPluginUpdateSchedule.spacing }"), true,
                "自动检查: 表的周期就是两个来源之间的间隔,调试时用调短的那个")
    let schedule = sourceBody("private func schedule() {", in: checker)
    expectEqual(sourceHas(schedule, "timer?.invalidate() let timer = Timer(timeInterval: period, repeats: true)"), true, "自动检查: 重起表之前收掉旧的,只留一只")
    expectEqual(sourceHas(schedule, "timer.tolerance = LyricPluginUpdateSchedule.timerTolerance(period)"), true, "自动检查: 表的容差跟日程用的是同一个数")
    let tick = sourceBody("func tick(now: Date = Date()) async {", in: checker)
    expectEqual(sourceHas(tick, "guard !running, store.autoUpdateCheck, FeatureSettingsStore.shared.anyLyricPluginOn else { return } store.refresh()"), true,
                "自动检查: 开关关着、或设置里一个来源都没开时什么都不做,连来源目录都不读")
    expectEqual(sourceHas(tick, "guard let id = LyricPluginUpdateSchedule.next(store.updateSources, now: now, autoCheck: store.autoUpdateCheck, launchedAt: launchedAt, lastRunAt: lastRunAt, launchDelay: debugSpacing == nil ? LyricPluginUpdateSchedule.launchDelay : 0, spacing: LyricPluginUpdateSchedule.timerSpacing(period)) else { return }"), true,
                "自动检查: 查哪个由日程定;间隔按表的周期减容差给,平时照等启动延迟")
    expectEqual(sourceHas(tick, "lastRunAt = now await check(id, feed: nil)"), true, "自动检查: 查之前记下这一次,下一个隔开")
    let sources = sourceBody("var updateSources: [LyricPluginUpdateSchedule.Source] {", in: store)
    expectEqual(sourceHas(sources, "LyricPluginUpdateSchedule.Source(id: $0.id, isOn: isOn($0.id), address: LyricPluginUpdate.address(meta: $0.meta), attemptedAt: updateRecords[$0.id]?.attemptedDate)"), true,
                "自动检查: 日程看的是名单里开没开、更新地址、上一次动手的时刻")

    // 查的那一下:先记账再发请求;请求用手动检查的那一份设置;新内容只做静态核对;不安装。
    let check = sourceBody("private func check(_ id: String, feed: URL?) async {", in: checker)
    expectEqual(sourceHas(check, "store.noteUpdateAttempt(id) let fetched: Result<Data, LyricPluginFetchFailure>"), true, "自动检查: 发请求之前先记一笔")
    expectEqual(sourceHas(check, "fetched = await store.fetcher.fetch(address, purpose: .autoUpdate)"), true, "自动检查: 用手动检查的同一份下载设置")
    expectEqual(sourceCount(checker, ".fetch("), 1, "自动检查: 一次检查只发这一个请求")
    expectEqual(sourceHas(check, "let finding = await store.automaticFinding(for: plugin, fetched: fetched) store.noteUpdateCheck(id, finding, checked: plugin)"), true,
                "自动检查: 查完把结论记下")
    expectEqual(sourceHas(check, "guard let plugin = store.installed.first(where: { $0.id == id }), let address = LyricPluginUpdate.address(meta: plugin.meta) else { return }"), true,
                "自动检查: 地址就是手动检查用的那个")
    let finding = sourceBody("func automaticFinding(for plugin: InstalledLyricPlugin, fetched: Result<Data, LyricPluginFetchFailure>) async -> LyricPluginUpdateFinding {", in: store)
    expectEqual(sourceHas(finding, "if LyricPluginUpdate.isCurrent(data, meta: plugin.meta) { return .upToDate }"), true, "自动检查: 内容没变不调引擎")
    expectEqual(sourceHas(finding, "await LyricPluginEngine.validate(payload.file, sourceURL: plugin.meta?.sourceURL, load: false)"), true,
                "自动检查: 新内容只做静态核对,不在后台执行新脚本")
    expectEqual(sourceHas(finding, "defer { discard(payload) }"), true, "自动检查: 核对用的临时文件用完就删")
    expectEqual(sourceHas(store, #"if !load { args.append("--no-load") }"#), true, "自动检查: 静态核对给 plugin-validate 带 --no-load")
    for (name, text) in [("LyricPluginUpdateChecker.swift", checker), ("automaticFinding", finding)] {
        expectEqual(text.contains("install(") || text.contains("pendingSheet") || text.contains("setOn(") || text.contains("setEnabled("), false,
                    "自动检查: \(name) 里不安装、不开面板、不动开关")
    }
    expectEqual(checker.contains("UNUserNotification") || checker.contains("NSAlert") || checker.contains("NSUserNotification"), false,
                "自动检查: 不弹通知、不弹窗")
    expectEqual(sourceHas(checker, #"Self.logger.info("automatic update check finished result=\(Self.label(finding), privacy: .public)")"#), true,
                "自动检查: 日志只记结论的类别")
    expectEqual(sourceBody("private static func label(_ finding: LyricPluginUpdateFinding) -> String {", in: checker).contains("version"), false,
                "自动检查: 日志不带版本号、id、地址")

    // 手动检查也记账:自动的同一天不再查,「上次检查」跟着更新。
    let sheet = sourceBody("struct LyricPluginAddSheet: View {", in: page)
    let manual = sourceBody("private func checkForUpdate(id: String, feed: URL?) async {", in: sheet)
    expectEqual(sourceHas(manual, "phase = .fetching // 手动查的也记一笔:自动检查同一天不再查这个来源,详情面板的「上次检查」跟着更新。 store.noteUpdateAttempt(id)"), true,
                "手动检查: 发请求之前同样记一笔")
    expectEqual(sourceHas(manual, "phase = .fetchFailed(failure) store.noteUpdateCheck(id, .failed(failure), checked: plugin)"), true, "手动检查: 没取到记下")
    expectEqual(sourceHas(manual, "phase = .upToDate store.noteUpdateCheck(id, .upToDate, checked: plugin)"), true, "手动检查: 已是最新记下")
    expectEqual(sourceHas(manual, "store.noteUpdateCheck(id, .of(outcome, validation: validation), checked: plugin)"), true, "手动检查: 核对之后的结论记下")
    expectEqual(sourceHas(manual, "fetched = await store.fetcher.fetch(address, purpose: .update)"), true, "手动检查: 用同一份下载设置")
    let fetcher = sourceBody("var fetcher: LyricPluginFetcher {", in: store)
    expectEqual(sourceHas(fetcher, "fetcher.allowsLoopbackHTTP = debugAllowsLoopback"), true, "下载设置: 本机地址只跟着调试开关")
    expectEqual(sourceCount(store, "debugAllowsLoopback = "), 1, "下载设置: 调试开关默认关,这个文件里没有别处打开它")
    expectEqual(sourceHas(store, "var debugAllowsLoopback = false"), true, "下载设置: 调试开关默认关")
    let note = sourceBody("func noteUpdateCheck(_ id: String, _ finding: LyricPluginUpdateFinding, checked: InstalledLyricPlugin, now: Date = Date()) {", in: store)
    expectEqual(sourceHas(note, "let installedSHA = checked.meta?.sha256") && !note.contains("directory.plugin(id)"), true,
                "记账: 校验值记拿去比的那份,不在查完时重读文件夹(查的过程中可能换装了别的版本)")
    expectEqual(sourceHas(note, "directory.setUpdateRecord(.finished(finding, previous: directory.updateRecord(id), installedSHA256: installedSHA, now: now), for: id)"), true,
                "记账: 结论连同装着的那份的校验值一起记")
    let install = sourceBody("func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil, fromUpdateCheck: Bool = false) throws {", in: store)
    expectEqual(sourceHas(install, "guard !fromUpdateCheck else { noteInstalledFromUpdateCheck(plugin) return }"), true,
                "记账: 检查更新装上之后改写记录,详情「上次检查」不只剩时刻")
    let installedNote = sourceBody("private func noteInstalledFromUpdateCheck(_ plugin: InstalledLyricPlugin, now: Date = Date()) {", in: store)
    expectEqual(sourceHas(installedNote, "let previous = directory.updateRecord(plugin.id) var record = LyricPluginUpdateRecord.finished(.upToDate, previous: previous, installedSHA256: plugin.meta?.sha256, now: previous?.checkedDate ?? now) if let previous { record.attemptedAt = previous.attemptedAt } directory.setUpdateRecord(record, for: plugin.id)"), true,
                "记账: 装上的记成已是最新,校验值是新装的这份,两个时刻沿用那次检查")

    // 界面:开关、列表行的小标、摘要里的个数、详情的上次检查和按钮。
    let card = sourceBody("private var optionsCard: some View {", in: page)
    expectEqual(sourceHas(card, #"lyricPluginsPageIcon("arrow.triangle.2.circlepath", tint: 0x2DB84D, top: 0x40C860) } label: { Text(L10n.t("自动检查更新"))"#)
                    && sourceHas(card, #"Text(L10n.t("每天检查一次，发现新版本后由你决定是否更新"))"#), true,
                "开关: 列表页上一行,一句说明")
    expectEqual(sourceHas(card, "isOn: Binding(get: { store.autoUpdateCheck }, set: { store.setAutoUpdateCheck($0) })"), true, "开关: 读写的是这一个设置")
    expectEqual(sourceHas(card, #".settingsSearchHighlight(title: L10n.t("自动检查更新"))"#), true, "开关: 设置搜索命中时亮这一行")
    expectEqual(sourceHas(page, "LyricPluginRow(plugin: plugin) } switchesHint } } optionsCard }"), true,
                "开关: 排在来源卡下面,不套条件,没装来源时也在")
    expectEqual(sourceHas(page, #"if store.pendingUpdate(plugin) != nil { LyricPluginTag(text: L10n.t("有新版本"), tint: .accentColor) }"#), true,
                "列表行: 有新版等着装时名字后面多一枚小标")
    let pending = sourceBody("func pendingUpdate(_ plugin: InstalledLyricPlugin) -> LyricPluginUpdateRecord.Available? {", in: store)
    expectEqual(sourceHas(pending, "updateRecords[plugin.id]?.pendingUpdate(installedSHA256: plugin.meta?.sha256)"), true, "列表行: 有没有新版对着现在装着的这一份判")
    let count = sourceBody("var updatesAvailableCount: Int {", in: store)
    expectEqual(sourceHas(count, "installed.filter { isOn($0.id) && pendingUpdate($0) != nil }.count") && !count.contains("guard"), true,
                "摘要: 只数开着的来源,没有别的闸")
    let summary = sourceBody("struct LyricPluginsSummaryLabel: View {", in: page)
    expectEqual(sourceHas(summary, #"if updates > 0 { Text(verbatim: " · ").foregroundStyle(.secondary) Text(String(format: L10n.plural("%@ 个可更新", count: updates), updates.formatted())) .foregroundStyle(.secondary) }"#), true,
                "摘要: 有新版的个数接在后面,同一种灰")
    expectEqual(sourceCount(page, #"L10n.plural("%@ 个可更新""#), 1, "摘要: 这一句只在共用的摘要里")
    let last = sourceBody("private func lastCheckRow(_ plugin: InstalledLyricPlugin) -> LyricPluginFacts.Row? {", in: page)
    expectEqual(sourceHas(last, "guard store.canCheckForUpdate(plugin), let record = store.updateRecords[plugin.id], let date = record.checkedDate else { return nil }"), true,
                "详情: 有更新地址、查完过一次才有上次检查这一行")
    expectEqual(sourceHas(last, #"guard let finding = record.finding(installedSHA256: plugin.meta?.sha256) else { return .init(label: L10n.t("上次检查"), value: when) }"#), true,
                "详情: 结论说的不是现在装着的这一份时只写时刻")
    expectEqual(sourceHas(last, #"return .init(label: L10n.t("上次检查"), value: LyricPluginText.updateFinding(finding), detail: when, tint: tint)"#), true,
                "详情: 写明这次检查的结论和时刻")
    expectEqual(sourceHas(page, "if let row = lastCheckRow(plugin) { rows.append(row) }"), true, "详情: 上次检查接在地址后面")
    expectEqual(sourceHas(page, #"Button(store.pendingUpdate(plugin) != nil ? L10n.t("更新…") : L10n.t("检查更新")) { store.checkForUpdate(plugin.id) }"#), true,
                "详情: 查到新版后那颗按钮写更新…,点了走的还是更新面板")
    let text = sourceBody("static func updateFinding(_ finding: LyricPluginUpdateFinding) -> String {", in: store)
    expectEqual(sourceHas(text, #"case .rejected(let reason): return signingRejection(reason)"#), true, "详情: 签名过不去的写原因,不写有新版")
    expectEqual(sourceHas(text, #"case .invalid: return L10n.t("新版本的脚本不符合规范")"#), true, "详情: 清单不合规的写明,不写有新版")
    expectEqual(sourceHas(text, #"case .failed(let failure): return String(format: L10n.t("%1$@：%2$@"), L10n.t("无法检查更新"), fetchFailure(failure))"#), true,
                "详情: 没取到的写原因")

    // 调试深链:走的是同一个入口,不带地址,不直接安装。
    func handler(_ name: String, until next: String) -> String {
        debug.components(separatedBy: "case let .\(name)").dropFirst().first?.components(separatedBy: "case let .\(next)").first ?? ""
    }
    let auto = handler("lyricPluginAutoCheck(id, file):", until: "lyricPluginUpdateAge")
    expectEqual(sourceHas(auto, "await LyricPluginUpdateChecker.shared.checkNow(id, feed: file.map { URL(fileURLWithPath: $0) })"), true,
                "调试深链: 自动检查走检查器自己的入口,喂的是本机文件")
    let now = sourceBody("func checkNow(_ id: String, feed: URL?, now: Date = Date()) async -> Bool {", in: checker)
    expectEqual(sourceHas(now, "LyricPluginUpdateSchedule.isDue(source, now: now, autoCheck: store.autoUpdateCheck) else { return false }"), true,
                "调试深链: 「自动检查更新」、来源自己的开关和一天一次的闸照样要过")
    expectEqual(sourceHas(handler("lyricPluginAutoUpdate(on):", until: "lyricPluginAutoCheck"), "LyricPluginStore.shared.setAutoUpdateCheck(on)"), true,
                "调试深链: 开关走页面上那个入口")
    expectEqual(sourceHas(handler("lyricPluginUpdateAge(id, seconds):", until: "lyricPluginLoopback"), "store.debugBackdateUpdateAttempt(id, seconds: seconds)"), true,
                "调试深链: 只往回拨动手的时刻")
    let backdate = sourceBody("func debugBackdateUpdateAttempt(_ id: String, seconds: Int, now: Date = Date()) -> Bool {", in: store)
    expectEqual(sourceHas(backdate, "guard installed.contains(where: { $0.id == id }) else { return false }"), true, "调试深链: 拨时刻只认装着的来源")
    expectEqual(sourceHas(handler("lyricPluginLoopback(on):", until: "lyricsSourceOrder"), "LyricPluginStore.shared.debugAllowsLoopback = on"), true,
                "调试深链: 本机地址的口子只在进程里")
    expectEqual(sourceHas(handler("lyricPluginUpdateSpacing(seconds):", until: "lyricPluginSetting"), "LyricPluginUpdateChecker.shared.debugSetSpacing(seconds)"), true,
                "调试深链: 间隔交给检查器")
    let pace = sourceBody("func debugSetSpacing(_ seconds: Int?) {", in: checker)
    expectEqual(sourceHas(pace, "debugSpacing = seconds.map(TimeInterval.init) schedule()"), true, "调试深链: 间隔只记在进程里,表按新周期重起")
    for name in ["lyricPluginAutoUpdate(on):", "lyricPluginAutoCheck(id, file):", "lyricPluginUpdateAge(id, seconds):", "lyricPluginLoopback(on):",
                 "lyricPluginUpdateSpacing(seconds):"] {
        let body = debug.components(separatedBy: "case let .\(name)").dropFirst().first?.components(separatedBy: "\n        case ").first ?? ""
        expectEqual(body.isEmpty || body.contains("install(") || body.contains("UserDefaults"), false, "调试深链: \(name) 不安装、不落盘到偏好")
    }
}
