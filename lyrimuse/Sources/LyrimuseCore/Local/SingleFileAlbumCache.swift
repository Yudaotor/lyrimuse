import Foundation
import LyrimuseCoreBase

public enum SingleFileAlbumCacheLookup: Equatable, Sendable {
    case resolved(SingleFileAlbumPlan)
    case negative(String?)
    case none
}

/// 单文件专辑解析结果的纯缓存。
///
/// 正缓存保存完整 plan；负缓存只保存 Apple 与 MusicBrainz 都已到达后的明确无结果。
/// 文件带版本号、原子写入；损坏或版本不符时整体当空。正缓存读回后仍要用当前父文件指纹
/// 重新严格校验，不能仅凭 key 命中直接信任。
public final class SingleFileAlbumCache: @unchecked Sendable {
    public static let version = 1
    public static let foundTTL: TimeInterval = 30 * 86_400
    public static let negativeTTL: TimeInterval = 15 * 60
    public static let maxEntries = 2_000

    public static var defaultURL: URL {
        LyrimusePaths.cachesDir.appendingPathComponent("lyrimuse-single-file-album-cache.json")
    }

    private enum Kind: String, Codable, Sendable {
        case plan
        case miss
        case rejected
    }

    private struct Entry: Codable, Equatable, Sendable {
        var kind: Kind
        var storedAt: Double
        var plan: SingleFileAlbumPlan?
        var reason: String?

        func expired(now: Date) -> Bool {
            let ttl = kind == .plan ? SingleFileAlbumCache.foundTTL : SingleFileAlbumCache.negativeTTL
            let age = max(0, now.timeIntervalSince1970 - storedAt)
            return age >= ttl
        }
    }

    private struct DiskFile: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    private let url: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public init(url: URL = SingleFileAlbumCache.defaultURL, now: Date = Date()) {
        self.url = url
        if let file = FileIO.decodeJSON(DiskFile.self, from: url), file.version == Self.version {
            entries = file.entries.filter { !$0.value.expired(now: now) }
        } else {
            entries = [:]
        }
    }

    public func lookup(for fingerprint: SingleFileAlbumFingerprint, now: Date = Date()) -> SingleFileAlbumCacheLookup {
        lock.lock()
        defer { lock.unlock() }
        let key = fingerprint.cacheKey
        guard let entry = entries[key] else { return .none }
        guard !entry.expired(now: now) else {
            entries.removeValue(forKey: key)
            _ = persistLocked(now: now)
            return .none
        }
        switch entry.kind {
        case .plan:
            guard let plan = entry.plan,
                  SingleFileAlbumValidator.validate(plan: plan, fingerprint: fingerprint) else {
                entries.removeValue(forKey: key)
                _ = persistLocked(now: now)
                return .none
            }
            return .resolved(plan)
        case .miss, .rejected:
            return .negative(entry.reason)
        }
    }

    @discardableResult
    public func store(
        plan: SingleFileAlbumPlan,
        for fingerprint: SingleFileAlbumFingerprint,
        now: Date = Date()
    ) -> Bool {
        guard SingleFileAlbumValidator.validate(plan: plan, fingerprint: fingerprint) else { return false }
        lock.lock()
        defer { lock.unlock() }
        entries[fingerprint.cacheKey] = Entry(
            kind: .plan,
            storedAt: now.timeIntervalSince1970,
            plan: plan,
            reason: nil
        )
        return persistLocked(now: now)
    }

    @discardableResult
    public func storeMiss(
        for fingerprint: SingleFileAlbumFingerprint,
        reason: String? = nil,
        now: Date = Date()
    ) -> Bool {
        storeNegative(
            for: fingerprint,
            kind: .miss,
            reason: reason,
            now: now
        )
    }

    @discardableResult
    public func storeRejected(
        for fingerprint: SingleFileAlbumFingerprint,
        reason: String,
        now: Date = Date()
    ) -> Bool {
        storeNegative(
            for: fingerprint,
            kind: .rejected,
            reason: reason,
            now: now
        )
    }

    @discardableResult
    public func persist(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return persistLocked(now: now)
    }

    private func storeNegative(
        for fingerprint: SingleFileAlbumFingerprint,
        kind: Kind,
        reason: String?,
        now: Date
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        entries[fingerprint.cacheKey] = Entry(
            kind: kind,
            storedAt: now.timeIntervalSince1970,
            plan: nil,
            reason: reason
        )
        return persistLocked(now: now)
    }

    private func persistLocked(now: Date) -> Bool {
        var changed = false
        let kept = entries.filter { !$0.value.expired(now: now) }
        if kept.count != entries.count {
            entries = kept
            changed = true
        }
        if entries.count > Self.maxEntries {
            let excess = entries.count - Self.maxEntries
            let drop = entries.sorted {
                if $0.value.storedAt != $1.value.storedAt {
                    return $0.value.storedAt < $1.value.storedAt
                }
                return $0.key < $1.key
            }.prefix(excess).map(\.key)
            drop.forEach { entries.removeValue(forKey: $0) }
            changed = true
        }
        guard changed || !entries.isEmpty || FileManager.default.fileExists(atPath: url.path) else {
            return true
        }
        guard let data = try? JSONEncoder().encode(DiskFile(version: Self.version, entries: entries)) else {
            return false
        }
        return FileIO.createDirectory(url.deletingLastPathComponent()) && FileIO.write(data, to: url)
    }
}
