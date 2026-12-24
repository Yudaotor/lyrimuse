import AVFoundation
import Foundation
import LyrimuseCore

// 声音面板顶行的音质信息(05 章决策 199):Apple Music 档位 → 徽标、有损不显示、补读间隔与徽标记忆、显示来源只认 Apple Music
// 和本地文件播放器、文件格式文字、采样率格式化、真文件读格式;源码契约钉住 helper 的 format 模式、面板接线、文案。

private typealias Q = NotchSoundQuality

func runNotchSoundQualityTests() {

    // ---- 档位 → 徽标 ----
    do {
        expectEqual([0, 1, 2, 3, 5].map { Q.badge(tier: $0, spatialized: false) },
                    [nil, nil, .lossless, .hiResLossless, nil], "徽标: 2 无损、3 高解析度无损,0 / 1 有损和不认识的档位不显示")
        expectEqual([Q.badge(tier: 2, spatialized: true), Q.badge(tier: 1, spatialized: true)], [.lossless, nil],
                    "徽标: 只看档位,立体声无损曲带着 spatialized 也不算全景声")
        expectEqual([Q.badge(tier: 4, spatialized: true), Q.badge(tier: 4, spatialized: false), Q.badge(tier: 4, spatialized: nil),
                     Q.badge(tier: nil, spatialized: true)],
                    [.dolbyAtmos, .dolbyAudio, .dolbyAudio, nil], "徽标: 4 且空间化是杜比全景声,否则杜比音效;没有档位不显示")
        expectEqual([Q.AudioBadge.lossless, .hiResLossless, .dolbyAtmos, .dolbyAudio].map(\.titleKey),
                    ["无损", "高解析度无损", "杜比全景声", "杜比音效"], "徽标: 文案键")
    }

    // ---- helper 输出 ----
    do {
        let lossless = Q.decodeActiveFormat(Data(#"{"title":"公转自转","format":{"bitDepth":24,"tier":2,"spatialized":true,"sampleRate":44100,"bitrate":0,"codec":"qlac"}}"#.utf8))
        expectEqual(lossless?.title, "公转自转", "helper: 歌名")
        expectEqual(lossless?.format, Q.ActiveFormat(tier: 2, codec: "qlac", sampleRate: 44100, bitDepth: 24, bitrate: 0, spatialized: true),
                    "helper: 格式各项")
        expectEqual(lossless?.format?.badge, .lossless, "helper: 无损曲是无损徽标")
        let lossy = Q.decodeActiveFormat(Data(#"{"title":"爱你等于爱自己","format":{"tier":1,"codec":"qaac","bitrate":64,"sampleRate":44100,"spatialized":true}}"#.utf8))
        expectEqual(lossy?.format?.badge, nil, "helper: 开播先报的 64 kbps AAC(tier 1)不显示")
        expectEqual(Q.decodeActiveFormat(Data(#"{"title":"Song"}"#.utf8))?.format, nil, "helper: 当前这首没有格式")
        expectEqual(Q.decodeActiveFormat(Data("null".utf8)) == nil && Q.decodeActiveFormat(Data("oops".utf8)) == nil, true,
                    "helper: 没注册、解不开为 nil")
        expectEqual([Q.reportMatches(reportTitle: "公转自转", currentTitle: "公转自转"),
                     Q.reportMatches(reportTitle: "Song (Remastered 2011)", currentTitle: "song"),
                     Q.reportMatches(reportTitle: nil, currentTitle: "Song"),
                     Q.reportMatches(reportTitle: "Song", currentTitle: ""),
                     Q.reportMatches(reportTitle: "下一首", currentTitle: "公转自转")],
                    [true, true, true, true, false], "helper: 报的歌名对不上此刻这首时不算(读的那一下刚好换歌)")
        let empty = Q.decodeActiveFormat(Data("{}".utf8))
        expectEqual(empty != nil, true, "helper: 队列里没有当前这一条时回 {},解得开")
        expectEqual([Q.reportAnswers(empty), Q.reportAnswers(nil), Q.reportAnswers(Q.decodeActiveFormat(Data(#"{"title":" "}"#.utf8))),
                     Q.reportAnswers(Q.decodeActiveFormat(Data(#"{"title":"Song"}"#.utf8))),
                     Q.reportAnswers(Q.decodeActiveFormat(Data(#"{"format":{"tier":2}}"#.utf8)))],
                    [false, false, false, true, true],
                    "helper: 歌名、格式都没有(含 {})算没答上,不当成这首是有损;报了歌名(没格式 = 有损)或格式才算")
    }

    // ---- 补读与徽标记忆 ----
    do {
        expectEqual((0..<6).map(Q.rereadDelay(afterRead:)), [3, 5, 7, 10, 30, 30], "补读: 前几次读得密,之后每 30 秒")
        // 流媒体开播约 20 秒后才从有损升到无损:换歌后 30 秒内至少读到第 20 秒之后的一次。
        let times = (0..<4).reduce(into: [0.0]) { $0.append($0.last! + Q.rereadDelay(afterRead: $1)) }
        expectEqual(times.contains { $0 > 20 && $0 <= 30 }, true, "补读: 开播 20～30 秒内有一次读")
        var memory = Q.BadgeMemory()
        memory.record(.lossless, trackKey: "A")
        expectEqual([memory.badge(for: "A"), memory.badge(for: "B")], [.lossless, nil], "记忆: 只记最近一首")
        memory.record(nil, trackKey: "B")
        expectEqual(memory.badge(for: "A"), .lossless, "记忆: 别的歌读到有损不清这一首")
        memory.record(nil, trackKey: "A")
        expectEqual(memory.badge(for: "A"), nil, "记忆: 这一首读到有损就不记")
        var fresh = Q.BadgeMemory()
        fresh.record(nil, trackKey: "C")
        expectEqual(fresh.badge(for: "C"), nil, "记忆: 开播时的有损读数不记成这首的结论")
    }

    // ---- 显示来源 ----
    do {
        let music = PlaybackPlayer.appleMusic.bundleIdentifier
        let vox = NowPlayingLocalFile(player: PlaybackPlayer.vox.bundleIdentifier, path: "/m/a.flac")
        expectEqual(Q.source(playerBundleID: music, simulating: false, localFile: nil), .appleMusic, "来源: Apple Music 读徽标")
        expectEqual(Q.source(playerBundleID: music, simulating: true, localFile: nil), .none, "来源: 模拟播放不读 Apple Music")
        expectEqual(Q.source(playerBundleID: vox.player, simulating: false, localFile: vox), .localFile(path: "/m/a.flac"),
                    "来源: 本地文件播放器读文件")
        for player in [PlaybackPlayer.spotify, .qqMusic, .netease, .kugou, .kuwo] {
            expectEqual(Q.source(playerBundleID: player.bundleIdentifier, simulating: false,
                                 localFile: NowPlayingLocalFile(player: player.bundleIdentifier, path: "/m/a.flac")), .none,
                        "来源: \(player.rawValue) 放本机文件也不显示")
        }
        expectEqual(Q.source(playerBundleID: "com.example.player", simulating: false, localFile: nil), .none, "来源: 别的播放器不显示")
        for player in [PlaybackPlayer.vox, .audirvana, .swinsian, .foobar2000, .cog, .iina, .reamp, .pinePlayer, .mygoMusic, .anyListen] {
            expectEqual(Q.localFilePlayers.contains(player.bundleIdentifier), true, "来源: \(player.rawValue) 在本地文件名单里")
        }
        expectEqual(Q.localFilePlayers.contains(music), false, "来源: Apple Music 只读徽标,不读文件")
    }

    // ---- 文件格式文字与采样率 ----
    do {
        func fourCC(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
        expectEqual([Q.codec(formatID: fourCC("flac"), pathExtension: "flac")?.name, Q.codec(formatID: fourCC("alac"), pathExtension: "m4a")?.name,
                     Q.codec(formatID: fourCC("lpcm"), pathExtension: "WAV")?.name, Q.codec(formatID: fourCC("lpcm"), pathExtension: "aiff")?.name,
                     Q.codec(formatID: fourCC(".mp3"), pathExtension: "mp3")?.name, Q.codec(formatID: fourCC("aac "), pathExtension: "m4a")?.name,
                     Q.codec(formatID: fourCC("ac-3"), pathExtension: "ac3")?.name],
                    ["FLAC", "ALAC", "WAV", "AIFF", "MP3", "AAC", nil], "文件: 编码名,不认识的不显示")
        expectEqual([Q.codec(formatID: fourCC("flac"), pathExtension: "")?.lossless, Q.codec(formatID: fourCC(".mp3"), pathExtension: "")?.lossless],
                    [true, false], "文件: 无损 / 有损")
        expectEqual([Q.fileFormatText(.init(codec: "FLAC", lossless: true, sampleRate: 96000, bitDepth: 24)),
                     Q.fileFormatText(.init(codec: "FLAC", lossless: true, sampleRate: 44100, bitDepth: 16)),
                     Q.fileFormatText(.init(codec: "ALAC", lossless: true, sampleRate: 44100, bitDepth: 24), decimalSeparator: ","),
                     Q.fileFormatText(.init(codec: "FLAC", lossless: true, sampleRate: 48000)),
                     Q.fileFormatText(.init(codec: "WAV", lossless: true, sampleRate: 0, bitDepth: 16)),
                     Q.fileFormatText(.init(codec: "MP3", lossless: false, sampleRate: 48000, bitRate: 256_000)),
                     Q.fileFormatText(.init(codec: "AAC", lossless: false, sampleRate: 44100))],
                    ["FLAC 24/96", "FLAC 16/44.1", "ALAC 24/44,1", "FLAC 48 kHz", "WAV", "MP3 256 kbps", "AAC"],
                    "文件: 无损写位深/千赫,有损写码率")
        expectEqual([44100, 48000, 88200, 96000, 176_400, 192_000, 352_800, 22050].map { Q.kHz($0) },
                    ["44.1", "48", "88.2", "96", "176.4", "192", "352.8", "22.1"], "采样率: 千赫最多一位小数")
        expectEqual([Q.kHz(0), Q.kHz(-1), Q.kHz(.nan), Q.kHz(.infinity)], [nil, nil, nil, nil], "采样率: 读不到不显示")
        expectEqual([Q.deviceRateText(48000), Q.deviceRateText(44100, decimalSeparator: ","), Q.deviceRateText(nil)],
                    ["48 kHz", "44,1 kHz", nil], "采样率: 设备名旁的小字")
    }

    // ---- 真文件 ----
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-sound-quality-\(getpid())-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, _ settings: [String: Any]) -> String {
            let url = dir.appendingPathComponent(name)
            let rate = settings[AVSampleRateKey] as? Double ?? 44100
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return url.path }
            buffer.frameLength = 4096
            // 只写一包时 FLAC 编码器一帧都不落盘,多写几包。
            if let file = try? AVAudioFile(forWriting: url, settings: settings) {
                for _ in 0..<4 { try? file.write(from: buffer) }
            }
            return url.path
        }
        let wav = write("a.wav", [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 96000.0, AVNumberOfChannelsKey: 2,
                                  AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        let alac = write("b.m4a", [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2,
                                   AVEncoderBitDepthHintKey: 24])
        let flac = write("c.flac", [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 2,
                                    AVEncoderBitDepthHintKey: 24])
        let aac = write("d.m4a", [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 2])
        let dsd = dir.appendingPathComponent("e.dsf")
        try? Data("DSD \u{1C}\u{0}\u{0}\u{0}".utf8 + [UInt8](repeating: 0, count: 64)).write(to: dsd)
        let text = { (path: String) in LocalAudioFileFormat.read(path: path).map { Q.fileFormatText($0) } }
        expectEqual(text(wav), "WAV 24/96", "真文件: WAV 24 位 96k")
        expectEqual(text(alac), "ALAC 24/48", "真文件: ALAC 24 位 48k(位深在 SourceBitDepth)")
        expectEqual(text(flac), "FLAC 24/44.1", "真文件: FLAC 24 位 44.1k")
        expectEqual(text(aac)?.hasPrefix("AAC"), true, "真文件: AAC 只写编码和码率")
        expectEqual(text(dsd.path) == nil && text(dir.appendingPathComponent("missing.flac").path) == nil, true,
                    "真文件: 打不开(DSD、不存在)不显示")
    }

    // ---- 源码契约 ----
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String { (try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let model = read("lyrimuse/UI/NotchSoundQualityModel.swift")
    let panel = read("lyrimuse/UI/NotchSoundPanelWindow.swift")
    let probe = read("LyrimuseCore/Local/NowPlayingClientsProbe.swift")
    let helperDir = base.deletingLastPathComponent().appendingPathComponent("native/nowplaying-clients")
    let helper = (try? String(contentsOf: helperDir.appendingPathComponent("nowplaying-clients.m"), encoding: .utf8)) ?? ""
    let loader = (try? String(contentsOf: helperDir.appendingPathComponent("nowplaying-clients.pl"), encoding: .utf8)) ?? ""
    do {
        expectEqual(sourceHas(loader, #"$ENV{LYRIMUSE_NOWPLAYING_FORMAT} = 1 if defined $mode && $mode eq "format";"#)
                    && sourceHas(helper, "if (want && formatMode) {\nemit(currentAudioFormat(h, c));")
                    && sourceHas(helper, #"return [metadata valueForKey:@"activeFormat"];"#), true,
                    "helper: format 模式读队列当前这条的 metadata.activeFormat")
        expectEqual(sourceHas(probe, #"[paths.script, paths.library, bundleID, "format"], timeout: timeout)"#)
                    && sourceHas(probe, "LYRIMUSE_NOWPLAYING_SEEK LYRIMUSE_NOWPLAYING_RATE_PLAYING LYRIMUSE_NOWPLAYING_FORMAT\nLYRIMUSE_NOWPLAYING_COMMANDS)};"), true,
                    "helper: App 按 bundle id 问 format,常驻 helper 每次请求清掉这个开关")
        let apply = sourceBody("private func applyAppleMusic(", in: model)
        expectEqual(sourceHas(apply, "if let report, NotchSoundQuality.reportAnswers(report),\nNotchSoundQuality.reportMatches(reportTitle: report.title, currentTitle: PlaybackCoordinator.shared.title) {"),
                    true, "接线: 没答上({})、歌名对不上都不动已显示的徽标和记忆")
        expectEqual(sourceHas(apply, "let next = report.format?.badge") && sourceHas(apply, "Self.memory.record(next, trackKey: key)")
                    && sourceHas(apply, "NotchSoundQuality.rereadDelay(afterRead: readIndex)")
                    && sourceHas(apply, "guard generation == self.generation else { return }"), true,
                    "面板: Apple Music 读到的徽标照档位显示(有损为空)、记下、按间隔补读,换歌后的旧读数丢掉")
        expectEqual(sourceHas(sourceBody("private func refresh()", in: model),
                              "NotchSoundQuality.source(playerBundleID: LocalPlaybackSource.shared.lastResolvedBundleID,"), true,
                    "面板: 来源按此刻在放的播放器判")
        expectEqual(sourceHas(sourceBody("private func readFile(", in: model), "Self.readQueue.async { [weak self] in\nlet text = LocalAudioFileFormat.read(path: path)")
                    && sourceHas(sourceBody("private func readAppleMusic()", in: model), "Self.readQueue.async { [weak self] in\nlet report = NowPlayingClientsProbe.activeFormat("), true,
                    "面板: 读文件、问 helper 都不在主线程")
        expectEqual(sourceHas(model, "AudioObjectAddPropertyListenerBlock(id, &address, self.queue, listener)")
                    && sourceHas(model, "AudioOutputMonitor.shared.$defaultID.removeDuplicates()"), true,
                    "面板: 设备采样率监听标称采样率、跟着默认输出换设备")
        expectEqual(sourceHas(panel, "@StateObject private var quality = NotchSoundQualityModel()")
                    && sourceHas(panel, "NotchSoundQuality.deviceRateText(quality.deviceRate,")
                    && sourceHas(panel, "if let label = quality.badge.map({ L10n.t($0.titleKey) }) ?? quality.fileText {"), true,
                    "面板: 顶行设备名旁采样率、右侧徽标或文件格式")
        let tagRow = sourceBody("ViewThatFits(in: .horizontal)", in: panel)
        expectEqual(sourceHas(tagRow, "{ deviceRow(current, tag: label)")
                    && sourceHas(tagRow, "deviceRow(current, tag: nil)\nNotchSoundQualityTag(text: label)"), true,
                    "面板: 一行放不下(西语、乌克兰语的高解析度无损)时音质标另起一行,不把设备名挤到只剩几个字")
    }

    // ---- 文案 ----
    do {
        let catalogText = (try? String(contentsOf: base.deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings"), encoding: .utf8)) ?? ""
        let strings = ((try? JSONSerialization.jsonObject(with: Data(catalogText.utf8))) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
        func languages(_ key: String) -> Set<String> {
            let locs = (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            return Set(locs.compactMap { lang, value in
                let unit = (value as? [String: Any])?["stringUnit"] as? [String: Any]
                return ((unit?["value"] as? String) ?? "").isEmpty ? nil : lang
            })
        }
        let reference = languages("空格子").subtracting(["zh-Hans"])
        for badge in [Q.AudioBadge.lossless, .hiResLossless, .dolbyAtmos, .dolbyAudio] {
            expectEqual(reference.subtracting(languages(badge.titleKey)).sorted(), [], "文案: 「\(badge.titleKey)」各语言齐全")
        }
    }
}
