import CryptoKit
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 单文件专辑的父文件指纹。只描述播放状态层已经拿到的信息，不读取播放器私有状态。
public struct SingleFileAlbumFingerprint: Codable, Equatable, Hashable, Sendable {
    public var player: String
    public var bundleIdentifier: String
    public var title: String
    public var artist: String
    public var album: String
    public var durationMs: Int64
    public var localFile: String?
    public var catalogTrackID: Int64?
    public var catalogCollectionID: Int64?
    public var nowPlayingItemID: String?
    public var browserURL: String?
    public var browserSource: String?
    public var browserTabID: String?
    public var browserSessionID: String?

    public init(
        player: String,
        bundleIdentifier: String,
        title: String,
        artist: String,
        album: String,
        durationMs: Int64,
        localFile: String? = nil,
        catalogTrackID: Int64? = nil,
        catalogCollectionID: Int64? = nil,
        nowPlayingItemID: String? = nil,
        browserURL: String? = nil,
        browserSource: String? = nil,
        browserTabID: String? = nil,
        browserSessionID: String? = nil
    ) {
        self.player = player
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.localFile = localFile
        self.catalogTrackID = catalogTrackID
        self.catalogCollectionID = catalogCollectionID
        self.nowPlayingItemID = nowPlayingItemID
        self.browserURL = browserURL
        self.browserSource = browserSource
        self.browserTabID = browserTabID
        self.browserSessionID = browserSessionID
    }

    public init?(
        snapshot: MediaControlSnapshot,
        player: String? = nil,
        localFile: String? = nil,
        catalogTrackID: Int64? = nil,
        catalogCollectionID: Int64? = nil,
        browserURL: String? = nil,
        browserSource: String? = nil,
        browserTabID: String? = nil,
        browserSessionID: String? = nil
    ) {
        guard let duration = snapshot.trackDuration else { return nil }
        self.init(
            player: player ?? snapshot.bundleIdentifier ?? "unknown-player",
            bundleIdentifier: snapshot.bundleIdentifier ?? "",
            title: snapshot.title ?? "",
            artist: snapshot.artist ?? "",
            album: snapshot.album ?? "",
            durationMs: Int64((duration * 1000).rounded()),
            localFile: localFile,
            catalogTrackID: catalogTrackID,
            catalogCollectionID: catalogCollectionID,
            nowPlayingItemID: snapshot.nowPlayingItemID,
            browserURL: browserURL,
            browserSource: browserSource,
            browserTabID: browserTabID,
            browserSessionID: browserSessionID
        )
    }

    /// 持久缓存的稳定键。易变的会话、tab、PID 和 URL query/fragment 不参与。
    public var cacheKey: String {
        let stableURL = browserURL.flatMap(Self.canonicalBrowserURL)
        let fields: [String] = [
            player,
            bundleIdentifier,
            title,
            artist,
            album,
            String(durationMs),
            localFile ?? "",
            catalogTrackID.map(String.init) ?? "",
            catalogCollectionID.map(String.init) ?? "",
            browserSource ?? "",
            stableURL ?? "",
        ]
        let raw = fields.map(Self.lengthPrefixed).joined(separator: "|")
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func lengthPrefixed(_ value: String) -> String {
        "\(value.utf8.count):\(value)"
    }

    private static func canonicalBrowserURL(_ raw: String) -> String? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased() else { return raw }
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(components.path)"
    }
}

/// 一次异步解析的绑定令牌。父进程切歌或重新起播后，旧令牌的结果必须丢弃。
public struct SingleFileAlbumResolutionToken: Codable, Equatable, Hashable, Sendable {
    public var appPID: Int32
    public var playSequence: Int
    public var fingerprint: SingleFileAlbumFingerprint

    public init(appPID: Int32, playSequence: Int, fingerprint: SingleFileAlbumFingerprint) {
        self.appPID = appPID
        self.playSequence = playSequence
        self.fingerprint = fingerprint
    }

