import Foundation

/// 把要交给系统的内容压到系统收得下的大小。编码后超过约 4096 字节系统会丢掉整次更新、不报错,画面停在上一句。
public enum LiveActivityPayload {
    /// 编码后最多这么多字节,给系统自己加的附带信息留了余量。
    public static let limit = 4_000

    public static func size(_ state: LiveActivityState) -> Int {
        (try? JSONEncoder().encode(state).count) ?? .max
    }

    /// 超了就依次去掉:后面的句子(从最远的减起)、前面的句子(从最远的减起)、副行、按卡片分好行的整句,
    /// 还超就把剩下的字越截越短。画面上最要紧的当前这一句留到最后。
    public static func fitted(_ state: LiveActivityState) -> LiveActivityState {
        var out = state
        func fits() -> Bool { size(out) <= limit }
        if fits() { return out }
        while let after = out.after, !after.isEmpty {
            out.after = after.dropLast()
            if fits() { return out }
        }
        while let before = out.before, !before.isEmpty {
            out.before = Array(before.dropFirst())
            if fits() { return out }
        }
        // 留空串不留 nil:版式按「这首有副行」留的那一行还在。
        if out.sub != nil { out.sub = "" }
        if out.pillSub != nil { out.pillSub = "" }
        if fits() { return out }
        out.full = nil
        out.fullSize = nil
        if fits() { return out }
        for bytes in [256, 128, 64, 32, 16] {
            func cut(_ text: inout String) { text = prefix(text, bytes: bytes) }
            cut(&out.title)
            cut(&out.artist)
            cut(&out.line)
            for k in out.rows.indices { cut(&out.rows[k].text) }
            if fits() { return out }
        }
        return out
    }

    /// 从头取不超过 `bytes` 个 UTF-8 字节,不切开一个字;头一个字自己就放不下时才切它后面叠的符号。
    /// 引号、反斜杠、控制字符编码后更长,按编码后的长度算。
    static func prefix(_ text: String, bytes: Int) -> String {
        func size(_ s: Unicode.Scalar) -> Int { s.value < 0x20 ? 6 : s == "\"" || s == "\\" || s == "/" ? 2 : String(s).utf8.count }
        var total = 0
        var end = text.startIndex
        while end < text.endIndex {
            let next = text.index(after: end)
            total += text[end..<next].unicodeScalars.reduce(0) { $0 + size($1) }
            if total > bytes { break }
            end = next
        }
        if end > text.startIndex || text.isEmpty { return String(text[..<end]) }
        var out = String.UnicodeScalarView()
        total = 0
        for s in text.unicodeScalars {
            total += size(s)
            if total > bytes { break }
            out.append(s)
        }
        return String(out)
    }
}
