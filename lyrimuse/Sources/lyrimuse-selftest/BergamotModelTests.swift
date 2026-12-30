import CryptoKit
import Foundation
import LyrimuseCore

private final class AsyncBox<T>: @unchecked Sendable { var value: T? }

/// 在同步的测试里等一段异步代码跑完。
private func wait<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T? {
    let box = AsyncBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await body()
        done.signal()
    }
    _ = done.wait(timeout: .now() + 10)
    return box.value
}

func runBergamotModelTests() {
    let fm = FileManager.default
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    func route(_ from: String, _ to: String) -> [String] { BergamotModelCatalog.route(from: from, to: to).map(\.id) }

    do {
        let packs = BergamotModelCatalog.packs
        expectEqual(packs.count > 100, true, "清单: 生成表解得出来,解坏了会少")
        expectEqual(packs.values.filter { pack in
            pack.files.flatMap(\.names).sorted() != BergamotModelCatalog.fileNames.sorted()
                || pack.files.contains { $0.url.scheme != "https" || $0.downloadSHA256.count != 64 || $0.unpackedSHA256.count != 64 || $0.downloadSize <= 0 }
        }.count, 0, "清单: 每个方向四个文件齐,地址是 https,两个 sha256 都在")
        expectEqual(packs.values.filter { $0.source != "en" && $0.target != "en" }.count, 0, "清单: 都以英语为中心")

        expectEqual(route("en", "zh"), ["en-zh-Hans"], "方向: 英 → 简中一跳")
        expectEqual(route("ja", "zh-Hans"), ["ja-en", "en-zh-Hans"], "方向: 日 → 简中经英语两跳")
        expectEqual(route("zh-Hant", "en"), ["zh-Hant-en"], "方向: 繁中 → 英一跳")
        expectEqual(route("en", "zh-TW"), ["en-zh-Hant"], "方向: zh-TW 归到繁中")
        expectEqual(route("ko", "pt-BR"), ["ko-en", "en-pt"], "方向: 地区去掉")
        expectEqual([route("ja", "ja"), route("zh-Hant", "zh-Hans"), route("xx", "en"), route("en", "xx")].filter { !$0.isEmpty }.count, 0,
                    "方向: 同一种语言、简繁之间、没有模型的语言都翻不了")
        let sources = BergamotModelCatalog.sources(for: "zh-Hans")
        expectEqual([sources.contains("en"), sources.contains("ja"), sources.contains("zh-Hans"), sources.contains("zh-Hant")],
                    [true, true, false, false], "源语言: 列得出英日,不列中文自己")
        let onDisk: Set<String> = ["en-zh-Hans", "ja-en", "ko-en", "en-ja"]
        expectEqual([BergamotModelCatalog.sourcesLost(removing: "en", to: "zh-Hans", installed: onDisk),
                     BergamotModelCatalog.sourcesLost(removing: "ja", to: "zh-Hans", installed: onDisk),
                     BergamotModelCatalog.sourcesLost(removing: "en", to: "zh-Hans", installed: ["en-zh-Hans"]),
                     BergamotModelCatalog.sourcesLost(removing: "xx", to: "zh-Hans", installed: onDisk)],
                    [["ja", "ko"], [], [], []], "删除: 英 → 中没了,下载好的日、韩跟着翻不了;没下载的不算,删日语不影响别的")
        // 设置里能选的每种译文语言都有模型。取值名单跟设置枚举的逐字对账在 telemetry 组。
        let choices = TelemetrySettingChoices.values.first { $0.setting == "lyricsTranslationLanguage" }?.values ?? []
        let targets = choices.filter { $0 != "auto" }
        expectEqual(targets.count, 20, "译文语言: 读到设置里那 20 种")
        expectEqual(targets.filter { BergamotModelCatalog.sources(for: $0).count < 40 }, [], "译文语言: 每种都有能翻过去的模型")
    }

    // 下载安放:假下载写出给定内容,假「解压」去掉前缀。
    let root = fm.temporaryDirectory.appendingPathComponent("lyrimuse-bergamot-\(getpid())-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    func file(_ names: [String], _ body: String) -> BergamotModelPack.File {
        let plain = Data(body.utf8), packed = Data("Z:\(body)".utf8)
        return .init(names: names, url: URL(string: "https://example.invalid/\(names[0])?\(body)")!, downloadSize: Int64(packed.count),
                     downloadSHA256: sha(packed), unpackedSize: Int64(plain.count), unpackedSHA256: sha(plain))
    }
    let pack = BergamotModelPack(source: "en", target: "zh-Hans", version: "9",
                                 files: [file(["model.bin"], "model"), file(["lex.bin"], "lex"), file(["srcvocab.spm", "trgvocab.spm"], "vocab")])
    @Sendable func fetch(_ url: URL, _ destination: URL, _ progress: @Sendable (Int64) -> Void) throws {
        let data = Data("Z:\(url.query ?? "")".utf8)
        progress(Int64(data.count))
        try data.write(to: destination)
    }
    let unpack: BergamotModelInstaller.Unpack = { input, output in
        try Data(contentsOf: input).dropFirst(2).write(to: output)
    }
    func install(_ pack: BergamotModelPack, free: Int64 = .max, fetch: @escaping BergamotModelInstaller.Fetch,
                 unpack: @escaping BergamotModelInstaller.Unpack = unpack) -> String {
        let installer = BergamotModelInstaller(root: root, fetch: fetch, unpack: unpack, freeSpace: { _ in free })
        return wait {
            do { try await installer.install(pack); return "ok" } catch is CancellationError { return "cancelled" } catch {
                switch error as? BergamotModelInstaller.Failure {
                case .download: return "download"
                case .corrupted: return "corrupted"
                case .noSpace: return "noSpace"
                case .disk: return "disk"
                case nil: return "other"
                }
            }
        } ?? "timeout"
    }
    func leftovers() -> [String] {
        (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(".staging").path)) ?? []
    }

    expectEqual(install(pack, fetch: { _, _, _ in throw URLError(.notConnectedToInternet) }), "download", "下载: 连不上报下载失败")
    expectEqual(install(pack, fetch: { try fetch($0, $1, $2); try Data("Z:mode1".utf8).write(to: $1) }), "corrupted", "下载: 大小对、内容不对报校验失败")
    expectEqual(install(pack, fetch: fetch, unpack: { _, output in try Data("x".utf8).write(to: output) }), "corrupted", "下载: 解出来的内容不对报校验失败")
    expectEqual(install(pack, free: 1000, fetch: fetch), "noSpace", "下载: 空间不够不开始")
    expectEqual(install(pack, fetch: { _, _, _ in throw CancellationError() }), "cancelled", "下载: 取消单独报")
    expectEqual([Array(BergamotModelInstaller.installed(in: root)), leftovers()], [[], []], "下载: 失败和取消都不留东西")

    let seen = AsyncBox<[Int64]>()
    seen.value = []
    let lock = NSLock()
    let good = BergamotModelInstaller(root: root, fetch: fetch, unpack: unpack, freeSpace: { _ in .max })
    let ok = wait { () -> Bool in
        (try? await good.install(pack) { value in lock.withLock { seen.value?.append(value) } }) != nil
    }
    expectEqual(ok, true, "安放: 装得上")
    expectEqual(seen.value?.last == pack.downloadSize && seen.value == seen.value?.sorted(), true, "安放: 进度只增不减、到头是总大小")
    expectEqual(BergamotModelInstaller.installed(in: root), ["en-zh-Hans"], "安放: 认得出已下载的方向")
    let home = root.appendingPathComponent("en-zh-Hans")
    expectEqual(BergamotModelCatalog.fileNames.map { (try? String(contentsOf: home.appendingPathComponent($0), encoding: .utf8)) ?? "" },
                ["model", "vocab", "vocab", "lex"], "安放: 共用的词表落成两个名字")
    expectEqual(BergamotModelInstaller.installedBytes(in: root), pack.unpackedSize, "安放: 占用跟清单算的一样")
    expectEqual((try? root.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup, true, "安放: 模型目录不进 Time Machine")
    expectEqual(leftovers(), [], "安放: 暂存清干净")
    expectEqual(install(pack, fetch: { _, _, _ in throw URLError(.timedOut) }) == "download" && BergamotModelInstaller.installed(in: root) == ["en-zh-Hans"],
                true, "重下: 失败时原来那份还在")
    expectEqual(install(pack, fetch: fetch), "ok", "重下: 换掉原来那份")

    try? fm.removeItem(at: home.appendingPathComponent("lex.bin"))
    expectEqual(BergamotModelInstaller.installed(in: root), [], "已下载: 缺一个文件就不算")
    try? BergamotModelInstaller.remove("../x", from: root)
    try? BergamotModelInstaller.remove("en-zh-Hans", from: root)
    expectEqual([fm.fileExists(atPath: home.path), leftovers().isEmpty], [false, true], "删除: 整个方向删掉,暂存不留")
    try? Data("x".utf8).write(to: root.appendingPathComponent(".staging/ja-en-1"))
    BergamotModelInstaller.sweepStaging(in: root)
    expectEqual(leftovers(), [], "启动: 清掉上次没下完的")

    // 校验按 1 MiB 一块读:跨好几块、最后一块不满的,后面的块坏了的,一个字节都没有的。
    let big = Data(repeating: 1, count: 1 << 20) + Data(repeating: 2, count: 1 << 20) + Data(repeating: 3, count: 1000)
    func bigInstall(_ plain: Data, damage: Int? = nil) -> String {
        let one = BergamotModelPack.File(names: ["model.bin"], url: URL(string: "https://example.invalid/big")!, downloadSize: Int64(plain.count),
                                         downloadSHA256: sha(plain), unpackedSize: Int64(plain.count), unpackedSHA256: sha(plain))
        var served = plain
        if let damage { served[damage] ^= 1 }
        let body = served
        return install(BergamotModelPack(source: "en", target: "ja", version: "9", files: [one]),
                       fetch: { _, destination, _ in try body.write(to: destination) }, unpack: { try fm.copyItem(at: $0, to: $1) })
    }
    expectEqual([bigInstall(big), bigInstall(big, damage: big.count - 1), bigInstall(big, damage: 1 << 20), bigInstall(Data())],
                ["ok", "corrupted", "corrupted", "ok"], "校验: 跨块的文件对得上,后面的块坏一个字节就不过,空文件照样算")

    do {
        let engine = source("lyrimuse-engine/translate_bergamot.go")
        expectEqual(sourceBytes(engine, contain: "\"\(BergamotModelInstaller.directoryName)\""), true, "接线: 模型目录跟引擎同一个名字")
        let features = source("lyrimuse/Sources/lyrimuse/Settings/FeatureSettingsStore.swift")
        let engineFeatures = source("lyrimuse-engine/features.go")
        for key in ["lyrics_translation_engines", "lyrics_bergamot_translation", "lyrics_translation_on_device_only"] {
            expectEqual(sourceBytes(features, contain: "\"\(key)\"") && sourceBytes(engineFeatures, contain: "json:\"\(key)"), true,
                        "接线: \(key) 两边同一个键名")
        }
        let helper = source("lyrimuse/native/bergamot/lyrics-translate-bergamot.mm")
        expectEqual(BergamotModelCatalog.fileNames.filter { !sourceBytes(helper, contain: "\"\($0)\"") }, [], "接线: helper 认同样的四个文件名")
        let settings = source("lyrimuse/Sources/lyrimuse/Settings/TranslationEngineRows.swift")
        expectEqual(sourceHas(settings, "case .bergamot:\nif BergamotModelStore.isAvailable {\nBergamotModelSection()")
                        && sourceHas(features, "if !BergamotModelStore.isAvailable { out.remove(.bergamot) }"), true,
                    "接线: 没带翻译程序的构建不列 Bergamot,也不显示模型那一段")
        let store = source("lyrimuse/Sources/lyrimuse/Settings/BergamotModelStore.swift")
        expectEqual(sourceHas(store, "guard !Task.isCancelled else { return }\n await self?.run(source, to: target)")
                        && sourceHas(sourceBody("func cancel(_ source: String) {", in: store),
                                     "guard running != source else { return }\n jobs[source] = nil\n progress[source] = nil"), true,
                    "接线: 排队中取消的下载当场从进度里撤掉,轮到它时也不再开下")
    }
}
