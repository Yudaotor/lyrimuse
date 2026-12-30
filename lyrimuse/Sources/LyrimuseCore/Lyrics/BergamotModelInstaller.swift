import CryptoKit
import Foundation
import LyrimuseCoreBase

/// 下载、校验、安放和删除 Bergamot 模型。模型根目录是数据目录下的 `translation-models/`(引擎 `bergamotModelsDirName` 同一个
/// 字面量),每个方向一个子目录。
///
/// 引擎拿根目录的修改时间当「增删过模型」的信号(翻不成的歌重试一次),所以根目录里只有整个方向的改名进出,
/// 下载中的东西都在 `.staging/` 里面。
public struct BergamotModelInstaller: Sendable {
    public enum Failure: Error, Equatable {
        case download(String)
        /// 下载下来或解开后的大小、sha256 跟清单对不上。
        case corrupted(String)
        case noSpace(needed: Int64)
        case disk(String)
    }

    /// 把 url 下到 destination,期间报已收到的字节数。
    public typealias Fetch = @Sendable (_ url: URL, _ destination: URL, _ progress: @escaping @Sendable (Int64) -> Void) async throws -> Void
    /// 解开一个 zstd 文件。
    public typealias Unpack = @Sendable (_ input: URL, _ output: URL) async throws -> Void

    public static let directoryName = "translation-models"
    static let stagingName = ".staging"
    /// 装完之后至少给磁盘留这么多。
    static let spareBytes: Int64 = 500_000_000

    public let root: URL
    private let fetch: Fetch
    private let unpack: Unpack
    private let freeSpace: @Sendable (URL) -> Int64?

    public init(root: URL, fetch: @escaping Fetch, unpack: @escaping Unpack,
                freeSpace: @escaping @Sendable (URL) -> Int64? = BergamotModelInstaller.availableSpace) {
        self.root = root
        self.fetch = fetch
        self.unpack = unpack
        self.freeSpace = freeSpace
    }

    /// 四个文件都在的方向。
    public static func installed(in root: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return Set(names.filter { name in
            !name.hasPrefix(".") && BergamotModelCatalog.fileNames.allSatisfy {
                FileManager.default.fileExists(atPath: root.appendingPathComponent(name).appendingPathComponent($0).path)
            }
        })
    }

    /// 已下载的模型一共占多少。
    public static func installedBytes(in root: URL) -> Int64 {
        installed(in: root).reduce(0) { total, id in
            total + BergamotModelCatalog.fileNames.reduce(0) { sum, name in
                let url = root.appendingPathComponent(id).appendingPathComponent(name)
                return sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
    }

    public static let availableSpace: @Sendable (URL) -> Int64? = { url in
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    /// 装一个方向;`progress` 报这个方向已收到的字节数。半路失败或取消不留东西,原来装着的那份不受影响。
    public func install(_ pack: BergamotModelPack, progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws {
        let fm = FileManager.default
        let staging = root.appendingPathComponent(Self.stagingName).appendingPathComponent("\(pack.id)-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw Failure.disk("\(error)")
        }
        defer { _ = FileIO.remove(staging) }
        excludeRootFromBackup()
        let needed = pack.downloadSize + pack.unpackedSize + Self.spareBytes
        if let free = freeSpace(root), free < needed { throw Failure.noSpace(needed: needed) }

        let ready = staging.appendingPathComponent("ready")
        try attempt { try fm.createDirectory(at: ready, withIntermediateDirectories: false) }
        var received: Int64 = 0
        for file in pack.files {
            try Task.checkCancellation()
            let archive = staging.appendingPathComponent("archive.zst")
            let base = received
            do {
                try await fetch(file.url, archive) { progress(base + min($0, file.downloadSize)) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw Failure.download("\(error)")
            }
            try verify(archive, size: file.downloadSize, sha256: file.downloadSHA256)
            received += file.downloadSize
            progress(received)
            guard let first = file.names.first else { continue }
            let unpacked = ready.appendingPathComponent(first)
            do { try await unpack(archive, unpacked) } catch { throw Failure.corrupted("unpack \(first): \(error)") }
            try verify(unpacked, size: file.unpackedSize, sha256: file.unpackedSHA256)
            for name in file.names.dropFirst() {
                try attempt { try fm.copyItem(at: unpacked, to: ready.appendingPathComponent(name)) }
            }
            try attempt { try fm.removeItem(at: archive) }
        }
        try Task.checkCancellation()
        let home = root.appendingPathComponent(pack.id)
        if fm.fileExists(atPath: home.path) {
            try attempt { try fm.moveItem(at: home, to: staging.appendingPathComponent("replaced")) }
        }
        try attempt { try fm.moveItem(at: ready, to: home) }
    }

    /// 删一个方向。先整个移进 `.staging/` 再删:引擎不会读到删了一半的模型。
    public static func remove(_ id: String, from root: URL) throws {
        guard BergamotModelCatalog.packs[id] != nil else { return }
        let fm = FileManager.default
        let home = root.appendingPathComponent(id)
        guard fm.fileExists(atPath: home.path) else { return }
        let staging = root.appendingPathComponent(stagingName)
        let parked = staging.appendingPathComponent("\(id)-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.moveItem(at: home, to: parked)
        try fm.removeItem(at: parked)
    }

    /// 清掉上次没下完就退出的残留。只在没有下载在跑时调。
    public static func sweepStaging(in root: URL) {
        let staging = root.appendingPathComponent(stagingName)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? [] {
            _ = FileIO.remove(staging.appendingPathComponent(name))
        }
    }

    private func attempt(_ body: () throws -> Void) throws {
        do { try body() } catch { throw Failure.disk("\(error)") }
    }

    private func verify(_ url: URL, size: Int64, sha256: String) throws {
        let name = url.lastPathComponent
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            var total: Int64 = 0
            // 读出来的块是自动释放的,每块套一个池,不然整个文件留在内存里直到这段任务结束。
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                total += Int64(chunk.count)
                return true
            }) {}
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard total == size, hex == sha256 else { throw Failure.corrupted("\(name): \(total) bytes, sha256 \(hex)") }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.disk("\(error)")
        }
    }

    /// 模型随时能重新下载,不进 Time Machine。
    private func excludeRootFromBackup() {
        var url = root
        guard (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        _ = FileIO.attempt("exclude from backup", url) { try url.setResourceValues(values) }
    }
}

/// `debug/translation-models` 的动作,语言是歌词的语言代码。
public enum TranslationModelsDebugAction: Equatable, Sendable {
    /// 摊开 / 收起模型那一行;`all` 连同「更多语言」,nil = 不动它。
    case expand(Bool, all: Bool?)
    case download(String)
    case cancel(String)
    case remove(String)
}
