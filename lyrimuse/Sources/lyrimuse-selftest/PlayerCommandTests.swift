import Foundation
import LyrimuseCore

/// 播放器登记的上一首 / 下一首 / 跳转标成不可用(02 章决策 395):helper 输出的解析、只作用于内置播放器表以外、没登记当能用、
/// 换歌防抖与过期、内置播放器行为不变、各展示面接线。
@MainActor
func runPlayerCommandTests() {
    let title = "U16 基准"
    func blocked(_ json: String, _ title: String = title) -> Set<PlayerCommand>? {
        PlayerCommandAvailability.blocked(in: Data(json.utf8), title: title)
    }

    // ---- 解析:样例是 helper 对真实会话的输出(Firefox / Zen 没接上一首下一首的网页、Chrome、WebKit、自造的原生播放器)
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{"5":false,"4":false,"24":true},"processIdentifier":1}]"#), [.next, .previous],
                "解析: Firefox / Zen 网页没接上一首下一首,两条都标成不可用")
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{"5":true,"4":false,"24":true}}]"#), [.next], "解析: 只有下一首不可用")
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{"5":false,"4":false,"24":false}}]"#), [.next, .previous, .seek],
                "解析: 三条都不可用")
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{"24":true}}]"#), [], "没登记当能用: Chrome 网页没接的上一首下一首不登记")
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{"4":true,"5":true}}]"#), [],
                "没登记当能用: WebKit 网页没登记跳转时跳转照样生效")
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{}}]"#), [], "没登记当能用: 一条都没登记")
    expectEqual([blocked("null"), blocked("[]"), blocked(""), blocked(#"[{"title":"U16 基准"}]"#),
                 blocked(#"[{"title":"上一首的歌名","commands":{"4":false}}]"#), blocked(#"[{"commands":{"4":false}}]"#)],
                [nil, nil, nil, nil, nil, nil], "没读到: 没有会话、解不出来、指令没回话、歌名对不上都不下结论")
    expectEqual(blocked(#"[{"title":"","commands":{"4":false}}]"#, ""), nil, "没读到: 空歌名不拿去对")
    expectEqual(blocked(#"[{"title":"别的标签页","commands":{"4":false}},{"title":"U16 基准","commands":{"4":true}}]"#), [],
                "同一个浏览器几份会话: 只看歌名对得上的那份")
    expectEqual(blocked(#"[{"title":"U16 基准","commands":{"4":false,"5":false}},{"title":"U16 基准","commands":{"4":true,"5":false}}]"#),
                [.previous], "同名的有几份: 每一份都标着不可用才算")

    // ---- 只作用于内置播放器表以外
    for player in PlaybackPlayer.allCases where player != .auto {
        expectEqual(PlayerCommandAvailability.applies(toBundleID: player.bundleIdentifier, webPlatformID: nil), false,
                    "只管表外: 内置的 \(player.rawValue) 不看这项")
    }
    for id in PlayerBundleAliases.all(for: PlaybackPlayer.qqMusic.bundleIdentifier) {
        expectEqual(PlayerCommandAvailability.applies(toBundleID: id, webPlatformID: nil), false, "只管表外: 内置播放器的别的版本 \(id) 不看这项")
    }
    expectEqual([PlayerCommandAvailability.applies(toBundleID: "app.zen-browser.zen", webPlatformID: "youtubeMusic"),
                 PlayerCommandAvailability.applies(toBundleID: "app.zen-browser.zen", webPlatformID: "spotifyWeb"),
                 PlayerCommandAvailability.applies(toBundleID: nil, webPlatformID: nil), PlayerCommandAvailability.applies(toBundleID: "", webPlatformID: nil)],
                [false, false, false, false], "只管表外: 认出是 YouTube Music / Spotify 网页版的不看,没有播放器不看")
    expectEqual(["app.zen-browser.zen", "com.apple.WebKit.GPU", "com.google.Chrome", "com.apple.QuickTimePlayerX"]
                    .map { PlayerCommandAvailability.applies(toBundleID: $0, webPlatformID: nil) }, [true, true, true, true],
                "只管表外: 浏览器里别的网页、表外 App 看这项")

    // ---- 能不能拖
    let web = "app.zen-browser.zen"
    expectEqual([LocalPlaybackSource.acceptsSeek(bundleID: web), LocalPlaybackSource.acceptsSeek(bundleID: web, blocked: [.next, .previous]),
                 LocalPlaybackSource.acceptsSeek(bundleID: web, blocked: [.seek]),
                 LocalPlaybackSource.acceptsSeek(bundleID: web, adBreak: true, blocked: [])],
                [true, true, false, false], "拖进度: 只有跳转标成不可用才不能拖,跟上一首下一首无关")
    for player in PlaybackPlayer.allCases where player != .auto {
        expectEqual(LocalPlaybackSource.acceptsSeek(bundleID: player.bundleIdentifier), !player.ignoresSeekCommand,
                    "拖进度: 内置的 \(player.rawValue) 照旧只看表里那一项")
    }

    // ---- 防抖
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    var gate = PlayerCommandGate()
    gate.follow(player: web, track: "甲", now: at(0))
    gate.note([.next], now: at(0))
    expectEqual([gate.blocked.isEmpty, gate.isConfirming], [true, true], "防抖: 头一次读到不可用先不变灰")
    gate.note([.next], now: at(1.4))
    expectEqual(gate.blocked, [], "防抖: 没满 1.5 秒不变灰")
    gate.note([.next], now: at(1.5))
    expectEqual(gate.blocked, [.next], "防抖: 连着满 1.5 秒才变灰")
    expectEqual(gate.isConfirming, false, "防抖: 变灰之后不再等确认")
    gate.note([], now: at(2))
    expectEqual(gate.blocked, [], "恢复: 一读到可用当场放开")

    gate.note([.next], now: at(3))
    gate.follow(player: web, track: "乙", now: at(4))
    gate.note([.next], now: at(4.6))
    expectEqual(gate.blocked, [], "换歌: 上一首攒的时间不算进这一首")
    gate.note([], now: at(5))
    gate.note([.next], now: at(6))
    gate.note([.next], now: at(7.4))
    expectEqual(gate.blocked, [], "换歌: 中间可用过一次就重新计时,短暂的不可用不变灰")
    gate.note([.next], now: at(7.6))
    expectEqual(gate.blocked, [.next], "换歌: 这一首一直不可用,照样变灰")
    gate.follow(player: web, track: "丙", now: at(8))
    expectEqual(gate.blocked, [.next], "换歌: 已经变灰的不闪回可用,等这首的读数")
    gate.note(nil, now: at(8.1))
    expectEqual(gate.blocked, [.next], "换歌: 这一拍没读到不改结论")
    gate.note([.next], now: at(8.2))
    expectEqual(gate.blocked, [.next], "换歌: 这首也不可用就一直灰着")

    gate.follow(player: web, track: "丙", now: at(8.2 + PlayerCommandGate.staleAfter))
    expectEqual(gate.blocked, [.next], "过期: 没到 15 秒留着")
    gate.follow(player: web, track: "丙", now: at(8.3 + PlayerCommandGate.staleAfter))
    expectEqual(gate.blocked, [], "过期: 15 秒没读到新的就当能用")

    // ---- 没人用得上时不读
    var idle = PlayerCommandGate()
    func follow(_ track: String, playing: Bool, locked: Bool = false, _ t: TimeInterval) {
        idle.follow(player: web, track: track, playing: playing, locked: locked, now: at(t))
    }
    follow("甲", playing: false, 100)
    expectEqual(idle.needsRead(now: at(100)), true, "少读: 暂停着刚看到的歌要读一次")
    idle.note([.next], now: at(100))
    expectEqual(idle.needsRead(now: at(101)), true, "少读: 还在等确认的接着读")
    idle.note([.next], now: at(101.6))
    follow("甲", playing: false, 107)
    expectEqual([idle.needsRead(now: at(107)), idle.blocked == [.next]], [false, true], "少读: 暂停着、有结论了就不再每拍读")
    for t in stride(from: 113.0, through: 125, by: 6) { follow("甲", playing: false, t) }
    expectEqual([idle.needsRead(now: at(125)), idle.blocked == [.next]], [false, true], "少读: 不读的这段不按过期放开")
    follow("甲", playing: false, 132)
    expectEqual(idle.needsRead(now: at(132)), true, "少读: 有键灰着时隔 30 秒再看一次,免得回不来")
    idle.note([], now: at(132))
    follow("甲", playing: false, 1_000)
    expectEqual(idle.needsRead(now: at(1_000)), false, "少读: 一个都没灰,暂停多久都不读")
    follow("甲", playing: true, 1_001)
    expectEqual(idle.needsRead(now: at(1_001)), true, "少读: 接着放马上读")
    follow("乙", playing: false, 1_002)
    expectEqual(idle.needsRead(now: at(1_002)), true, "少读: 暂停着换了歌要读")
    idle.note([.next], now: at(1_002)); idle.note([.next], now: at(1_004))
    for t in stride(from: 1_005.0, through: 1_065, by: 2) { follow("乙", playing: true, locked: true, t) }
    expectEqual([idle.needsRead(now: at(1_065)), idle.blocked == [.next]], [false, true], "少读: 锁屏时放着也不读,结论留着")
    follow("乙", playing: true, 1_066)
    expectEqual([idle.needsRead(now: at(1_066)), idle.blocked == [.next]], [true, true], "少读: 解锁马上读,灰着的键不闪")
    idle.note(nil, now: at(1_066))
    for t in stride(from: 1_068.0, through: 1_086, by: 6) { follow("乙", playing: false, t) }
    expectEqual([idle.needsRead(now: at(1_086)), idle.blocked.isEmpty], [true, true], "少读: 读不到的不算有结论,照旧过期放开")

    gate.note([.previous, .seek], now: at(30))
    gate.note([.previous], now: at(32))
    expectEqual(gate.blocked, [.previous], "防抖: 三条各算各的")
    gate.follow(player: "com.apple.QuickTimePlayerX", track: "丙", now: at(32.1))
    expectEqual(gate.blocked, [], "换播放器: 从头来,不带过去")

    // ---- 接线
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func code(_ path: String) -> String {
        strippingCommentLines((try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)) ?? "")
    }
    let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
    let refresh = sourceBody("private func refreshBlockedCommands() {", in: source)
    expectEqual(sourceBody("private func finishPoll() {", in: source).contains("refreshBlockedCommands()")
                    && sourceHas(refresh, "PlayerCommandAvailability.applies(\ntoBundleID: bundleID, webPlatformID: BrowserPositionProbe.shared.playingPlatformID(forBundleID: bundleID)) else {\ncommandGate = PlayerCommandGate()\npublishBlockedCommands([])\nreturn")
                    && refresh.contains("!PlaybackSimulation.isActive")
                    && sourceHas(refresh, "commandGate.follow(player: bundleID, track: track, playing: isPlayingNow, locked: screenLocked, now: Date())")
                    && refresh.contains("commandGate.needsRead(now: Date())")
                    && sourceBody("public func setScreenLocked(_ locked: Bool) {", in: source).contains("refreshBlockedCommands()")
                    && refresh.contains("Self.runOffPool(Self.commandQueue)"), true,
                "接线: 每拍收尾看一次,不归它管的清空不读,读在后台队列上")
    expectEqual(sourceHas(sourceBody("private func finishCommandRead(", in: source), "player == lastResolvedBundleID, track == lastKey else { return }"),
                true, "接线: 读回来已经换了播放器或换了歌就不用")
    let controller = code("LyrimuseCore/Local/MusicPlaybackController.swift")
    // 真调一次:标成不可用时不发、每次都响一声、交回 nil。闸不在时调下去会把指令发给这台机器上真在放的播放器,所以先核对两处闸都在。
    let guarded = [("nextTrack", ".next"), ("previousTrack", ".previous")].allSatisfy { name, command in
        sourceHas(sourceBody("public static func \(name)(completion: Completion? = nil) {", in: controller),
                  "guard !LocalPlaybackSource.shared.blockedCommands.contains(\(command)) else {")
    }
    expectEqual(guarded, true, "接线: 上一首 / 下一首标成不可用时所有入口(快捷键、手势、深链、窗口按键)都不发")
    if guarded {
        let original = MusicPlaybackController.onControlWithheld
        defer { MusicPlaybackController.onControlWithheld = original }
        nonisolated(unsafe) var beeps = 0
        nonisolated(unsafe) var routes: [MusicPlaybackController.ControlRoute?] = []
        MusicPlaybackController.onControlWithheld = { _ in beeps += 1 }
        LocalPlaybackSource.shared.setBlockedCommandsOverride([.next, .previous])
        expectEqual(LocalPlaybackSource.shared.blockedCommands, [.next, .previous], "不发: 当作不可用的那几条当场生效")
        MusicPlaybackController.nextTrack()
        MusicPlaybackController.previousTrack()
        MusicPlaybackController.nextTrack { routes.append($0) }
        MusicPlaybackController.previousTrack { routes.append($0) }
        for _ in 0..<100 where beeps < 4 { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        expectEqual(beeps, 4, "不发: 每次都响一声,传没传 completion 都一样")
        expectEqual(routes.count == 2 && routes.allSatisfy { $0 == nil }, true, "不发: 传了 completion 的交回 nil(没发出去)")
        LocalPlaybackSource.shared.setBlockedCommandsOverride(nil)
        expectEqual(LocalPlaybackSource.shared.blockedCommands, [], "不发: 交还之后没有曲目就清空")
    }
    expectEqual(sourceBody("public static func playPause(completion: Completion? = nil) {", in: controller).contains("blockedCommands"), false,
                "接线: 播放 / 暂停不受影响")
    // 每个画上一首 / 下一首的地方:两颗各按自己那条指令画灰。
    let previousAndNext = ["playback.commandOpacity(.previous)", "playback.commandOpacity(.next)"]
    for (file, needles) in [
        ("lyrimuse/UI/LyricsWindowView.swift", previousAndNext + ["self?.blockedCommands = $0"]),
        ("lyrimuse/UI/LyricsOverlayView.swift", previousAndNext + ["self?.blockedCommands = $0"]),
        ("lyrimuse/UI/NotchPlayback.swift", ["self?.blockedCommands = $0"]),
        ("lyrimuse/UI/NotchLyricsView+TopRow.swift", ["controlButton(\"backward.fill\", command: .previous)", "controlButton(\"forward.fill\", command: .next)"]),
        ("lyrimuse/UI/NotchLyricsView+Expanded.swift", ["hintKey: \"transport.previous\", command: .previous)", "hintKey: \"transport.next\", command: .next)",
                                                        "playback.commandOpacity(command) : PlaybackCoordinator.withheldControlOpacity"]),
        ("lyrimuse/UI/NotchExpandedLyricList.swift", ["self?.blockedCommands = $0"]),
        ("lyrimuse/MenuBar/MenuBarPanel.swift", ["self?.blockedCommands = $0", "size: 12, command: .previous)", "size: 12, command: .next)",
                                                 "size: 13, command: .previous)", "size: 13, command: .next)",
                                                 "playback.controlsWithheldReason == nil && playback.commandOpacity(command) == 1"]),
        ("lyrimuse/MenuBar/MenuBarStatusItem.swift", ["self?.hoverControls.setBlocked(commands)", "self?.centerLyrics.setHoverBlocked(commands)",
                                                      "blocked: coordinator.blockedCommands)"]),
        ("lyrimuse/MenuBar/MenuBarHoverControlsView.swift", ["fraction: isDimmed(control) ?"]),
        ("lyrimuse/TouchBar/TouchBarLyricsController.swift", ["enabled && !blocked.contains(.previous), enabled, enabled && !blocked.contains(.next)"]),
        ("lyrimuse/WebLyrics/WebLyricsScreen.swift", ["Float(c.previousOpacity)", "Float(c.nextOpacity)", "previousOpacity: playback.commandOpacity(.previous)",
                                                      "nextOpacity: playback.commandOpacity(.next)", "button == .previous && playback.blockedCommands.contains(.previous)",
                                                      "button == .next && playback.blockedCommands.contains(.next)"]),
        ("lyrimuse/LyricsManager/LyricsManagerView.swift", ["self?.blockedCommands = $0"]),
        ("lyrimuse/LyricsManager/LyricsSearchSheet.swift", ["self?.blockedCommands = $0"]),
    ] {
        let text = code(file)
        for needle in needles { expectEqual(sourceBytes(text, contain: needle), true, "接线: \(file) 有 \(needle)") }
    }
    expectEqual(sourceCount(code("lyrimuse/UI/LyricsWindowView.swift"), "playback.commandOpacity(.previous)"), 2,
                "接线: 歌词窗口完整、迷你两排都画灰")
}
