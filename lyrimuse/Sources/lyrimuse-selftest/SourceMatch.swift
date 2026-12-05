import Foundation

/// 源码契约的宽松比对:源码和片段都把连续空白(空格、Tab、换行)压成一个空格,片段再去掉首尾空白,然后按字节找。
/// 缩进、断行变了不算违约 —— 给视图多套一层、整段缩进变了,钉着原文的断言不该红。要判「单独一行」「行首」这类版式的
/// 别用它,还用 contains / range(of:)。片段压完是空的返回 false。
func sourceHas<S: StringProtocol>(_ text: S, _ snippet: String) -> Bool {
    let needle = collapsedWhitespace(snippet.utf8, trim: true)
    guard !needle.isEmpty else { return false }
    return SourceMatchCache.shared.collapsed(String(text)).withUnsafeBufferPointer { hay in
        needle.withUnsafeBufferPointer { p in
            hay.count >= p.count && memmem(hay.baseAddress, hay.count, p.baseAddress, p.count) != nil
        }
    }
}

/// 把连续的空格 / Tab / 换行压成一个空格。trim 时去掉首尾空白。
private func collapsedWhitespace<C: Collection>(_ bytes: C, trim: Bool) -> [UInt8] where C.Element == UInt8 {
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count)
    var pendingSpace = false
    for b in bytes {
        if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
            pendingSpace = true
            continue
        }
        if pendingSpace && !(trim && out.isEmpty) { out.append(0x20) }
        pendingSpace = false
        out.append(b)
    }
    if pendingSpace && !trim { out.append(0x20) }
    return out
}

/// 同一份源码文本压一次就记住:一个文件常被同一段里几十条断言比对。按字节长度分桶、桶里逐字节比;
/// 别拿 String 当字典键:整篇文本的哈希和相等比较要按 Unicode 规范化走一遍。见 15 章决策 154。
private final class SourceMatchCache: @unchecked Sendable {
    static let shared = SourceMatchCache()
    private let lock = NSLock()
    private var memo: [Int: [(text: String, collapsed: [UInt8])]] = [:]

    func collapsed(_ text: String) -> [UInt8] {
        var text = text
        return text.withUTF8 { bytes in
            lock.lock()
            defer { lock.unlock() }
            for var entry in memo[bytes.count] ?? [] {
                let same = entry.text.withUTF8 { $0.count == bytes.count && memcmp($0.baseAddress, bytes.baseAddress, bytes.count) == 0 }
                if same { return entry.collapsed }
            }
            let value = collapsedWhitespace(bytes, trim: false)
            memo[bytes.count, default: []].append((String(decoding: bytes, as: UTF8.self), value))
            return value
        }
    }
}

/// 片段在源码里出现几次,比对口径同 sourceHas(不重叠地数)。片段压完是空的返回 0。
func sourceCount<S: StringProtocol>(_ text: S, _ snippet: String) -> Int {
    let needle = collapsedWhitespace(snippet.utf8, trim: true)
    guard !needle.isEmpty else { return 0 }
    return SourceMatchCache.shared.collapsed(String(text)).withUnsafeBufferPointer { hay in
        needle.withUnsafeBufferPointer { p in
            var count = 0
            var offset = 0
            while offset + p.count <= hay.count,
                  let hit = memmem(hay.baseAddress! + offset, hay.count - offset, p.baseAddress, p.count) {
                count += 1
                offset = hay.baseAddress!.distance(to: hit.assumingMemoryBound(to: UInt8.self)) + p.count
            }
            return count
        }
    }
}

