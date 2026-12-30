import Foundation

/// 控件名字闸(14 章决策 401)的扫描器:App target 里读屏念不出名字的控件。
/// - 空标题的开关、步进、下拉、输入框(`Toggle("", …)` 这类)和没有标题参数的 `Slider(value:`:自己的修饰链里要有名字。
///   开关直接用 `SettingsSwitch`,滑杆用 `SteppedSlider`,名字取所在那一行的标题。
/// - 标题直接当第一个参数、没写 `prompt:` 的输入框:标题只画成占位,读屏拿不到名字,同样要挂。
/// - 写了 `prompt:` 又 `labelsHidden()` 的输入框:SwiftUI 把标题丢掉,读屏只剩占位的例子,同样要挂名字。
/// - 只画图标的 `Button`:自己的修饰链或标签闭包里要有名字,图标加悬停提示的写 `iconButtonName(_:)`。只有 `.help` 不算:
///   读屏把提示念成说明,名字仍是符号自己的描述(「减号」)。
/// - 紧挨着文字、输入框或滑杆的裸 SF 符号(`Image(systemName:)` 后面就是 `Text`、`VStack`、`TextField`、`Slider` 这几样):读屏会停在上面,念符号自己的描述,而且按系统语言念、
///   不按界面语言。纯装饰的挂 `accessibilityHidden(true)`,有意思的给名字。按钮、菜单、`Label` 里的由外层合成一个元素,不看。
/// 标签闭包里有文字的、标签交给别的视图画的不看。
/// 共用的取值控件另由 `unnamedValueControls` 看。
enum ControlNameGate {
    struct Exception {
        let file: String
        let lineContains: String
        let reason: String
    }

    static let exceptions: [Exception] = [
        Exception(file: "UI/NotchButtons.swift", lineContains: "Button(action: action) {",
                  reason: "`NotchIconButton` 自己不知道动作叫什么,名字由各调用处在外面挂"),
        Exception(file: "UI/NotchScrubber.swift", lineContains: "Button(action: action) {",
                  reason: "偏移那几颗小键,名字由调用处在外面挂"),
        Exception(file: "Settings/NotificationChannelsSection.swift", lineContains: "Button(action: action) {",
                  reason: "条数的加减两颗:整块对读屏是一个可增减的数值,按钮不单独露出来"),
        Exception(file: "UI/LiveActivityPreviewStage.swift", lineContains: "Image(systemName: \"battery.100\")",
                  reason: "预览里画的假菜单栏,整块预览对读屏隐藏"),
    ]

    static let names: Set<String> = ["accessibilityLabel", "iconButtonName", "namedForAccessibility", "accessibilityHidden",
                                     "accessibilityRepresentation"]
    static let textFields: Set<String> = ["TextField", "SecureField"]
    /// 把里面的图标和文字合成一个元素的闭包。
    static let combiningContainers: Set<String> = ["Button", "Label", "Link", "Toggle", "ChipButton", "Menu", "contextMenu", "actionContextMenu"]
    /// 同上,带名字的尾随闭包(`label: { … }`)。后面没有冒号的不算:`if let icon { … }` 不是闭包。
    static let combiningLabels: Set<String> = ["label", "icon"]
    static let besideWords: Set<String> = ["Text", "VStack", "TextField", "SecureField", "Slider", "RangeSlider"]
    static let titled: Set<String> = ["Toggle", "Stepper", "Picker", "TextField", "SecureField", "ColorPicker", "DatePicker"]
    /// 系统自己画、名字取外层的闭包。
    static let systemContainers: Set<String> = ["Menu", "contextMenu", "actionContextMenu"]

