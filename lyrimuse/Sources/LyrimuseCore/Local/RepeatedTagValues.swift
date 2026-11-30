import Foundation

/// 本机文件的一个标签存了几份值、读出来是「;」连着的一串时收成一份。老转码工具(Lavf56)把 ID3v1 那份(GBK 字节被当 Latin-1 存的乱码)
/// 和 v2 那份并进同一个文本帧,AudioToolbox、FFmpeg 和各家播放器自己的读法都原样读出「³ÂÞÈÑ¸;陈奕迅」。
///
/// 判据要严,只认这一种成因:一栏按「;」拆开、每份去掉首尾空白,至少两份,各自还原乱码(`PlayerTitleSplit.repairingCJKMojibake`)后
/// 全都一样,而且里面既有还原前是乱码的一份、也有本来就是正常文字的一份(`collapsing`)。歌手或歌名这样收过时,同一首里只是同一份
/// 写两遍的栏(专辑「rice & shine;rice & shine」)也收。几份不一样的(真的写了几位歌手、歌名本来带「;」)、只是同一份写两遍而同一首
/// 没有乱码佐证的,原样留着。
///
/// 只接在读本机文件标签的路上:文件标签换来的身份(`PlayerTitleSplit.identity(from:)`,QQ 音乐、网易云、酷狗、Spotify 等放本机文件时
/// 也走它)、按开着的文件认这一首时两边收过再比(`sameTrack`,MyGo、网易云报的不是标签原样)、只放本机文件的播放器的快照出口
/// (`applied`,`bundleIDs`)和它们独立取回的封面载荷(`PlayerArtistFix.correctedTrackKey`)。
/// IINA 另有一套更宽的(同一份写两遍也收,`IINAPlayerInfo.collapsingDuplicateValues`)。见 02 章决策 318、319。
public enum RepeatedTagValues {
    /// 快照出口和封面载荷也收的播放器:只放本机文件(和网络电台)、歌名歌手就是文件标签原样的那几家。在线音源的播放器(MyGo 的插件音源、
    /// QQ 音乐、网易云、酷狗、Spotify)不在这里,它们只在对上了开着的本机文件时经 `PlayerTitleSplit.identity(from:)` 收。
    public static let bundleIDs: Set<String> = [
        PlaybackPlayer.foobar2000.bundleIdentifier, PlaybackPlayer.vox.bundleIdentifier,
        PlaybackPlayer.swinsian.bundleIdentifier, PlaybackPlayer.pinePlayer.bundleIdentifier,
        PlaybackPlayer.reamp.bundleIdentifier, PlaybackPlayer.cog.bundleIdentifier,
    ]

    /// 一栏按「;」拆开的结果。
    struct Split: Equatable {
        /// 各份还原乱码后共同的那一份。
        var value: String
        /// 里面既有还原前是乱码的一份、也有本来就是正常文字的一份。
        var pairsMojibake: Bool
    }

    /// 按「;」(`separators`)拆开:各份去掉首尾空白(空的不算)、各自还原乱码,至少两份、全都一样才有结果;没有分隔符、几份不一样为 nil。
    /// 纯函数,selftest 覆盖。
    static func split(_ field: String, separators: Set<Character> = [";"]) -> Split? {
        guard field.contains(where: separators.contains) else { return nil }
        var value: String?
        var count = 0, garbled = false, plain = false
        for piece in field.split(whereSeparator: separators.contains) {
            let raw = piece.trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            let fixed = PlayerTitleSplit.repairingCJKMojibake(raw)
            if let value, value != fixed { return nil }
            value = fixed
            count += 1
            if fixed == raw { plain = true } else { garbled = true }
        }
        guard count >= 2, let value else { return nil }
        return Split(value: value, pairsMojibake: garbled && plain)
    }

    /// 歌手、歌名、专辑各收一遍(判据见类型头注);不用收的栏原样返回。纯函数,selftest 覆盖。
    public static func collapsing(artist: String, title: String, album: String) -> (artist: String, title: String, album: String) {
        collapsing(artist: artist, title: title, album: album, artistSeparators: [";"])
    }