/// 从 `signature` 起、到它之后第一个 `{` 配对的 `}` 为止的那一段(含两头);找不到返回空串。按括号配对、不看缩进:
/// 函数挪进别的类型、外面多套一层,切出来的还是同一段。字符串字面量里的括号不另作处理。
/// 按 UTF-8 字节找、按字节配对(`{` `}` 不会出现在多字节字符中间)。别改回逐字符走:debug 构建下慢几十倍。见 15 章决策 154。
func sourceBody<S: StringProtocol>(_ signature: String, in text: S) -> String {
    var text = String(text), signature = signature
    return text.withUTF8 { hay in
        signature.withUTF8 { needle -> String in
            guard !needle.isEmpty, hay.count >= needle.count,
                  let hit = memmem(hay.baseAddress, hay.count, needle.baseAddress, needle.count) else { return "" }
            let start = hay.baseAddress!.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            guard let open = hay[start...].firstIndex(of: UInt8(ascii: "{")) else { return "" }
            var depth = 0
            for i in open ..< hay.count {
                if hay[i] == UInt8(ascii: "{") {
                    depth += 1
                } else if hay[i] == UInt8(ascii: "}") {
                    depth -= 1
                    if depth == 0 { return String(decoding: UnsafeBufferPointer(rebasing: hay[start ... i]), as: UTF8.self) }
                }
            }
            return ""
        }
    }
}

/// App 与 Core 两个目标(`Sources/lyrimuse`、`Sources/LyrimuseCore`)的代码里 `snippet` 出现在哪:一处一条「目录/相对路径」,
/// 按路径排序。先剥掉 `//` 开头的注释行,比对口径同 sourceCount。钉「这个读取器只在后台那一处被读」用:
/// 主线程上再冒出一处同步读,这份清单就多一条。
func appCodeOccurrences(of snippet: String) -> [String] {
    var hits: [String] = []
    for file in appCodeFiles where sourceBytes(file.text, contain: snippet) {
        let code = strippingCommentLines(file.text)
        hits += Array(repeating: file.label, count: sourceCount(code, snippet))
    }
    return hits.sorted()
}

/// App 与 Core 两个目标的全部 `.swift`(「目录/相对路径」和全文),进程里第一次用到时读一遍,之后各次
/// `appCodeOccurrences` 共用。见 15 章决策 154。
private let appCodeFiles: [(label: String, text: String)] = {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var files: [(label: String, text: String)] = []
    for dir in ["lyrimuse", "LyrimuseCore"] {
        let root = sources.appendingPathComponent(dir)
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { continue }
        for case let rel as String in walker where rel.hasSuffix(".swift") {
            guard let text = try? String(contentsOfFile: root.appendingPathComponent(rel).path, encoding: .utf8) else { continue }
            files.append(("\(dir)/\(rel)", text))
        }
    }
    return files
}()

/// 去掉整行注释(行首空白之后是 `//` 的行),其余行原样用 `\n` 拼回。结果跟
/// `text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")`
/// 一样,按字节切行、判行首:逐字符切整篇在 debug 构建下慢几十倍。行首空白里有非 ASCII 字符、`//` 后面紧跟非 ASCII 字符的行,
/// 以及带 `\r` 的整篇,照上面那句逐字符判(组合附加符、CRLF 按字符算时结果不同)。见 15 章决策 154。
func strippingCommentLines<S: StringProtocol>(_ text: S) -> String {
    var source = String(text)
    func slowIsComment(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    if sourceBytes(source, contain: "\r") {
        return source.split(separator: "\n", omittingEmptySubsequences: false).filter { !slowIsComment($0) }.joined(separator: "\n")
    }
    return source.withUTF8 { bytes -> String in
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var kept = false
        var start = 0
        while start <= bytes.count {
            let end = start < bytes.count
                ? memchr(bytes.baseAddress! + start, 0x0A, bytes.count - start)
                    .map { bytes.baseAddress!.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? bytes.count
                : bytes.count
            var i = start
            while i < end, bytes[i] == 0x20 || bytes[i] == 0x09 { i += 1 }
            let comment: Bool
            if (i < end && bytes[i] >= 0x80) || (i + 2 < end && bytes[i] == 0x2F && bytes[i + 1] == 0x2F && bytes[i + 2] >= 0x80) {
                comment = slowIsComment(Substring(String(decoding: UnsafeBufferPointer(rebasing: bytes[start ..< end]), as: UTF8.self)))
            } else {
                comment = i + 1 < end && bytes[i] == 0x2F && bytes[i + 1] == 0x2F
            }
            if !comment {
                if kept { out.append(0x0A) }
                out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start ..< end]))
                kept = true
            }
            start = end + 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
