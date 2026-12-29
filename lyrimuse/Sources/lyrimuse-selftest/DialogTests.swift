import Foundation
import LyrimuseCore

/// 弹窗:错误怎么归类、按钮的键和语言、说明只有一段、日期跟界面语言走。扫的是 App 和 Core 两个目标的源码。
func runDialogTests() {
    let app = appCodeFiles.filter { $0.label.hasPrefix("lyrimuse/") }
    func text(_ label: String) -> String { app.first { $0.label == "lyrimuse/" + label }?.text ?? "" }
    func lineNumber(_ source: String, _ index: String.Index) -> Int { source[..<index].utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 } }
    /// `needle` 每次出现的位置,整行注释不算。
    func places(_ needle: String, in source: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var from = source.startIndex
        while let hit = source.range(of: needle, options: .literal, range: from..<source.endIndex) {
            let lineStart = source[..<hit.lowerBound].lastIndex(of: "\n").map(source.index(after:)) ?? source.startIndex
            if !source[lineStart..<hit.lowerBound].trimmingCharacters(in: .whitespaces).hasPrefix("//") { out.append(hit) }
            from = hit.upperBound
        }
        return out
    }

    // ---- 系统错误归类 ----
    do {
        func url(_ code: Int) -> ErrorCause? { ErrorCause.classify(NSError(domain: NSURLErrorDomain, code: code)) }
        func cocoa(_ code: Int) -> ErrorCause? { ErrorCause.classify(NSError(domain: NSCocoaErrorDomain, code: code)) }
        func posix(_ code: Int32) -> ErrorCause? { ErrorCause.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(code))) }
        expectEqual([url(NSURLErrorNotConnectedToInternet), url(NSURLErrorTimedOut), url(NSURLErrorCannotFindHost),
                     url(NSURLErrorCannotConnectToHost), url(NSURLErrorNetworkConnectionLost), url(NSURLErrorSecureConnectionFailed),
                     url(NSURLErrorServerCertificateUntrusted), url(NSURLErrorBadServerResponse)],
                    [.offline, .timedOut, .unreachable, .unreachable, .unreachable, .insecure, .insecure, nil], "错误归类: 网络")
        expectEqual([cocoa(NSFileWriteOutOfSpaceError), cocoa(NSFileWriteVolumeReadOnlyError), cocoa(NSFileWriteNoPermissionError),
                     cocoa(NSFileReadNoSuchFileError), cocoa(NSFileReadCorruptFileError)],
                    [.diskFull, .readOnlyDisk, .noPermission, .fileMissing, nil], "错误归类: 读写文件")
        expectEqual([posix(ENOSPC), posix(EROFS), posix(EACCES), posix(ENOENT), posix(ETIMEDOUT), posix(ECONNREFUSED), posix(EINVAL)],
                    [.diskFull, .readOnlyDisk, .noPermission, .fileMissing, .timedOut, .unreachable, nil], "错误归类: POSIX")
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSUnderlyingErrorKey: full])
        expectEqual(ErrorCause.classify(wrapped), .diskFull, "错误归类: 外层笼统时看里面那一层")
        expectEqual(ErrorCause.classify(NSError(domain: "x", code: NSURLErrorTimedOut)), nil, "错误归类: 别的 domain 的同号不认")
    }

    // ---- Last.fm 登录失败归类 ----
    do {
        func classify(_ status: Int, _ body: String) -> LastfmLoginFailure { LastfmLoginFailure.classify(httpStatus: status, body: Data(body.utf8)) }
        func failure(_ code: Int, _ message: String = "x", status: Int = 403) -> LastfmLoginFailure {
            classify(status, #"{"error":\#(code),"message":"\#(message)"}"#)
        }
        expectEqual([failure(10), failure(26), failure(33), failure(13), failure(14), failure(4), failure(15), failure(29), failure(8), failure(11), failure(16)],
                    [.keyInvalid, .keySuspended, .needsPro, .badSignature, .notAuthorized, .tokenExpired, .tokenExpired, .rateLimited, .server, .server, .server],
                    "登录失败: 10、26、33 各说各的,其余按码归类")
        expectEqual([classify(502, "<html>Bad gateway</html>"), classify(200, "{}"), failure(6, "Invalid parameters", status: 400)],
                    [.server, .unreadable, .other("Invalid parameters")], "登录失败: 5xx、读不出、认不出的带原话")
        let samples: [(Int, String)] = [4, 6, 8, 9, 10, 11, 13, 14, 15, 16, 17, 26, 29, 33].flatMap { code in
            [(403, #"{"error":\#(code),"message":"x"}"#), (200, #"{"error":\#(code),"message":"Last.fm Pro subscription required"}"#)]
        } + [(403, "<html>Forbidden</html>"), (500, ""), (200, "{}")]
        expectEqual(samples.filter { status, body in
            classify(status, body).keyRejected != (LastfmErrorClassifier.classify(httpStatus: status, body: Data(body.utf8)).0 == .keyRejected)
        }.map(\.1), [], "登录失败: key 算不算被拒跟 LastfmErrorClassifier 一致")
    }

    // ---- NSAlert 的按钮 ----
    do {
        let helper = "lyrimuse/Settings/AlertButtons.swift"
        expectEqual(app.filter { $0.label != helper && !places("addButton(withTitle:", in: $0.text).isEmpty }.map(\.label), [],
                    "弹窗按钮: 只经 AlertButtons 加(键和语言都在那里定)")
        let source = text("Settings/AlertButtons.swift")
        let destructive = sourceBody("func addDestructiveButton(", in: source)
        expectEqual([sourceHas(sourceBody("func addDefaultButton(", in: source), #"keyEquivalent = "\r""#),
                     sourceHas(destructive, "hasDestructiveAction = true") && sourceHas(destructive, #"keyEquivalent = """#),
                     sourceHas(sourceBody("func addCancelButton(", in: source), #"keyEquivalent = "\u{1b}""#),
                     sourceHas(sourceBody("static func notice(", in: source), #"addDefaultButton(L10n.t("好"))"#)],
                    [true, true, true, true], "弹窗按钮: 回车归默认、删除标红不接回车、取消接 Esc、提示有「好」")
        // 自己拼的 NSAlert 到弹出来之前要有取消那颗;只有一颗「好」的走 NSAlert.notice。
        var missing: [String] = []
        for file in app where file.label != helper && sourceBytes(file.text, contain: "NSAlert()") {
            for hit in places("NSAlert()", in: file.text) {
                let rest = file.text[hit.upperBound...]
                let shown = ["runModal(", "beginSheetModal("].compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
                if !rest[..<shown].contains("addCancelButton(") { missing.append("\(file.label):\(lineNumber(file.text, hit.lowerBound))") }
            }
        }
        expectEqual(missing, [], "弹窗按钮: 自己拼的 NSAlert 都有接 Esc 的取消")
    }

    // ---- alert / confirmationDialog 的取消 ----
    do {
        /// 参数括号后面那个闭包(放按钮的);后面不是闭包就是别的同名方法,返回 nil。
        func buttons(after open: String.Index, in source: String) -> String? {
            var depth = 1, i = open
            while i < source.endIndex, depth > 0 {
                if source[i] == "(" { depth += 1 } else if source[i] == ")" { depth -= 1 }
                i = source.index(after: i)
            }
            let rest = source[i...]
            guard rest.first(where: { !$0.isWhitespace }) == "{" else { return nil }
            return sourceBody("{", in: rest)
        }
        var missing: [String] = [], seen = 0
        for file in app {
            for needle in [".alert(", ".confirmationDialog("] where sourceBytes(file.text, contain: needle) {
                for hit in places(needle, in: file.text) {
                    guard let body = buttons(after: hit.upperBound, in: file.text) else { continue }
                    seen += 1
                    if !body.contains("role: .cancel") { missing.append("\(file.label):\(lineNumber(file.text, hit.lowerBound))") }
                }
            }
        }
        expectEqual(seen > 30, true, "弹窗取消: 扫得到 alert 和 confirmationDialog")
        expectEqual(missing, [], "弹窗取消: 每个都自己写取消那颗(不写时系统补的按系统语言,不跟界面语言)")
    }

    // ---- alert / confirmationDialog 的说明 ----
    do {
        /// 同时显示的 Text 有几个:`else` 分支跟 `if` 那支只出现一个,不重复算。
        func shownTexts(_ body: String) -> Int {
            var body = body
            while let hit = body.range(of: "else") {
                let block = sourceBody("else", in: body[hit.lowerBound...])
                guard !block.isEmpty else { break }
                body.replaceSubrange(hit.lowerBound..<body.index(hit.lowerBound, offsetBy: block.count), with: "")
            }
            return body.components(separatedBy: "Text(").count - 1
        }
        expectEqual([shownTexts(#"{ Text("a") Text("b") }"#), shownTexts(#"{ if x { Text("a") } else if y { Text("b") } else { Text("c") } }"#)], [2, 1],
                    "弹窗说明: 数得出同时显示几段")
        var several: [String] = [], seen = 0
        for file in app where sourceBytes(file.text, contain: "message: {") {
            for hit in places("message: {", in: file.text) {
                seen += 1
                if shownTexts(sourceBody("message:", in: file.text[hit.lowerBound...])) > 1 {
                    several.append("\(file.label):\(lineNumber(file.text, hit.lowerBound))")
                }
            }
        }
        expectEqual(seen > 20, true, "弹窗说明: 扫得到 message 闭包")
        expectEqual(several, [], "弹窗说明: message 里只放一个 Text(macOS 只显示第一个),几句话自己拼成一段")
    }

    // ---- 日期跟界面语言走、错误不直接用系统原话 ----
    do {
        var dates: [String] = [], raw: [String] = []
        for file in appCodeFiles {
            for needle in [".formatted(date:", "DateFormatter()", ".dateTime.", "Date.FormatStyle(", "DateComponentsFormatter()", "DateIntervalFormatter()"]
            where sourceBytes(file.text, contain: needle) {
                for hit in places(needle, in: file.text) {
                    if needle == "DateFormatter()", file.text[..<hit.lowerBound].hasSuffix("ISO8601") { continue }
                    // 共用实例在每次取用前设语言,看整份文件;当场写的看它后面这几行。
                    let line = file.text[..<hit.lowerBound].lastIndex(of: "\n").map(file.text.index(after:)) ?? file.text.startIndex
                    let shared = needle == "DateFormatter()" && file.text[line..<hit.lowerBound].contains("static")
                    let scope = file.text[hit.lowerBound...].split(separator: "\n", maxSplits: 10, omittingEmptySubsequences: false).prefix(needle == "DateFormatter()" ? 10 : 1)
                    let ok = needle != ".formatted(date:" && (shared ? file.text.contains("locale = ") : scope.contains { $0.contains("locale") })
                    if !ok { dates.append("\(file.label):\(lineNumber(file.text, hit.lowerBound))") }
                }
            }
        }
        // SettingsDateText 的共用实例写成立即执行的闭包,语言在 mediumShort 里设。
        let settings = text("SettingsView.swift")
        let sharedInSettings = places("DateFormatter()", in: settings).filter { hit in
            settings[hit.upperBound...].prefix(120).contains("f.dateStyle = .medium\n        f.timeStyle = .short\n        return f\n    }()")
        }.map { "lyrimuse/SettingsView.swift:\(lineNumber(settings, $0.lowerBound))" }
        expectEqual(sharedInSettings.count == 1 && sourceHas(sourceBody("static func mediumShort(", in: settings), "mediumShortFormatter.locale = L10n.locale"), true,
                    "日期: 设置页共用的格式化器用之前设成界面语言")
        expectEqual(dates.filter { !sharedInSettings.contains($0) }, [], "日期: 每个格式化器都写明语言(给人看的用 L10n.locale,文件名和解析用 en_US_POSIX)")

        for file in app where file.label != "lyrimuse/Settings/ErrorText.swift" && sourceBytes(file.text, contain: "localizedDescription") {
            for (i, line) in file.text.components(separatedBy: "\n").enumerated()
            where line.contains("localizedDescription") && !line.contains("privacy:") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                raw.append("\(file.label):\(i + 1) \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        // 诊断报告是给开发者看的英文文件,照抄系统原话。
        expectEqual(raw.map { $0.components(separatedBy: " ").dropFirst().joined(separator: " ") },
                    [#"scan.listError = "(cannot list \(dir.path): \(error.localizedDescription))""#],
                    "错误: 给用户看的经 ErrorText.describe,不直接用系统原话")
    }

    // ---- 各处弹窗的接线 ----
    do {
        let channels = text("Settings/NotificationChannelsSection.swift")
        expectEqual([sourceHas(channels, ".onAppear { if isNew { DispatchQueue.main.async { urlFocused = true } } }"), sourceHas(channels, "ViewThatFits(in: .horizontal)")], [true, true],
                    "推送渠道: 新建时先聚焦地址框,底部按钮放不下就分两行")
        expectEqual([sourceHas(channels, "SettingsFlowRow(spacing: 8, centersRowItems: true, reportsFirstBaseline: true)"),
                     sourceHas(text("Settings/SettingsDesignSystem.swift"), "guard reportsFirstBaseline, guide == .firstTextBaseline")], [true, true],
                    "推送渠道: 「报告内容」标签跟分段控件那一行平齐")
        let template = text("Settings/DigestTemplateEditor.swift")
        expectEqual([sourceHas(sourceBody("private static var editorWidth", in: template), "return min(460, window - 10 - 2 * padding - columnSpacing - previewWidth)"),
                     sourceHas(template, ".frame(width: Self.editorWidth + Self.columnSpacing + Self.previewWidth, alignment: .leading)")], [true, true],
                    "模板编辑器: 说明限宽到两栏总宽,整张不宽过设置窗的最窄宽度")
        let commands = sourceBody("func textView(_ textView: NSTextView, doCommandBy", in: text("Settings/PlaceholderTextView.swift"))
        expectEqual([sourceHas(commands, "textView.window?.selectNextKeyView(textView) return true"),
                     sourceHas(commands, "textView.window?.selectPreviousKeyView(textView) return true")], [true, true],
                    "模板编辑器: Tab 和 Shift-Tab 换到别的控件,不困在输入框里")
        let plugins = text("Settings/LyricPluginsPage.swift")
        expectEqual(sourceHas(sourceBody("private struct LyricPluginFittedScroll", in: plugins), "ScrollViewReader"), true,
                    "自定义来源: 试查完滚到结果")
        let banner = text("Settings/ConfigFileDamageBanner.swift")
        expectEqual(sourceHas(banner, ".frame(minWidth: SettingsSidebarWidth.minDetailWidth, maxWidth: .infinity, alignment: .leading)"), true,
                    "损坏横幅: 有最小宽度,量高时不按 0 宽折行")
        let js = sourceBody("private func browserJSSwitchCaption(", in: text("SettingsView.swift"))
        let literals = js.components(separatedBy: "L10n.t(\"").dropFirst()
        expectEqual([literals.count >= 5, literals.allSatisfy { $0.hasPrefix("JavaScript 开关：") }], [true, true],
                    "浏览器气泡: 几种状态都说明是 JavaScript 开关")
        let accounts = text("AccountLinkingTab.swift")
        /// 这一段里接回车的按钮的标题,按出现顺序;动作没经 lastfmWizardReturnAction 的记成「?」。
        func returnButtons(_ body: String) -> [String] {
            body.components(separatedBy: ".keyboardShortcut(.defaultAction)").dropLast().map { before in
                guard let button = before.range(of: "Button(", options: .backwards),
                      let action = before.range(of: ", action: lastfmWizardReturnAction {", range: button.upperBound..<before.endIndex) else { return "?" }
                return String(before[button.upperBound..<action.lowerBound])
            }
        }
        let authStep = sourceBody("private var lastfmAuthStepContent", in: accounts).components(separatedBy: "\n        case ").flatMap { $0.components(separatedBy: "\n        default:") }
        expectEqual(authStep.dropFirst().map(returnButtons),
                    [[], [#"L10n.t("我已完成授权，继续")"#], [#"L10n.t("重试")"#], [#"lastfmConnected ? L10n.t("重新授权") : L10n.t("打开授权页")"#]],
                    "Last.fm 向导: 授权那一步每个状态最多一颗接回车,就是主按钮;请求令牌时没有")
        expectEqual([returnButtons(sourceBody("private var lastfmKeyStepHeaderTrailing", in: accounts)), returnButtons(accounts).count == 4 ? [] : ["别处还有接回车的"]],
                    [[#"L10n.t("完成")"#], []], "Last.fm 向导: 填密钥那一步回车是「完成」,其余地方没有接回车的")
        expectEqual(sourceHas(sourceBody("private func lastfmWizardReturnAction(", in: accounts), "event.type == .keyDown, event.isARepeat { return }"), true,
                    "Last.fm 向导: 按住回车不放时连发的按键不算")
        let music = text("Settings/AppleMusicConnection.swift")
        expectEqual([sourceHas(music, "didFailProvisionalNavigation"), sourceHas(music, #"L10n.t("重试")"#)], [true, true],
                    "Apple Music 登录: 页面没打开时说明原因、能重试")
    }
}
