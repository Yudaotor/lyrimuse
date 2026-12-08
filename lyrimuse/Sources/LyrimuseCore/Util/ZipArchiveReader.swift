import Compression
import Foundation

/// 只读的 ZIP 解包:按中央目录列条目,逐个解出(存储 / Deflate 两种方法)。给 ListenBrainz 导出包用(Python `zipfile` 写的,
/// `ZIP_DEFLATED`)。不认 ZIP64、加密、分卷:遇到就当读不了(调用方退回别的取法)。
public struct ZipArchiveReader {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let method: UInt16
        public let compressedSize: Int
        public let uncompressedSize: Int
        let localHeaderOffset: Int
        let flags: UInt16
    }

    public enum ZipError: Error, Equatable {
        case notZip
        case unsupported(String)
        case corrupt(String)
    }

    private let data: Data
    public let entries: [Entry]

    /// 解出单个条目的上限(防坏包里写着离谱的大小把内存撑爆)。
    public static let maxEntrySize = 512 * 1024 * 1024

    public init(data: Data) throws {
        self.data = data
        self.entries = try Self.readCentralDirectory(data)
    }

    private static func u16(_ d: Data, _ at: Int) -> UInt16? {
        guard at >= 0, at + 2 <= d.count else { return nil }
        let i = d.startIndex + at
        return UInt16(d[i]) | UInt16(d[i + 1]) << 8
    }

    private static func u32(_ d: Data, _ at: Int) -> UInt32? {
        guard at >= 0, at + 4 <= d.count else { return nil }
        let i = d.startIndex + at
        return UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
    }

    private static func readCentralDirectory(_ d: Data) throws -> [Entry] {
        // 中央目录结尾记录(EOCD)在末尾 22 字节起往前,最多再隔一段 65535 字节的注释。
        guard d.count >= 22 else { throw ZipError.notZip }
        var eocd = -1
        let lowest = max(0, d.count - 22 - 65_535)
        var at = d.count - 22
        while at >= lowest {
            if u32(d, at) == 0x0605_4b50 { eocd = at; break }
            at -= 1
        }
        guard eocd >= 0, let count = u16(d, eocd + 10), let cdSize = u32(d, eocd + 12), let cdOffset = u32(d, eocd + 16)
        else { throw ZipError.notZip }
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw ZipError.unsupported("zip64") }
        var entries: [Entry] = []
        var p = Int(cdOffset)
        for _ in 0..<Int(count) {
            guard u32(d, p) == 0x0201_4b50, let flags = u16(d, p + 8), let method = u16(d, p + 10),
                  let csize = u32(d, p + 20), let usize = u32(d, p + 24), let nameLen = u16(d, p + 28),
                  let extraLen = u16(d, p + 30), let commentLen = u16(d, p + 32), let local = u32(d, p + 42),
                  p + 46 + Int(nameLen) <= d.count
            else { throw ZipError.corrupt("central directory") }
            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF || local == 0xFFFF_FFFF { throw ZipError.unsupported("zip64") }
            let start = d.startIndex + p + 46
            let name = String(decoding: d[start..<(start + Int(nameLen))], as: UTF8.self)
            entries.append(Entry(name: name, method: method, compressedSize: Int(csize), uncompressedSize: Int(usize),
                                 localHeaderOffset: Int(local), flags: flags))
            p += 46 + Int(nameLen) + Int(extraLen) + Int(commentLen)
        }
        return entries
    }

    /// 解出一个条目的内容。
    public func extract(_ entry: Entry) throws -> Data {
        if entry.flags & 0x1 != 0 { throw ZipError.unsupported("encrypted") }
        guard entry.uncompressedSize <= Self.maxEntrySize else { throw ZipError.unsupported("too large") }
        let p = entry.localHeaderOffset
        guard Self.u32(data, p) == 0x0403_4b50, let nameLen = Self.u16(data, p + 26), let extraLen = Self.u16(data, p + 28)
        else { throw ZipError.corrupt("local header") }
        let begin = p + 30 + Int(nameLen) + Int(extraLen)
        guard begin + entry.compressedSize <= data.count else { throw ZipError.corrupt("truncated") }
        let start = data.startIndex + begin
        let compressed = data[start..<(start + entry.compressedSize)]
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { throw ZipError.corrupt("stored size") }
            return Data(compressed)
        case 8:
            if entry.uncompressedSize == 0 { return Data() }
            var out = Data(count: entry.uncompressedSize)
            let written = out.withUnsafeMutableBytes { dst -> Int in
                compressed.withUnsafeBytes { src -> Int in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                          let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    // COMPRESSION_ZLIB 是不带 zlib 头的裸 Deflate(RFC 1951),正是 ZIP 方法 8 的格式。
                    return compression_decode_buffer(d, entry.uncompressedSize, s, entry.compressedSize, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.uncompressedSize else { throw ZipError.corrupt("inflate") }
            return out
        default:
            throw ZipError.unsupported("method \(entry.method)")
        }
    }
}