    public init?(
        snapshot: MediaControlSnapshot,
        appPID: Int32,
        playSequence: Int,
        player: String? = nil,
        localFile: String? = nil,
        catalogTrackID: Int64? = nil,
        catalogCollectionID: Int64? = nil,
        browserURL: String? = nil,
        browserSource: String? = nil,
        browserTabID: String? = nil,
        browserSessionID: String? = nil
    ) {
        guard let fingerprint = SingleFileAlbumFingerprint(
            snapshot: snapshot,
            player: player,
            localFile: localFile,
            catalogTrackID: catalogTrackID,
            catalogCollectionID: catalogCollectionID,
            browserURL: browserURL,
            browserSource: browserSource,
            browserTabID: browserTabID,
            browserSessionID: browserSessionID
        ) else { return nil }
        self.init(appPID: appPID, playSequence: playSequence, fingerprint: fingerprint)
    }
}

public enum SingleFileAlbumSource: String, Codable, Equatable, Hashable, Sendable {
    case appleCatalog
    case musicBrainz
}

public struct SingleFileAlbumCandidateTrack: Codable, Equatable, Hashable, Sendable {
    public var disc: Int
    public var track: Int
    public var title: String
    public var durationMs: Int64

    public init(disc: Int, track: Int, title: String, durationMs: Int64) {
        self.disc = disc
        self.track = track
        self.title = title
        self.durationMs = durationMs
    }
}

public struct SingleFileAlbumCandidate: Codable, Equatable, Hashable, Sendable {
    public var identifier: String?
    public var artist: String
    public var album: String
    public var tracks: [SingleFileAlbumCandidateTrack]

    public init(identifier: String? = nil, artist: String, album: String, tracks: [SingleFileAlbumCandidateTrack]) {
        self.identifier = identifier
        self.artist = artist
        self.album = album
        self.tracks = tracks
    }
}

public struct SingleFileAlbumTrack: Codable, Equatable, Hashable, Sendable {
    public var disc: Int
    public var track: Int
    public var title: String
    public var durationMs: Int64
    public var startMs: Int64
    public var endMs: Int64

    public init(disc: Int, track: Int, title: String, durationMs: Int64, startMs: Int64, endMs: Int64) {
        self.disc = disc
        self.track = track
        self.title = title
        self.durationMs = durationMs
        self.startMs = startMs
        self.endMs = endMs
    }
}

public struct SingleFileAlbumPlan: Codable, Equatable, Hashable, Sendable {
    public var artist: String
    public var album: String
    /// 单碟或从多碟套装中选出的某一碟；nil 表示整张多碟套装。
    public var selectedDisc: Int?
    public var tracks: [SingleFileAlbumTrack]
    public var totalDurationMs: Int64
    public var source: SingleFileAlbumSource

    public init(
        artist: String,
        album: String,
        selectedDisc: Int?,
        tracks: [SingleFileAlbumTrack],
        totalDurationMs: Int64,
        source: SingleFileAlbumSource
    ) {
        self.artist = artist
        self.album = album
        self.selectedDisc = selectedDisc
        self.tracks = tracks
        self.totalDurationMs = totalDurationMs
        self.source = source
    }
}

public enum SingleFileAlbumValidationOutcome: Equatable, Sendable {
    case accepted(SingleFileAlbumPlan)
    case rejected(String)
}

/// 严格校验候选专辑。只接受能够由当前标题或专辑名直接证明、且时长与曲目边界同时吻合的结果。
public enum SingleFileAlbumValidator {
    public static let minimumTracks = 2
    public static let minimumDurationToleranceMs: Double = 2_000
    public static let durationToleranceFraction = 0.0025

    public static func select(
        fingerprint: SingleFileAlbumFingerprint,
        candidates: [SingleFileAlbumCandidate],
        source: SingleFileAlbumSource
    ) -> SingleFileAlbumValidationOutcome {
        guard fingerprint.durationMs > 0 else { return .rejected("父文件时长无效") }
        guard !candidates.isEmpty else { return .rejected("没有候选专辑") }
        var accepted: [SingleFileAlbumPlan] = []
        var lastReason = "没有满足证据与时长约束的候选"
        for candidate in candidates {
            switch validateCandidate(candidate, fingerprint: fingerprint, source: source) {
            case .plans(let plans): accepted.append(contentsOf: plans)
            case .rejected(let reason): lastReason = reason
            }
        }
        let unique = deduplicated(accepted)
        guard let first = unique.first else { return .rejected(lastReason) }
        guard unique.count == 1 else { return .rejected("多个候选同时匹配，存在歧义") }
        return .accepted(first)
    }

