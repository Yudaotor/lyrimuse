import Foundation
import LyrimuseCore

private typealias V = PlayerVariants

/// 「音乐 App」格子的版本角标与版本浮层:版本目录跟别名表对得上、排除表收成生效的那份、拨开关的规则(关掉最后一个 = 取消勾选
/// 整款)、空表等于没这个设置、门控(关掉的版本不认、别名映射照旧)、读 features.json、接线契约。见 02 章决策 362。
@MainActor
func runPlayerVariantsTests() {
    let mac = PlaybackPlayer.kugou.bundleIdentifier
    let ipad = KugouIPadNowPlaying.bundleID
    let lite = KugouLiteNowPlaying.bundleID
    let qqIPad = QQIPadNowPlaying.bundleID

    // ---- 版本目录 ----
    do {
        for (player, variants) in V.catalog {
            let ids = variants.map(\.bundleID)
            expectEqual(Set(ids), Set(PlayerBundleAliases.all(for: player.bundleIdentifier)),
                        "版本目录: \(player.rawValue) 的版本跟别名表加本体逐个对上")
            expectEqual(ids.first, player.bundleIdentifier, "版本目录: \(player.rawValue) 本体排第一")
            expectEqual(variants.count >= 2, true, "版本目录: \(player.rawValue) 至少两个版本才出角标")
            expectEqual(variants.allSatisfy { $0.player == player }, true, "版本目录: \(player.rawValue) 每个版本记的播放器是它自己")
            expectEqual(variants.allSatisfy { $0.limited == PlayerBundleAliases.otherClients.contains($0.bundleID) }, true,
                        "版本目录: \(player.rawValue) 缺喜欢 / 模式 / 音量的就是另一个程序的那几个版本")
        }
        let aliased = Set(PlayerBundleAliases.aliases.values)
        expectEqual(Set(V.catalog.keys), aliased, "版本目录: 别名表里有别的版本的播放器都进了目录,别的不进")
        expectEqual(V.variants(of: .kugou).map(\.kind), [.mac, .ipad, .concept], "版本目录: 酷狗按 Mac 版、iPad 版、概念版排")
        expectEqual(V.variants(of: .appleMusic), [], "版本目录: 只有一个版本的不出角标")
        expectEqual(V.variant(bundleID: lite)?.player, .kugou, "版本目录: 按 bundle id 找得到版本")
        expectEqual(V.variant(bundleID: "com.example.nope"), nil, "版本目录: 不在目录里的为 nil")
    }

    // ---- 排除表收成生效的那份 ----
    do {
        expectEqual(V.sanitized([]), [], "排除表: 空表 = 全部版本都认")
        expectEqual(V.sanitized([" \(lite) ", "com.example.nope"]), [lite], "排除表: 去空白,不在目录里的不认")
        expectEqual(V.sanitized([mac, ipad, lite, qqIPad]), [qqIPad], "排除表: 一款播放器的版本全在表里时整款不算")
    }

    // ---- 设置里留着的别名换成本体 ----
    do {
        let spotube = PlaybackPlayer.spotube.bundleIdentifier
        let legacy = SpotubePlayerInfo.legacyBundleID, nightly = SpotubePlayerInfo.nightlyBundleID
        let origin = "com.audirvana.Audirvana-Origin"
        for (alias, player) in PlayerBundleAliases.aliases {
            let manual = PlayerAliasMigration.trusted([" \(alias) ": "旧名字", "com.example.app": "Example"], players: [.appleMusic])
            expectEqual(manual.trusted, ["com.example.app": "Example"], "别名迁移: \(alias) 从信任名单里挪走,别的 App 留着")
            expectEqual(manual.players, [.appleMusic, player], "别名迁移: 手动选择时补勾 \(player.rawValue)")
            expectEqual(PlayerAliasMigration.exclusions([alias]), [player.bundleIdentifier], "别名迁移: 排除 \(alias) 换成排除本体")
            expectEqual(PlayerAliasMigration.offsets([alias: -300]), [player.bundleIdentifier: -300], "别名迁移: \(alias) 的偏移换到本体名下")
        }
        expectEqual(PlayerAliasMigration.trusted([legacy: "Spotube", nightly: "Spotube"], players: [.auto]).players, [.auto], "别名迁移: 自动识别不用补勾")
        expectEqual(PlayerAliasMigration.exclusions([legacy, nightly, spotube, " com.example.app ", ""]), [spotube, "com.example.app"], "别名迁移: 排除名单去空白、去重")
        expectEqual(PlayerAliasMigration.offsets([legacy: 200, spotube: 0, "com.example.app": 50]), [spotube: 0, "com.example.app": 50],
                    "别名迁移: 本体自己配过的以本体为准,配成 0 也算")
        expectEqual(PlayerAliasMigration.offsets([legacy: 200, nightly: -100]), [spotube: -100], "别名迁移: 两个别名都配过时结果固定")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("alias-migration-\(UUID().uuidString)")
        guard let defaults = InMemoryUserDefaults.make() else { fatalError("alias migration suite") }
        defer {
            try? FileManager.default.removeItem(at: dir)
        }
        let now = Date(timeIntervalSince1970: 1_798_300_000)
        let backup = dir.appendingPathComponent("backups/\(StorageMigration.stamp(now))-player-alias")
        let storedOffsets = "{\"\(origin)\":120}"
        defaults.set(storedOffsets, forKey: PlayerAliasMigration.offsetsKey)
        defaults.set([legacy, "com.example.app"], forKey: PlayerAliasMigration.discordExcludedKey)
        // 备份的位置被一个文件占着:原件存不下,一个键都不动。
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data().write(to: dir.appendingPathComponent("backups"))
        expectEqual(PlayerAliasMigration.migrateDefaults(defaults, dataDir: dir, now: now), false, "别名迁移: 原件存不下就不换")
        expectEqual(defaults.string(forKey: PlayerAliasMigration.offsetsKey), storedOffsets, "别名迁移: 存不下时设置原样")
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("backups"))
        expectEqual(PlayerAliasMigration.migrateDefaults(defaults, dataDir: dir, now: now), true, "别名迁移: UserDefaults 里有别名就换")
        expectEqual(LyricsOffsetStore.decodedPlayerOffsets(defaults.string(forKey: PlayerAliasMigration.offsetsKey)),
                    [PlaybackPlayer.audirvana.bundleIdentifier: 120], "别名迁移: 偏移写回本体名下")
        expectEqual(defaults.stringArray(forKey: PlayerAliasMigration.discordExcludedKey), ["com.example.app", spotube], "别名迁移: Discord 排除名单写回本体")
        let saved = (try? Data(contentsOf: backup.appendingPathComponent("defaults.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual(saved?[PlayerAliasMigration.offsetsKey] as? String, storedOffsets, "别名迁移: 换之前的偏移原样备份")
        expectEqual(saved?[PlayerAliasMigration.discordExcludedKey] as? [String], [legacy, "com.example.app"], "别名迁移: 换之前的 Discord 名单原样备份")
        expectEqual(PlayerAliasMigration.migrateDefaults(defaults, dataDir: dir, now: now.addingTimeInterval(5)), false, "别名迁移: 换过之后再跑什么都不做")
        expectEqual((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path))?.count, 1,
                    "别名迁移: 再跑不多存备份")
        let features = dir.appendingPathComponent("features.json")
        try? Data("{}".utf8).write(to: features)
        expectEqual(PlayerAliasMigration.backUpFeatures(features, dataDir: dir, now: now), true, "别名迁移: features.json 写回前存原件")
        expectEqual(try? Data(contentsOf: backup.appendingPathComponent("features.json")), Data("{}".utf8), "别名迁移: 存的就是原件")
        expectEqual(StorageMigration.pruneRewriteBackups(in: dir, now: now.addingTimeInterval(40 * 24 * 3600)), 1, "别名迁移: 过期的备份跟搬迁快照一起清")

        // 引擎只有 shared/players.json 生成的那张表,旧收听日志里的别名靠它认。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let spec = (try? Data(contentsOf: root.appendingPathComponent("shared/players.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        var shared: [String: String] = [:]
        for player in spec?["players"] as? [[String: Any]] ?? [] {
            for alias in player["aliasBundleIDs"] as? [String] ?? [] { shared[alias] = player["bundleID"] as? String }
        }
        expectEqual(shared, PlayerBundleAliases.aliases.mapValues(\.bundleIdentifier), "别名表: shared/players.json 跟 PlayerBundleAliases 逐个一致")

        let sources = root.appendingPathComponent("lyrimuse/Sources")
        func source(_ path: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? "" }
        let store = source("lyrimuse/Settings/FeatureSettingsStore.swift")
        let load = sourceBody("public func load()", in: store)
        expectEqual(["PlayerAliasMigration.backUpFeatures(document.url", "PlayerAliasMigration.trusted(f.trustedPlayers",
                     "lastfmExcludedBundles = PlayerAliasMigration.exclusions(lastfmExcludedBundles)",
                     "listenBrainzExcludedBundles = PlayerAliasMigration.exclusions(listenBrainzExcludedBundles)"].filter { !sourceHas(load, $0) }, [],
                    "别名迁移接线: 读 features.json 时换信任名单和两份排除名单,换之前先存原件")
        let settings = source("lyrimuse/Settings/AppSettings.swift")
        let migrate = settings.range(of: "PlayerAliasMigration.migrateDefaults(defaults")
        let read = settings.range(of: "discordExcludedBundles = Set((defaults.array(")
        expectEqual(migrate != nil && read != nil && migrate!.lowerBound < read!.lowerBound, true, "别名迁移接线: 排在读 Discord 排除名单之前")
        expectEqual(sourceHas(sourceBody("public func trust(bundleID:", in: store), "PlayerBundleAliases.canonical(id)")
                    && sourceHas(source("lyrimuse/SettingsView.swift"), "bundleID: PlayerBundleAliases.canonical(bundleID),"), true,
                    "别名迁移接线: 手动添加内置播放器的别的版本时按内置的说,不进信任名单")
    }

    // ---- 拨开关 ----
    do {
        let manual: Set<PlaybackPlayer> = [.kugou, .appleMusic]
        expectEqual(V.toggling(lite, on: false, players: manual, off: [])?.off, [lite], "拨开关: 还有别的版本开着,关掉就记进排除表")
        expectEqual(V.toggling(lite, on: false, players: manual, off: [])?.players, manual, "拨开关: 关掉一个版本不动勾选")
        expectEqual(V.toggling(lite, on: true, players: manual, off: [lite, qqIPad])?.off, [qqIPad], "拨开关: 打开就从排除表拿掉")
        expectEqual(V.toggling(lite, on: true, players: manual, off: [])?.off, nil, "拨开关: 本来开着的再打开不算一次改动")
        expectEqual(V.toggling(lite, on: false, players: manual, off: [lite])?.off, nil, "拨开关: 本来关着的再关不算一次改动")
        let last = V.toggling(mac, on: false, players: manual, off: [ipad, lite, qqIPad])
        expectEqual(last?.players, [.appleMusic], "拨开关: 手动模式关掉最后一个开着的版本 = 取消勾选整款")
        expectEqual(last?.off, [qqIPad], "拨开关: 取消勾选整款时清掉这款的排除项,别款的不动")
        expectEqual(V.toggling(mac, on: false, players: [.kugou], off: [ipad, lite]) == nil, true,
                    "拨开关: 它是唯一勾着的播放器时关不掉(勾选集合不能空)")
        expectEqual(V.toggling(mac, on: false, players: [.auto, .kugou], off: [ipad, lite]) == nil, true,
                    "拨开关: 开着自动识别时最后一个开着的版本关不掉")
        expectEqual(V.toggling(mac, on: false, players: [.appleMusic], off: [ipad, lite]) == nil, true,
                    "拨开关: 这款没勾时最后一个开着的版本关不掉")
        expectEqual(V.toggling(lite, on: false, players: [.auto], off: [])?.off, [lite], "拨开关: 自动识别下照样能关掉一个版本")
        expectEqual(V.toggling("com.example.nope", on: false, players: manual, off: []) == nil, true, "拨开关: 不在目录里的拨不了")
        expectEqual(V.enabledCount(of: .kugou, off: [lite]), 2, "拨开关: 角标上的数是开着的版本数")
    }

    // ---- 空表等价与门控 ----
    do {
        V.note([])
        let before = Set(PlayerBundleAliases.inProbeOrder(for: mac))
        expectEqual(before, [mac, ipad, lite], "门控: 空表时三个版本都问,跟没有这个设置一样")
        expectEqual(MediaControlClient.isTurnedOffVariant(lite, excluded: V.excluded), false, "门控: 空表时谁报的都不挡")
        V.note([lite])
        expectEqual(V.isExcluded(lite), true, "门控: 写进排除表就生效")
        expectEqual(Set(PlayerBundleAliases.inProbeOrder(for: mac)), [mac, ipad], "门控: 单问会话、封面时跳过关掉的版本")
        expectEqual(Set(PlayerBundleAliases.inProbeOrder(for: lite)), [mac, ipad], "门控: 从别的版本问进来同样跳过")
        expectEqual(PlayerBundleAliases.canonical(lite), mac, "门控: 别名映射照旧(关掉的版本仍记在本体名下)")
        expectEqual(PlayerBundleAliases.canonical(ipad), mac, "门控: 别的版本的别名映射不受影响")
        expectEqual(MediaControlClient.isTurnedOffVariant(lite, excluded: V.excluded), true, "门控: 关掉的版本报的会话挡下")
        expectEqual(MediaControlClient.isTurnedOffVariant(mac, excluded: V.excluded), false, "门控: 开着的版本照常认")
        expectEqual(MediaControlClient.isFocusHeldElsewhere(.variantTurnedOff), true,
                    "门控: 关掉的版本占着焦点按焦点被占处理,不当成没人在报")
        V.note([mac, ipad, lite])
        expectEqual(V.excluded, [], "门控: 手改出来的整款全关按没关处理")
        V.note([PlaybackPlayer.audirvana.bundleIdentifier, "com.audirvana.Audirvana"])
        expectEqual(PlayerBundleAliases.automationBundleID(for: .audirvana), "com.audirvana.Audirvana-Origin",
                    "门控: 本体关掉、只剩一个版本时自动化权限对准留下的那个,不回落到关掉的本体")
        V.note([])

        let json = """
        [{"bundleIdentifier":"com.kugou.kgyouth","playing":true,"playbackRate":1,"title":"Lite","timestamp":1792949010},
         {"bundleIdentifier":"com.apple.Music","playing":true,"playbackRate":1,"title":"Music","timestamp":1792949000}]
        """
        let sessions = (try? JSONDecoder().decode([NowPlayingClientsProbe.ClientSession].self, from: Data(json.utf8))) ?? []
        let pine = PlaybackPlayer.pinePlayer.bundleIdentifier
        expectEqual(MediaControlClient.pausedFocusContenders(sessions, focusBundleID: pine, accepts: { _ in true }),
                    [mac, PlaybackPlayer.appleMusic.bundleIdentifier], "门控: 焦点暂停顶替时没关的版本换成本体列出")
        expectEqual(MediaControlClient.pausedFocusContenders(sessions, focusBundleID: pine, excluded: [lite], accepts: { _ in true }),
                    [PlaybackPlayer.appleMusic.bundleIdentifier], "门控: 焦点暂停顶替时关掉的版本不列")

        let dropsBefore = V.lastDropped?.count ?? 0
        V.noteDropped(lite)
        expectEqual(V.lastDropped?.bundleID, lite, "门控读数: 记下最近被挡的版本")
        expectEqual(V.lastDropped?.count, dropsBefore + 1, "门控读数: 累计次数加一")
    }

    // ---- 读 features.json ----
    do {
        let data = Data(#"{"players":["kugou"],"player_variants_off":["com.kugou.kgyouth"]}"#.utf8)
        expectEqual(PlaybackPlayerPreference.playerVariantsOff(inFeatures: data), [lite], "读设置: player_variants_off 按 bundle id 读")
        expectEqual(PlaybackPlayerPreference.playerVariantsOff(inFeatures: Data(#"{"players":["kugou"]}"#.utf8)), [],
                    "读设置: 缺这个键 = 空表")
    }

    // ---- 接线契约 ----
    do {
        let pkg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: pkg.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let store = source("lyrimuse/Settings/FeatureSettingsStore.swift")
        expectEqual(sourceHas(store, "case playerVariantsOff = \"player_variants_off\""), true, "契约: 存储键名是 player_variants_off")
        expectEqual(sourceHas(store, "playerVariantsOff: playerVariantsOff.isEmpty ? nil : playerVariantsOff.sorted(),"), true,
                    "契约: 空表不写进文件(缺失 = 现在的行为)")
        expectEqual(sourceBody("public func setPlayerVariant(", in: store).contains("PlayerVariants.toggling("), true,
                    "契约: 拨开关走 Core 的同一套规则")
        expectEqual(sourceBody("public func setPlayerVariant(", in: store).contains("PlayerVariants.note("), true,
                    "契约: 拨完当场同步给 Core 的门控")
        let client = source("LyrimuseCore/Local/MediaControlClient.swift")
        let raw = sourceBody("public static func rawSnapshot(fromPayload", in: client)
        let gate = raw.range(of: "isTurnedOffVariant(reportedBundleID")
        let noted = raw.range(of: "noteReportingClient(reportedBundleID")
        let ungated = raw.range(of: "recordUngatedNowPlaying(")
        expectEqual(gate != nil && noted != nil && ungated != nil
                    && gate!.lowerBound < noted!.lowerBound && gate!.lowerBound < ungated!.lowerBound, true,
                    "契约: 取原始快照时先挡关掉的版本,再记报告方、喂「发现未知播放器」")
        expectEqual(sourceHas(source("LyrimuseCore/Local/NowPlayingClientsProbe.swift"), "!PlayerVariants.isExcluded(main)"), true,
                    "契约: 单问会话的兜底不替关掉的本体问")
        let picker = source("lyrimuse/Settings/PlayerPicker.swift")
        let compactGrid = sourceBody("private func compactGrid(", in: picker)
        expectEqual(compactGrid.contains("CompactPlayerTileCell("), true, "契约: 设置页方块格用版本行 + 版本落后标记的格子视图")
        expectEqual(sourceBody("private struct CompactPlayerTileCell", in: picker).contains("PlayerVariantsLine("), true,
                    "契约: 设置页方块格在名字下面写版本")
        expectEqual(compactGrid.contains("PlayerPickerLayout.sublineRows(")
                    && compactGrid.components(separatedBy: "reservesSubline: rows.contains(").count - 1 == 2, true,
                    "契约: 方块格和「更多播放器」那一格按行决定空不空名字下面那一行")
        expectEqual(sourceBody("private func regularGrid(", in: picker).contains("PlayerVariantsLine("), false,
                    "契约: 引导页的大卡不露版本")
        let line = sourceBody("struct PlayerVariantsLine", in: source("lyrimuse/Settings/PlayerVariantsPopover.swift"))
        expectEqual(line.contains(".hoverNote(") || line.contains(".help("), false, "契约: 版本那一行不另弹悬停说明")
        expectEqual(line.contains("ViewThatFits"), true, "契约: 版本短名一行放不下时退回「N 个版本」")
        for (path, needle) in [("lyrimuse/AppDelegate.swift", "applicationURL(forBundleID: player.bundleIdentifier, launching: true)"),
                               ("lyrimuse/PlaybackCoordinator.swift", "applicationURL(forBundleID: id, launching: true)"),
                               ("lyrimuse/UI/IdlePlaybackActions.swift", "includingOtherClients: false, launching: true)")] {
            expectEqual(sourceHas(source(path), needle), true, "契约: 拉起播放器时跳过关掉的版本(\(path))")
        }
    }
}
