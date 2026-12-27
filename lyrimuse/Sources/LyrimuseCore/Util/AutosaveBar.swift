import Foundation

/// 账号类页面(Last.fm、ListenBrainz、推送提醒、网页推送)底部那条保存状态:没在保存、没出错、不是刚保存完时整条不画,
/// 连分隔线一起(12 章决策 222)。
public enum AutosaveBar: Equatable, Sendable {
    case saving
    /// 出错时一直留着,下一次保存成功才换掉。
    case failed
    case saved

    /// 「上次保存」停多久。输入停下来之后才自动保存,那时视线还在输入框上,要够看到底部那一行;再久就又成了一条常驻的空白。
    public static let savedHold: Duration = .seconds(4)

    /// nil = 不画。`justSaved`:保存成功之后、`savedHold` 之内。
    public static func resolve(isSaving: Bool, hasError: Bool, justSaved: Bool) -> AutosaveBar? {
        if isSaving { return .saving }
        if hasError { return .failed }
        return justSaved ? .saved : nil
    }
}

/// `debug/account-save?state=…`:账号类页面底部那条状态当作在这一步,不写配置和钥匙串。`saved` 走真的停留和收起。
public enum AutosaveBarPreview: String, CaseIterable, Equatable, Sendable {
    case saving, failed, saved
}