    public static func validate(plan: SingleFileAlbumPlan, fingerprint: SingleFileAlbumFingerprint) -> Bool {
        guard fingerprint.durationMs > 0,
              plan.totalDurationMs > 0,
              plan.tracks.count >= minimumTracks,
              !plan.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !plan.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              validateTrackNumbering(plan.tracks, selectedDisc: plan.selectedDisc),
              validateTimeline(plan.tracks, totalDurationMs: plan.totalDurationMs),
              durationIsWithinTolerance(plan.totalDurationMs, expectedMs: fingerprint.durationMs),
              planEvidenceMatches(
                artist: plan.artist,
                album: plan.album,
                trackTitles: plan.tracks.map(\.title),
                selectedDisc: plan.selectedDisc,
                fingerprint: fingerprint
              ) else { return false }
        return true
    }

    private enum CandidateValidationOutcome {
        case plans([SingleFileAlbumPlan])
        case rejected(String)
    }

    private struct StructuralSet: Sendable {
        let tracks: [SingleFileAlbumCandidateTrack]
        let discCount: Int
        let totalDurationMs: Int64
    }

    private static func validateCandidate(
        _ candidate: SingleFileAlbumCandidate,
        fingerprint: SingleFileAlbumFingerprint,
        source: SingleFileAlbumSource
    ) -> CandidateValidationOutcome {
        guard let structure = validateStructure(candidate) else {
            return .rejected("候选曲目结构不合法")
        }
        guard artistsMatch(fingerprint.artist, candidate.artist) else {
            return .rejected("歌手与候选不一致")
        }
        let albumHint = albumAndDiscHint(fingerprint.album)
        let titleDiscHint = albumAndDiscHint(fingerprint.title).disc
        let explicitDisc = albumHint.disc ?? titleDiscHint
        let candidateAlbum = albumAndDiscHint(candidate.album)
        let albumHintIsEffective = isEffectiveAlbumHint(albumHint.base)
        if albumHintIsEffective {
            guard normalized(candidateAlbum.base) == normalized(albumHint.base) else {
                return .rejected("有效专辑提示与候选专辑不一致")
            }
        }
        if let explicitDisc, !(1...structure.discCount).contains(explicitDisc) {
            return .rejected("父文件指定的碟号不在候选专辑中")
        }

        var plans: [SingleFileAlbumPlan] = []
        if structure.discCount == 1 {
            if let plan = makePlan(
                candidate: candidate,
                tracks: structure.tracks,
                selectedDisc: 1,
                fingerprint: fingerprint,
                source: source
            ) {
                plans.append(plan)
            }
        } else if explicitDisc == nil,
                  let plan = makePlan(
                    candidate: candidate,
                    tracks: structure.tracks,
                    selectedDisc: nil,
                    fingerprint: fingerprint,
                    source: source
                  ) {
            plans.append(plan)
        }

        if plans.isEmpty, structure.discCount > 1 {
            let discsToTry = explicitDisc.map { [$0] } ?? Array(1...structure.discCount)
            for disc in discsToTry {
                let tracks = structure.tracks.filter { $0.disc == disc }
                if let plan = makePlan(
                    candidate: candidate,
                    tracks: tracks,
                    selectedDisc: disc,
                    fingerprint: fingerprint,
                    source: source
                ) {
                    plans.append(plan)
                }
            }
        }
        guard !plans.isEmpty else { return .rejected("候选时长或标题证据不匹配") }
        return .plans(plans)
    }

