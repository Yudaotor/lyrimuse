import Foundation
import LyrimuseCore

private typealias F = NetEaseIPadNowPlaying.Frame
private typealias L = LocalPlaybackSource
private typealias N = NetEaseIPadNowPlaying

func runNetEaseIPadTests() {
    let mac = PlaybackPlayer.netease.bundleIdentifier

    // ---- 按网易云 Mac 版认,找进程、权限行不算它 ----
    do {
        expectEqual(PlayerBundleAliases.canonical(N.bundleID), mac, "iPad 网易云: bundle id 换成 Mac 版的")
        expectEqual(MediaControlClient.reportingPlayerBundleID(N.bundleID, owner: nil), mac, "iPad 网易云: 系统报上来的一进来就当 Mac 版")
        expectEqual(PlayerBundleAliases.all(for: mac), [mac, N.bundleID], "iPad 网易云: 判装没装、在不在跑把它算上")
        expectEqual(PlayerBundleAliases.all(for: mac, includingOtherClients: false), [mac],
                    "iPad 网易云: 按本体的菜单、界面、数据做事的地方不算它")
        let pinePro = "com.digipine.pineplayer.pro"
        expectEqual(PlayerBundleAliases.all(for: pinePro, includingOtherClients: false).contains(pinePro), true,
                    "iPad 网易云: Pine 的付费版是同一个程序,照旧算")
    }

    // ---- 位置:iPad 版偏差过门槛就对齐读数,Mac 版照旧 ----
    do {
        expectEqual(L.snapsToReportedPosition(bundleID: mac, client: N.bundleID), true, "iPad 网易云 位置: 对齐它重报的读数")
        expectEqual(L.snapsToReportedPosition(bundleID: mac, client: mac), false, "iPad 网易云 位置: Mac 版照旧不对齐")
        expectEqual(L.snapsToReportedPosition(bundleID: mac), false, "iPad 网易云 位置: 不知道谁报的按 Mac 版")
        expectEqual([L.resumeReadingNeverLeads(bundleID: mac, client: N.bundleID), L.resumeReadingNeverLeads(bundleID: mac, client: mac),
                     L.resumeReadingNeverLeads(bundleID: mac)], [true, false, false],
                    "iPad 网易云 位置: 恢复 / 开播那一拍的读数原样采信,Mac 版照旧削")
        MediaControlClient.noteReportingClient(N.bundleID, forBundleID: mac)
        expectEqual(MediaControlClient.reportingClient(forBundleID: mac), N.bundleID, "iPad 网易云 位置: 记下这份会话是 iPad 版报的")
        MediaControlClient.noteReportingClient(mac, forBundleID: mac)
        expectEqual(MediaControlClient.reportingClient(forBundleID: mac), mac, "iPad 网易云 位置: 换成 Mac 版报的就改记")
        expectEqual(MediaControlClient.reportingClient(forBundleID: nil), nil, "iPad 网易云 位置: 没有播放器时为 nil")
    }

    // ---- 锁屏歌词开着:换歌那一帧记下真名,后面的歌词帧还原(录到的真实序列) ----
    do {
        var memory = N.Memory()
        let plain = F(title: "Billie Jean", artist: "Michael Jackson", album: "Thriller", duration: 293, elapsed: 0)
        expectEqual(N.normalized(plain, memory: &memory), plain, "iPad 网易云: 真名那一帧原样")
        let lyric = F(title: "制作人: Quincy Jones/Michael Jackson", artist: "Michael Jackson/Billie Jean", album: "Thriller",
                      duration: 293, elapsed: 1.9)
        let restored = N.normalized(lyric, memory: &memory)
        expectEqual([restored.title, restored.artist], ["Billie Jean", "Michael Jackson"], "iPad 网易云: 歌词帧还原成真名")
        expectEqual(restored.elapsed, 1.9, "iPad 网易云: 进度照原样")
        let next = N.normalized(F(title: "She was more like a beauty queen from a movie scene", artist: "Michael Jackson/Billie Jean",
                                  album: "Thriller", duration: 293, elapsed: 29.9), memory: &memory)
        expectEqual(next.title, "Billie Jean", "iPad 网易云: 换了一句还是同一首")
        let again = N.normalized(lyric, memory: &memory)
        expectEqual(again, restored, "iPad 网易云: 同一帧再整理一次结果不变")
        let otherAlbum = F(title: "Duet", artist: "Michael Jackson/Billie Jean", album: "Other", duration: 200, elapsed: 0)
        expectEqual(N.normalized(otherAlbum, memory: &memory), otherAlbum, "iPad 网易云: 专辑不同的不当歌词帧(歌手恰好写成「歌手/歌名」的另一首)")
    }

    // ---- 唱到跟歌名一样的那句:还是这一首,不变成歌手叫「歌手/歌名」的另一首 ----
    do {
        let plain = F(title: "Hello", artist: "Adele", album: "25", duration: 295, elapsed: 0)
        func line(_ title: String, _ elapsed: Double) -> F {
            F(title: title, artist: "Adele/Hello", album: "25", duration: 295, elapsed: elapsed)
        }
        var memory = N.Memory()
        let shown = [plain, line("Hello", 12), line("It's me", 15), line("Hello", 60), line("Hello", 60)].map {
            let out = N.normalized($0, memory: &memory)
            return [out.title, out.artist]
        }
        expectEqual(shown, Array(repeating: ["Hello", "Adele"], count: 5), "iPad 网易云: 唱到跟歌名一样的那句不当新歌")
        expectEqual(memory.real, plain, "iPad 网易云: 唱到跟歌名一样的那句不改记住的真名")
        let cover = N.names(title: "Hello", artist: "Adele/Hello", memory: memory)
        expectEqual([cover.title, cover.artist], ["Hello", "Adele"], "iPad 网易云: 唱到跟歌名一样的那句,封面载荷也按真名")
        // 上一帧原样是真名帧、没进记住的真名里(换专辑写法之类),照上一帧认回来。
        let fromLast = N.lyricLineOfLast(line("Hello", 12), last: plain)
        expectEqual([fromLast?.title, fromLast?.artist], ["Hello", "Adele"], "iPad 网易云: 真名帧之后第一句就跟歌名一样,认回上一帧")
    }

    // ---- 多位歌手、同专辑、时长相同的两首相邻:读得到引擎写的此刻这首就不拆 ----
    do {
        let one = F(title: "第一首", artist: "甲/乙", album: "合辑", duration: 200, elapsed: 0)
        let two = F(title: "第二首", artist: "甲/乙", album: "合辑", duration: 200, elapsed: 0)
        func after(_ current: N.Current?) -> [String?] {
            var memory = N.Memory()
            _ = N.normalized(one, memory: &memory, current: { current })
            let out = N.normalized(two, memory: &memory, current: { current })
            return [out.title, out.artist]
        }
        expectEqual([after(.init(title: "第一首", artists: ["甲", "乙"])), after(.init(title: "第二首", artists: ["甲", "乙"]))],
                    [["第二首", "甲/乙"], ["第二首", "甲/乙"]], "iPad 网易云: 多位歌手、同时长的两首相邻不拆成歌词帧")
        expectEqual(after(nil), ["乙", "甲"], "iPad 网易云: 没有那份文件时跟歌词帧分不开,照旧拆")
    }

    // ---- 换歌:第一帧还是上一首的名字、时长已是新歌的(录到的真实序列) ----
    do {
        var memory = N.Memory()
        _ = N.normalized(F(title: "Memorable Trip", artist: "陈玖仟", album: "Good Mood Today", duration: 102, elapsed: 0), memory: &memory)
        _ = N.normalized(F(title: "纯音乐，请欣赏", artist: "陈玖仟/Memorable Trip", album: "Good Mood Today", duration: 102,
                           elapsed: 60), memory: &memory)
        let torn = N.normalized(F(title: "Memorable Trip", artist: "陈玖仟", album: "Good Mood Today", duration: 139, elapsed: 0),
                                memory: &memory)
        expectEqual(torn.duration, 102, "iPad 网易云: 撕裂那一帧按上一首的时长报")
        let newSong = F(title: "沢の河城工務店 (山涧的河城工务店)", artist: "Foxtail-Grass Studio", album: "ときかけエオリア",
                        duration: 139, elapsed: 0)
        expectEqual(N.normalized(newSong, memory: &memory), newSong, "iPad 网易云: 新歌那一帧原样")
        expectEqual(TornTrackHold.isTorn(current: .init(title: "Memorable Trip", artist: "陈玖仟", album: "Good Mood Today",
                                                        bundle: mac, duration: torn.duration ?? 0, isRadio: false),
                                         next: .init(title: newSong.title ?? "", artist: newSong.artist ?? "", album: newSong.album ?? "",
                                                     bundle: mac, duration: 139, isRadio: false)),
                    false, "iPad 网易云: 新歌那一帧不会被当成时长没跟上按住")
        let lyric = N.normalized(F(title: "作曲: ZUN", artist: "Foxtail-Grass Studio/沢の河城工務店 (山涧的河城工务店)",
                                   album: "ときかけエオリア", duration: 139, elapsed: 0.8), memory: &memory)
        expectEqual([lyric.title, lyric.artist], ["沢の河城工務店 (山涧的河城工务店)", "Foxtail-Grass Studio"], "iPad 网易云: 新歌的歌词帧还原")
    }

    // ---- 换歌:第一帧 title 还是上一首最后一句歌词、artist / 专辑 / 时长已是新歌的(录到的真实序列) ----
    do {
        var memory = N.Memory()
        let previous = F(title: "阴天快乐", artist: "陈奕迅", album: "Rice & Shine", duration: 260, elapsed: 0)
        _ = N.normalized(previous, memory: &memory)
        _ = N.normalized(F(title: "那个酒窝", artist: "陈奕迅/阴天快乐", album: "Rice & Shine", duration: 260, elapsed: 79),
                         memory: &memory)
        var midSong = memory
        let notAtStart = F(title: "那个酒窝", artist: "胡夏/同桌的你 (电影《同桌的你》片尾主题曲)", album: "同桌的你", duration: 270,
                           elapsed: 30)
        expectEqual(N.normalized(notAtStart, memory: &midSong), notAtStart, "iPad 网易云: 进度不在开头的不当歌词撕裂帧")
        let tornRaw = F(title: "那个酒窝", artist: "胡夏/同桌的你 (电影《同桌的你》片尾主题曲)", album: "同桌的你", duration: 270,
                        elapsed: 0)
        let torn = N.normalized(tornRaw, memory: &memory)
        expectEqual(torn, previous, "iPad 网易云: 歌词撕裂帧整帧按上一首报")
        expectEqual(N.normalized(tornRaw, memory: &memory), previous, "iPad 网易云: 歌词撕裂帧再整理一次结果不变")
        let newSong = F(title: "同桌的你 (电影《同桌的你》片尾主题曲)", artist: "胡夏", album: "同桌的你", duration: 270, elapsed: 0)
        expectEqual(N.normalized(newSong, memory: &memory), newSong, "iPad 网易云: 歌词撕裂帧之后的真名帧原样")
        expectEqual(memory.lyricTitle, nil, "iPad 网易云: 换了真名就忘掉上一首的歌词")
        expectEqual(TornTrackHold.isTorn(current: .init(title: torn.title ?? "", artist: torn.artist ?? "", album: torn.album ?? "",
                                                        bundle: mac, duration: torn.duration ?? 0, isRadio: false),
                                         next: .init(title: newSong.title ?? "", artist: newSong.artist ?? "", album: newSong.album ?? "",
                                                     bundle: mac, duration: 270, isRadio: false)),
                    false, "iPad 网易云: 歌词撕裂帧之后的真名帧不会被按住")
        let lyric = N.normalized(F(title: "老师们都已想不起", artist: "胡夏/同桌的你 (电影《同桌的你》片尾主题曲)", album: "同桌的你",
                                   duration: 270, elapsed: 18.3), memory: &memory)
        expectEqual([lyric.title, lyric.artist], ["同桌的你 (电影《同桌的你》片尾主题曲)", "胡夏"], "iPad 网易云: 新歌的歌词帧还原")
        let later = N.normalized(F(title: "那个酒窝", artist: "陈奕迅/阴天快乐", album: "Rice & Shine", duration: 260, elapsed: 30),
                                 memory: &memory)
        expectEqual(later.title, "那个酒窝", "iPad 网易云: 换了真名之后不再按上一首的歌词认")
    }

    // ---- 歌词撕裂帧的 title 是没报过的那一句(它在后台时不逐句重报,录到的真实序列) ----
    do {
        var memory = N.Memory()
        let previous = F(title: "成都", artist: "赵雷", album: "成都", duration: 328, elapsed: 0)
        _ = N.normalized(previous, memory: &memory)
        _ = N.normalized(F(title: "作词: 赵雷", artist: "赵雷/成都", album: "成都", duration: 328, elapsed: 0), memory: &memory)
        let torn = N.normalized(F(title: "成都 带不走的 只有你", artist: "方大同/Billie Jean(Live)", album: "Timeless演唱会",
                                  duration: 292, elapsed: 0), memory: &memory)
        expectEqual(torn, previous, "iPad 网易云: title 是没报过的歌词也按上一首报")
        let newSong = F(title: "Billie Jean(Live)", artist: "方大同", album: "Timeless演唱会", duration: 292, elapsed: 0)
        expectEqual(N.normalized(newSong, memory: &memory), newSong, "iPad 网易云: 后面的真名帧原样")
    }

    // ---- 多位歌手:撕裂帧之后的真名帧 artist 本身带「/」,不当撕裂帧 ----
    do {
        var memory = N.Memory()
        let previous = F(title: "成都", artist: "赵雷", album: "成都", duration: 328, elapsed: 0)
        _ = N.normalized(previous, memory: &memory)
        _ = N.normalized(F(title: "作词: 赵雷", artist: "赵雷/成都", album: "成都", duration: 328, elapsed: 0), memory: &memory)
        let torn = N.normalized(F(title: "走到玉林路的尽头", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "VI",
                                  duration: 224, elapsed: 0), memory: &memory)
        expectEqual(torn, previous, "iPad 网易云 多位歌手: 撕裂帧按上一首报")
        let newSong = F(title: "Flower In A Hurricane", artist: "Justice/Tame Impala/SZA", album: "VI", duration: 224, elapsed: 0)
        expectEqual(N.normalized(newSong, memory: &memory), newSong, "iPad 网易云 多位歌手: 紧跟着的真名帧原样")
    }

    // ---- 多位歌手、没有撕裂帧:真名帧先按上一首报,下一帧歌词帧把它认回来 ----
    do {
        var memory = N.Memory()
        let previous = F(title: "成都", artist: "赵雷", album: "成都", duration: 328, elapsed: 0)
        _ = N.normalized(previous, memory: &memory)
        _ = N.normalized(F(title: "作词: 赵雷", artist: "赵雷/成都", album: "成都", duration: 328, elapsed: 0), memory: &memory)
        let held = N.normalized(F(title: "Flower In A Hurricane", artist: "Justice/Tame Impala/SZA", album: "VI", duration: 224,
                                  elapsed: 0), memory: &memory)
        expectEqual(held, previous, "iPad 网易云 多位歌手: 分不出撕裂帧和真名帧时先按上一首报")
        var otherAlbum = memory
        expectEqual(N.normalized(F(title: "作曲: Justice", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "Other",
                                   duration: 224, elapsed: 0), memory: &otherAlbum).title, "成都",
                    "iPad 网易云 多位歌手: 专辑不同的不认回上一帧")
        let lyric = N.normalized(F(title: "作曲: Justice", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "VI",
                                   duration: 224, elapsed: 0), memory: &memory)
        expectEqual([lyric.title, lyric.artist], ["Flower In A Hurricane", "Justice/Tame Impala/SZA"],
                    "iPad 网易云 多位歌手: 下一帧歌词帧认回上一帧的真名")
        expectEqual(N.normalized(F(title: "作曲: Justice", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "VI",
                                   duration: 224, elapsed: 0), memory: &memory).title, "Flower In A Hurricane",
                    "iPad 网易云 多位歌手: 这一帧再整理一次结果不变")
    }

    // ---- 多位歌手、自动连播整帧开播:那一行是真名,不当撕裂帧(录到的真实序列) ----
    do {
        var memory = N.Memory()
        let ts = "@1793178273127000"
        _ = N.normalized(F(title: "Forever", artist: "The Little Dippers", album: "Forever", duration: 144, elapsed: 0), memory: &memory)
        _ = N.normalized(F(title: "forever", artist: "The Little Dippers/Forever", album: "Forever", duration: 144, elapsed: 144,
                           timestamp: "@1793178272560000"), memory: &memory)
        let raw = F(title: "Chevrolet (feat. Jelly Roll)", artist: "Jelly Roll/Dustin Lynch", album: "Chevrolet", duration: 184,
                    elapsed: 0, timestamp: ts)
        let primed = memory
        var manual = primed
        expectEqual(N.normalized(raw, memory: &manual).title, "Forever", "iPad 网易云 多位歌手: 没记到整帧开播那一行时照旧按上一首报")
        memory.bareStartTimestamp = ts
        memory.fullStart = true
        let start = N.normalized(raw, memory: &memory)
        expectEqual([start.title, start.artist], ["Chevrolet (feat. Jelly Roll)", "Jelly Roll/Dustin Lynch"],
                    "iPad 网易云 多位歌手: 自动连播整帧开播那一行原样")
        expectEqual(start.elapsed, N.fullStartLead, "iPad 网易云 多位歌手: 自动连播那一行补整帧的提前量")
        var bare = primed
        bare.bareStartTimestamp = ts
        expectEqual(N.normalized(raw, memory: &bare).title, "Forever", "iPad 网易云 多位歌手: 只翻速率的开播差量那一行不豁免")
        let lyric = N.normalized(F(title: "Wanna get lost on the backroads", artist: "Jelly Roll/Dustin Lynch/Chevrolet (feat. Jelly Roll)",
                                   album: "Chevrolet", duration: 184, elapsed: 38.2, timestamp: "@1793178311089000"), memory: &memory)
        expectEqual(lyric.title, "Chevrolet (feat. Jelly Roll)", "iPad 网易云 多位歌手: 之后的歌词帧认回真名")
    }

    // ---- 锁屏歌词开着、没有撕裂帧:单个歌手的新歌真名帧原样 ----
    do {
        var memory = N.Memory()
        _ = N.normalized(F(title: "成都", artist: "赵雷", album: "成都", duration: 328, elapsed: 0), memory: &memory)
        _ = N.normalized(F(title: "作词: 赵雷", artist: "赵雷/成都", album: "成都", duration: 328, elapsed: 0), memory: &memory)
        let newSong = F(title: "Billie Jean(Live)", artist: "方大同", album: "Timeless演唱会", duration: 292, elapsed: 0)
        expectEqual(N.normalized(newSong, memory: &memory), newSong, "iPad 网易云: 单个歌手的新歌真名帧不按住")
    }

    // ---- 锁屏歌词关着(上一首没报过歌词帧):多位歌手的新歌原样 ----
    do {
        var memory = N.Memory()
        _ = N.normalized(F(title: "成都", artist: "赵雷", album: "成都", duration: 328, elapsed: 0), memory: &memory)
        _ = N.normalized(F(title: "成都", artist: "赵雷", album: "成都", duration: 328, elapsed: 80), memory: &memory)
        let newSong = F(title: "Flower In A Hurricane", artist: "Justice/Tame Impala/SZA", album: "VI", duration: 224, elapsed: 0)
        expectEqual(N.normalized(newSong, memory: &memory), newSong, "iPad 网易云 锁屏歌词关着: 多位歌手的新歌不按住")
    }

    // ---- 歌词撕裂帧之后直接是新歌的歌词帧:照「没记到真名」拆 ----
    do {
        var memory = N.Memory()
        _ = N.normalized(F(title: "阴天快乐", artist: "陈奕迅", album: "Rice & Shine", duration: 260, elapsed: 0), memory: &memory)
        _ = N.normalized(F(title: "那个酒窝", artist: "陈奕迅/阴天快乐", album: "Rice & Shine", duration: 260, elapsed: 79),
                         memory: &memory)
        _ = N.normalized(F(title: "那个酒窝", artist: "胡夏/同桌的你", album: "同桌的你", duration: 270, elapsed: 0), memory: &memory)
        let lyric = N.normalized(F(title: "作词: 高晓松", artist: "胡夏/同桌的你", album: "同桌的你", duration: 270, elapsed: 1),
                                 memory: &memory)
        expectEqual([lyric.title, lyric.artist], ["同桌的你", "胡夏"], "iPad 网易云: 没等到真名帧也拆得出新歌")
        let past = N.normalized(F(title: "那个酒窝", artist: "胡夏/同桌的你", album: "同桌的你", duration: 270, elapsed: 0.2),
                                memory: &memory)
        expectEqual(past.title, "同桌的你", "iPad 网易云: 歌词跟上一首重名的也按新歌还原")
    }

    // ---- 没记到真名(放到一半才开始读):连着两帧只有 title 在变才拆 ----
    do {
        var memory = N.Memory()
        let first = F(title: "第一句", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "VI", duration: 200, elapsed: 50)
        expectEqual(N.normalized(first, memory: &memory), first, "iPad 网易云: 只见过一帧时认不出,原样")
        let second = N.normalized(F(title: "第二句", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "VI",
                                    duration: 200, elapsed: 54), memory: &memory)
        expectEqual([second.title, second.artist], ["Flower In A Hurricane", "Justice/Tame Impala/SZA"],
                    "iPad 网易云: title 变了、歌手专辑时长都没变,按最后一个「/」拆")
        let third = N.normalized(F(title: "第三句", artist: "Justice/Tame Impala/SZA/Flower In A Hurricane", album: "VI",
                                   duration: 200, elapsed: 58), memory: &memory)
        expectEqual(third.title, "Flower In A Hurricane", "iPad 网易云: 拆出来的真名记下,后面的帧照它还原")
    }

    // ---- 冷启动 / 放到一半才开始读:头一份是歌词帧,第二份拆出真名,不当撕裂按住(录到的真实序列) ----
    do {
        var memory = N.Memory()
        let artist = "Imagine Dragons/JID/英雄联盟/双城之战"
        let title = "Enemy (from the series Arcane League of Legends) (动画剧集《英雄联盟：双城之战》全球主题曲)"
        let first = N.normalized(F(title: "（Look out for yourself）", artist: artist + "/" + title, album: "Enemy", duration: 173,
                                   elapsed: 0), memory: &memory)
        let second = N.normalized(F(title: "I wake up to the sounds of the silence that allows", artist: artist + "/" + title,
                                    album: "Enemy", duration: 173, elapsed: 7), memory: &memory)
        expectEqual([second.title, second.artist], [title, artist], "iPad 网易云 冷启动: 第二份歌词帧拆出真名")
        func fields(_ f: F) -> TornTrackHold.Fields {
            .init(title: f.title ?? "", artist: f.artist ?? "", album: f.album ?? "", bundle: mac, duration: f.duration ?? 0,
                  isRadio: false)
        }
        expectEqual(TornTrackHold.isTorn(current: fields(first), next: fields(second)), false,
                    "iPad 网易云 冷启动: 从歌词帧还原出的真名不当撕裂按住")
        expectEqual(TornTrackHold.isTorn(current: fields(F(title: "别的歌词", artist: "某人/另一首", album: "Enemy", duration: 173,
                                                            elapsed: 0)), next: fields(second)), true,
                    "iPad 网易云 冷启动: 上一份不是这一首的歌词帧时照旧按时长没跟上判")
        expectEqual(TornTrackHold.isTorn(current: fields(F(title: "（Look out for yourself）", artist: artist + "/" + title,
                                                            album: "Other", duration: 173, elapsed: 0)), next: fields(second)), true,
                    "iPad 网易云 冷启动: 专辑不同的不算这一首的歌词帧")
    }

    // ---- 冷启动第一帧就是歌词帧:照引擎写的此刻这首一帧拆出真名(录到的真实帧) ----
    do {
        let purpleRain = F(title: "作词: Prince", artist: "Prince/The Revolution/Purple Rain", album: "Purple Rain", duration: 521,
                           elapsed: 0)
        let loveYou = F(title: "作曲：张亚东", artist: "王菲/我爱你 (I Love You)", album: "潜流", duration: 310, elapsed: 0.046)
        let state = N.current(fromStateJSON: Data(#"{"updatedAt":1,"episodes":[],"song":{"title":"Purple Rain","artists":["Prince","The Revolution"]}}"#.utf8))
        expectEqual(state, N.Current(title: "Purple Rain", artists: ["Prince", "The Revolution"]), "iPad 网易云 冷启动: 解出引擎写的此刻这首")
        for bad in ["{}", "[]", #"{"episodes":[{"title":"一集","host":"主播"}]}"#, #"{"song":{"title":"","artists":["甲"]}}"#,
                    #"{"song":{"title":"歌","artists":[]}}"#] {
            expectEqual(N.current(fromStateJSON: Data(bad.utf8)), nil, "iPad 网易云 冷启动: 没有这首歌的不认 \(bad)")
        }
        func alone(_ frame: F, _ current: N.Current?, _ memory: N.Memory = N.Memory()) -> [String?] {
            var memory = memory
            let out = N.normalized(frame, memory: &memory, current: { current })
            return [out.title, out.artist]
        }
        func sung(_ frame: F) -> F { var f = frame; f.title = "随便一句"; return f }
        let love = N.Current(title: "我爱你", artists: ["王菲"])
        expectEqual([alone(purpleRain, state), alone(sung(purpleRain), state)],
                    [["Purple Rain", "Prince/The Revolution"], ["Purple Rain", "Prince/The Revolution"]],
                    "iPad 网易云 冷启动: 第一帧是制作名单行或随便一句歌词,都拆出真名")
        expectEqual([alone(loveYou, love), alone(sung(loveYou), love)],
                    [["我爱你 (I Love You)", "王菲"], ["我爱你 (I Love You)", "王菲"]], "iPad 网易云 冷启动: 歌名带别名的照系统那份报")
        expectEqual(alone(F(title: "一句", artist: "甲/乙/丙", album: "丁", duration: 200, elapsed: 0), N.Current(title: "乙/丙", artists: ["甲"])),
                    ["乙/丙", "甲"], "iPad 网易云 冷启动: 歌名里带「/」也不拆错")

        // 记着的是上次退出前那首、它报过歌词:不当成那一首的撕裂帧。
        var before = N.Memory()
        _ = N.normalized(F(title: "同桌的你", artist: "胡夏", album: "同桌的你", duration: 270, elapsed: 0), memory: &before)
        _ = N.normalized(F(title: "明天你是否会想起", artist: "胡夏/同桌的你", album: "同桌的你", duration: 270, elapsed: 30), memory: &before)
        expectEqual(before.lyricTitle, "明天你是否会想起", "iPad 网易云 冷启动: 前提,上一首报过歌词")
        expectEqual([alone(purpleRain, state, before), alone(sung(purpleRain), state, before)],
                    Array(repeating: ["Purple Rain", "Prince/The Revolution"], count: 2),
                    "iPad 网易云 冷启动: 记着上次那首时也报新歌")
        expectEqual(alone(purpleRain, nil, before), ["同桌的你", "胡夏"],
                    "iPad 网易云 冷启动: 没有旁证时跟换歌的撕裂帧分不开,照旧先按上一首报")

        // 拆出来的真名记下:后面的歌词帧、真名帧都照它,只有歌名歌手的封面载荷也一样。
        var memory = N.Memory()
        _ = N.normalized(sung(purpleRain), memory: &memory, current: { state })
        let next = N.normalized(F(title: "I never meant to cause you any pain.", artist: "Prince/The Revolution/Purple Rain",
                                  album: "Purple Rain", duration: 521, elapsed: 27.67), memory: &memory)
        expectEqual([next.title, next.artist], ["Purple Rain", "Prince/The Revolution"], "iPad 网易云 冷启动: 下一句照记下的真名还原")
        let paused = F(title: "Purple Rain", artist: "Prince/The Revolution", album: "Purple Rain", duration: 521, elapsed: 0)
        expectEqual(N.normalized(paused, memory: &memory, current: { state }), paused, "iPad 网易云 冷启动: 真名帧原样")
        let cover = N.names(title: "随便一句", artist: "Prince/The Revolution/Purple Rain", memory: N.Memory(), current: { state })
        expectEqual([cover.title, cover.artist], ["Purple Rain", "Prince/The Revolution"], "iPad 网易云 冷启动: 先到的封面也按真名")

        // 那份文件不在、还是上一首的:制作名单行按最后一个「/」拆,别的歌词单看一帧认不出。
        expectEqual([alone(loveYou, nil), alone(loveYou, state)],
                    [["我爱你 (I Love You)", "王菲"], ["我爱你 (I Love You)", "王菲"]], "iPad 网易云 冷启动: 没有旁证时制作名单行也拆")
        expectEqual([alone(sung(loveYou), nil), alone(sung(loveYou), state)],
                    [["随便一句", "王菲/我爱你 (I Love You)"], ["随便一句", "王菲/我爱你 (I Love You)"]],
                    "iPad 网易云 冷启动: 没有旁证的歌词原样,等下一句")

        // 多位歌手的真名帧、歌名像署名词的不误拆。
        let trio = F(title: "Flower In A Hurricane", artist: "Justice/Tame Impala/SZA", album: "VI", duration: 224, elapsed: 0)
        expectEqual(alone(trio, N.Current(title: "Flower In A Hurricane", artists: ["Justice", "Tame Impala", "SZA"])),
                    [trio.title, trio.artist], "iPad 网易云 冷启动: 多位歌手的真名帧不拆")
        let trioNow = N.Current(title: "Flower In A Hurricane", artists: ["Justice", "Tame Impala", "SZA"])
        expectEqual([alone(trio, trioNow, before), alone(trio, state, before)],
                    [[trio.title, trio.artist], ["同桌的你", "胡夏"]],
                    "iPad 网易云 冷启动: 多位歌手的真名帧对得上此刻这首就不当上次那首的撕裂帧,对不上照旧按住")
        expectEqual(alone(F(title: "Lyrics To Go", artist: "甲/乙", album: "丙", duration: 200, elapsed: 0), nil), ["Lyrics To Go", "甲/乙"],
                    "iPad 网易云 冷启动: 署名词开头但不带冒号的歌名不拆")
        expectEqual(alone(F(title: "Purple Rain", artist: "Prince/Purple Rain", album: "丙", duration: 200, elapsed: 0),
                          N.Current(title: "Purple Rain", artists: ["Prince"])), ["Purple Rain", "Prince"],
                    "iPad 网易云 冷启动: 第一帧正唱到跟歌名一样的那句,照样拆出真名")
        expectEqual(alone(F(title: "一句", artist: "Prince/Purple Rainbow", album: "丙", duration: 200, elapsed: 0),
                          N.Current(title: "Purple Rain", artists: ["Prince"])), ["一句", "Prince/Purple Rainbow"],
                    "iPad 网易云 冷启动: 歌名只对上开头的不算")
        var reads = 0
        var idle = N.Memory()
        _ = N.normalized(F(title: "同桌的你", artist: "胡夏", album: "同桌的你", duration: 270, elapsed: 0), memory: &idle,
                         current: { reads += 1; return nil })
        _ = N.normalized(F(title: "一句", artist: "胡夏/同桌的你", album: "同桌的你", duration: 270, elapsed: 9), memory: &idle,
                         current: { reads += 1; return nil })
        expectEqual(reads, 0, "iPad 网易云 冷启动: 认得出的帧、没有「/」的帧不去读那份文件")
    }

    // ---- 锁屏歌词关着:多位歌手的「/」不拆 ----
    do {
        var memory = N.Memory()
        let a = F(title: "Flower In A Hurricane", artist: "Justice/Tame Impala/SZA", album: "VI", duration: 200, elapsed: 0)
        let b = F(title: "Flower In A Hurricane", artist: "Justice/Tame Impala/SZA", album: "VI", duration: 200, elapsed: 30)
        expectEqual([N.normalized(a, memory: &memory), N.normalized(b, memory: &memory)], [a, b], "iPad 网易云: 歌名不变就不当歌词模式")
    }

    // ---- 🅴 去掉 ----
    do {
        expectEqual(N.stripExplicitMark("im so blue for you 🅴"), "im so blue for you", "iPad 网易云: 末尾的 🅴 连空格去掉")
        expectEqual(N.stripExplicitMark("So Good🅴"), "So Good", "iPad 网易云: 没空格也去掉")
        expectEqual(N.stripExplicitMark("🅴 Intro"), "🅴 Intro", "iPad 网易云: 不在末尾的不动")
        var memory = N.Memory()
        let plain = N.normalized(F(title: "im so blue for you 🅴", artist: "zombiwebz", album: "im so blue for you", duration: 133,
                                   elapsed: 0), memory: &memory)
        expectEqual(plain.title, "im so blue for you", "iPad 网易云: 真名那一帧去掉 🅴")
        let lyric = N.normalized(F(title: "some line", artist: "zombiwebz/im so blue for you 🅴", album: "im so blue for you",
                                   duration: 133, elapsed: 3), memory: &memory)
        expectEqual([lyric.title, lyric.artist], ["im so blue for you", "zombiwebz"], "iPad 网易云: 歌词帧里「歌手/歌名」带 🅴 也认得")
    }

    // ---- 只读还原(封面载荷没有专辑、时长,不改状态) ----
    do {
        var memory = N.Memory()
        _ = N.normalized(F(title: "Billie Jean", artist: "Michael Jackson", album: "Thriller", duration: 293, elapsed: 0), memory: &memory)
        let before = memory
        let names = N.names(title: "编曲: Michael Jackson", artist: "Michael Jackson/Billie Jean", memory: memory)
        expectEqual([names.title, names.artist], ["Billie Jean", "Michael Jackson"], "iPad 网易云: 封面载荷按记住的真名还原")
        expectEqual(memory, before, "iPad 网易云: 只读还原不改状态")
        expectEqual(N.names(title: "X", artist: "Y", bundleID: mac).title, "X", "iPad 网易云: 别家的封面载荷原样")
    }

    // ---- 整份载荷 / 事件流的合并状态 ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        let plain: [String: Any] = ["bundleIdentifier": N.bundleID, "title": "Billie Jean", "artist": "Michael Jackson",
                                    "album": "Thriller", "duration": 293.0, "elapsedTime": 0.0]
        _ = N.normalizedFields(plain)
        let lyric: [String: Any] = ["bundleIdentifier": N.bundleID, "title": "编曲: Michael Jackson",
                                    "artist": "Michael Jackson/Billie Jean", "album": "Thriller", "duration": 293.0, "elapsedTime": 1.0]
        let out = N.normalizedFields(lyric)
        expectEqual([out["title"] as? String, out["artist"] as? String], ["Billie Jean", "Michael Jackson"], "iPad 网易云: 事件流合并状态还原")
        let macLyric = F(title: "编曲: Michael Jackson", artist: "Michael Jackson/Billie Jean", album: "Thriller", duration: 293, elapsed: 2)
        expectEqual(N.normalized(macLyric, bundleID: mac), macLyric, "iPad 网易云: 别家报的帧原样(记着的真名不套到别家头上)")
        let other: [String: Any] = ["bundleIdentifier": mac, "title": "编曲: Michael Jackson", "artist": "Michael Jackson/Billie Jean"]
        expectEqual(N.normalizedFields(other)["title"] as? String, "编曲: Michael Jackson", "iPad 网易云: Mac 版的原样")
        let payload = try? JSONSerialization.data(withJSONObject: [
            "bundleIdentifier": N.bundleID, "title": "第二句", "artist": "Michael Jackson/Billie Jean", "album": "Thriller",
            "durationMicros": 293_000_000, "elapsedTimeMicros": 5_000_000,
        ])
        let rewritten = payload.map(N.normalizedPayload).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual([rewritten?["title"] as? String, rewritten?["artist"] as? String], ["Billie Jean", "Michael Jackson"],
                    "iPad 网易云: 单问那一份的整份载荷改写")
        expectEqual((rewritten?["durationMicros"] as? NSNumber)?.int64Value, 293_000_000, "iPad 网易云: 微秒的时长键原样保留")
        let garbage = Data("null".utf8)
        expectEqual(N.normalizedPayload(garbage), garbage, "iPad 网易云: 解不开的载荷原样交回")
    }

    // ---- 开播那一行(只翻速率的差量、自动连播的整帧)晚:认出那一行、记下时间戳和是哪一种,进度 0 的那个锚点补提前量,头几秒的重报按它推 ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        let ts = "@1793154659900000", pausedTs = "@1793154658602000"
        let merged: [String: Any] = ["bundleIdentifier": N.bundleID, "title": "致你", "artist": "yihuik苡慧", "album": "致你",
                                     "duration": 200.0, "elapsedTime": 0.0, "timestamp": ts]
        let bare: [String: Any] = ["playbackRate": 1, "timestamp": ts]
        expectEqual(N.isBareStart(payload: bare, merged: merged), true, "iPad 网易云 开播: 只翻速率、进度 0 的差量认出来")
        var resumed = merged; resumed["elapsedTime"] = 9.04
        expectEqual(N.isBareStart(payload: bare, merged: resumed), false, "iPad 网易云 开播: 恢复播放(进度不是 0)不算")
        expectEqual(N.isBareStart(payload: ["playbackRate": 1, "timestamp": ts, "elapsedTime": 0.0], merged: merged), true,
                    "iPad 网易云 开播: 自动连播整帧带进度 0 报的也算")
        expectEqual(N.isBareStart(payload: ["playbackRate": 1, "timestamp": ts, "elapsedTime": 3.0], merged: resumed), false,
                    "iPad 网易云 开播: 整帧带的进度不是 0 不算")
        expectEqual(N.isBareStart(payload: ["playbackRate": 0, "timestamp": ts], merged: merged), false, "iPad 网易云 开播: 速率 0 不算")
        expectEqual(N.isBareStart(payload: ["playbackRate": 1], merged: merged), false, "iPad 网易云 开播: 没有时间戳不算")
        var macMerged = merged; macMerged["bundleIdentifier"] = mac
        expectEqual(N.isBareStart(payload: bare, merged: macMerged), false, "iPad 网易云 开播: Mac 版不算")

        var memory = N.Memory(bareStartTimestamp: ts)
        let start = F(title: "致你", artist: "yihuik苡慧", album: "致你", duration: 200, elapsed: 0, timestamp: ts)
        expectEqual(N.normalized(start, memory: &memory).elapsed, N.bareStartLead, "iPad 网易云 开播: 记下的那个锚点补提前量")
        expectEqual(N.normalized(start, memory: &memory).elapsed, N.bareStartLead, "iPad 网易云 开播: 再整理一次结果不变")
        var paused = start; paused.timestamp = pausedTs
        expectEqual(N.normalized(paused, memory: &memory).elapsed, 0, "iPad 网易云 开播: 别的时间戳(暂停那一帧)不补")
        var later = start; later.elapsed = 3.62
        expectEqual(N.normalized(later, memory: &memory).elapsed, 3.62, "iPad 网易云 开播: 同一时间戳进度不是 0 不补")
        expectEqual(N.bareStartLead > 0.4 && N.bareStartLead < 0.5, true, "iPad 网易云 开播: 提前量在实测 0.41~0.48 之间")
        expectEqual(N.fullStartLead > 0.2 && N.fullStartLead < 0.4, true, "iPad 网易云 开播: 整帧的提前量在实测中位 0.3 上下")

        // 开播后头几秒的重报(实测报小 0.1~0.5 秒)按开播锚点推过来的报。
        var early = F(title: "致你", artist: "yihuik苡慧", album: "致你", duration: 200, elapsed: 1.53, timestamp: "@1793154661900000")
        let carried = N.normalized(early, memory: &memory).elapsed ?? -1
        expectEqual(abs(carried - (2 + N.bareStartLead)) < 0.000_1, true, "iPad 网易云 开播: 头几秒的重报按开播锚点推过来")
        expectEqual(N.normalized(early, memory: &memory).elapsed, carried, "iPad 网易云 开播: 头几秒的重报再整理一次结果不变")
        early.elapsed = 3.5
        expectEqual(N.normalized(early, memory: &memory).elapsed, 3.5, "iPad 网易云 开播: 跟开播锚点差出 1 秒的(拖动过)照原样")
        var steady = early; steady.elapsed = 4.3; steady.timestamp = "@1793154664100000"
        expectEqual(N.normalized(steady, memory: &memory).elapsed, 4.3, "iPad 网易云 开播: 进度过了 4 秒的重报照原样")
        var fullMemory = N.Memory(bareStartTimestamp: ts, fullStart: true)
        expectEqual(N.normalized(start, memory: &fullMemory).elapsed, N.fullStartLead, "iPad 网易云 开播: 整帧开播补整帧的提前量")
        early.elapsed = 1.53
        let fullCarried = N.normalized(early, memory: &fullMemory).elapsed ?? -1
        expectEqual(abs(fullCarried - (2 + N.fullStartLead)) < 0.000_1, true, "iPad 网易云 开播: 整帧开播之后的重报按整帧的提前量推")
        var noStart = N.Memory()
        expectEqual(N.normalized(early, memory: &noStart).elapsed, 1.53, "iPad 网易云 开播: 没记到开播那一行时照原样")

        // 事件流:暂停帧 → 只翻速率的差量;这一行的锚点身份带提前量,跟轮询整理出来的同一份。
        let fullLine = Data(("{\"type\":\"data\",\"diff\":false,\"payload\":{\"bundleIdentifier\":\"\(N.bundleID)\","
            + "\"title\":\"致你\",\"artist\":\"yihuik苡慧\",\"album\":\"致你\",\"playing\":false,\"playbackRate\":0,"
            + "\"elapsedTimeMicros\":0,\"timestampEpochMicros\":1793154658602000,\"durationMicros\":200000000}}").utf8)
        let arrival = Date(timeIntervalSince1970: 1793154659.95)
        let d1 = MediaControlStreamWatcher.digest(line: fullLine, merged: [:], arrivedAt: arrival)
        expectEqual(d1.anchorKey, MediaControlClient.anchorKey(artist: "yihuik苡慧", title: "致你", elapsedTime: 0, timestamp: pausedTs),
                    "iPad 网易云 开播: 暂停帧照原样")
        let bareLine = Data(("{\"type\":\"data\",\"diff\":true,\"payload\":{\"playbackRate\":1,"
            + "\"timestampEpochMicros\":1793154659900000,\"contentItemIdentifier\":\"x\"}}").utf8)
        let d2 = MediaControlStreamWatcher.digest(line: bareLine, merged: d1.merged, arrivedAt: arrival)
        expectEqual(d2.anchorKey, MediaControlClient.anchorKey(artist: "yihuik苡慧", title: "致你", elapsedTime: N.bareStartLead, timestamp: ts),
                    "iPad 网易云 开播: 差量那一行的锚点身份带提前量")
        expectEqual((d2.merged["elapsedTime"] as? NSNumber)?.doubleValue, 0, "iPad 网易云 开播: 合并状态里留原样")
        let fields = N.normalizedFields(d2.merged)
        expectEqual((fields["elapsedTime"] as? NSNumber)?.doubleValue, N.bareStartLead, "iPad 网易云 开播: 事件流合并状态补提前量")

        let payload = try? JSONSerialization.data(withJSONObject: [
            "bundleIdentifier": N.bundleID, "title": "致你", "artist": "yihuik苡慧", "album": "致你", "durationMicros": 200_000_000,
            "elapsedTimeMicros": 0, "elapsedTimeNowMicros": 120_000, "timestampEpochMicros": 1_793_154_659_900_000, "playbackRate": 1,
        ])
        let rewritten = payload.map(N.normalizedPayload).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual((rewritten?["elapsedTimeMicros"] as? NSNumber)?.int64Value, 450_000, "iPad 网易云 开播: 单问载荷的进度补提前量")
        expectEqual((rewritten?["elapsedTimeNowMicros"] as? NSNumber)?.int64Value, 570_000, "iPad 网易云 开播: 外推的进度一起挪")

        // 单问会话 helper 的原样输出:时间戳是 epoch 秒数(跟事件流截成的整微秒差 1 微秒),锚点在 anchorElapsedTime,
        // elapsedTime 是外推到此刻的。
        func helperLine(anchor: Double, live: Double, timestamp: String, bundle: String = N.bundleID) -> Data {
            Data(("{\"bundleIdentifier\":\"\(bundle)\",\"title\":\"致你\",\"artist\":\"yihuik苡慧\",\"album\":\"致你\","
                + "\"duration\":200,\"playbackRate\":1,\"playing\":true,\"isMusicApp\":true,\"processIdentifier\":4242,"
                + "\"anchorElapsedTime\":\(anchor),\"elapsedTime\":\(live),\"timestamp\":\(timestamp)}").utf8)
        }
        let probed = NowPlayingClientsProbe.decodeSnapshot(helperLine(anchor: 0, live: 0.12, timestamp: "1793154659.900001"))
        expectEqual(abs((probed?.snapshot.anchorElapsedTime ?? -1) - N.bareStartLead) < 0.000_1, true,
                    "iPad 网易云 开播: 单问会话的锚点补提前量")
        expectEqual(abs((probed?.snapshot.elapsedTime ?? -1) - (0.12 + N.bareStartLead)) < 0.000_1, true,
                    "iPad 网易云 开播: 单问会话外推的进度一起挪")
        let reReport = NowPlayingClientsProbe.decodeSnapshot(helperLine(anchor: 1.53, live: 1.6, timestamp: "1793154661.9"))
        expectEqual(abs((reReport?.snapshot.anchorElapsedTime ?? -1) - (2 + N.bareStartLead)) < 0.000_1, true,
                    "iPad 网易云 开播: 单问会话头几秒的重报按开播锚点推过来")
        expectEqual(abs((reReport?.snapshot.elapsedTime ?? -1) - (1.6 + 2 + N.bareStartLead - 1.53)) < 0.000_1, true,
                    "iPad 网易云 开播: 单问会话头几秒的重报外推的进度一起挪")
        let macProbed = NowPlayingClientsProbe.decodeSnapshot(helperLine(anchor: 0, live: 0.12, timestamp: "1793154659.900001",
                                                                         bundle: mac))
        expectEqual([macProbed?.snapshot.anchorElapsedTime, macProbed?.snapshot.elapsedTime], [0, 0.12],
                    "iPad 网易云 开播: Mac 版的单问会话原样")
        expectEqual([N.isStartStamp("@1793154659900001", start: ts), N.isStartStamp("@1793154659902000", start: ts),
                     N.isStartStamp(nil, start: ts)], [true, false, false],
                    "iPad 网易云 开播: 差 1 微秒算开播那一行,差 2 毫秒不算")

        var macFields = d2.merged; macFields["bundleIdentifier"] = mac
        expectEqual((N.normalizedFields(macFields)["elapsedTime"] as? NSNumber)?.doubleValue, 0, "iPad 网易云 开播: Mac 版的原样")

        // 事件流:自动连播整帧开播 → 2 秒后报小了的重报;两行的锚点身份都按整帧的提前量。
        let autoLine = Data(("{\"type\":\"data\",\"diff\":false,\"payload\":{\"bundleIdentifier\":\"\(N.bundleID)\","
            + "\"title\":\"晚安\",\"artist\":\"颜人中\",\"album\":\"晚安\",\"playing\":true,\"playbackRate\":1,"
            + "\"elapsedTimeMicros\":0,\"timestampEpochMicros\":1793175185011000,\"durationMicros\":289000000}}").utf8)
        let d3 = MediaControlStreamWatcher.digest(line: autoLine, merged: [:], arrivedAt: arrival)
        expectEqual(d3.anchorKey, MediaControlClient.anchorKey(artist: "颜人中", title: "晚安", elapsedTime: N.fullStartLead,
                                                              timestamp: "@1793175185011000"),
                    "iPad 网易云 开播: 自动连播那一行的锚点身份带整帧的提前量")
        let lyricLine = Data(("{\"type\":\"data\",\"diff\":false,\"payload\":{\"bundleIdentifier\":\"\(N.bundleID)\","
            + "\"title\":\"编曲: 关天天\",\"artist\":\"颜人中/晚安\",\"album\":\"晚安\",\"playing\":true,\"playbackRate\":1,"
            + "\"elapsedTimeMicros\":2177709,\"timestampEpochMicros\":1793175187443000,\"durationMicros\":289000000}}").utf8)
        let d4 = MediaControlStreamWatcher.digest(line: lyricLine, merged: d3.merged, arrivedAt: arrival)
        let carriedFields = N.normalizedFields(d4.merged)
        expectEqual(carriedFields["title"] as? String, "晚安", "iPad 网易云 开播: 头一句重报认回真名")
        let carriedElapsed = (carriedFields["elapsedTime"] as? NSNumber)?.doubleValue ?? -1
        expectEqual(abs(carriedElapsed - (2.432 + N.fullStartLead)) < 0.000_1, true, "iPad 网易云 开播: 头一句重报按开播锚点推过来")
    }


    // ---- 事件流手动换歌(撕裂帧 → 真名帧 → 只翻速率 → 歌词帧,录到的真实序列):真名帧那一行报换歌 ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        func full(_ title: String, _ artist: String, _ album: String, _ duration: Int, _ elapsed: Int, _ ts: Int, _ rate: Int) -> Data {
            Data(("{\"type\":\"data\",\"diff\":false,\"payload\":{\"bundleIdentifier\":\"\(N.bundleID)\",\"title\":\"\(title)\","
                + "\"artist\":\"\(artist)\",\"album\":\"\(album)\",\"playing\":\(rate == 1),\"playbackRate\":\(rate),"
                + "\"elapsedTimeMicros\":\(elapsed),\"timestampEpochMicros\":\(ts),\"durationMicros\":\(duration)}}").utf8)
        }
        let lines = [
            full("阴天快乐", "陈奕迅", "Rice & Shine", 260_000_000, 30_000_000, 1_793_178_100_000_000, 1),
            full("那个酒窝", "陈奕迅/阴天快乐", "Rice & Shine", 260_000_000, 79_000_000, 1_793_178_179_000_000, 1),
            full("那个酒窝", "胡夏/同桌的你", "同桌的你", 270_000_000, 0, 1_793_178_200_000_000, 0),
            full("同桌的你", "胡夏", "同桌的你", 270_000_000, 0, 1_793_178_200_500_000, 0),
            Data("{\"type\":\"data\",\"diff\":true,\"payload\":{\"playbackRate\":1,\"timestampEpochMicros\":1793178201000000}}".utf8),
            full("作词: 高晓松", "胡夏/同桌的你", "同桌的你", 270_000_000, 1_000_000, 1_793_178_202_000_000, 1),
        ]
        var merged: [String: Any] = [:]
        var changes: [String?] = []
        for line in lines {
            let d = MediaControlStreamWatcher.digest(line: line, merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_793_178_300))
            merged = d.merged
            changes.append(d.trackChangeKey)
        }
        expectEqual(changes, ["陈奕迅|阴天快乐", nil, nil, "胡夏|同桌的你", nil, nil],
                    "iPad 网易云 事件流: 手动换歌在真名帧那一行报换歌,撕裂帧那一行不报")
    }

    // ---- 换歌第一帧的歌手、专辑、歌词都还是上一首的,只有时长已是新歌的(录到的真实序列) ----
    do {
        func hold(_ from: F, _ to: F) -> Bool {
            func fields(_ f: F) -> TornTrackHold.Fields {
                .init(title: f.title ?? "", artist: f.artist ?? "", album: f.album ?? "", bundle: mac, duration: f.duration ?? 0, isRadio: false)
            }
            return TornTrackHold.isTorn(current: fields(from), next: fields(to))
        }
        var memory = N.Memory()
        let first = F(title: "宽容", artist: "崔健", album: "红旗下的蛋", duration: 487, elapsed: 0)
        _ = N.normalized(first, memory: &memory)
        let tornRaw = F(title: "制作人: 崔健", artist: "崔健/宽容", album: "红旗下的蛋", duration: 423, elapsed: 0)
        let torn = N.normalized(tornRaw, memory: &memory)
        expectEqual(torn, first, "iPad 网易云 只换了时长: 第一帧整帧按上一首报")
        expectEqual(N.normalized(tornRaw, memory: &memory), first, "iPad 网易云 只换了时长: 再整理一次结果不变")
        let second = F(title: "大石碎胸口", artist: "万能青年旅店", album: "万能青年旅店 同名专辑", duration: 423, elapsed: 0)
        let shown = N.normalized(second, memory: &memory)
        expectEqual(shown, second, "iPad 网易云 只换了时长: 紧跟着的真名帧原样")
        expectEqual(hold(torn, shown), false, "iPad 网易云 只换了时长: 真名帧不会被当成时长没跟上按住")
        let tornAgain = N.normalized(F(title: "制作人: 万能青年旅店", artist: "万能青年旅店/大石碎胸口", album: "万能青年旅店 同名专辑",
                                       duration: 281, elapsed: 0), memory: &memory)
        expectEqual(tornAgain, second, "iPad 网易云 只换了时长: 再换一首,第一帧还是按上一首报")
        let many = F(title: "我想part2", artist: "法老/杨秋儒", album: "生于未来", duration: 281, elapsed: 0)
        let shownMany = N.normalized(many, memory: &memory)
        expectEqual(shownMany, many, "iPad 网易云 只换了时长: 多位歌手的真名帧不当撕裂帧")
        expectEqual(N.normalized(many, memory: &memory), many, "iPad 网易云 只换了时长: 多位歌手的真名帧再整理一次结果不变")
        expectEqual(hold(tornAgain, shownMany), false, "iPad 网易云 只换了时长: 多位歌手的真名帧不会被按住")

        var playing = N.Memory()
        _ = N.normalized(first, memory: &playing)
        let midSong = N.normalized(F(title: "制作人: 崔健", artist: "崔健/宽容", album: "红旗下的蛋", duration: 423, elapsed: 30),
                                   memory: &playing)
        expectEqual([midSong.title, "\(midSong.duration ?? 0)"], ["宽容", "423.0"], "iPad 网易云 只换了时长: 放到中间的歌词帧时长照它报的")
        let other = N.normalized(F(title: "我想part2", artist: "法老/杨秋儒", album: "生于未来", duration: 281, elapsed: 0), memory: &playing)
        expectEqual(other.title, "宽容", "iPad 网易云 只换了时长: 上一帧不是换歌第一帧的,多位歌手照旧先按上一首报")

        // 时长跟换歌第一帧对不上的,不当它后面的真名帧。
        var mismatched = N.Memory()
        _ = N.normalized(first, memory: &mismatched)
        _ = N.normalized(tornRaw, memory: &mismatched)
        expectEqual(N.normalized(many, memory: &mismatched).title, "宽容", "iPad 网易云 只换了时长: 时长跟第一帧对不上的照旧先按上一首报")
    }

    // ---- 同一种换歌走事件流:只在真名帧那一行报换歌,专辑跟着歌名走(另一种第一帧的专辑已是新歌的) ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        func full(_ title: String, _ artist: String, _ album: String, _ duration: Int, _ ts: Int) -> Data {
            Data(("{\"type\":\"data\",\"diff\":false,\"payload\":{\"bundleIdentifier\":\"\(N.bundleID)\",\"title\":\"\(title)\","
                + "\"artist\":\"\(artist)\",\"album\":\"\(album)\",\"playing\":false,\"playbackRate\":0,"
                + "\"elapsedTimeMicros\":0,\"timestampEpochMicros\":\(ts),\"durationMicros\":\(duration)}}").utf8)
        }
        let started = Data("{\"type\":\"data\",\"diff\":true,\"payload\":{\"playbackRate\":1,\"playing\":true}}".utf8)
        let lines = [
            full("宽容", "崔健", "红旗下的蛋", 487_000_000, 1_798_112_386_000_000), started,
            full("制作人: 崔健", "崔健/宽容", "红旗下的蛋", 423_000_000, 1_798_112_407_000_000),
            full("大石碎胸口", "万能青年旅店", "万能青年旅店 同名专辑", 423_000_000, 1_798_112_407_500_000), started,
            full("制作人: 万能青年旅店", "万能青年旅店/大石碎胸口", "万能青年旅店 同名专辑", 281_000_000, 1_798_112_419_000_000),
            full("我想part2", "法老/杨秋儒", "生于未来", 281_000_000, 1_798_112_419_700_000), started,
        ]
        var merged: [String: Any] = [:]
        var changes: [String?] = []
        for line in lines {
            let d = MediaControlStreamWatcher.digest(line: line, merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_798_112_500))
            merged = d.merged
            changes.append(d.trackChangeKey)
        }
        expectEqual(changes, ["崔健|宽容", nil, nil, "万能青年旅店|大石碎胸口", nil, nil, "法老/杨秋儒|我想part2", nil],
                    "iPad 网易云 事件流 只换了时长: 只在真名帧那一行报换歌")

        N.resetForTesting()
        let base: [String: Any] = ["bundleIdentifier": N.bundleID, "duration": 328.0, "elapsedTime": 0.0]
        func fields(_ title: String, _ artist: String, _ album: String, _ duration: Double) -> [String: Any] {
            base.merging(["title": title, "artist": artist, "album": album, "duration": duration]) { $1 }
        }
        _ = N.normalizedFields(fields("成都", "赵雷", "成都", 328))
        _ = N.normalizedFields(fields("作词: 赵雷", "赵雷/成都", "成都", 328))
        let torn = fields("作词: 赵雷", "方大同/Billie Jean(Live)", "Timeless演唱会", 292)
        expectEqual(N.normalizedFields(torn)["album"] as? String, "成都", "iPad 网易云 事件流: 按上一首报时专辑也是上一首的")
        let payload = (try? JSONSerialization.data(withJSONObject: torn)).map(N.normalizedPayload)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expectEqual([payload?["title"] as? String, payload?["album"] as? String], ["成都", "成都"],
                    "iPad 网易云 单问: 按上一首报时专辑也是上一首的")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func sourceText(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let client = sourceText("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual(sourceHas(sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift"),
                              "NetEaseIPadNowPlaying.noteReported(timestamp: next[\"timestamp\"] as? String)"), true,
                    "iPad 网易云 漏了开播接线: 事件流每一行都记时间戳")
        expectEqual(sourceHas(client, "NetEaseIPadNowPlaying.notePolledStart(elapsed: times.elapsedTime, timestamp: times.timestamp, now: Date())"), true,
                    "iPad 网易云 漏了开播接线: 轮询解码时补记")
        expectEqual([sourceHas(client, "let names = NetEaseIPadNowPlaying.normalized("),
                     sourceHas(client, ".init(title: names.title, artist: names.artist, album: names.album), bundleID: bundleIdentifier)")],
                    [true, true], "iPad 网易云 接线: 轮询那一路解码时整理,专辑也用整理过的")
        expectEqual(sourceHas(client, "var (keyTitle, keyArtist) = NetEaseIPadNowPlaying.names(title: raw.title, artist: raw.artist, bundleID: raw.bundleIdentifier)"),
                    true, "iPad 网易云 接线: 取封面那一路的曲目标识按真名算")
        let watcher = sourceText("LyrimuseCore/Local/MediaControlStreamWatcher.swift")
        expectEqual([sourceHas(watcher, "NetEaseIPadNowPlaying.normalizedFields(next))"),
                     sourceHas(watcher, "let changed = changedTrackKey(before: before, after: identity)"),
                     sourceHas(watcher, "artist: identity[\"artist\"] as? String, title: identity[\"title\"] as? String,"),
                     sourceHas(watcher, "\"bundleIdentifier\", \"duration\", \"album\"] where payload.keys.contains(key) {")],
                    [true, true, true, true], "iPad 网易云 接线: 事件流判换歌、算锚点身份用整理过的,合并状态存专辑")
        expectEqual([sourceHas(client, "elapsed: times.elapsedTime, timestamp: times.timestamp),"),
                     sourceHas(client, "playing: playing, elapsed: names.elapsed, timestamp: reportedTimestamp, rate: kugou.rate)"),
                     sourceHas(client, "plexamp.elapsed == names.elapsed && mygo.timestamp == plexamp.timestamp")
                        && sourceHas(client, "? times.elapsedTimeNow.map { $0 + lead - kuwoLead * (plexamp.rate ?? 1) } : nil,"),
                     sourceHas(watcher, "NetEaseIPadNowPlaying.noteBareStart(timestamp: timestamp, full: payload[\"elapsedTime\"] != nil)"),
                     sourceHas(watcher, "let elapsed = (identity[\"elapsedTime\"] as? NSNumber)?.doubleValue")],
                    [true, true, true, true, true], "iPad 网易云 接线: 开播提前量轮询、事件流两路都用整理过的进度")
        let probe = sourceText("LyrimuseCore/Local/NowPlayingClientsProbe.swift")
        expectEqual([sourceHas(probe, "NetEaseIPadNowPlaying.normalizedPayload(raw))"),
                     sourceHas(probe, "NetEaseIPadNowPlaying.names(title: decoded.title, artist: decoded.artist, bundleID: foundID)")],
                    [true, true], "iPad 网易云 接线: 单问会话、单问封面都整理")
        expectEqual([sourceHas(sourceText("LyrimuseCore/Local/PlayerProcess.swift"),
                               "let ids = PlayerBundleAliases.all(for: bundleID, includingOtherClients: false)"),
                     sourceHas(sourceText("lyrimuse/Settings/AccessibilityPermission.swift"),
                               "PlayerBundleAliases.isInstalled(player, includingOtherClients: false)"),
                     sourceHas(sourceText("lyrimuse/Settings/FullDiskAccessPermission.swift"),
                               "PlayerBundleAliases.isInstalledForContainerReads(player)")],
                    [true, true, true], "iPad 网易云 接线: 找进程、辅助功能和完全磁盘访问那两行不算它")
        expectEqual([sourceHas(client, "noteReportingClient(reportedBundleID, forBundleID: bundleID)"),
                     sourceHas(probe, "MediaControlClient.noteReportingClient(id, forBundleID: main)"),
                     sourceHas(sourceText("LyrimuseCore/Local/LocalPlaybackSource.swift"),
                               "client: MediaControlClient.reportingClient(forBundleID: lastSnapshot?.bundleIdentifier))")],
                    [true, true, true], "iPad 网易云 接线: 轮询、单问都记下是谁报的,伺服按它决定对不对齐")
    }

    // ---- 事件流漏了开播那一行:轮询读到没报过的 0 秒锚点,按差量那一档补 ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        let stamp = "@1798126633529879"
        let anchored = MediaControlClient.parseTimestamp(stamp)!
        func missed(_ elapsed: Double?, _ timestamp: String?, start: String? = nil, reported: String? = nil, after: TimeInterval = 1) -> Bool {
            N.isMissedStart(elapsed: elapsed, timestamp: timestamp, start: start, reported: reported, now: anchored.addingTimeInterval(after))
        }
        expectEqual([missed(0, stamp), missed(0, stamp, start: stamp), missed(0, stamp, reported: stamp), missed(0, stamp, after: 0.2), missed(0.5, stamp), missed(nil, stamp), missed(0, nil)],
                    [true, false, false, false, false, false, false],
                    "iPad 网易云 漏了开播: 进度 0、没记过、事件流没报过、已过 0.3 秒才认")
        func poll() -> Double? {
            N.normalized(.init(title: "丢了", artist: "甲", album: "乙", duration: 200, elapsed: 0, timestamp: stamp), bundleID: N.bundleID).elapsed
        }
        expectEqual(poll(), 0, "iPad 网易云 漏了开播: 没补记之前照原样")
        N.noteReported(timestamp: stamp)
        N.notePolledStart(elapsed: 0, timestamp: stamp, now: anchored.addingTimeInterval(1))
        expectEqual(poll(), 0, "iPad 网易云 漏了开播: 事件流报过、没认成开播的(拖回开头)不补")
        N.noteReported(timestamp: "@1798126600000000")
        N.notePolledStart(elapsed: 0, timestamp: stamp, now: anchored.addingTimeInterval(1))
        expectEqual(poll(), N.bareStartLead, "iPad 网易云 漏了开播: 补记之后按差量那一档补")
        N.resetForTesting()
        N.noteBareStart(timestamp: "@1798126600000000", full: true)
        N.notePolledStart(elapsed: 0, timestamp: stamp, now: anchored.addingTimeInterval(1))
        expectEqual(poll(), N.bareStartLead, "iPad 网易云 漏了开播: 上一首是自动连播的,漏了的这一首照样按差量那一档补")
        N.resetForTesting()
        N.notePolledStart(elapsed: 0, timestamp: stamp, now: anchored.addingTimeInterval(1))
        N.noteBareStart(timestamp: stamp, full: true)
        N.notePolledStart(elapsed: 0, timestamp: stamp, now: anchored.addingTimeInterval(3))
        expectEqual(poll(), N.fullStartLead, "iPad 网易云 漏了开播: 事件流随后补到,以它认的为准")
    }

    // ---- 退出后重开、又从头放同一首:开播进度补成固定的提前量,跟上一次开播逐 ms 相等,不当陈旧重发(录到的真实时间戳) ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        let first = "@1798126633529879", again = "@1798126697726108", soon = "@1798126635529879"
        let track = MediaControlSnapshot.trackKey(artist: "法老/帕特龙", title: "桃克希克的爱part2")
        func at(_ timestamp: String) -> Date { MediaControlClient.parseTimestamp(timestamp)! }
        let kept = MediaControlClient.PlayingAnchor(track: track, elapsed: N.fullStartLead, timestamp: first, instant: at(first))
        func stale(_ timestamp: String, elapsed: Double = N.fullStartLead) -> Bool {
            MediaControlClient.isStaleAnchorRepublish(
                last: kept, track: track, elapsed: elapsed, timestamp: timestamp, duration: 190,
                bundleID: PlaybackPlayer.netease.bundleIdentifier, now: at(timestamp).addingTimeInterval(0.3),
                startFrame: N.isStartFrame(timestamp))
        }
        N.noteBareStart(timestamp: first, full: true)
        expectEqual([N.isStartFrame(first), N.isStartFrame(again), N.isStartFrame(nil)], [true, false, false],
                    "iPad 网易云 重开同一首: 只有最近一次开播那一行的时间戳算开播那一份")
        expectEqual(stale(again), true, "iPad 网易云 重开同一首: 不是开播那一份的,进度逐 ms 相等照旧当陈旧重发")
        N.noteBareStart(timestamp: again, full: true)
        expectEqual(stale(again), false, "iPad 网易云 重开同一首: 隔 64 秒又开播一次按新起点算")
        N.noteBareStart(timestamp: soon, full: true)
        expectEqual(stale(soon), true, "iPad 网易云 重开同一首: 开播 5 秒内的连发照旧认第一份")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let client = (try? String(contentsOfFile: root.appendingPathComponent("LyrimuseCore/Local/MediaControlClient.swift").path,
                                  encoding: .utf8)) ?? ""
        expectEqual(sourceHas(client, "|| NetEaseIPadNowPlaying.isStartFrame(timestamp),"), true,
                    "iPad 网易云 重开同一首接线: 判陈旧重发时问这一份是不是开播那一份")
    }

    // ---- 放着歌跳转:那一行的进度就是目标位置,晚约 0.47 秒;跳后头几秒的重报按它推(录到的真实行) ----
    do {
        N.resetForTesting()
        defer { N.resetForTesting() }
        var merged: [String: Any] = [:]
        /// 喂一行,给整理过的进度(毫秒)。
        func feed(_ payload: String, diff: Bool = true) -> Int? {
            let line = Data("{\"type\":\"data\",\"diff\":\(diff),\"payload\":{\(payload)}}".utf8)
            merged = MediaControlStreamWatcher.digest(line: line, merged: merged, arrivedAt: Date(timeIntervalSince1970: 1_798_541_154)).merged
            return ms(merged)
        }
        func ms(_ fields: [String: Any]) -> Int? {
            (N.normalizedFields(fields)["elapsedTime"] as? NSNumber).map { Int(($0.doubleValue * 1000).rounded()) }
        }
        func full(_ title: String, _ elapsed: Int, _ ts: Int, rate: Int = 1) -> Int? {
            feed("\"bundleIdentifier\":\"\(N.bundleID)\",\"title\":\"\(title)\",\"artist\":\"某幻君/感同身受\",\"album\":\"我们想和世界谈谈\","
                + "\"durationMicros\":174000000,\"elapsedTimeMicros\":\(elapsed),\"timestampEpochMicros\":\(ts),\"playbackRate\":\(rate),"
                + "\"playing\":\(rate == 1)", diff: false)
        }
        let at = 1_798_541_154_108_163
        func lyric() -> Int? { full("出品： bilibili音乐 X网易云音乐", 12_120_375, at - 590_820) }
        func jump(_ elapsed: Int = 168_000_000) -> Int? { feed("\"elapsedTimeMicros\":\(elapsed),\"timestampEpochMicros\":\(at)") }
        expectEqual([lyric(), jump(), ms(merged)], [12_120, 168_470, 168_470], "iPad 网易云 跳转: 差量那一行补 0.47 秒,再整理一次不重复补")
        expectEqual((merged["elapsedTime"] as? NSNumber)?.doubleValue, 168, "iPad 网易云 跳转: 合并状态里留原样")
        var polled = merged
        polled["timestamp"] = "@\(at + 1)"
        expectEqual(ms(polled), 168_470, "iPad 网易云 跳转: 单问那份(时刻差 1 微秒)一样补")
        expectEqual(full("下一句", 168_720_375, at + 925_330), 169_395, "iPad 网易云 跳转: 头几秒报小了的重报按跳转那一行推")
        expectEqual(full("对不上", 170_720_375, at + 1_000_000), 170_720, "iPad 网易云 跳转: 头几秒的重报跟推过来的差出 1 秒的照原样")
        expectEqual(full("再下一句", 172_300_000, at + 4_200_000), 172_300, "iPad 网易云 跳转: 过了头几秒的重报照原样")
        expectEqual([lyric(), full("又一句", 100_000_000, at)], [12_120, 100_470], "iPad 网易云 跳转: 整帧来的跳转一样补")
        expectEqual(full("差得远", 105_000_000, at + 1_000_000), 105_470, "iPad 网易云 跳转: 紧接着又跳一次,按新的那次补")
        expectEqual([lyric(), jump(40_370_000)], [12_120, 40_840], "iPad 网易云 跳转: 跳到带小数的位置一样补")
        expectEqual([lyric(), full("再一句", 144_227_000, at)], [12_120, 144_227], "iPad 网易云 跳转: 带小数又换了歌名的是逐句重报,不补")
        expectEqual([lyric(), jump(12_400_000), lyric(), jump(13_650_000), lyric(), jump(13_750_000)],
                    [12_120, 12_400, 12_120, 13_650, 12_120, 14_220],
                    "iPad 网易云 跳转: 带小数、离推过来的不到 1 秒的是逐句重报,不补")
        expectEqual([lyric(), jump(), full("停了", 169_000_000, at + 1_000_000, rate: 0)], [12_120, 168_470, 169_000],
                    "iPad 网易云 跳转: 跳后头几秒暂停,暂停帧原样")
        expectEqual(feed("\"playing\":true"), 169_000, "iPad 网易云 跳转: 只翻在放的那一行原样")
        expectEqual(feed("\"playbackRate\":1,\"timestampEpochMicros\":\(at + 2_500_000)"), 169_000, "iPad 网易云 跳转: 随后恢复播放,不算停着的那截")
        expectEqual([lyric(), jump(), feed("\"playbackRate\":1,\"timestampEpochMicros\":\(at + 300_000)")], [12_120, 168_470, 168_000],
                    "iPad 网易云 跳转: 不带进度的新时间戳是恢复播放,原样")
        expectEqual([full("停着", 12_000_000, at - 1_000_000, rate: 0), jump(), feed("\"playbackRate\":1,\"playing\":true")], [12_000, 168_000, 168_000],
                    "iPad 网易云 跳转: 停着跳转不补,恢复之后也不补")
        expectEqual([lyric(), jump(0)], [12_120, 0], "iPad 网易云 跳转: 回到开头那一行的不当跳转")
        _ = lyric(); _ = jump()
        N.noteBareStart(timestamp: "@\(at + 2_000_000)", full: true)
        let sought = ms(merged)
        merged["elapsedTime"] = 0.0; merged["timestamp"] = "@\(at + 2_000_000)"
        expectEqual([ms(merged), sought], [Int((N.fullStartLead * 1000).rounded()), 168_000],
                    "iPad 网易云 跳转: 之后开播,按开播算、跳转作废")
        let before: [String: Any] = ["bundleIdentifier": N.bundleID, "album": "甲", "duration": 174.0, "timestamp": "@1", "elapsedTime": 12.0,
                                     "playing": true, "playbackRate": 1]
        func seeks(_ change: [String: Any], from: [String: Any] = [:]) -> Bool {
            let was = before.merging(from) { $1 }
            return N.isSeek(payload: change, before: was, merged: was.merging(change) { $1 })
        }
        expectEqual([seeks(["elapsedTime": 40.0, "timestamp": "@2"]), seeks(["elapsedTime": 40.0]), seeks(["timestamp": "@2"]),
                     seeks(["elapsedTime": 40.0, "timestamp": "@1"]), seeks(["elapsedTime": 40.0, "timestamp": "@2", "album": "乙"]),
                     seeks(["elapsedTime": 40.0, "timestamp": "@2", "duration": 200.0]),
                     seeks(["elapsedTime": 40.0, "timestamp": "@2"], from: ["playing": false]),
                     seeks(["elapsedTime": 40.0, "timestamp": "@2", "playing": true], from: ["playing": false]),
                     seeks(["elapsedTime": 40.0, "timestamp": "@2"], from: ["bundleIdentifier": mac])],
                    [true, false, false, false, false, false, false, false, false],
                    "iPad 网易云 跳转: 少了进度或时间戳、时间戳没换、换了专辑或时长、之前没在放、Mac 版的都不算")
    }
}
