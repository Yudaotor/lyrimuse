import Foundation
import LyrimuseCore

// 连接 ListenBrainz:Token 草稿校验通过才存、换了 Token 当场撤红标、「更改」从空的开始、断开、Last.fm 报错旁的「改用 ListenBrainz」。
// 见 12 章决策 113。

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

        edit.beginChange()
        edit.draft = token
        expectEqual(edit.resolve(.valid(user: "alice"), checkedToken: token, savedToken: " \(token) ")?.clearsRejection, false,
                    "Token 草稿: 粘回同一个 Token 不撤红标(引擎拒的就是它)")
        var empty = ListenBrainzTokenEdit()
        expectEqual(empty.resolve(.valid(user: "alice"), checkedToken: "", savedToken: ""), nil, "Token 草稿: 草稿是空的不交")
    }

    // ---- 「更改」从空的开始,「粘贴」整个换掉,「取消」不动 Token ----
    do {
        var edit = ListenBrainzTokenEdit()
        edit.draft = "leftover"
        edit.beginChange()
        expectEqual(edit.draft, "", "更改: 输入框清空,粘贴不会接在旧值后面")
        expectEqual(edit.fieldOpen(savedToken: token), true, "更改: 有 Token 也展开")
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
        edit.beginChange()
        edit.draft = other
        expectEqual(edit.disconnect(), ListenBrainzTokenEdit.Commit(token: "", user: "", clearsRejection: true),
                    "断开: 清掉 Token 和用户名,撤红标")
        expectEqual(edit.draft == "" && edit.fieldOpen(savedToken: ""), true, "断开: 草稿清空、输入框回到没连接的样子")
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
        // 更改清空、粘贴按钮点了才读剪贴板。
        let row = sourceBody("private var listenBrainzTokenRow: some View", in: tab)
        expectEqual(sourceHas(row, "Button(L10n.t(\"更改\")) { lbTokenEdit.beginChange() }")
                    && sourceHas(row, "Button(L10n.t(\"粘贴\")) { lbTokenEdit.paste(NSPasteboard.general.string(forType: .string)) }")
                    && sourceCount(tab, "NSPasteboard.general.string(") == 1, true,
                    "更改 / 粘贴(契约): 更改从空的开始,剪贴板只在点「粘贴」时读")
        // 断开:确认框里的「断开」才调,已连接那一行有主页和「断开…」。
        let fields = sourceBody("private var listenBrainzFields: some View", in: tab)
        expectEqual(sourceHas(fields, "Button(L10n.t(\"断开\"), role: .destructive) { applyListenBrainzCommit(lbTokenEdit.disconnect()) }")
                    && sourceHas(sourceBody("private var listenBrainzAccountRow: some View", in: tab), "showListenBrainzDisconnectConfirm = true")
                    && sourceHas(sourceBody("private var listenBrainzAccountRow: some View", in: tab), "ListenBrainzLinks.profileURL(user: user)"), true,
                    "断开(契约): 走确认框;已连接那一行有主页链接")
        // 有 Token 没用户名时报已连接(页面上没有用户名这一栏)。
        expectEqual(!sourceHas(tab, "缺少用户名，无法生成听歌报告")
                    && sourceHas(sourceBody("func destinationStatus(for destination: AccountDestination", in: tab),
                                 "if config.isListenBrainzConfigured {\n            return .active(L10n.t(\"已连接\"))"), true,
                    "缺用户名(契约): 有 Token 就报已连接")
        // Last.fm 报错里写着「也可改用 ListenBrainz」的几处旁边有跳转。
        let suggestions = app("Settings/LastfmAccountSuggestions.swift")
        expectEqual(sourceHas(sourceBody("struct LastfmKeyRejectedSuggestionRow: View", in: suggestions), "SwitchToListenBrainzButton()")
                    && sourceHas(sourceBody("struct LastfmReconnectSuggestionRow: View", in: suggestions),
                                 "if LastfmAuthError.suggestsListenBrainz(detail) { SwitchToListenBrainzButton() }")
                    && sourceHas(sourceBody("struct SwitchToListenBrainzButton: View", in: suggestions),
                                 "AppActions.shared.requestSettings(.account(.listenBrainz))")
                    && sourceHas(sourceBody("private var lastfmScrobbleToggleRow: some View", in: tab),
                                 "if info.keyRejected, !info.ownKeyNeedsRelogin, !info.builtinKeyRejected {\n                        SwitchToListenBrainzButton()")
                    && sourceHas(tab, "if LastfmAuthError.suggestsListenBrainz(message) {\n                    SwitchToListenBrainzButton {"), true,
                    "Last.fm 报错带跳转(契约): 建议行、连接失败、Scrobble 开关的暂停原因、连接向导都有「改用 ListenBrainz」")
        // 说「也可改用 ListenBrainz」的文案只有这几处,新加一处要一起加按钮。系统通知放不了按钮,点了去 Last.fm 页,页头有。
        expectEqual(appCodeOccurrences(of: "也可改用 ListenBrainz"),
                    ["lyrimuse/AccountLinkingTab.swift", "lyrimuse/Settings/LastfmAccountSuggestions.swift", "lyrimuse/Settings/LastfmAuthFlow.swift",
                     "lyrimuse/Settings/LastfmMirrorNotifier.swift"],
                    "Last.fm 报错带跳转(契约): 说改用 ListenBrainz 的文案只在这几个文件")
    }
}