    /// `artistSeparators`:歌手一栏按哪几个字符拆(判据不变)。
    static func collapsing(artist: String, title: String, album: String,
                           artistSeparators: Set<Character>) -> (artist: String, title: String, album: String) {
        let artistSplit = split(artist, separators: artistSeparators), titleSplit = split(title), albumSplit = split(album)
        let attested = artistSplit?.pairsMojibake == true || titleSplit?.pairsMojibake == true
        func pick(_ field: String, _ split: Split?) -> String {
            guard let split, split.pairsMojibake || attested else { return field }
            return split.value
        }
        return (pick(artist, artistSplit), pick(title, titleSplit), pick(album, albumSplit))
    }

    /// 按开着的文件认这一首:文件标签的歌手或歌名按上面的判据收过(本来就是一份的不归这里管,`PlayerOpenFile.sameTag` 比原样),
    /// 播放器报的歌手、歌名按同一个判据收,两边收完逐字相同;报的歌手为空时只比歌名。报的那边歌手另按「,」拆(MyGo 把标签里的「;」拆开、
    /// 再用「, 」连起来报),报的歌手换成了在线曲库那份(网易云)时它本来就只有一份,跟标签收过的那份比。纯函数,selftest 覆盖。
    static func sameTrack(tagArtist: String, tagTitle: String, reportedArtist: String, reportedTitle: String) -> Bool {
        let tag = collapsing(artist: tagArtist, title: tagTitle, album: "")
        guard tag.artist != tagArtist || tag.title != tagTitle else { return false }
        let reported = collapsing(artist: reportedArtist, title: reportedTitle, album: "", artistSeparators: [";", ","])
        return tag.title == reported.title && (reportedArtist.isEmpty || tag.artist == reported.artist)
    }

    /// 文件标签换来的身份,三栏一起收。
    static func collapsing(_ identity: PlayerTitleSplit.FileIdentity) -> PlayerTitleSplit.FileIdentity {
        let fixed = collapsing(artist: identity.artist, title: identity.title, album: identity.album)
        return PlayerTitleSplit.FileIdentity(artist: fixed.artist, title: fixed.title, album: fixed.album, duration: identity.duration)
    }

    /// 快照出口:`bundleIDs` 里的播放器报的歌名、歌手、专辑一起收,别的字段照旧;别的播放器、都不用收的原样返回。对上了开着的文件、
    /// 换成标签那份的已经收过,这里兜的是没对上文件的那份和 VOX、Pine 自己的读数。纯函数,selftest 覆盖。
    public static func applied(to snapshot: MediaControlSnapshot?) -> MediaControlSnapshot? {
        guard let snapshot, let bundleID = snapshot.bundleIdentifier, bundleIDs.contains(bundleID) else { return snapshot }
        let fixed = collapsing(artist: snapshot.artist ?? "", title: snapshot.title ?? "", album: snapshot.album ?? "")
        return snapshot.withNames(title: snapshot.title.map { _ in fixed.title }, artist: snapshot.artist.map { _ in fixed.artist },
                                  album: snapshot.album.map { _ in fixed.album })
    }
}

extension MediaControlSnapshot {
    /// 换掉歌名、歌手、专辑(nil 的不换),别的字段(含 `with…` 系列不带的进程号、媒体类型、补查时刻这些)原样带过来;都没变时原样返回。
    func withNames(title: String?, artist: String?, album: String?) -> MediaControlSnapshot {
        guard title != self.title || artist != self.artist || album != self.album else { return self }
        var out = self
        if let title, title != self.title { out = out.withTitle(title) }
        if let artist, artist != self.artist { out = out.withArtist(artist) }
        if let album, album != self.album { out = out.withAlbum(album) }
        out.isMusicVideo = isMusicVideo
        out.isWaitingToPlay = isWaitingToPlay
        out.republishDueBy = republishDueBy
        out.isAd = isAd
        out.adDuration = adDuration
        out.adElapsed = adElapsed
        out.positionIsPrecise = positionIsPrecise
        out.processIdentifier = processIdentifier
        out.nowPlayingItemID = nowPlayingItemID
        out.mediaType = mediaType
        return out
    }
}
