import Foundation

/// 玻璃控件闸(AGENTS.md「设置及相关界面的改动优先用液态玻璃」那条)的扫描器:App target 里没有任何样式落到身上的
/// `Button` / `Picker` / `Menu`。macOS 26 上不写样式的按钮画成灰色平底,跟旁边的玻璃件不是一套。
///
/// 一颗控件算有样式:
/// - 自己或某层外围容器的修饰链里挂了样式(`settingsGlassButtons`、`buttonStyle(` 这类,或定义体里挂样式的
///   `extension View` 函数 / `ViewModifier`,由扫描自动认出);
/// - 在系统菜单类闭包里(`contextMenu`、`alert`、`toolbar`、`Menu` 的内容…),那里由系统画;
/// - 放进了自带玻璃的插槽:`SettingsRow` / `SettingsSubRow`,或定义里给 `@ViewBuilder` 参数挂了按钮样式的视图 / 函数(自动认出);
/// - `let x = Button(…)` 之后同一作用域里给 `x` 挂了样式。
/// 往外找到函数、计算属性或视图 `body` 的边界还没有样式时,去它的每个调用点接着找,全部调用点都有样式才算。
/// 不认识的写法宁可报出来:确实要原生样子的,加进 `exceptions` 并写明理由。
enum GlassControlGate {
    enum Kind: String, CaseIterable { case button = "Button", picker = "Picker", menu = "Menu" }

    struct Exception {
        let file: String
        let lineContains: String
        let reason: String
    }

    static let exceptions: [Exception] = [
        Exception(file: "UI/RecentListensPanel.swift", lineContains: "L10n.t(\"上一页\")",
                  reason: "歌词窗口播放记录铺在封面模糊图上时翻页保持系统按钮,玻璃压在封面上读不出边(07 章决策 153)"),
        Exception(file: "UI/RecentListensPanel.swift", lineContains: "L10n.t(\"下一页\")",
                  reason: "同上一行(07 章决策 153)"),
    ]

    /// 这些调用的闭包里的控件由系统画(菜单项、弹窗按钮、工具栏),不挂玻璃。
    static let systemContainers: Set<String> = [
        "Menu", "contextMenu", "actionContextMenu", "alert", "confirmationDialog", "toolbar", "ToolbarItem", "ToolbarItemGroup",
        "CommandMenu", "CommandGroup", "commands", "swipeActions", "MenuBarExtra", "dialogSuppressionToggle",
        "accessibilityActions", "trackAppLinksMenu", "ChartRowContextMenu", "settingsIconMenu",
    ]

    static let glassSlots: Set<String> = ["SettingsRow", "SettingsSubRow"]

    static let styleNames: [Kind: [String]] = [
        .button: ["buttonStyle", "settingsGlassButtons", "settingsProminentGlassButton"],
        .picker: ["pickerStyle"],
        .menu: ["menuStyle", "settingsGlassMenu", "settingsGlassMenuCapsule"],
    ]

    struct Result {
        var scanned = 0
        var offenders: [String] = []
        var glassModifiers: [String] = []
        var slots: [String] = []
    }

