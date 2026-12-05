import Foundation
import LyrimuseCore

private typealias L = LocalPlaybackSource

/// 同一首换了本地文件时按正在放的那份重取封面(03 章决策 74)。cover-art 组调。
func checkArtworkFollowsLocalFile() {
    // ---- 要不要重取 ----
    do {
        let a = L.ArtworkLocalFile(key: "歌手|歌名", path: "/m/A/歌名.mp3")
        expectEqual(L.localFileSwitchRefetchesArtwork(previous: nil, key: "歌手|歌名", path: "/m/A/歌名.mp3"), false,
                    "换文件跟封面: 头一次记下这首的文件不重取(换歌那一拍已经取过)")
        expectEqual(L.localFileSwitchRefetchesArtwork(previous: a, key: "歌手|歌名", path: "/m/A/歌名.mp3"), false,
                    "换文件跟封面: 同一首同一个文件不重取")
        expectEqual(L.localFileSwitchRefetchesArtwork(previous: a, key: "歌手|歌名", path: "/m/B/歌名.mp3"), true,
                    "换文件跟封面: 同一首换了文件重取")
        expectEqual(L.localFileSwitchRefetchesArtwork(previous: a, key: "歌手|别的歌", path: "/m/B/别的歌.mp3"), false,
                    "换文件跟封面: 换了歌不在这里重取")
    }

    // ---- 取到的怎么落 ----
    do {
        let red = Data([1, 2, 3]), blue = Data([4, 5, 6])
        expectEqual(L.fileSwitchArtworkOutcome(fetched: nil, shown: red), .hold,
                    "换文件跟封面: 没取到图留着挂着的那张,交给确认循环")
        expectEqual(L.fileSwitchArtworkOutcome(fetched: Data([1, 2, 3]), shown: red), .unchanged,
                    "换文件跟封面: 新文件的图跟挂着的逐字节相同就不重发")
        expectEqual(L.fileSwitchArtworkOutcome(fetched: blue, shown: red), .replace, "换文件跟封面: 不一样才换")
        expectEqual(L.fileSwitchArtworkOutcome(fetched: blue, shown: nil), .replace, "换文件跟封面: 原来没封面、新文件有就换上")
    }

    // ---- 接线(契约) ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let lps = (try? String(contentsOf: root.appendingPathComponent("LyrimuseCore/Local/LocalPlaybackSource.swift"), encoding: .utf8)) ?? ""
    let publish = sourceBody("private func publishPlaybackState(", in: lps)
    let follow = sourceBody("private func followLocalFileArtwork(path: String?, snapshot: MediaControlSnapshot)", in: lps)
    let fetch = sourceBody("private func fetchArtworkForCurrentTrack(expectedKey: String, album: String?, bundleID: String?, fileSwitch: Bool = false)", in: lps)
    expectEqual(sourceHas(publish, "followLocalFileArtwork(path: input.localFile, snapshot: snapshot)"), true,
                "换文件跟封面: 每拍发布状态时拿算好的 local_file 去比")
    expectEqual(sourceHas(lps, "artworkLocalFile = nil\n fetchArtworkForCurrentTrack(expectedKey: key, album: snapshot.album, bundleID: snapshot.bundleIdentifier)"),
                true, "换文件跟封面: 换歌时清掉记下的文件,同一首停了再放不会多起一轮")
    expectEqual(sourceHas(follow, "guard let path, !key.isEmpty, key == lastKey else { return }")
                && sourceHas(follow, "let previous = artworkLocalFile\n let now = ArtworkLocalFile(key: key, path: path)\n if previous != now { artworkLocalFile = now }")
                && sourceHas(follow, "guard Self.localFileSwitchRefetchesArtwork(previous: previous, key: key, path: path) else { return }")
                && sourceHas(follow, "fetchArtworkForCurrentTrack(expectedKey: key, album: snapshot.album, bundleID: snapshot.bundleIdentifier, fileSwitch: true)"),
                true, "换文件跟封面: 只对正在放的这首、换了文件时起一轮换文件取图")
    expectEqual(["reloadCurrentLyrics", "TrackChangeSettle", "lastKey =", "scheduleArtworkStaleTimeout", "applyPosition"]
                    .filter { follow.contains($0) }, [],
                "换文件跟封面: 不算换歌,歌词、换歌动效、位置、兜底清封面都不碰")
    expectEqual(sourceCount(lps, "fetchArtworkForCurrentTrack(expectedKey: key,"), 2, "换文件跟封面: 取图只有换歌、换文件两处起")
    expectEqual(sourceHas(fetch, "&& !isPrevious(data) && !(fileSwitch && data == previousData)")
                && sourceHas(fetch, "!fileSwitch && Self.lxMusicArtworkIsPrevious("), true,
                "换文件跟封面: 读到的还是挂着那张时按重试表再读,不当成上一首的图")
    expectEqual(sourceHas(fetch, "} else if fileSwitch, Self.fileSwitchArtworkOutcome(fetched: data, shown: self.artworkData) == .hold {\n holdingPrevious = true\n }")
                && sourceHas(fetch, "if fileSwitch, Self.fileSwitchArtworkOutcome(fetched: data, shown: self.artworkData) == .unchanged {")
                && sourceHas(fetch, "if !fileSwitch { self.artworkData = confirmData }"), true,
                "换文件跟封面: 没取到留着、一样不重发、留着的等到了也不重发")
}
