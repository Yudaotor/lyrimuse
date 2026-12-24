import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 播放器往系统登记的指令里,上一首 / 下一首 / 跳转这三条。原始值是 MediaRemote 的命令号。
public enum PlayerCommand: Int, CaseIterable, Sendable {
    case next = 4
    case previous = 5
    case seek = 24

    /// 深链和 `debug/state` 里写的名字。
    public var name: String {
        switch self {
        case .next: return "next"
        case .previous: return "previous"
        case .seek: return "seek"
        }
    }

    public init?(name: String) {
        guard let hit = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = hit
    }
}

/// 播放器登记的指令此刻标着「不可用」的有哪几条(helper 的 commands 模式,`NowPlayingClientsProbe.commandSessions`)。
///
/// 只认「登记了、并且标为不可用」。没登记不算:Chrome 和 WebKit 的网页没接的指令干脆不登记,而 WebKit 没登记跳转时跳转照样
/// 生效。系统不替播放器拦标成不可用的指令,发过去照样送到,所以要由我们这边不发。见 02 章决策 395。
public enum PlayerCommandAvailability {
    /// 只管内置播放器表以外的 App 和网页:内置播放器、认出是内置网页平台的(YouTube Music / Spotify 网页版)照各自登记的能力走。
    /// 纯函数。
    public static func applies(toBundleID bundleID: String?, webPlatformID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty, webPlatformID == nil, BrowserWebApp.platformID(of: bundleID) == nil else { return false }
        return PlaybackPlayer.builtin(forBundleID: PlayerBundleAliases.canonical(bundleID)) == nil
    }

    private struct Session: Decodable {
        let title: String?
        let commands: [String: Bool]?
    }

    /// helper 输出(同一个 bundle id 的每份会话各一条)里,歌名是 `title` 的那份标着不可用的指令。同名的有好几份时,每一份都标着
    /// 不可用才算。没有对得上的、那份没读到指令、解不出来都返回 nil(等于没读到)。`title` 传整理过的(`EnrichCacheKeys.cleanTag`)。
    /// 纯函数。
    public static func blocked(in raw: Data, title: String) -> Set<PlayerCommand>? {
        guard !title.isEmpty, let sessions = try? JSONDecoder().decode([Session].self, from: raw) else { return nil }
        let readings = sessions.compactMap { session -> Set<PlayerCommand>? in
            guard let commands = session.commands, EnrichCacheKeys.cleanTag(session.title ?? "") == title else { return nil }
            return Set(PlayerCommand.allCases.filter { commands[String($0.rawValue)] == false })
        }
        guard let first = readings.first else { return nil }
        return readings.dropFirst().reduce(first) { $0.intersection($1) }
    }
}

/// 读数到「画不画灰」之间的一道闸:标成不可用要连着 `confirmAfter` 秒都是才算数,换歌那一下的短暂不可用不会闪;
/// 恢复可用、没登记当场放开;`staleAfter` 秒没读到新的就当能用;换了播放器从头来。
public struct PlayerCommandGate: Sendable {
    public static let confirmAfter: TimeInterval = 1.5
    /// 比暂停时的轮询间隔(6 秒)长一倍多,漏读一拍不会放开又变灰。
    public static let staleAfter: TimeInterval = 15

    public private(set) var blocked: Set<PlayerCommand> = []
    private var player = ""
    private var track = ""
    private var pendingSince: [PlayerCommand: Date] = [:]
    private var lastReadAt: Date?

    public init() {}

    /// 有标成不可用、还没满 `confirmAfter` 的。
    public var isConfirming: Bool { !pendingSince.isEmpty }

    /// 每拍先对一次此刻在放的是谁。换歌时已经变灰的留着,等这首的读数来定;还在等确认的重新计时。
    public mutating func follow(player: String, track: String, now: Date) {
        if player != self.player {
            self = PlayerCommandGate()
            self.player = player
        }
        if track != self.track {
            self.track = track
            pendingSince = [:]
        }
        if let lastReadAt, now.timeIntervalSince(lastReadAt) > Self.staleAfter {
            blocked = []
            pendingSince = [:]
            self.lastReadAt = nil
        }
    }

    /// 记一次读数;nil(没读到)不改结论,只等过期。
    public mutating func note(_ reading: Set<PlayerCommand>?, now: Date) {
        guard let reading else { return }
        lastReadAt = now
        for command in PlayerCommand.allCases {
            guard reading.contains(command) else {
                blocked.remove(command)
                pendingSince[command] = nil
                continue
            }
            guard !blocked.contains(command) else { continue }
            let since = pendingSince[command] ?? now
            if now.timeIntervalSince(since) >= Self.confirmAfter {
                blocked.insert(command)
                pendingSince[command] = nil
            } else {
                pendingSince[command] = since
            }
        }
    }
}
