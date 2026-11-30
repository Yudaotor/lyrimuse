import Foundation
import LyrimuseCore

/// 本机文件多值标签(`RepeatedTagValues`):「;」连着的乱码和正常文字收成一份,正常含「;」的歌名、多歌手不误伤,只接在本机文件那几条路。
func runRepeatedTagValuesTests() {
    typealias R = RepeatedTagValues
    let eason = "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};陈奕迅"
    let cloudy = "\u{D2}\u{F5}\u{CC}\u{EC}\u{BF}\u{EC}\u{C0}\u{D6};阴天快乐"
    let rice = "rice & shine;rice & shine"
    func joined(_ a: String, _ t: String, _ al: String) -> String {
        let c = R.collapsing(artist: a, title: t, album: al)
        return "\(c.artist)|\(c.title)|\(c.album)"
    }

    // ---- 收:一份乱码、一份正常文字,还原后一样 ----
    expectEqual(joined(eason, cloudy, rice), "陈奕迅|阴天快乐|rice & shine",
                "多值标签: GBK 乱码那份和正确那份收成一份,同一首里写两遍的专辑跟着收")
    expectEqual([joined(" \u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8} ; 陈奕迅 ", "x", ""),
                 joined("陈奕迅;\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8}", "x", ""),
                 joined("Lyrimuse\u{B2}\u{E2}\u{CA}\u{D4};Lyrimuse测试", "Hello;Hello", "")],
                ["陈奕迅|x|", "陈奕迅|x|", "Lyrimuse测试|Hello|"],
                "多值标签: 首尾空白、正常那份在前、半截 ASCII 的乱码都认;歌手收过时同一份写两遍的歌名也收")
    expectEqual(joined("\u{BE}H\u{C4}R\u{A7}g;鄧麗君", "", ""), "鄧麗君||", "多值标签: Big5 乱码那份也认")
    expectEqual([joined("陈奕迅;陈奕迅", cloudy, ""), joined(eason, "Hello;", "")], ["陈奕迅|阴天快乐|", "陈奕迅|Hello;|"],
                "多值标签: 歌名收过时同一份写两遍的歌手也收;有佐证时只有一份的栏照旧")

    // ---- 不收:正常含「;」、多歌手、没有乱码佐证 ----
    expectEqual([joined("周杰伦;方文山", "稻香", ""), joined("A;B", "A;B", "A;B"),
                 joined("Prince", "The Ballad Of Dorothy Parker(With Horns; 2020 Remaster)", ""),
                 joined("M\u{F6}tley Cr\u{FC}e;Motley Crue", "Kickstart My Heart", ""),
                 joined("\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};周杰伦", "x", ""), joined("Hello;", ";", " ; ")],
                ["周杰伦;方文山|稻香|", "A;B|A;B|A;B", "Prince|The Ballad Of Dorothy Parker(With Horns; 2020 Remaster)|",
                 "M\u{F6}tley Cr\u{FC}e;Motley Crue|Kickstart My Heart|", "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};周杰伦|x|",
                 "Hello;|;| ; "],
                "多值标签: 几份不一样(真的几位歌手、歌名本来带「;」、西文、还原后对不上)、只有一份的原样")
    expectEqual([joined("陈奕迅;陈奕迅", rice, ""), joined("Hello;Hello", "x", rice),
                 joined("\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8}", "x", ""),
                 joined("A;A", "B;B", "\u{D2}\u{F5}\u{CC}\u{EC}\u{BF}\u{EC}\u{C0}\u{D6};阴天快乐")],
                ["陈奕迅;陈奕迅|\(rice)|", "Hello;Hello|x|\(rice)",
                 "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8};\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8}|x|", "A;A|B;B|阴天快乐"],
                "多值标签: 只是同一份写两遍、同一首没有乱码配正常文字的佐证不收;专辑的佐证不带歌手歌名")

    // ---- 文件标签换来的身份(本机文件那条路,放本机文件的 QQ / 网易云 / 酷狗 / Spotify 也走它)----
    let sample = LocalAudioFileTags(title: cloudy, artist: eason, album: rice, duration: 260.5)
    let id = PlayerTitleSplit.identity(from: sample)
    expectEqual(id.map { "\($0.artist)|\($0.title)|\($0.album)|\($0.duration ?? 0)" }, "陈奕迅|阴天快乐|rice & shine|260.5",
                "多值标签: 文件标签换来的身份收成一份,时长照带")
    expectEqual([PlayerTitleSplit.identity(from: LocalAudioFileTags(title: "稻香", artist: "周杰伦;方文山", album: "", duration: 1))?.artist,
                 PlayerTitleSplit.identity(from: LocalAudioFileTags(title: "A;B", artist: "x", album: "", duration: 1))?.title],
                ["周杰伦;方文山", "A;B"], "多值标签: 文件标签里的多歌手、带「;」的歌名不动")
    let foobarQueued = FoobarPlaylist.track(path: "/m/陈奕迅 - 阴天快乐.mp3", tags: sample)
    let swinsianQueued = SwinsianPlayerInfo.queueTrack(name: cloudy, artist: eason, album: rice, duration: 260, path: "/m/a.mp3", tags: sample)
    expectEqual(["\(foobarQueued.artist)|\(foobarQueued.title)|\(foobarQueued.album)",
                 "\(swinsianQueued.artist)|\(swinsianQueued.title)|\(swinsianQueued.album ?? "")"],
                ["陈奕迅|阴天快乐|rice & shine", "陈奕迅|阴天快乐|rice & shine"], "多值标签: 待播那份跟真放到时认的是同一个身份")
    let pineTags = PinePlayerInfo.identity(tags: sample, fileName: "a.mp3")
    let pineRow = PinePlayerInfo.identity(title: cloudy, artist: "\(eason)∙\(rice)")
    expectEqual(["\(pineTags.artist)|\(pineTags.title)|\(pineTags.album)", "\(pineRow.artist)|\(pineRow.title)|\(pineRow.album)"],
                ["陈奕迅|阴天快乐|rice & shine", "陈奕迅|阴天快乐|rice & shine"], "多值标签: Pine 按文件标签和按它报的一行都收")

    // ---- 快照出口:只放本机文件的几家收,流媒体和放在线音源的原样 ----
    func snapshot(_ bundle: String, title: String = cloudy, artist: String = eason) -> MediaControlSnapshot {
        var s = MediaControlSnapshot.forReplay(title: title, artist: artist, album: rice, duration: 260.5, elapsedTime: 3, playing: true,
                                               bundleIdentifier: bundle, anchorElapsedTime: 3)
        s.processIdentifier = 4242
        s.nowPlayingItemID = "item-1"
        s.mediaType = "kMRMediaRemoteNowPlayingInfoTypeAudio"
        s.positionIsPrecise = true
        s.republishDueBy = Date(timeIntervalSince1970: 100)
        return s
    }
    let local: [PlaybackPlayer] = [.foobar2000, .vox, .swinsian, .pinePlayer, .reamp, .cog]
    expectEqual(R.bundleIDs, Set(local.map(\.bundleIdentifier)), "多值标签: 快照出口只认只放本机文件的这几家")
    for player in local {
        let out = R.applied(to: snapshot(player.bundleIdentifier))
        expectEqual([out?.title, out?.artist, out?.album, out?.processIdentifier.map { "\($0)" }, out?.nowPlayingItemID, out?.mediaType,
                     out?.positionIsPrecise.map { "\($0)" }, out?.republishDueBy.map { "\($0.timeIntervalSince1970)" },
                     out?.duration.map { "\($0)" }],
                    ["阴天快乐", "陈奕迅", "rice & shine", "4242", "item-1", "kMRMediaRemoteNowPlayingInfoTypeAudio", "true", "100.0", "260.5"],
                    "多值标签: \(player.rawValue) 的快照收成一份,进程号、条目标识、媒体类型、精确标记、补查时刻照留")
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: player.bundleIdentifier, artist: eason, title: cloudy, state: nil),
                    out?.identityKey ?? "", "多值标签: \(player.rawValue) 独立取回的封面载荷跟收过的快照同一个身份")
    }
    let streaming: [PlaybackPlayer] = [.appleMusic, .spotify, .qqMusic, .netease, .kugou, .kuwo, .mygoMusic, .amazonMusic]
    for player in streaming {
        let raw = snapshot(player.bundleIdentifier)
        let out = R.applied(to: raw)
        expectEqual([out?.title, out?.artist, out?.album], [cloudy, eason, rice], "多值标签: \(player.rawValue) 的快照出口原样")
        expectEqual(PlayerArtistFix.correctedTrackKey(bundle: player.bundleIdentifier, artist: eason, title: cloudy, state: nil),
                    "\(eason)|\(cloudy)", "多值标签: \(player.rawValue) 的封面载荷原样")
    }
    let unchanged = snapshot(PlaybackPlayer.foobar2000.bundleIdentifier, title: "A;B", artist: "周杰伦;方文山")
    expectEqual([R.applied(to: unchanged)?.title, R.applied(to: unchanged)?.artist], ["A;B", "周杰伦;方文山"],
                "多值标签: 本机播放器报的多歌手、带「;」的歌名照旧")
    let reamp = PlaybackPlayer.reamp.bundleIdentifier
    var reampRaw = MediaControlSnapshot.forReplay(title: "\(eason) - \(cloudy)", artist: "", duration: 260, elapsedTime: 3, playing: true,
                                                  bundleIdentifier: reamp, anchorElapsedTime: 3)
    reampRaw.processIdentifier = nil
    let reampOut = R.applied(to: PlayerTitleSplit.applied(to: reampRaw))
    expectEqual(["\(reampOut?.artist ?? "")|\(reampOut?.title ?? "")",
                 PlayerArtistFix.correctedTrackKey(bundle: reamp, artist: "", title: "\(eason) - \(cloudy)", state: nil)],
                ["陈奕迅|阴天快乐", reampOut?.identityKey ?? ""],
                "多值标签: reAMP 拆标题拆出来的那份拆完再收,封面载荷跟它对得上")

    // ---- 接线契约 ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func text(_ path: String) -> String {
        (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
    }
    expectEqual([sourceHas(text("LyrimuseCore/Local/MediaControlClient.swift"),
                           "let identified = IINAPlayerInfo.collapsingDuplicateValues(in: RepeatedTagValues.applied( to: PlayerOpenFile.applied("),
                 sourceHas(sourceBody("public static func identity(from tags: LocalAudioFileTags)",
                                      in: text("LyrimuseCore/Local/PlayerTitleSplit.swift")),
                           "return RepeatedTagValues.collapsing(FileIdentity(")],
                [true, true], "多值标签 接线: 快照链在对上开着的文件之后收、文件标签身份收")
}