    static func load(appSources: URL) -> [SourceFile] {
        var files: [SourceFile] = []
        if let e = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
            for case let url as URL in e where url.pathExtension == "swift" {
                guard let data = try? Data(contentsOf: url) else { continue }
                let rel = url.path.replacingOccurrences(of: appSources.path + "/", with: "")
                files.append(SourceFile(rel: rel, raw: [UInt8](data)))
            }
        }
        files.sort { $0.rel < $1.rel }
        return files
    }

    static func scan(files: [SourceFile]) -> Result {
        let scanner = Walker(files: files)
        var result = Result()
        result.scanned = files.count
        result.glassModifiers = scanner.glassModifiers.sorted()
        result.slots = scanner.slots.sorted()
        result.offenders = scanner.offenders()
        return result
    }

    // MARK: - 源文件:去掉注释和字面量内容,建括号树

    final class SourceFile {
        let rel: String
        let raw: [UInt8]
        let s: [UInt8]
        var opens: [Int] = []
        var closeOf: [Int] = []
        var parent: [Int] = []
        var closePositions: [Int] = []
        var closeOpenIndex: [Int] = []
        var calleeCache: [Int: String] = [:]
        var boundaryCache: [Int: String?] = [:]
        var chainCache: [Int: ChainInfo] = [:]

        init(rel: String, raw: [UInt8]) {
            self.rel = rel
            self.raw = raw
            self.s = SourceFile.strip(raw)
            let n = s.count
            var count = 0
            s.withUnsafeBufferPointer { p in
                var i = 0
                while i < n {
                    let c = p[i]
                    if c == 0x28 || c == 0x7B || c == 0x5B { count += 1 }
                    i += 1
                }
            }
            var opens = [Int](repeating: 0, count: count)
            var closeOf = [Int](repeating: n, count: count)
            var parent = [Int](repeating: -1, count: count)
            var closePositions = [Int](repeating: 0, count: count)
            var closeOpenIndex = [Int](repeating: 0, count: count)
            var stack = [Int](repeating: 0, count: count + 1)
            var depth = 0, next = 0, closed = 0
            s.withUnsafeBufferPointer { p in
                opens.withUnsafeMutableBufferPointer { opens in
                    closeOf.withUnsafeMutableBufferPointer { closeOf in
                        parent.withUnsafeMutableBufferPointer { parent in
                            closePositions.withUnsafeMutableBufferPointer { cp in
                                closeOpenIndex.withUnsafeMutableBufferPointer { co in
                                    stack.withUnsafeMutableBufferPointer { stack in
                                        var i = 0
                                        while i < n {
                                            let c = p[i]
                                            i += 1
                                            if c == 0x28 || c == 0x7B || c == 0x5B {
                                                parent[next] = depth > 0 ? stack[depth - 1] : -1
                                                stack[depth] = next
                                                depth += 1
                                                opens[next] = i - 1
                                                next += 1
                                            } else if (c == 0x29 || c == 0x7D || c == 0x5D) && depth > 0 {
                                                depth -= 1
                                                let top = stack[depth]
                                                closeOf[top] = i - 1
                                                cp[closed] = i - 1
                                                co[closed] = top
                                                closed += 1
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            self.opens = opens
            self.closeOf = closeOf
            self.parent = parent
            self.closePositions = Array(closePositions[0..<closed])
            self.closeOpenIndex = Array(closeOpenIndex[0..<closed])
        }

        /// 注释换成空格、字面量内容换成 `x`(换行保留,行号不变),非 ASCII 字节换成 `x`。
        static func strip(_ input: [UInt8]) -> [UInt8] {
            var out = input
            input.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { out in
                    stripInto(src, out)
                }
            }
            return out
        }

        private static func stripInto(_ src: UnsafeBufferPointer<UInt8>, _ out: UnsafeMutableBufferPointer<UInt8>) {
            let n = src.count
            func blank(_ a: Int, _ b: Int, _ ch: UInt8) {
                var k = a
                let e = min(b, n)
                while k < e {
                    if out[k] != 0x0A { out[k] = ch }
                    k += 1
                }
            }
            func hashes(_ at: Int) -> Int {
                var k = at
                while k < n && src[k] == 0x23 { k += 1 }
                return k - at
            }
            /// 普通字面量里的 `\(…)`:跳到配对的右括号后面,里面的短字面量一并跳过。
            func skipInterpolation(_ at: Int) -> Int {
                var depth = 0
                var k = at
                while k < n {
                    let c = src[k]
                    if c == 0x28 { depth += 1 } else if c == 0x29 {
                        depth -= 1
                        if depth == 0 { return k + 1 }
                    } else if c == 0x22 {
                        k += 1
                        while k < n && src[k] != 0x22 && src[k] != 0x0A {
                            if src[k] == 0x5C { k += 1 }
                            k += 1
                        }
                    } else if c == 0x0A { return k }
                    k += 1
                }
                return n
            }
            var i = 0
            while i < n {
                let c = src[i]
                if c >= 0x80 { out[i] = 0x78; i += 1; continue }
                if c != 0x2F && c != 0x22 && c != 0x23 { i += 1; continue }
                if c == 0x2F && i + 1 < n && src[i + 1] == 0x2F {
                    var j = i
                    while j < n && src[j] != 0x0A { j += 1 }
                    blank(i, j, 0x20)
                    i = j
                    continue
                }
                if c == 0x2F && i + 1 < n && src[i + 1] == 0x2A {
                    var depth = 0
                    var j = i
                    while j < n {
                        if j + 1 < n && src[j] == 0x2F && src[j + 1] == 0x2A { depth += 1; j += 2; continue }
                        if j + 1 < n && src[j] == 0x2A && src[j + 1] == 0x2F {
                            depth -= 1
                            j += 2
                            if depth == 0 { break }
                            continue
                        }
                        j += 1
                    }
                    blank(i, j, 0x20)
                    i = j
                    continue
                }
                if c == 0x22 || (c == 0x23 && i + 1 < n && (src[i + 1] == 0x22 || src[i + 1] == 0x23)) {
                    let h = hashes(i)
                    let q = i + h
                    guard q < n && src[q] == 0x22 else { i = q; continue }
                    let multi = q + 2 < n && src[q + 1] == 0x22 && src[q + 2] == 0x22
                    let start = q + (multi ? 3 : 1)
                    var k = start
                    var end = n
                    while k < n {
                        let d = src[k]
                        if h == 0 && d == 0x5C {
                            k = (k + 1 < n && src[k + 1] == 0x28) ? skipInterpolation(k + 1) : k + 2
                            continue
                        }
                        if !multi && d == 0x0A { end = k; break }
                        if d == 0x22 {
                            if multi {
                                if k + 2 < n && src[k + 1] == 0x22 && src[k + 2] == 0x22 && hashes(k + 3) >= h { end = k; break }
                            } else if hashes(k + 1) >= h { end = k; break }
                        }
                        k += 1
                    }
                    blank(start, end, 0x78)
                    i = end >= n ? n : end + (multi ? 3 : 1) + h
                    continue
                }
                i += 1
            }
        }

        static func isWord(_ c: UInt8) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
        }

        static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x09 || c == 0x0D }

        func skipSpace(_ at: Int) -> Int {
            var k = at
            while k < s.count && SourceFile.isSpace(s[k]) { k += 1 }
            return k
        }

        func skipSpaceBack(_ at: Int) -> Int {
            var k = at
            while k >= 0 && SourceFile.isSpace(s[k]) { k -= 1 }
            return k
        }

        /// 以 `at` 结尾的标识符(`at` 是最后一个字符)。
        func wordEnding(at: Int) -> (String, Int) {
            var k = at
            while k >= 0 && SourceFile.isWord(s[k]) { k -= 1 }
            return (String(decoding: s[(k + 1)..<(at + 1)], as: UTF8.self), k + 1)
        }

        func wordStarting(at: Int) -> String {
            var k = at
            while k < s.count && SourceFile.isWord(s[k]) { k += 1 }
            return String(decoding: s[at..<k], as: UTF8.self)
        }

        func text(_ a: Int, _ b: Int) -> String {
            String(decoding: s[max(0, a)..<min(b, s.count)], as: UTF8.self)
        }

        func line(of pos: Int) -> Int {
            var count = 1
            s.withUnsafeBufferPointer { p in
                var k = 0
                let e = min(pos, p.count)
                while k < e {
                    if p[k] == 0x0A { count += 1 }
                    k += 1
                }
            }
            return count
        }

        func rawLine(_ number: Int) -> String {
            var current = 1
            var start = 0
            for k in 0..<raw.count {
                if current == number { start = k; break }
                if raw[k] == 0x0A { current += 1 }
            }
            var end = start
            while end < raw.count && raw[end] != 0x0A { end += 1 }
            return String(decoding: raw[start..<end], as: UTF8.self)
        }

        func openIndex(ofClose pos: Int) -> Int? {
            var lo = 0, hi = closePositions.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if closePositions[mid] < pos { lo = mid + 1 } else { hi = mid }
            }
            return lo < closePositions.count && closePositions[lo] == pos ? closeOpenIndex[lo] : nil
        }

        /// 包住 `pos` 的最内层括号(开括号的序号),没有时 -1。
        func innermost(_ pos: Int) -> Int {
            var lo = 0, hi = opens.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if opens[mid] < pos { lo = mid + 1 } else { hi = mid }
            }
            var o = lo - 1
            while o >= 0 && closeOf[o] < pos { o = parent[o] }
            return o
        }

        /// 开括号 `o` 属于哪个调用:`Menu {`、`.contextMenu {`、`SettingsRow(`、`foo(x) {`、`label: {`(跳过参数标签)。
        func callee(_ o: Int) -> String {
            if let c = calleeCache[o] { return c }
            var k = skipSpaceBack(opens[o] - 1)
            if k >= 0 && s[k] == 0x3A {
                let (_, start) = wordEnding(at: skipSpaceBack(k - 1))
                k = start - 1
                while k >= 0 && (SourceFile.isSpace(s[k]) || s[k] == 0x2C) { k -= 1 }
            }
            if k >= 0 && s[k] == 0x29, let open = openIndex(ofClose: k) {
                k = skipSpaceBack(opens[open] - 1)
            }
            let name = k >= 0 ? wordEnding(at: k).0 : ""
            calleeCache[o] = name
            return name
        }

        static let boundaryRegex = try! NSRegularExpression(pattern:
            #"(?:var\s+(\w+)\s*:[^{}=;]*|func\s+(\w+)[^{};]*|init\s*\([^{}]*\)[^{}]*|(?:struct|class|enum|extension)\s+(\w+)[^{}]*)$"#)

        /// `{` 是不是函数 / 计算属性 / 类型的定义体:是就给名字(类型带 `TYPE:` 前缀、构造器叫 `init`)。
        func boundary(_ o: Int) -> String? {
            if let c = boundaryCache[o] { return c }
            var r: String?
            let p = opens[o]
            if s[p] == 0x7B {
                let end = skipSpaceBack(p - 1) + 1
                let prefix = text(p - 300, end)
                let ns = prefix as NSString
                if let m = SourceFile.boundaryRegex.firstMatch(in: prefix, range: NSRange(location: 0, length: ns.length)) {
                    for g in 1...3 where m.range(at: g).location != NSNotFound {
                        let name = ns.substring(with: m.range(at: g))
                        r = g == 3 ? "TYPE:" + name : name
                    }
                    if r == nil { r = "init" }
                }
            }
            boundaryCache[o] = r
            return r
        }

        func ownerType(_ pos: Int) -> String? {
            var o = innermost(pos)
            while o >= 0 {
                if let b = boundary(o), b.hasPrefix("TYPE:") { return String(b.dropFirst(5)) }
                o = parent[o]
            }
            return nil
        }

        struct ChainInfo {
            var names: [String] = []
            var text = ""
        }

        /// 闭括号 `e` 后面的修饰链:先跳过尾随闭包,再收 `.name(…)` / `.name { … }`(跨 `#if` 行)。
        func chain(_ e: Int) -> ChainInfo {
            if let c = chainCache[e] { return c }
            var info = ChainInfo()
            var k = e + 1
            var first = true
            let n = s.count
            while k < n {
                var j = skipSpace(k)
                if first {
                    if j < n && s[j] == 0x7B {
                        k = closeOf[openIndexAt(j)] + 1
                        continue
                    }
                    if j < n && SourceFile.isWord(s[j]) {
                        let w = wordStarting(at: j)
                        var t = skipSpace(j + w.utf8.count)
                        if t < n && s[t] == 0x3A {
                            t = skipSpace(t + 1)
                            if t < n && s[t] == 0x7B {
                                k = closeOf[openIndexAt(t)] + 1
                                continue
                            }
                        }
                    }
                }
                while j < n && s[j] == 0x23 {
                    while j < n && s[j] != 0x0A { j += 1 }
                    j = skipSpace(j)
                }
                guard j + 1 < n && s[j] == 0x2E && SourceFile.isWord(s[j + 1]) else { break }
                first = false
                let name = wordStarting(at: j + 1)
                info.names.append(name)
                info.text += " " + name
                k = j + 1 + name.utf8.count
                let a = skipSpace(k)
                if a < n && (s[a] == 0x28 || s[a] == 0x7B) {
                    let close = closeOf[openIndexAt(a)]
                    info.text += text(a, close + 1)
                    k = close + 1
                    if s[a] == 0x28 {
                        let b = skipSpace(k)
                        if b < n && s[b] == 0x7B { k = closeOf[openIndexAt(b)] + 1 }
                    }
                }
            }
            chainCache[e] = info
            return info
        }

        func openIndexAt(_ pos: Int) -> Int {
            var lo = 0, hi = opens.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if opens[mid] < pos { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        /// `needle` 作为整词出现的位置(前面不是字母数字下划线,`noDotBefore` 时前面也不是 `.`)。
        func wordOccurrences(_ needle: String, noDotBefore: Bool) -> [Int] {
            var hits: [Int] = []
            let pat = Array(needle.utf8)
            s.withUnsafeBufferPointer { h in
                pat.withUnsafeBufferPointer { p in
                    var from = 0
                    while from + p.count <= h.count {
                        guard let hit = memmem(h.baseAddress! + from, h.count - from, p.baseAddress!, p.count) else { break }
                        let at = h.baseAddress!.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                        let before: UInt8 = at > 0 ? h[at - 1] : 0x20
                        let after: UInt8 = at + p.count < h.count ? h[at + p.count] : 0x20
                        if !SourceFile.isWord(before) && !(noDotBefore && before == 0x2E) && !SourceFile.isWord(after) {
                            hits.append(at)
                        }
                        from = at + 1
                    }
                }
            }
            return hits
        }

        func isDeclaration(at pos: Int) -> Bool {
            let k = skipSpaceBack(pos - 1)
            guard k >= 0 else { return false }
            let word = wordEnding(at: k).0
            return ["var", "func", "struct", "let", "class", "enum", "extension"].contains(word)
        }
    }

    // MARK: - 扫描

    final class Walker {
        let files: [SourceFile]
        var glassModifiers: Set<String> = []
        var slots: Set<String> = []
        var memo: [String: Bool] = [:]

        static let styleTokens = ["settingsGlassButtons(", "settingsProminentGlassButton(", "buttonStyle(",
                                  "settingsGlassMenu", "menuStyle(", "pickerStyle("]
        static let buttonStyleTokens = ["settingsGlassButtons(", "buttonStyle(", "settingsProminentGlassButton("]

        init(files: [SourceFile]) {
            self.files = files
            collectGlassModifiers()
            collectSlots()
        }

        func contains(_ f: SourceFile, _ a: Int, _ b: Int, any tokens: [String]) -> Bool {
            let body = f.text(a, b)
            return tokens.contains { body.contains($0) }
        }

        /// 定义体里挂样式的 `extension View` 函数和 `ViewModifier`:修饰链里出现它们就算有样式。
        func collectGlassModifiers() {
            let funcRe = try! NSRegularExpression(pattern: #"func\s+(\w+)[^{]*\{"#)
            let modRe = try! NSRegularExpression(pattern: #"struct\s+(\w+)\s*(?:<[^>]*>)?\s*:\s*ViewModifier\s*\{"#)
            for f in files {
                let hasExtension = bytesHave(f.s, "extension View")
                let hasModifier = bytesHave(f.s, "ViewModifier")
                guard hasExtension || hasModifier else { continue }
                let str = String(decoding: f.s, as: UTF8.self)
                let range = NSRange(location: 0, length: (str as NSString).length)
                if hasExtension {
                    for m in funcRe.matches(in: str, range: range) {
                        let brace = m.range.location + m.range.length - 1
                        let o = f.openIndexAt(brace)
                        guard o < f.opens.count, f.opens[o] == brace, f.ownerType(brace + 1) == "View" else { continue }
                        if contains(f, brace, f.closeOf[o], any: Walker.styleTokens) {
                            glassModifiers.insert((str as NSString).substring(with: m.range(at: 1)))
                        }
                    }
                }
                if hasModifier {
                    for m in modRe.matches(in: str, range: range) {
                        let brace = m.range.location + m.range.length - 1
                        let o = f.openIndexAt(brace)
                        guard o < f.opens.count, f.opens[o] == brace else { continue }
                        if contains(f, brace, f.closeOf[o], any: Walker.styleTokens) {
                            glassModifiers.insert((str as NSString).substring(with: m.range(at: 1)))
                        }
                    }
                }
            }
        }

        /// 自带玻璃的插槽:`@ViewBuilder` 参数在定义体里被调用(`name()`,或带一个不嵌套的尾随闭包 `name { … }`)、
        /// 紧接着(同一个表达式里)挂了按钮样式的视图 / 函数。
        func collectSlots() {
            let declRe = try! NSRegularExpression(pattern: #"(?:func|struct)\s+(\w+)[^{]*\{"#)
            let paramRe = try! NSRegularExpression(pattern: #"@ViewBuilder\s+(?:(?:let|var)\s+)?(\w+)\s*:"#)
            for f in files where bytesHave(f.s, "@ViewBuilder") {
                let str = String(decoding: f.s, as: UTF8.self)
                let ns = str as NSString
                for m in declRe.matches(in: str, range: NSRange(location: 0, length: ns.length)) {
                    let brace = m.range.location + m.range.length - 1
                    let o = f.openIndexAt(brace)
                    guard o < f.opens.count, f.opens[o] == brace else { continue }
                    let end = f.closeOf[o]
                    guard contains(f, brace, end, any: Walker.buttonStyleTokens) else { continue }
                    let headAndTop = ns.substring(with: NSRange(location: m.range.location,
                                                                length: min(end, brace + 3000) - m.range.location))
                    guard headAndTop.contains("@ViewBuilder") else { continue }
                    let hns = headAndTop as NSString
                    let body = ns.substring(with: NSRange(location: brace, length: end - brace))
                    for p in paramRe.matches(in: headAndTop, range: NSRange(location: 0, length: hns.length)) {
                        let name = hns.substring(with: p.range(at: 1))
                        let useRe = try! NSRegularExpression(pattern:
                            #"(?<![\w.])"# + name + #"\s*(?:\(\s*\)|\{[^{}\n]*\})(?:(?!\n\s*\n)[\s\S]){0,400}?\.(?:settingsGlassButtons|buttonStyle|settingsProminentGlassButton)\("#)
                        if useRe.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) != nil {
                            slots.insert(ns.substring(with: m.range(at: 1)))
                            break
                        }
                    }
                }
            }
        }

        func styled(_ info: SourceFile.ChainInfo, _ kind: Kind) -> Bool {
            if styleNames[kind]!.contains(where: { info.text.contains($0) }) { return true }
            if info.names.contains(where: { glassModifiers.contains($0) }) { return true }
            return glassModifiers.contains { info.text.contains("modifier(" + $0) }
        }

        func covered(_ f: SourceFile, _ pos: Int, _ kind: Kind, _ depth: Int, _ seen: Set<String>) -> Bool {
            var o = f.innermost(pos)
            while o >= 0 {
                let ch = f.s[f.opens[o]]
                let callee = f.callee(o)
                if ch == 0x7B && systemContainers.contains(callee) { return true }
                if kind == .button && (glassSlots.contains(callee) || slots.contains(callee)) { return true }
                if let b = f.boundary(o) {
                    if b.hasPrefix("TYPE:") || depth > 5 { return false }
                    let key = "\(f.rel)#\(o)#\(kind.rawValue)"
                    if let r = memo[key] { return r }
                    memo[key] = false
                    let r = callSitesCovered(f, o, b, pos, kind, depth, seen)
                    memo[key] = r
                    return r
                }
                if styled(f.chain(f.closeOf[o]), kind) { return true }
                o = f.parent[o]
            }
            return false
        }

        func callSitesCovered(_ f: SourceFile, _ o: Int, _ b: String, _ pos: Int, _ kind: Kind, _ depth: Int,
                              _ seen: Set<String>) -> Bool {
            var sites: [(SourceFile, Int)] = []
            let own = f.opens[o]...f.closeOf[o]
            if b == "body" {
                guard let t = f.ownerType(pos), !seen.contains(t) else { return false }
                for g in files where bytesHave(g.s, t) {
                    for at in g.wordOccurrences(t, noDotBefore: true) where !g.isDeclaration(at: at) {
                        let next = g.skipSpace(at + t.utf8.count)
                        guard next < g.s.count, [0x28, 0x7B, 0x2E].contains(g.s[next]) else { continue }
                        sites.append((g, at))
                    }
                }
                return check(sites, kind, depth, seen.union([t]))
            }
            guard !seen.contains(b) else { return false }
            let local = f.wordOccurrences(b, noDotBefore: false).filter { !f.isDeclaration(at: $0) && !own.contains($0) }
            if local.isEmpty {
                for g in files where bytesHave(g.s, b) {
                    for at in g.wordOccurrences(b, noDotBefore: false) where !g.isDeclaration(at: at) {
                        if g === f && own.contains(at) { continue }
                        sites.append((g, at))
                    }
                }
            } else {
                sites = local.map { (f, $0) }
            }
            return check(sites, kind, depth, seen.union([b]))
        }

        func check(_ sites: [(SourceFile, Int)], _ kind: Kind, _ depth: Int, _ seen: Set<String>) -> Bool {
            guard !sites.isEmpty else { return false }
            for (g, at) in sites where !covered(g, at, kind, depth + 1, seen) { return false }
            return true
        }

        /// `let name = Button(…)` 之后同一作用域里 `name.` 挂了样式。
        func styledLocalBinding(_ f: SourceFile, _ at: Int, _ kind: Kind) -> Bool {
            var k = f.skipSpaceBack(at - 1)
            guard k >= 0 && f.s[k] == 0x3D else { return false }
            k = f.skipSpaceBack(k - 1)
            let (name, start) = f.wordEnding(at: k)
            guard !name.isEmpty, f.wordEnding(at: f.skipSpaceBack(start - 1)).0 == "let" else { return false }
            let scope = f.innermost(at)
            let end = scope >= 0 ? f.closeOf[scope] : f.s.count
            let rest = f.text(at, end)
            return styleNames[kind]!.contains { rest.contains(name + "." + $0) }
        }

        func offenders() -> [String] {
            var out: [String] = []
            for f in files {
                for kind in Kind.allCases where bytesHave(f.s, kind.rawValue) {
                    for at in f.wordOccurrences(kind.rawValue, noDotBefore: true) {
                        let open = f.skipSpace(at + kind.rawValue.utf8.count)
                        guard open < f.s.count else { continue }
                        let c = f.s[open]
                        guard c == 0x28 || (c == 0x7B && kind != .picker) else { continue }
                        if kind == .button && c == 0x28 {
                            let q = f.skipSpace(open + 1)
                            if q + 2 < f.s.count && f.s[q] == 0x22 && f.s[q + 1] == 0x22 && f.s[q + 2] != 0x22 { continue }
                        }
                        let e = f.closeOf[f.openIndexAt(open)]
                        if styled(f.chain(e), kind) { continue }
                        if styledLocalBinding(f, at, kind) { continue }
                        if covered(f, at, kind, 0, []) { continue }
                        let line = f.line(of: at)
                        let text = f.rawLine(line)
                        if exceptions.contains(where: { $0.file == f.rel && text.contains($0.lineContains) }) { continue }
                        out.append("\(f.rel):\(line) \(kind.rawValue)")
                    }
                }
            }
            return out
        }
    }

    static func bytesHave(_ bytes: [UInt8], _ needle: String) -> Bool {
        let p = Array(needle.utf8)
        return bytes.withUnsafeBufferPointer { h in
            p.withUnsafeBufferPointer { q in
                h.count >= q.count && memmem(h.baseAddress, h.count, q.baseAddress, q.count) != nil
            }
        }
    }
}
