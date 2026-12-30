import Foundation
import LyrimuseCore

// 连接 ListenBrainz:Token 草稿校验通过才存、换了 Token 当场撤红标、「更改」预填已存那把并全选、断开、Last.fm 拒收提示不推荐 ListenBrainz。
// 见 12 章决策 113、152、166。

private typealias LB = ListenBrainzSubmitStatus
private typealias P = ListenBrainzLinkPreview

@MainActor
func runListenBrainzLinkChecks() {
    print("\n== 连接 ListenBrainz ==")
    let token = "11111111-2222-3333-4444-555555555555"
    let other = "66666666-7777-8888-9999-000000000000"

    // ---- 草稿:校验通过才交出要写的那一份 ----
    do {
        var edit = ListenBrainzTokenEdit()
        expectEqual(edit.fieldOpen(savedToken: ""), true, "Token 草稿: 没有 Token 时输入框展开")
        expectEqual(edit.fieldOpen(savedToken: token), false, "Token 草稿: 有 Token 时收起")
        edit.draft = "  \(other)\n"
        for state in [ListenBrainzTokenState.empty, .checking, .invalid, .unreachable, .valid(user: "")] {
            expectEqual(edit.resolve(state, checkedToken: other, savedToken: token), nil, "Token 草稿: \(state) 不存")
        }
        expectEqual(edit.draft, "  \(other)\n", "Token 草稿: 没存时草稿留着(连不上会自动重试)")
        expectEqual(edit.resolve(.valid(user: "alice"), checkedToken: token, savedToken: token), nil,
                    "Token 草稿: 结论校验的是改掉之前的草稿,不交")
        expectEqual(edit.draft, "  \(other)\n", "Token 草稿: 结论对不上草稿时草稿留着")
        expectEqual(edit.resolve(.valid(user: "alice"), checkedToken: other, savedToken: token),
                    ListenBrainzTokenEdit.Commit(token: other, user: "alice", clearsRejection: true),
                    "Token 草稿: 校验通过才交出,去掉首尾空白,换了 Token 要撤红标")
        expectEqual(edit.draft.isEmpty && !edit.changing, true, "Token 草稿: 存了就清空草稿、收起")

        edit.beginChange(savedToken: token)
        edit.draft = token
        expectEqual(edit.resolve(.valid(user: "alice"), checkedToken: token, savedToken: " \(token) ")?.clearsRejection, false,
                    "Token 草稿: 粘回同一个 Token 不撤红标(引擎拒的就是它)")
        var empty = ListenBrainzTokenEdit()
        expectEqual(empty.resolve(.valid(user: "alice"), checkedToken: "", savedToken: ""), nil, "Token 草稿: 草稿是空的不交")
    }

    // ---- 「更改」预填已存那把,没改动等于没改;「粘贴」整个换掉,「取消」不动 Token ----
    do {
        var edit = ListenBrainzTokenEdit()
        edit.draft = "leftover"
        edit.beginChange(savedToken: " \(token)\n")
        expectEqual(edit.draft, token, "更改: 输入框预填已存那把(去掉首尾空白)")
        expectEqual(edit.fieldOpen(savedToken: token), true, "更改: 有 Token 也展开")
        expectEqual(edit.draftUnchanged(savedToken: token) && edit.draftUnchanged(savedToken: "\(token) "), true,
                    "更改: 预填的草稿等于没改(不校验、不提交)")
        expectEqual(edit.resolve(.empty, checkedToken: "", savedToken: token), nil, "更改: 没改动不交")
        expectEqual(ListenBrainzTokenEdit().draftUnchanged(savedToken: ""), false, "更改: 没有已存的 Token 时空草稿不算没改")
        edit.draft = "abc"
        edit.paste("\t\(other) \n")
        expectEqual(edit.draft, other, "粘贴: 整个换掉草稿,去掉首尾空白")
        edit.paste("  ")
        edit.paste(nil)
        expectEqual(edit.draft, other, "粘贴: 剪贴板里没有文字就不动")
        edit.cancel()
        expectEqual(edit.draft == "" && !edit.fieldOpen(savedToken: token), true, "取消: 清空草稿、收起")
    }

    // ---- 断开 ----
    do {
        var edit = ListenBrainzTokenEdit()
        edit.beginChange(savedToken: token)
        edit.draft = other
        expectEqual(edit.disconnect(), ListenBrainzTokenEdit.Commit(token: "", user: "", clearsRejection: true),
                    "断开: 清掉 Token 和用户名,撤红标")
        expectEqual(edit.draft == "" && edit.fieldOpen(savedToken: ""), true, "断开: 草稿清空、输入框回到没连接的样子")
    }

    // ---- 提交开关跟着连接走:连上打开、断开关上、换一把不动(同 Last.fm) ----
    do {
        var edit = ListenBrainzTokenEdit()
        edit.paste(token)
        let linked = edit.resolve(.valid(user: "u"), checkedToken: token, savedToken: "")
        expectEqual(linked?.submitSwitch(savedToken: ""), true, "提交开关: 原来没有 Token、存进一把 → 打开")
        expectEqual(linked?.submitSwitch(savedToken: " \n"), true, "提交开关: 已存的只有空白算没有 Token")
        var change = ListenBrainzTokenEdit()
        change.beginChange(savedToken: token)
        change.draft = other
        let swapped = change.resolve(.valid(user: "u"), checkedToken: other, savedToken: token)
        expectEqual(swapped != nil && swapped?.submitSwitch(savedToken: token) == nil, true, "提交开关: 已有 Token 时换一把不动")
        var unlink = ListenBrainzTokenEdit()
        let disconnected = unlink.disconnect()
        expectEqual(disconnected.submitSwitch(savedToken: token), false, "提交开关: 断开关上")
        expectEqual(disconnected.submitSwitch(savedToken: ""), false, "提交开关: 没 Token 时断开也是关")
    }

    // ---- 全选被点掉后粘贴拼成「旧 + 新」:只留粘进来的那把 ----
    do {
        func spliced(_ draft: String, changing: Bool = true) -> (Bool, String) {
            var edit = ListenBrainzTokenEdit()
            if changing { edit.beginChange(savedToken: token) }
            edit.draft = draft
            let changed = edit.dropSplicedSavedToken(savedToken: token)
            return (changed, edit.draft)
        }
        let mid = token.index(token.startIndex, offsetBy: 10)
        expectEqual(spliced(token + other).1, other, "拼接: 光标在末尾粘贴,只留新的")
        expectEqual(spliced(other + token).1, other, "拼接: 光标在开头粘贴,只留新的")
        expectEqual(spliced(String(token[..<mid]) + other + String(token[mid...])).1, other, "拼接: 光标在中间粘贴,只留新的")
        expectEqual(spliced(token + "\n\(other) \n").1, other, "拼接: 粘进来的带首尾空白也认")
        expectEqual(spliced(token + token).1, token, "拼接: 粘回同一把,剩下的就是它(等于没改)")
        expectEqual(spliced(token + "a").0 || spliced(token + "abc-def").0, false, "拼接: 粘进来的不像一把完整 Token 不动")
        expectEqual(spliced(other).0 || spliced("").0, false, "拼接: 整个换掉、清空的不动")
        expectEqual(spliced(token + other, changing: false).0, false, "拼接: 没在改已存的 Token 不动")
        var noSaved = ListenBrainzTokenEdit()
        noSaved.draft = token + other
        expectEqual(noSaved.dropSplicedSavedToken(savedToken: ""), false, "拼接: 没有已存的 Token 不动")
        expectEqual(ListenBrainzTokenEdit.looksLikeToken(" \(token.uppercased())\n") && !ListenBrainzTokenEdit.looksLikeToken(token + "0")
                    && !ListenBrainzTokenEdit.looksLikeToken(token.replacingOccurrences(of: "-", with: "")), true,
                    "拼接: 完整 Token = 36 个字符、带连字符的 UUID")
    }

    // ---- 换了 Token 撤掉的那一次被拒不再报,引擎之后再被拒照报 ----
    do {
        let info = LB.Info(schema: 1, kind: "auth", status: 401, since: 1_800_000_000)
        expectEqual(LB.shown(info, dismissedSince: nil), info, "撤红标: 没撤过照报")
        expectEqual(LB.shown(info, dismissedSince: info.since), nil, "撤红标: 撤掉的那一次不报(引擎删文件之前读到的还是它)")
        let later = LB.Info(schema: 1, kind: "auth", status: 403, since: info.since + 60)
        expectEqual(LB.shown(later, dismissedSince: info.since), later, "撤红标: 之后再被拒(新的 since)照报")
        expectEqual(LB.shown(nil, dismissedSince: info.since), nil, "撤红标: 没有状态文件就是没有")
    }

    // ---- 主页链接 ----
    do {
        expectEqual(ListenBrainzLinks.profileURL(user: "yudaotor")?.absoluteString, "https://listenbrainz.org/user/yudaotor/",
                    "主页: listenbrainz.org/user/<名字>/")
        expectEqual(ListenBrainzLinks.profileURL(user: "a b/c")?.absoluteString, "https://listenbrainz.org/user/a%20b%2Fc/",
                    "主页: 用户名里的空格、斜杠转义")
        expectEqual(ListenBrainzLinks.profileURL(user: "  "), nil, "主页: 没有用户名不给链接")
    }

    // ---- 调试预览:各状态怎么画 ----
    do {
        expectEqual(P.allCases.filter(\.hidesConnection), [.disconnected, .checking], "调试预览: 当作没连接的两档")
        expectEqual(P.allCases.compactMap(\.draftState), [.checking, .invalid, .unreachable], "调试预览: 盖草稿校验结论的三档")
        expectEqual(P.allCases.filter { $0.draftPlaceholder != nil }, [.checking, .invalid, .unreachable, .validated],
                    "调试预览: 输入框里有圆点的几档")
        expectEqual(P.allCases.compactMap(\.savedState), [.invalid, .unreachable], "调试预览: 盖已存 Token 校验结论的两档")
        expectEqual(P(rawValue: "saved-invalid") == .savedInvalid && P(rawValue: "saved-unreachable") == .savedUnreachable, true,
                    "调试预览: 已存 Token 那两档的深链写法")
        expectEqual(P(rawValue: "change") == .change && !P.change.hidesConnection && P.change.draftState == nil
                    && P.change.draftPlaceholder == nil && P.change.savedState == nil, true,
                    "调试预览: 点了「更改 Token…」那一档当作已连接、草稿是已存那把、不盖校验结论")
    }

    // ---- 契约:App 侧怎么接 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func app(_ path: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/" + path), encoding: .utf8)) ?? ""
        }
        let tab = app("AccountLinkingTab.swift")
        let apply = sourceBody("private func applyListenBrainzCommit(", in: tab)
        // 校验不过不存盘:输入框只绑草稿;往配置里写 Token 只有一处,在提交入口里;提交入口只由「校验有效」和「断开」调。
        expectEqual(sourceHas(sourceBody("private var listenBrainzTokenRow: some View", in: tab),
                              "SecureField(L10n.t(\"账号 Token\"), text: $lbTokenEdit.draft)")
                    && !sourceHas(tab, "$config.listenbrainzToken")
                    && appCodeOccurrences(of: "config.listenbrainzToken = ") == ["lyrimuse/AccountLinkingTab.swift"]
                    && sourceHas(apply, "config.listenbrainzToken = commit.token")
                    && sourceCount(tab, "config.listenbrainzToken = ") == 1, true,
                    "校验不过不存盘(契约): 输入框绑草稿,写配置只在提交入口")
        expectEqual(sourceHas(sourceBody("private func listenBrainzDraftResolved(", in: tab),
                              "guard let commit = lbTokenEdit.resolve(state, checkedToken: checkedToken, savedToken: listenBrainzSavedToken) else { return }")
                    && sourceHas(tab, ".onReceive(lbDraftCheck.$state) { listenBrainzDraftResolved($0, checkedToken: lbDraftCheck.checkedToken) }")
                    && sourceCount(tab, "applyListenBrainzCommit(") == 3, true,
                    "校验不过不存盘(契约): 草稿的每个校验结论都过 resolve,只有它和断开调提交入口")
        // 结论带着它校验的那个 Token:每处先写 lastChecked 再写 state,订阅 $state 的一拍里 checkedToken 已是这一次的。
        let check = app("ListenBrainzTokenCheck.swift")
        expectEqual(sourceHas(check, "var checkedToken: String { lastChecked }")
                    && sourceHas(check, "self?.lastChecked = trimmed\n self?.state = outcome")
                    && sourceHas(check, "lastChecked = trimmed\n state = .valid(user: knownUser)")
                    && sourceHas(check, "lastChecked = trimmed\n state = .checking")
                    && sourceHas(check, "lastChecked = token.trimmingCharacters(in: .whitespacesAndNewlines)\n state = .valid(user: user)"), true,
                    "草稿结论(契约): checkedToken 先于 state 写,结论和它校验的 Token 绑在一起")
        // 校验通过清红标:提交入口按 clearsRejection 撤;观察器撤掉眼下那一次,通知看状态文件那份、跟着撤。
        let watcher = app("Settings/ListenBrainzSubmitStatusWatcher.swift")
        expectEqual(sourceHas(apply, "if commit.clearsRejection { lbStatus.dismissRejection() }")
                    && sourceHas(sourceBody("func dismissRejection()", in: watcher), "dismissedSince = since")
                    && sourceHas(sourceBody("private func publish()", in: watcher),
                                 "let fromFile = ListenBrainzSubmitStatus.shown(rawFileInfo, dismissedSince: dismissedSince)")
                    && sourceHas(app("Settings/ListenBrainzAuthNotifier.swift"), "watcher.$fileInfo.combineLatest(watcher.$loaded)"), true,
                    "校验通过清红标(契约): 换了 Token 当场撤红标,通知跟着状态文件那份撤")
        expectEqual(sourceHas(apply, "if lbPreview.state == nil {") && sourceHas(apply, "tokenCheck.adopt(token: commit.token, user: commit.user)"), true,
                    "提交入口(契约): 调试预览不写配置;写进去的 Token 已经查过,不再转圈")
        // 提交开关:写 Token 之前按旧 Token 判(写完再判就分不出连上和换一把),只在调试预览之外拨;Last.fm 连上开、断开关。
        let switchAt = apply.range(of: "commit.submitSwitch(savedToken: config.listenbrainzToken)")
        let tokenWriteAt = apply.range(of: "config.listenbrainzToken = commit.token")
        let previewAt = apply.range(of: "if lbPreview.state == nil {")
        expectEqual(sourceHas(apply, "if let submit = commit.submitSwitch(savedToken: config.listenbrainzToken), features.listenBrainzSubmit != submit { "
                              + "features.listenBrainzSubmit = submit\n Task { await features.save() } }")
                    && switchAt != nil && tokenWriteAt != nil && previewAt != nil
                    && previewAt!.lowerBound < switchAt!.lowerBound && switchAt!.lowerBound < tokenWriteAt!.lowerBound
                    && sourceHas(sourceBody("private func performLastfmDisconnect()", in: tab), "features.lastfmMirrorScrobble = false")
                    && sourceHas(tab, "guard ok else { return }\n // 连接成功 = 想要 scrobble,直接开,不让用户猜\"还差一个开关\"。\n features.lastfmMirrorScrobble = true"), true,
                    "提交开关(契约): ListenBrainz 写 Token 前按旧 Token 判开关、调试预览不拨;同 Last.fm 连上开、断开关")
        // 更改预填并全选、拼接修复与没改动不校验、粘贴按钮点了才读剪贴板。
        let row = sourceBody("private var listenBrainzTokenRow: some View", in: tab)
        let headerActions = sourceBody("private var listenBrainzHeaderActions: some View", in: tab)
        let selectAll = app("Settings/SecureFieldSelectAll.swift")
        expectEqual(sourceHas(headerActions, "Button(L10n.t(\"更改 Token…\")) { beginListenBrainzTokenChange() }")
                    && sourceHas(sourceBody("private func beginListenBrainzTokenChange()", in: tab),
                                 "lbTokenEdit.beginChange(savedToken: listenBrainzSavedToken)\n lbTokenSelectAllPending = true")
                    && sourceHas(row, "SecureField(L10n.t(\"账号 Token\"), text: $lbTokenEdit.draft) .labelsHidden() "
                                 + ".background(SecureFieldSelectAll(pending: $lbTokenSelectAllPending, probe: .listenBrainzToken))")
                    && sourceHas(sourceBody("fileprivate func selectAll(retries: Int, done: @escaping () -> Void)", in: selectAll),
                                 "if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }\n field.currentEditor()?.selectAll(nil)"), true,
                    "更改(契约): 预填已存那把,输入框拿焦点并全选")
        let draftChanged = sourceBody("private func listenBrainzDraftChanged()", in: tab)
        expectEqual(sourceHas(draftChanged, "if lbTokenEdit.dropSplicedSavedToken(savedToken: listenBrainzSavedToken) { return }\n guard lbPreview.state == nil else { return }")
                    && sourceHas(draftChanged, "if lbTokenEdit.draftUnchanged(savedToken: listenBrainzSavedToken) { lbDraftCheck.tokenChanged(\"\") { _ in }\n return }")
                    && sourceHas(row, ".onSubmit { if lbTokenEdit.draftUnchanged(savedToken: listenBrainzSavedToken) { lbTokenEdit.cancel() } }"), true,
                    "更改(契约): 拼进来的整把新 Token 只留新的;没改动不校验,回车等于取消")
        expectEqual(sourceHas(row, "Button(L10n.t(\"粘贴\")) { lbTokenEdit.paste(NSPasteboard.general.string(forType: .string)) }")
                    && sourceCount(tab, "NSPasteboard.general.string(") == 1, true,
                    "粘贴(契约): 整个换掉草稿,剪贴板只在点「粘贴」时读")
        // 断开:确认框里的「断开」才调,页头胶囊旁的「断开…」只开确认框。
        let fields = sourceBody("private var listenBrainzFields: some View", in: tab)
        let page = sourceBody("private var listenBrainzPage: some View", in: tab)
        expectEqual(sourceHas(page, "Button(L10n.t(\"断开\"), role: .destructive) { applyListenBrainzCommit(lbTokenEdit.disconnect()) }")
                    && sourceHas(headerActions, "Button(L10n.t(\"断开…\")) { showListenBrainzDisconnectConfirm = true }"), true,
                    "断开(契约): 走确认框")
        // 已连接的常态:没有「账号信息」卡,账号名、主页、「更改 Token…」「断开…」、提交开关和待补交都在页头那一块(12 章决策 159、169)。
        let chipAccount = sourceBody("private var labsChipAccount: (name: String, url: URL?, help: String)?", in: tab)
        expectEqual(sourceHas(fields, #"SettingsCardHeader(title: L10n.t("账号信息")) SettingsRawRow(insetToText: true, icon: "key.fill", centersIconOnFirstLine: true) {"#)
                    && sourceHas(page, "VStack(spacing: 14) { if listenBrainzFieldOpen { listenBrainzFields } listenBrainzSuggestionsGroup")
                    && sourceHas(sourceBody("private var accountHeaderControls: some View", in: tab),
                                 "case .listenBrainz: if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen {")
                    && !sourceHas(fields, "person.crop.circle") && !sourceHas(fields, "已设置") && !sourceHas(fields, "断开…")
                    && !sourceHas(row, "已设置") && !sourceHas(row, "beginChange()")
                    && sourceHas(sourceBody("private var accountHeaderActions: some View", in: tab),
                                 "case .listenBrainz: if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen { listenBrainzHeaderActions }")
                    && sourceHas(chipAccount, #"guard !listenBrainzSavedToken.isEmpty, !user.isEmpty else { return nil } return ("@" + user, ListenBrainzLinks.profileURL(user: user), L10n.t("在 ListenBrainz 上查看"))"#), true,
                    "页头收拢(契约): 连着时没有账号卡,胶囊里是 @用户名和主页小图标,旁边「更改 Token…」「断开…」和提交开关,下面待补交;改 Token 时输入框在卡里、页头不再给这些")
        // 主页:用户名后面紧挨着小图标,两页同一份视图,不是文字按钮(12 章决策 158)。
        expectEqual(sourceHas(sourceBody("private var labsStatusChip: some View", in: tab),
                              "Text(verbatim: account.name) accountProfileLink(account.url, help: account.help) .font(.system(size: 11)) .foregroundStyle(.secondary)")
                    && !sourceHas(tab, #"Button(L10n.t("在 ListenBrainz 上查看"))"#)
                    && sourceHas(sourceBody("private func accountProfileLink(_ url: URL?, help: String) -> some View", in: tab),
                                 #"if let url { Link(destination: url) { Image(systemName: "arrow.up.forward.square") } .help(help) .accessibilityLabel(help) }"#)
                    && sourceHas(sourceBody("private var lastfmProfileLinkButton: some View", in: tab),
                                 #"accountProfileLink(lastfmProfileURL, help: L10n.t("在 Last.fm 网站查看主页"))"#), true,
                    "主页(契约): 胶囊里用户名后是去主页的小图标、悬停说去 ListenBrainz 上查看,同 Last.fm,没有文字按钮")
        // 连着账号时 Token 连不上 / 判了无效,胶囊下面一行小字说(连不上胶囊照旧报已连接,无效给获取 Token 的链接)。
        let headerDetail = sourceBody("private var listenBrainzHeaderDetail: some View", in: tab)
        expectEqual(sourceHas(headerDetail, "if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen { switch listenBrainzSavedState { case .unreachable: listenBrainzTokenStatus(.unreachable)")
                    && sourceHas(sourceBody("private var listenBrainzSavedState: ListenBrainzTokenState", in: tab), "lbPreview.state?.savedState ?? tokenCheck.state")
                    && sourceHas(headerDetail, #"case .invalid: Link(L10n.t("获取 Token →"), destination: ListenBrainzLinks.tokenPage)"#)
                    && sourceHas(sourceBody("private var accountHeaderDetail: some View", in: tab), "case .listenBrainz: listenBrainzHeaderDetail"), true,
                    "页头收拢(契约): 连着时 Token 连不上、判无效的说明和获取 Token 链接在胶囊下面,不随 Token 那一行一起丢")
        // 有 Token 没用户名时报已连接(页面上没有用户名这一栏)。
        expectEqual(!sourceHas(tab, "缺少用户名，无法生成听歌报告")
                    && sourceHas(sourceBody("func destinationStatus(for destination: AccountDestination", in: tab),
                                 "if config.isListenBrainzConfigured {\n            return .active(L10n.t(\"已连接\"))"), true,
                    "缺用户名(契约): 有 Token 就报已连接")
        // Last.fm 拒收提示(页头悬停、授权报错、建议卡、系统通知)只说订阅 Pro,不推荐 ListenBrainz,旁边也没有跳转按钮。
        let suggestions = app("Settings/LastfmAccountSuggestions.swift")
        let rejected = "你的 API Key 没有开通 Pro，Last.fm 已停止接收。订阅 Pro 后自动恢复"
        expectEqual(appCodeOccurrences(of: "L10n.t(\"\(rejected)\")"),
                    ["lyrimuse/AccountLinkingTab.swift", "lyrimuse/Settings/LastfmAccountSuggestions.swift", "lyrimuse/Settings/LastfmAuthFlow.swift",
                     "lyrimuse/Settings/LastfmMirrorNotifier.swift"],
                    "Last.fm 拒收提示(契约): 悬停说明、授权报错、建议卡、系统通知四处同一句")
        expectEqual(appCodeOccurrences(of: "也可改用 ListenBrainz") + appCodeOccurrences(of: "SwitchToListenBrainzButton")
                    + appCodeOccurrences(of: "L10n.t(\"改用 ListenBrainz\")"), [],
                    "Last.fm 拒收提示(契约): 不写「也可改用 ListenBrainz」、没有「改用 ListenBrainz」按钮")
        let keyRejectedRow = sourceBody("struct LastfmKeyRejectedSuggestionRow: View", in: suggestions)
        expectEqual(sourceHas(keyRejectedRow, "openLastfmPro()") && !sourceHas(keyRejectedRow, ".listenBrainz"), true,
                    "Last.fm 拒收提示(契约): 建议卡只有「了解 Last.fm Pro」")
    }
}