    static func offenders(in files: [GlassControlGate.SourceFile]) -> (checked: Int, offenders: [String]) {
        var checked = 0
        var out: [String] = []
        for f in files {
            for (index, open) in f.opens.enumerated() {
                let c = f.s[open]
                guard c == 0x28 || c == 0x7B else { continue }
                let nameEnd = f.skipSpaceBack(open - 1)
                guard nameEnd >= 0, GlassControlGate.SourceFile.isWord(f.s[nameEnd]) else { continue }
                let (word, start) = f.wordEnding(at: nameEnd)
                var closures: [Int] = []
                var end = f.closeOf[index] + 1
                let args = c == 0x28 ? f.text(open + 1, f.closeOf[index]) : ""
                if c == 0x7B { closures.append(index) }
                (closures, end) = trailingClosures(f, from: end, into: closures)
                let bare: Bool
                let (after, chainEnd) = chain(f, from: end)
                if titled.contains(word) {
                    bare = args.hasPrefix("\"\"") || (args.contains("prompt:") && after.contains("labelsHidden"))
                        || (textFields.contains(word) && !args.contains("prompt:"))
                } else if word == "Image" {
                    guard args.hasPrefix("systemName:"), sitsBesideText(f, after: chainEnd), !insideNamedContainer(f, index) else { continue }
                    bare = true
                } else if word == "Slider" {
                    bare = true
                } else if word == "Button" {
                    guard let label = closures.last else { continue }
                    let titledArgument = args.hasPrefix("L10n") || args.hasPrefix("\"") || args.hasPrefix("title")
                    let body = f.text(f.opens[label], f.closeOf[label]).replacingOccurrences(of: "Text(Image(", with: "Image(")
                    bare = !titledArgument && body.contains("Image(") && !["Text(", "Label(", "Title", "title", "row("].contains { body.contains($0) }
                        && !names.contains { body.contains($0) }
                } else {
                    continue
                }
                checked += 1
                guard bare, !after.contains(where: names.contains), !insideSystemContainer(f, index) else { continue }
                let number = f.line(of: start)
                let raw = f.rawLine(number).trimmingCharacters(in: .whitespaces)
                if exceptions.contains(where: { $0.file == f.rel && raw.contains($0.lineContains) }) { continue }
                out.append("\(f.rel):\(number) \(raw.prefix(80))")
            }
        }
        return (checked, out)
    }

    /// 紧跟在后面的尾随闭包(含 `label: { … }` 这种带名字的)。
    private static func trailingClosures(_ f: GlassControlGate.SourceFile, from: Int, into found: [Int]) -> ([Int], Int) {
        var closures = found
        var end = from
        while true {
            var k = f.skipSpace(end)
            guard k < f.s.count else { break }
            if f.s[k] != 0x7B {
                let word = f.wordStarting(at: k)
                guard !word.isEmpty else { break }
                k = f.skipSpace(k + word.utf8.count)
                guard k < f.s.count, f.s[k] == 0x3A else { break }
                k = f.skipSpace(k + 1)
                guard k < f.s.count, f.s[k] == 0x7B else { break }
            }
            guard let o = openIndex(f, at: k) else { break }
            closures.append(o)
            end = f.closeOf[o] + 1
        }
        return (closures, end)
    }

    /// 从 `from` 起一串 `.xxx(…)` 修饰的名字,和这一串结束的位置。
    private static func chain(_ f: GlassControlGate.SourceFile, from: Int) -> ([String], Int) {
        var out: [String] = []
        var end = from
        while true {
            let k = f.skipSpace(end)
            guard k < f.s.count, f.s[k] == 0x2E else { break }
            let word = f.wordStarting(at: k + 1)
            guard !word.isEmpty else { break }
            out.append(word)
            end = k + 1 + word.utf8.count
            let p = f.skipSpace(end)
            if p < f.s.count, f.s[p] == 0x28, let o = openIndex(f, at: p) { end = f.closeOf[o] + 1 }
            end = trailingClosures(f, from: end, into: []).1
        }
        return (out, end)
    }