    private static func validateStructure(_ candidate: SingleFileAlbumCandidate) -> StructuralSet? {
        guard candidate.tracks.count >= minimumTracks,
              !candidate.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !candidate.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard candidate.tracks.allSatisfy({
            $0.durationMs > 0 && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        guard let discCount = validatedDiscCount(candidate.tracks.map { (disc: $0.disc, track: $0.track) }),
              let totalDurationMs = checkedDurationSum(candidate.tracks.map(\.durationMs)) else { return nil }
        return StructuralSet(tracks: candidate.tracks, discCount: discCount, totalDurationMs: totalDurationMs)
    }

    private static func validateTrackNumbering(
        _ tracks: [SingleFileAlbumTrack],
        selectedDisc: Int?
    ) -> Bool {
        guard tracks.count >= minimumTracks,
              tracks.allSatisfy({
                  $0.durationMs > 0 && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return false }
        if let selectedDisc {
            guard selectedDisc >= 1 else { return false }
            for (offset, track) in tracks.enumerated() {
                guard track.disc == selectedDisc, track.track == offset + 1 else { return false }
            }
            return true
        }
        return validatedDiscCount(tracks.map { (disc: $0.disc, track: $0.track) }) != nil
    }

    private static func validateTimeline(
        _ tracks: [SingleFileAlbumTrack],
        totalDurationMs: Int64
    ) -> Bool {
        guard totalDurationMs > 0 else { return false }
        var cursor: Int64 = 0
        for track in tracks {
            guard track.startMs == cursor,
                  track.durationMs > 0,
                  !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let (end, overflow) = track.startMs.addingReportingOverflow(track.durationMs)
            guard !overflow, track.endMs == end else { return false }
            cursor = end
        }
        return cursor == totalDurationMs
    }

    private static func validatedDiscCount(_ numbers: [(disc: Int, track: Int)]) -> Int? {
        guard !numbers.isEmpty else { return nil }
        var expectedDisc = 1
        var expectedTrack = 1
        var currentDisc = 0
        for item in numbers {
            guard item.disc >= 1, item.track >= 1 else { return nil }
            if currentDisc == 0 {
                guard item.disc == 1, item.track == 1 else { return nil }
                currentDisc = 1
                expectedDisc = 1
                expectedTrack = 1
            } else if item.disc == currentDisc {
                guard item.track == expectedTrack else { return nil }
            } else {
                guard item.disc == expectedDisc + 1, item.track == 1 else { return nil }
                expectedDisc = item.disc
                expectedTrack = 1
            }
            currentDisc = item.disc
            let (nextExpectedTrack, overflow) = expectedTrack.addingReportingOverflow(1)
            guard !overflow else { return nil }
            expectedTrack = nextExpectedTrack
        }
        return expectedDisc
    }

    private static func makePlan(
        candidate: SingleFileAlbumCandidate,
        tracks: [SingleFileAlbumCandidateTrack],
        selectedDisc: Int?,
        fingerprint: SingleFileAlbumFingerprint,
        source: SingleFileAlbumSource
    ) -> SingleFileAlbumPlan? {
        guard tracks.count >= minimumTracks,
              let total = checkedDurationSum(tracks.map(\.durationMs)),
              durationIsWithinTolerance(total, expectedMs: fingerprint.durationMs),
              planEvidenceMatches(
                artist: candidate.artist,
                album: candidate.album,
                trackTitles: tracks.map(\.title),
                selectedDisc: selectedDisc,
                fingerprint: fingerprint
              ) else { return nil }

        var output: [SingleFileAlbumTrack] = []
        var cursor: Int64 = 0
        for item in tracks {
            let (end, overflow) = cursor.addingReportingOverflow(item.durationMs)
            guard !overflow else { return nil }
            output.append(SingleFileAlbumTrack(
                disc: item.disc,
                track: item.track,
                title: item.title,
                durationMs: item.durationMs,
                startMs: cursor,
                endMs: end
            ))
            cursor = end
        }
        return SingleFileAlbumPlan(
            artist: candidate.artist,
            album: candidate.album,
            selectedDisc: selectedDisc,
            tracks: output,
            totalDurationMs: total,
            source: source
        )
    }

    private static func planEvidenceMatches(
        artist: String,
        album: String,
        trackTitles: [String],
        selectedDisc: Int?,
        fingerprint: SingleFileAlbumFingerprint
    ) -> Bool {
        guard fingerprint.durationMs > 0, artistsMatch(fingerprint.artist, artist) else { return false }
        let albumHint = albumAndDiscHint(fingerprint.album)
        let titleDiscHint = albumAndDiscHint(fingerprint.title).disc
        let explicitDisc = albumHint.disc ?? titleDiscHint
        if let explicitDisc, selectedDisc != explicitDisc { return false }
        let candidateAlbum = albumAndDiscHint(album)
        if isEffectiveAlbumHint(albumHint.base) {
            return normalized(candidateAlbum.base) == normalized(albumHint.base)
        }
        return directTitleMatches(fingerprint.title, album: candidateAlbum.base, trackTitles: trackTitles)
    }

    private static func checkedDurationSum(_ durations: [Int64]) -> Int64? {
        var total: Int64 = 0
        for duration in durations {
            guard duration > 0 else { return nil }
            let (next, overflow) = total.addingReportingOverflow(duration)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }

    private static func durationIsWithinTolerance(_ actualMs: Int64, expectedMs: Int64) -> Bool {
        guard actualMs > 0, expectedMs > 0 else { return false }
        let (difference, overflow) = actualMs.subtractingReportingOverflow(expectedMs)
        guard !overflow else { return false }
        let magnitude: UInt64 = difference >= 0 ? UInt64(difference) : UInt64(-difference)
        let tolerance = max(minimumDurationToleranceMs, Double(expectedMs) * durationToleranceFraction)
        return Double(magnitude) <= tolerance
    }

    static func artistsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let left = artistCreditKeys(lhs)
        let right = artistCreditKeys(rhs)
        return !left.isEmpty && left == right
    }

    private static func artistCreditKeys(_ raw: String) -> [String] {
        let folded = HanScript.foldedSimplified(raw)
            .precomposedStringWithCompatibilityMapping
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
        let separated = folded
            .replacingOccurrences(
                of: #"(?i)\b(?:feat(?:uring)?|ft)\b\.?"#,
                with: "\u{1F}",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)\band\b"#,
                with: "\u{1F}",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\s*(?:&|×|、|,|，|;|；)\s*"#,
                with: "\u{1F}",
                options: .regularExpression
            )
        return separated
            .split(separator: "\u{1F}", omittingEmptySubsequences: true)
            .map { normalized(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func directTitleMatches(
        _ rawTitle: String,
        album: String,
        trackTitles: [String]
    ) -> Bool {
        let title = normalized(albumAndDiscHint(rawTitle).base)
        guard !title.isEmpty else { return false }
        let albumKey = normalized(album)
        if !albumKey.isEmpty, title == albumKey { return true }
        return trackTitles.contains { title == normalized($0) }
    }

    private static func isEffectiveAlbumHint(_ raw: String) -> Bool {
        let key = normalized(albumAndDiscHint(raw).base)
        return !key.isEmpty && !placeholderAlbumKeys.contains(key)
    }

    private static let placeholderAlbumKeys: Set<String> = [
        "unknown", "unknownalbum", "album", "untitled", "unknownartist",
        "未知", "未知专辑", "无专辑", "未命名", "未命名专辑",
    ]

    private static func albumAndDiscHint(_ raw: String) -> (base: String, disc: Int?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)(?:^|[\s\(\[【\-_/])(?:cd|disc|disk)[\s._#\-]*(\d{1,2})$"#,
            #"(?i)(?:^|[\s\(\[【\-_/])(?:cd|disc|disk)[\s._#\-]*(\d{1,2})(?=[\s\)\]】\-_/])"#,
            #"第\s*(\d{1,2})\s*(?:碟|盘|張|张)$"#,
            #"第\s*(\d{1,2})\s*(?:碟|盘|張|张)(?=[\s\)\]】\-_/])"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range),
               match.numberOfRanges > 1,
               let numberRange = Range(match.range(at: 1), in: trimmed),
               let disc = Int(trimmed[numberRange]) {
                let full = Range(match.range(at: 0), in: trimmed)!
                let prefix = trimmed[..<full.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " -_/（([【"))
                let suffix = trimmed[full.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " -_/）)]】"))
                let base = (prefix + (prefix.isEmpty || suffix.isEmpty ? "" : " ") + suffix).trimmingCharacters(in: .whitespacesAndNewlines)
                return (base.isEmpty ? trimmed : base, disc)
            }
        }
        return (trimmed, nil)
    }

    static func normalized(_ raw: String) -> String {
        let folded = HanScript.foldedSimplified(raw)
            .precomposedStringWithCompatibilityMapping
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
        let scalars = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func deduplicated(_ plans: [SingleFileAlbumPlan]) -> [SingleFileAlbumPlan] {
        var seen = Set<SingleFileAlbumPlan>()
        return plans.filter { seen.insert($0).inserted }
    }
}

public struct SingleFileAlbumPosition: Equatable, Sendable {
    public var trackIndex: Int
    public var track: SingleFileAlbumTrack
    public var parentMs: Int64
    public var childMs: Int64

    public init(trackIndex: Int, track: SingleFileAlbumTrack, parentMs: Int64, childMs: Int64) {
        self.trackIndex = trackIndex
        self.track = track
        self.parentMs = parentMs
        self.childMs = childMs
    }
}

public enum SingleFileAlbumControlAction: Equatable, Sendable {
    case previous
    case next
}

public enum SingleFileAlbumControlDecision: Equatable, Sendable {
    case seek(parentMs: Int64)
    case nativePrevious
    case nativeNext
}

/// 父文件时间与子曲目时间的唯一换算口径；所有曲目区间均为半开区间 `[startMs, endMs)`。
public struct SingleFileAlbumTimeline: Equatable, Sendable {
    public static let previousRestartThresholdMs: Int64 = 3_000

    public let plan: SingleFileAlbumPlan

    public init(plan: SingleFileAlbumPlan) {
        self.plan = plan
    }

    public func locate(parentMs: Int64) -> SingleFileAlbumPosition? {
        guard let first = plan.tracks.first, let last = plan.tracks.last else { return nil }
        let clamped = min(max(parentMs, 0), plan.totalDurationMs)
        if clamped == plan.totalDurationMs, last.endMs == plan.totalDurationMs {
            let index = plan.tracks.count - 1
            return SingleFileAlbumPosition(
                trackIndex: index,
                track: last,
                parentMs: clamped,
                childMs: last.durationMs
            )
        }
        if let index = plan.tracks.firstIndex(where: { clamped >= $0.startMs && clamped < $0.endMs }) {
            let track = plan.tracks[index]
            return SingleFileAlbumPosition(
                trackIndex: index,
                track: track,
                parentMs: clamped,
                childMs: clamped - track.startMs
            )
        }
        return SingleFileAlbumPosition(
            trackIndex: 0,
            track: first,
            parentMs: clamped,
            childMs: 0
        )
    }

    public func track(at index: Int) -> SingleFileAlbumTrack? {
        guard plan.tracks.indices.contains(index) else { return nil }
        return plan.tracks[index]
    }

    public func parentMs(forTrackIndex index: Int, childMs: Int64) -> Int64? {
        guard plan.tracks.indices.contains(index) else { return nil }
        let track = plan.tracks[index]
        guard track.durationMs >= 0 else { return nil }
        let clampedChild = min(max(childMs, 0), track.durationMs)
        let (parentMs, overflow) = track.startMs.addingReportingOverflow(clampedChild)
        return overflow ? nil : parentMs
    }

    public func control(_ action: SingleFileAlbumControlAction, parentMs: Int64) -> SingleFileAlbumControlDecision {
        guard let position = locate(parentMs: parentMs) else {
            return action == .previous ? .nativePrevious : .nativeNext
        }
        switch action {
        case .previous:
            if position.trackIndex == 0 {
                return position.parentMs < Self.previousRestartThresholdMs
                    ? .nativePrevious
                    : .seek(parentMs: 0)
            }
            if position.childMs < Self.previousRestartThresholdMs {
                return .seek(parentMs: plan.tracks[position.trackIndex - 1].startMs)
            }
            return .seek(parentMs: position.track.startMs)
        case .next:
            if position.trackIndex + 1 < plan.tracks.count {
                return .seek(parentMs: plan.tracks[position.trackIndex + 1].startMs)
            }
            return .nativeNext
        }
    }
}
