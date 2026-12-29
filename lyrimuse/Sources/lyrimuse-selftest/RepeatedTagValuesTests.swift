import Foundation
import LyrimuseCore

private typealias F = PlayerOpenFile
private typealias R = RepeatedTagValues

/// 本机文件多值标签(`RepeatedTagValues`):「;」连着的乱码和正常文字收成一份,正常含「;」的歌名、多歌手不误伤,只接在本机文件那几条路。
func runRepeatedTagValuesTests() {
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
    let local: [PlaybackPlayer] = [.foobar2000, .vox, .swinsian, .pinePlayer, .reamp, .cog, .vlc]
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
                "多值标签: Reamp 拆标题拆出来的那份拆完再收,封面载荷跟它对得上")

    // ---- 按开着的文件认:报的不是标签原样(MyGo 用「, 」连歌手,网易云把歌手换成在线曲库那份)----
    let mygoArtist = "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8}, 陈奕迅"
    func loose(_ artist: String, _ title: String, _ duration: Double? = 260, tags: LocalAudioFileTags = sample) -> Bool {
        F.repeatsMatch(reportedArtist: artist, reportedTitle: title, reportedDuration: duration, tags: tags)
    }
    expectEqual([F.fileMatches(reportedArtist: mygoArtist, reportedTitle: cloudy, reportedDuration: 260, tags: sample, fileName: "a.mp3"),
                 F.fileMatches(reportedArtist: "陈奕迅", reportedTitle: cloudy, reportedDuration: 260, tags: sample, fileName: "a.mp3")],
                [false, false], "多值标签 认文件: 照原样比对不上 MyGo、网易云报的那份")
    expectEqual([loose(mygoArtist, cloudy), loose("陈奕迅", cloudy), loose("", cloudy), loose(eason, cloudy), loose("陈奕迅", "阴天快乐"),
                 loose(" \u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8} ,陈奕迅 ", cloudy, nil),
                 loose("陈奕迅", cloudy, tags: LocalAudioFileTags(title: cloudy, artist: "\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8}", album: "",
                                                                 duration: 260))],
                [true, true, true, true, true, true, true],
                "多值标签 认文件: MyGo 的「, 」、网易云换成在线那份的歌手、没报歌手、标签原样、两栏都是一份、标签里另一栏整串是乱码,收过都对得上")
    expectEqual([loose("周杰伦", cloudy), loose("\u{B3}\u{C2}\u{DE}\u{C8}\u{D1}\u{B8}, 周杰伦", cloudy), loose("陈奕迅", "阴天"),
                 loose("陈奕迅", cloudy, 270), loose("陈奕迅", ""),
                 loose("Lyrimuse测试甲, Lyrimuse测试乙", "多值;正常",
                       tags: LocalAudioFileTags(title: "多值;正常", artist: "Lyrimuse测试甲;Lyrimuse测试乙", album: "", duration: 260)),
                 loose("陈奕迅", "阴天快乐", tags: LocalAudioFileTags(title: "阴天快乐", artist: "陈奕迅", album: "", duration: 260)),
                 loose("陈奕迅", "阴天快乐", tags: LocalAudioFileTags(title: "", artist: eason, album: "", duration: 260))],
                [false, false, false, false, false, false, false, false],
                "多值标签 认文件: 歌手歌名收完不同、时长差太多、标签里正常的多歌手和本来一份的、没写歌名的,都不归这条认")
    let cloudyNFD = cloudy.decomposedStringWithCanonicalMapping
    let motley = "M\u{F6}tley Cr\u{FC}e;Motley Crue".decomposedStringWithCanonicalMapping
    expectEqual([cloudyNFD.unicodeScalars.contains { $0.value == 0x300 }, loose("陈奕迅", cloudyNFD)], [true, true],
                "多值标签 认文件: 网易云按分解形式(O 加 U+0300)报的乱码歌名照样还原、认得上")
    expectEqual([joined(eason, cloudyNFD, rice), joined(motley, "x", "")], ["陈奕迅|阴天快乐|rice & shine", "\(motley)|x|"],
                "多值标签: 分解形式的乱码照样收,分解形式的带重音西文照旧不当乱码")
    let seen = "/Users/x/Music/a.mp3", other = "/Users/x/Music/b.mp3"
    let plainTags = LocalAudioFileTags(title: "阴天快乐", artist: "陈奕迅", album: "", duration: 260)
    let otherTags = LocalAudioFileTags(title: "稻香", artist: "周杰伦", album: "魔杰座", duration: 223)
    func open(_ files: [String: LocalAudioFileTags], order: [String], artist: String, title: String = cloudy,
              cache: Bool = false) -> String {
        switch F.matchingOpenFile(paths: order, artist: artist, title: title, duration: 260, foobar: false, baseName: cache,
                                  skipsWhenCacheMatches: cache, tags: { files[$0] }) {
        case .file(let id, let path):
            return "\(id.map { "\($0.artist)|\($0.title)|\($0.album)|\($0.duration ?? 0)" } ?? "-") @ \(path)"
        case .playerCache: return "cache"
        case .none: return "none"
        }
    }
    let collapsed = "陈奕迅|阴天快乐|rice & shine|260.5"
    expectEqual([open([other: otherTags, seen: sample], order: [other, seen], artist: mygoArtist, cache: true),
                 open([other: otherTags, seen: sample], order: [other, seen], artist: "陈奕迅")],
                ["\(collapsed) @ \(seen)", "\(collapsed) @ \(seen)"],
                "多值标签 认文件: MyGo、网易云开着的文件里认出这一首,换成收过的标签身份")
    expectEqual(open([other: otherTags, seen: sample], order: [other, seen], artist: "陈奕迅", title: cloudyNFD),
                "\(collapsed) @ \(seen)", "多值标签 认文件: 网易云分解形式的歌名也在开着的文件里认出")
    let copy = "/Users/x/Downloads/a.mp3"
    let mygoCache = "/Users/x/Library/Caches/MyGo Music/songs/1.mp3"
    expectEqual([open([seen: sample, copy: sample], order: [seen, copy], artist: "陈奕迅"),
                 open([seen: sample, copy: plainTags], order: [seen, copy], artist: "陈奕迅", title: "阴天快乐"),
                 open([seen: sample, mygoCache: sample], order: [seen, mygoCache], artist: mygoArtist, cache: true),
                 open([other: otherTags, seen: sample], order: [other, seen], artist: "周杰伦、方文山", title: "稻香;七里香"),
                 open([seen: sample], order: [seen], artist: "周杰伦/方文山", title: "稻香"),
                 open([seen: sample], order: [seen], artist: "周杰伦;方文山", title: cloudy)],
                ["none", "陈奕迅|阴天快乐||260.0 @ \(copy)", "cache", "none", "none", "none"],
                "多值标签 认文件: 两个都只靠收过才对得上的不认、照原样对得上的优先、MyGo 缓存里的算在线音源、在线歌的多歌手不认")
    for player in [PlaybackPlayer.netease, .mygoMusic] {
        for (artist, title) in [("陈奕迅、王菲", "因为爱情"), ("A/B", "C"), ("周杰伦;方文山", "稻香"), (mygoArtist, cloudy)] {
            let raw = snapshot(player.bundleIdentifier, title: title, artist: artist)
            let out = R.applied(to: raw)
            expectEqual([out?.title, out?.artist], [title, artist], "多值标签: \(player.rawValue) 没对上本机文件时报的原样(\(artist))")
        }
    }
    expectEqual(joined(mygoArtist, "x", ""), "\(mygoArtist)|x|", "多值标签: 快照出口和文件标签身份不按「,」拆")

    // ---- 按开着的文件认:播放器把标签里的多位歌手用「, 」连起来报(MyGo 拆开再连、Cog 把一栏里的几个值连起来)----
    let ma = "Lyrimuse测试甲", mb = "Lyrimuse测试乙"
    expectEqual([F.joinedArtists("\(ma);\(mb)"), F.joinedArtists("A / B feat. C"), F.joinedArtists("A FT. B Feat. C"),
                 F.joinedArtists("甲、乙;甲"), F.joinedArtists(" A ; ;a; B "), F.joinedArtists("Earth, Wind & Fire"),
                 F.joinedArtists("AC/DC")],
                ["\(ma), \(mb)", "A, B, C", "A, B, C", "甲, 乙", "A, B", "Earth, Wind & Fire", "AC/DC"],
                "多歌手 认文件: 标签照 MyGo 的分隔符拆开、去重后用「, 」连;不按「,」和不带空格的「/」拆")
    func byArtists(_ artist: String, _ title: String = "分号多歌手", _ duration: Double? = 90, tag: String = "\(ma);\(mb)",
                   tagTitle: String = "分号多歌手") -> Bool {
        F.joinedArtistsMatch(reportedArtist: artist, reportedTitle: title, reportedDuration: duration,
                             tags: LocalAudioFileTags(title: tagTitle, artist: tag, album: "Lyrimuse测试专辑", duration: 90))
    }
    expectEqual([byArtists("\(ma), \(mb)"), byArtists("\(ma), \(mb)", tag: "\(ma) / \(mb)"),
                 byArtists("\(ma), \(mb)", tag: "\(ma) feat. \(mb)"), byArtists("lyrimuse测试甲, LYRIMUSE测试乙"),
                 byArtists("\(ma), \(mb)", "分号多歌手", nil), byArtists("\(ma), \(mb)", "分号多歌手", 91.4),
                 byArtists("\(ma), \(mb)", tag: ma), byArtists("\(ma), \(mb), Lyrimuse测试丙", tag: ma),
                 byArtists("Earth, Wind & Fire, Someone", tag: "Earth, Wind & Fire;Someone")],
                [true, true, true, true, true, true, true, true, true],
                "多歌手 认文件: MyGo 拆开再连的(「;」「 / 」「 feat. 」)、不分大小写、没报时长、时长差 1.5 秒内、"
                + "Cog 连起来报而标签只读出第一个值的、名字里本来带「,」的,都认")
    expectEqual([byArtists("\(ma), \(mb)", "别的歌"), byArtists("\(ma), \(mb)", "分号多歌手", 92),
                 byArtists("\(ma), Lyrimuse测试丙"), byArtists(ma), byArtists(""), byArtists("\(ma)\(mb)"),
                 byArtists("\(ma), \(mb)", tagTitle: ""), byArtists("\(mb), \(ma)"),
                 byArtists("\(ma), \(mb)", tag: "\(ma),\(mb)"), byArtists("\(ma), \(mb)", tag: mb),
                 byArtists("Earth, Wind & Fire", tag: "Earth, Wind & Fire"), byArtists("\(ma)2, \(mb)", tag: ma)],
                [false, false, false, false, false, false, false, false, false, false, false, false],
                "多歌手 认文件: 歌名不同、时长差太多、歌手对不上、只报一位、没报歌手、没用「, 」连、标签没写歌名、顺序不同、"
                + "标签里用「,」连的、标签那份不在开头、照原样相同的(归 fileMatches)、标签那份只是报的第一位的前半截,都不归这条认")
    let semiFile = "/Users/x/Music/MyGo/ma-semi.mp3", otherSemi = "/Users/x/Music/MyGo/ma-semi-copy.mp3"
    let earthFile = "/Users/x/Music/ewf.mp3", earthFirst = "/Users/x/Music/ewf-first.mp3"
    let semiTags = LocalAudioFileTags(title: "分号多歌手", artist: "\(ma);\(mb)", album: "Lyrimuse测试专辑", duration: 90)
    let firstOnly = LocalAudioFileTags(title: "分号多歌手", artist: ma, album: "", duration: 90.5)
    func multi(_ files: [String: LocalAudioFileTags], order: [String], artist: String = "\(ma), \(mb)",
               title: String = "分号多歌手", joins: Bool = true, cache: Bool = false) -> String {
        switch F.matchingOpenFile(paths: order, artist: artist, title: title, duration: 90, foobar: false, baseName: false,
                                  skipsWhenCacheMatches: cache, joinsArtists: joins, tags: { files[$0] }) {
        case .file(let id, let path):
            return "\(id.map { "\($0.artist)|\($0.title)|\($0.album)|\($0.duration ?? 0)" } ?? "-") @ \(path)"
        case .playerCache: return "cache"
        case .none: return "none"
        }
    }
    let earthTags = LocalAudioFileTags(title: "September", artist: "Earth, Wind & Fire", album: "", duration: 90)
    let earthPrefix = LocalAudioFileTags(title: "September", artist: "Earth", album: "", duration: 90)
    expectEqual([multi([seen: otherTags, semiFile: semiTags], order: [seen, semiFile]),
                 multi([semiFile: firstOnly], order: [semiFile])],
                ["\(ma), \(mb)|分号多歌手|Lyrimuse测试专辑|90.0 @ \(semiFile)", "\(ma), \(mb)|分号多歌手||90.5 @ \(semiFile)"],
                "多歌手 认文件: MyGo、Cog 开着的文件里认出这一首,歌手留播放器报的那份,专辑和时长换成标签的")
    expectEqual([multi([semiFile: semiTags, otherSemi: firstOnly], order: [semiFile, otherSemi]),
                 multi([seen: otherTags, semiFile: semiTags], order: [seen, semiFile], joins: false),
                 multi([semiFile: semiTags, mygoCache: semiTags], order: [semiFile, mygoCache], cache: true),
                 multi([earthFirst: earthPrefix, earthFile: earthTags], order: [earthFirst, earthFile],
                       artist: "Earth, Wind & Fire", title: "September")],
                ["none", "none", "cache", "Earth, Wind & Fire|September||90.0 @ \(earthFile)"],
                "多歌手 认文件: 两个都只靠拆开才对得上的不认、别的播放器不放宽、MyGo 缓存里对得上的算在线音源、"
                + "一位歌手名本来带「,」时照原样对上的优先")
    expectEqual(F.joinedArtistsBundleIDs, [PlaybackPlayer.mygoMusic.bundleIdentifier, PlaybackPlayer.cog.bundleIdentifier,
                                           PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.spotube.bundleIdentifier],
                "多歌手 认文件: 只对 MyGo、Cog、foobar2000、Spotube 放宽")
    expectEqual(F.joinedArtistsBundleIDs.contains(PlaybackPlayer.foobar2000.bundleIdentifier)
                && !F.joinedArtistsBundleIDs.contains(PlaybackPlayer.netease.bundleIdentifier)
                && !F.joinedArtistsBundleIDs.contains(PlaybackPlayer.swinsian.bundleIdentifier), true,
                "多歌手 认文件: foobar2000 在名单里、其余按开着的文件认的播放器不在")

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
    let openFile = text("LyrimuseCore/Local/PlayerOpenFile.swift")
    expectEqual([sourceHas(openFile, "joinsArtists: joinedArtistsBundleIDs.contains(bundleID), now: now) else {"),
                 sourceHas(openFile, "baseName: baseName, skipsWhenCacheMatches: mygo, joinsArtists: joinsArtists)"),
                 sourceHas(openFile, "skipsWhenCacheMatches: bundleID == PlaybackPlayer.mygoMusic.bundleIdentifier, "
                                     + "joinsArtists: joinedArtistsBundleIDs.contains(bundleID))?.path"),
                 sourceHas(openFile, "skipsWhenCacheMatches: true, joinsArtists: joinedArtistsBundleIDs.contains(bundleID),")],
                [true, true, true, true], "多歌手 接线: 换快照、取封面那份文件、改播放器数据前核对,三处都按 bundle id 放宽")
}