    /// `end` 之后(跳过收尾的 `}`,即 `if` 包着的图标)紧接着就是文字、输入框或滑杆。
    private static func sitsBesideText(_ f: GlassControlGate.SourceFile, after end: Int) -> Bool {
        var k = f.skipSpace(end)
        while k < f.s.count, f.s[k] == 0x7D { k = f.skipSpace(k + 1) }
        guard k < f.s.count else { return false }
        return besideWords.contains(f.wordStarting(at: k))
    }

    /// 外面某一层给了名字、藏起来了,或者把图标和文字合成一个元素。
    private static func insideNamedContainer(_ f: GlassControlGate.SourceFile, _ index: Int) -> Bool {
        var o = f.parent[index]
        while o >= 0 {
            let after = chain(f, from: trailingClosures(f, from: f.closeOf[o] + 1, into: []).1).0
            if after.contains(where: { names.contains($0) || $0 == "accessibilityElement" }) { return true }
            if f.s[f.opens[o]] == 0x7B {
                var k = f.skipSpaceBack(f.opens[o] - 1)
                if k >= 0, f.s[k] == 0x3A {
                    k = f.skipSpaceBack(k - 1)
                    if k >= 0, GlassControlGate.SourceFile.isWord(f.s[k]), combiningLabels.contains(f.wordEnding(at: k).0) { return true }
                    o = f.parent[o]
                    continue
                }
                if k >= 0, f.s[k] == 0x29, let call = f.openIndex(ofClose: k) { k = f.skipSpaceBack(f.opens[call] - 1) }
                if k >= 0, GlassControlGate.SourceFile.isWord(f.s[k]), combiningContainers.contains(f.wordEnding(at: k).0) { return true }
            }
            o = f.parent[o]
        }
        return false
    }

    private static func insideSystemContainer(_ f: GlassControlGate.SourceFile, _ index: Int) -> Bool {
        var o = f.parent[index]
        while o >= 0 {
            var k = f.skipSpaceBack(f.opens[o] - 1)
            if k >= 0, f.s[k] == 0x29, let call = f.openIndex(ofClose: k) { k = f.skipSpaceBack(f.opens[call] - 1) }
            if k >= 0, GlassControlGate.SourceFile.isWord(f.s[k]), systemContainers.contains(f.wordEnding(at: k).0) { return true }
            o = f.parent[o]
        }
        return false
    }

    /// 带 `@Binding var selection / isOn / value` 的视图:自己要取所在那一行的标题(或自己带名字),不然读屏只念得出当前那一档、
    /// 不知道是哪一项设置。转手交给另一个取了的控件也算。
    static func unnamedValueControls(in sources: [String]) -> (checked: Int, offenders: [String]) {
        var bodies: [String: String] = [:]
        for source in sources {
            for line in source.split(separator: "\n") where line.contains("struct ") && line.contains(": View {") {
                let body = sourceBody(String(line), in: source)
                guard ["selection", "isOn", "value"].contains(where: { body.contains("@Binding var \($0):") }),
                      let name = line.components(separatedBy: "struct ").last?.prefix(while: { $0.isLetter || $0.isNumber }) else { continue }
                bodies[String(name)] = body
            }
        }
        let named = ["accessibilityLabel", "accessibilityRepresentation", "ForAccessibility(", "settingsControlName"]
        var good: Set<String> = ["SettingsSwitch", "SteppedSlider", "SettingsGlassPopoverMenu"]
        var left = bodies.filter { entry in !named.contains { entry.value.contains($0) } }
        good.formUnion(bodies.keys.filter { left[$0] == nil })
        while true {
            let next = left.filter { entry in good.contains { entry.value.contains($0 + "(") } }.keys
            guard !next.isEmpty else { return (bodies.count, left.keys.sorted()) }
            good.formUnion(next)
            next.forEach { left[$0] = nil }
        }
    }

    private static func openIndex(_ f: GlassControlGate.SourceFile, at pos: Int) -> Int? {
        var lo = 0, hi = f.opens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if f.opens[mid] < pos { lo = mid + 1 } else { hi = mid }
        }
        return lo < f.opens.count && f.opens[lo] == pos ? lo : nil
    }
}
