import AppKit
import Combine
import LyrimuseCore
import SwiftUI

// 每张卡片的连接状态——只有三态会在"账号连接"这个分类里实际出现(这里只关心"有没有
// 配好",不关心"这个功能要不要用",所以 .disabled 这个"未启用"分支在这里永远不会被
// 构造;它是给"功能开关"tab 复用同一套视觉/文案时才会用到的第四态)。颜色驱动而不是
// 纯文字驱动,一眼扫过图标颜色就能分辨状态。
enum DestinationStatus {
    case disabled                  // 灰:开关关闭,不管凭据填没填都不报错(仅"功能开关"tab 用)
    // 这是个**可选**功能,而且用户一个字段都没填过 —— 侧边栏不给徽标。
    //
    // "你没配这个可选功能"根本不是问题,拿警告图标去说它,等于让用户在一列感叹号里自己分辨哪个才是真
    // 出事了 —— 而真出事(.error)恰恰长得差不多。没什么要说的时候就什么都不说。
    //
    // 跟 .missingCreds 的分界是"碰没碰过":填了一半(网页推送有地址没令牌)仍然是 .missingCreds ——
    // 那种"我明明配过却不工作"才是真需要被指出来的。
    case notConfigured(String)     // 无徽标:可选功能,从没配过
    case missingCreds(String)      // 橙:凭据不全(hint 点名具体缺哪个字段)
    case warning(String)           // 橙:配全了,但最近一直没生效(网页推送一直连不上同步服务这类)
    case active(String? = nil)     // 绿:凭据齐全,可选带一句更具体的文案(如"已连接:xxx")
    case error(String)             // 红:硬性错误(ListenBrainz 缺 token / Last.fm 连接失败)

    var label: some View {
        // .id(L10n.current) 必须加在这里(调用方外部),不能加在 DestinationStatusLabel 自己
        // body 内部:SwiftUI 判断是否重新执行某个子 View 的 body,依据是这个子 View 自己的
        // 存储属性(这里是 status)有没有变,跟父视图是否重新渲染无关。切换语言时 status 的
        // 值没变,若 .id() 放在子 View body 内部就永远等不到被重新求值的机会。放在这里让
        // 调用方在决定"要不要跳过"之前先比较 id,id 一变就判定是全新 View、无条件整体
        // 重新构造。
        DestinationStatusLabel(status: self)
            .id(L10n.current)
    }

    // 只要图标、不带文字的紧凑版——侧边栏行(AccountSidebarRow)改用这个:
    // 一行"Last.fm + 一堆状态描述文字"在只有 220pt 宽的侧边栏里本来就挤不下、也没必要,
    // 颜色/图标本身已经足够传达"配好了没有",文字留给有更多空间、也更需要具体信息的
    // 详情页头部(仍然用上面的 label)。不需要绑 .id(L10n.current)——图标本身不随语言
    // 变化,没有"切语言后没刷新"这个问题。
    var indicator: some View {
        DestinationStatusIndicator(status: self)
    }
}

// 侧边栏这一行被选中时系统会铺一层高亮蓝底——固定的 .orange/.green/.red 不会跟着换色,
// 深绿/深红字压在亮蓝底上对比度很差、看不清。用 backgroundProminence 这个环境值(选中+
// 聚焦时是 .increased)判断当前是否铺着高亮底,是就退回 .primary(会跟随高亮底自动换成
// 清晰的颜色),不铺高亮底时才用状态本身的颜色,保持"一眼扫图标颜色分辨状态"这个设计
// 意图不变。
private struct DestinationStatusLabel: View {
    let status: DestinationStatus
    @Environment(\.backgroundProminence) private var backgroundProminence

    private var dimmed: Bool { backgroundProminence == .increased }

    var body: some View {
        // .id(L10n.current) 放在这个 body 内部不生效——SwiftUI 判断是否重新执行这个 View
        // 的 body 依据的是 DestinationStatusLabel 自己的存储属性(status)有没有变,跟
        // 父视图/List 是否重新渲染无关。真正生效的修复在 DestinationStatus.label 那个
        // 计算属性里(调用方外部),见那边的注释。
        Group {
            switch status {
            case .disabled:
                Label(L10n.t("未开启"), systemImage: "circle").foregroundStyle(.secondary)
            case .notConfigured(let hint):
                // 详情页仍然如实说明状态(用户既然点进来了就是想知道),只是外观中性 ——
                // 空心圆 + 次要色,跟"未启用"一个量级,不是警告。
                Label(hint, systemImage: "circle").foregroundStyle(.secondary)
            case .missingCreds(let hint), .warning(let hint):
                Label(hint, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(dimmed ? Color.primary : Color.orange)
            case .active(let detail):
                Label(detail ?? L10n.t("正在生效"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(dimmed ? Color.primary : Color.green)
            case .error(let msg):
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(dimmed ? Color.primary : Color.red)
            }
        }
    }
}

// DestinationStatusLabel 的图标——文字部分,同一套颜色/图标映射,只是不带 Label 的
// 文字槽位。.disabled 分支的图标沿用"circle"(空心圆),视觉上跟"未启用"这个语义
// 一致,不会被误认成"出错了"。
private struct DestinationStatusIndicator: View {
    let status: DestinationStatus
    @Environment(\.backgroundProminence) private var backgroundProminence

    private var dimmed: Bool { backgroundProminence == .increased }

    var body: some View {
        switch status {
        case .disabled:
            Image(systemName: "circle").foregroundStyle(.secondary)
        case .notConfigured:
            // 侧边栏这一档**什么都不画**。没配一个可选功能不是状态,不需要占一个位置。
            EmptyView()
        case .missingCreds, .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(dimmed ? Color.primary : Color.orange)
        case .active:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(dimmed ? Color.primary : Color.green)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(dimmed ? Color.primary : Color.red)
        }
    }
}

// 敏感凭据字段(Token/API Key/Secret)的统一展示方式:填过的凭据收成一行紧凑的"已设置 + 更改"
// (遮罩输入框一排圆点不好看,内容反正不可见,摆着也没有信息量);只有从没填过、或者用户主动点"更改"
// 时,才展开成可编辑的 SecureField。isEditing 的初始值取决于构造时刻 value 是否为空 —— 已配置的字段
// 一开始收起,从没配置过的字段一开始就是展开可填状态。
private struct SecretFieldRow: View {
    let label: String
    @Binding var value: String
    var prompt: String? = nil
    /// 输入时要不要遮成圆点。不是密钥、只是填好后收起来的字段(Telegram 的 Chat ID)传 false:粘进去得看得见对不对。
    var masked = true

    @State private var isEditing: Bool

    init(_ label: String, value: Binding<String>, prompt: String? = nil, masked: Bool = true) {
        self.label = label
        self._value = value
        self.prompt = prompt
        self.masked = masked
        self._isEditing = State(initialValue: value.wrappedValue.isEmpty)
    }

    var body: some View {
        if isEditing {
            HStack {
                // 标题常驻在框外:框里的占位字一填上内容就没了,只剩一串圆点看不出是哪一项。
                Text(label).fixedSize()
                Group {
                    if masked {
                        SecureField(label, text: $value, prompt: prompt.map(Text.init))
                    } else {
                        TextField(label, text: $value, prompt: prompt.map(Text.init))
                    }
                }
                .labelsHidden()
                .namedForAccessibility(label)
                .settingsGlassTextField()
                if !value.isEmpty {
                    Button(L10n.t("完成")) { isEditing = false }
                        .buttonBorderShape(.capsule)
                        .settingsGlassButtons()
                }
            }
        } else {
            HStack {
                Text(label)
                Spacer()
                Label(L10n.t("已设置"), systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
                Button(L10n.t("更改")) { isEditing = true }
                    .buttonBorderShape(.capsule)
                    .settingsGlassButtons()
            }
        }
    }
}

// 可连接的账号/目的地——只是 UI 层的路由标识,不涉及底层数据结构。
enum AccountDestination: Hashable, CaseIterable, Identifiable {
    case listenBrainz, lastfm, stateRelay, bark, discord
    var id: Self { self }

    var title: String {
        switch self {
        case .listenBrainz: return "ListenBrainz"
        case .lastfm: return "Last.fm"
        case .stateRelay: return L10n.t("网页推送")
        case .bark: return L10n.t("推送提醒")
        case .discord: return "Discord"
        }
    }

    /// 住在侧栏的「实验室」里(总览页 LabsPage 列出它们)。Last.fm 是顶上的身份区,ListenBrainz、Discord 在它下面的「关联平台」里,
    /// 推送提醒是分类组里的一行。ListenBrainz 不在实验室里(14 章决策 315)。
    var livesInLabs: Bool {
        switch self {
        case .stateRelay: return true
        case .listenBrainz, .lastfm, .discord, .bark: return false
        }
    }

    /// 排进侧栏「关联平台」那一行的平台,按圆标从左到右的顺序。这几页没有自己的侧栏行,停在上面时侧栏亮「关联平台」。
    /// 见 14 章决策 317、318。
    static let linkedPlatforms: [AccountDestination] = [.listenBrainz, .discord]

    var livesInLinkedPlatforms: Bool { Self.linkedPlatforms.contains(self) }

    /// 存进 `LinkedPlatforms.lastPlatformKey` 的名字:这一页的深链路径(`account/listenbrainz`)。
    var linkedPlatformKey: String { SettingsSidebarItem.account(self).deepLinkPath }

    /// 点「关联平台」那一行圆标以外的地方、键盘选中这一行、深链 `settings/linked-platforms` 进哪个平台页:正停在其中一个平台页
    /// (`current`)时就是它,否则是上次停留的那个(`remembered`,`LinkedPlatforms.lastPlatformKey` 里存的名字),没有记录时 ListenBrainz。
    static func linkedPlatformTarget(current: AccountDestination?, remembered: String?) -> AccountDestination {
        let rememberedPlatform = linkedPlatforms.first { $0.linkedPlatformKey == remembered }
        return LinkedPlatforms.rowTarget(current: current, remembered: rememberedPlatform, platforms: linkedPlatforms) ?? .listenBrainz
    }
}

// 账号图标徽标:Last.fm、ListenBrainz、Discord 用品牌图,网页推送 / 推送提醒用 iconBadge(SF Symbol 白色
// 剪影 + 纯色圆角方块背景)。放在这里而不是 SettingsView.swift 的 iconBadge 旁边——只有 AccountDestination
// 需要"某个 case 换成自定义图片"这个分支,不该让通用的 iconBadge 也认识 AccountDestination。
// 徽标一律对读屏隐藏:旁边写着平台名;单独当按钮标签的,名字挂在按钮上。
@ViewBuilder
func accountIconBadge(_ destination: AccountDestination, size: CGFloat = 20, cornerRadius: CGFloat = 5) -> some View {
    switch destination {
    case .listenBrainz:
        Image(nsImage: listenBrainzBadgeImage)
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    case .lastfm:
        lastfmBadge(size: size, cornerRadius: cornerRadius)
    case .stateRelay:
        iconBadge("dot.radiowaves.left.and.right", tint: .blue, size: size, cornerRadius: cornerRadius)
    case .bark:
        iconBadge("bell.badge.fill", tint: .red, size: size, cornerRadius: cornerRadius)
    case .discord:
        Image(nsImage: discordBadgeImage)
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }
}

// Discord 品牌图(蓝紫底 + 白色标志),标志矢量取自 Simple Icons(CC0)。整张不透明,圆角由调用方裁。
// 这里的品牌图都预先画成一组位图(`AppIconResolver.prerendered`),整张 512 直接缩到二三十像素满是锯齿。
private let discordBadgeImage: NSImage = {
    guard let path = Bundle.main.path(forResource: "DiscordIcon", ofType: "png"),
          let image = NSImage(contentsOfFile: path) else {
        // 没走 build.sh 打包(直接 swift build 跑)时找不到资源,退回 SF Symbol。
        return NSImage(systemSymbolName: "bubble.left.and.bubble.right.fill", accessibilityDescription: nil) ?? NSImage()
    }
    return AppIconResolver.prerendered(image)
}()

// Telegram 品牌图(蓝底 + 白色纸飞机),标志矢量取自 Simple Icons(CC0)。整张不透明,圆角由调用方裁。
// 「关于」页头的社群按钮用它;推送渠道的 Telegram 图标(NotificationPlatformBadge)用同一张资源。
let telegramBadgeImage: NSImage = {
    guard let path = Bundle.main.path(forResource: "TelegramIcon", ofType: "png"),
          let image = NSImage(contentsOfFile: path) else {
        return NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil) ?? NSImage()
    }
    return AppIconResolver.prerendered(image)
}()

// QQ 品牌图(蓝底 + 白色企鹅),标志矢量取自 Simple Icons(CC0)。整张不透明,圆角由调用方裁。「关于」页头的 QQ 群按钮用它。
let qqGroupBadgeImage: NSImage = {
    guard let path = Bundle.main.path(forResource: "QQIcon", ofType: "png"),
          let image = NSImage(contentsOfFile: path) else {
        return NSImage(systemSymbolName: "person.3.fill", accessibilityDescription: nil) ?? NSImage()
    }
    return AppIconResolver.prerendered(image)
}()

// ListenBrainz 官方 logo(左紫右橙的六边形)。跟 lastfmBadgeImage 同一套路:矢量描摹官方素材而不是
// 截图抠像素 —— 原始 SVG 取自 MetaBrainz 自己的 design-system 仓库(brand/logos/ListenBrainz/.../logo_icon.svg),
// 那边原文就是两个多边形(#353070 / #EB743B),照它的坐标重画成 PNG。
// 底色留透明:官方 logo 本身是双色图形、不是"纯色底+白符号"那种形状,填一层底反而失真,
// 而透明底在浅色/深色模式下都立得住。
// 不加 private:Dock 菜单的 ListenBrainz 那一条也用它(DockMenuController)。
let listenBrainzBadgeImage: NSImage = {
    guard let path = Bundle.main.path(forResource: "ListenBrainzIcon", ofType: "png"),
          let image = NSImage(contentsOfFile: path) else {
        // 跟 Last.fm 那支同样的兜底:没走 build.sh 打包时(直接 swift build 跑)找不到资源,
        // 退回旧的 SF Symbol,别让图标位裸奔成空白。
        return NSImage(
            systemSymbolName: "waveform.circle.fill", accessibilityDescription: nil) ?? NSImage()
    }
    return AppIconResolver.prerendered(image)
}()

// 不加 private:菜单栏面板底栏那一项(见 MenuBarPanel.footer)也要用同一张品牌图 ——
// 那儿只有约 105pt 宽,靠"Last.fm"三个字加个泛化符号说不清是哪个服务,品牌图一眼就认得出。
/// Last.fm 品牌图,**必须**经由这个函数画。
///
/// 资源本身四角是**不透明的纯白**:实测 LastfmIcon.png 512×512、`hasAlpha=true` 但
/// **一个透明像素都没有**,红色圆角方块之外的四角是 R1 G1 B1 A1(圆角半径约边长的 20%)。
/// 浅色界面上白角混在白底里看不出来,深色模式下就是四个白点。
///
/// 所以每一处都得按圆角裁一次。半径默认取 **22%**(比美术的 ~20% 略大),宁可切掉一丝红也
/// 不留白边;调用方要对齐别处的圆角时可以显式传。
///
/// 没去改那张 PNG:白角要抠干净得按几何遮罩或从四角泛洪,而图**内部**的"as"字母也是纯白,
/// 全局键白会把字母一起打穿;裁剪这条路的边缘由 SwiftUI 抗锯齿,更干净也可逆。
// 不加 @MainActor:accountIconBadge 是 nonisolated 的自由函数,得能调它。
func lastfmBadge(size: CGFloat, cornerRadius: CGFloat? = nil) -> some View {
    Image(nsImage: lastfmBadgeImage)
        .resizable()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.22,
                                    style: .continuous))
        .accessibilityHidden(true)
}

// 真实的 Last.fm 品牌图标(红底+白色"scrobble"符号)。素材取自 Simple Icons(CC0 授权、专门收录给第三方集成
// 场景用的品牌图标合集),矢量描摹自 Last.fm 官方标志,不是从官网截图里抠像素。用 Bundle.main 而不是
// Bundle.module(原因见 L10n.swift 顶部注释),PNG 由 build.sh 拷进 Contents/Resources/。不设 isTemplate ——
// 它不需要跟随系统明暗色重新上色,品牌色本身就该固定显示红+白。
let lastfmBadgeImage: NSImage = {
    guard let path = Bundle.main.path(forResource: "LastfmIcon", ofType: "png"),
          let image = NSImage(contentsOfFile: path) else {
        // 找不到就退回泛化符号兜底(比如 swift build 直接跑、没走 build.sh 打包的场景),
        // 不让图标位置裸奔成空白。
        return NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil) ?? NSImage()
    }
    return AppIconResolver.prerendered(image)
}()

// 抽成自由函数而不是 AccountLinkingTab 的实例方法——侧边栏行(AccountSidebarRow)和
// 详情页头部(AccountLinkingTab.detailHeader)两处都要算同一个目的地的状态,不想维护
// 两份逻辑。两边各自持有同一对共享单例(ConfigStore.shared/LastfmConnectController.shared)
// 的 @ObservedObject 引用,传进来算,不做隐式全局访问。
/// Last.fm 显示用的账号名:scrobble 用户名优先,回落到只读用的用户名(只填了读的那半边时
/// 仍然报得出名字)。抽出来是因为菜单栏面板底栏也要显示同一个名字 —— 回落顺序只该有一份。
@MainActor
func lastfmDisplayName(config: ConfigStore) -> String {
    config.lastfmScrobbleUsername.isEmpty ? config.lastfmUser : config.lastfmScrobbleUsername
}

@MainActor
/// mirrorInfo 是引擎落盘的"授权已失效"状态,调用方从 LastfmMirrorStatusWatcher
/// 取 —— 必须经由观察器而不是在这里直接读文件:文件被删(引擎自愈)不触发任何
/// SwiftUI 观察,直接读的话红标会滞留到下一次无关的重渲染。relayVerdict 是引擎报的网页推送结果,
/// 同理从 RelayPushStatusWatcher 取;lbInfo 是引擎报的 ListenBrainz 令牌被拒,从 ListenBrainzSubmitStatusWatcher 取;
/// notifyLatest 是每个推送渠道最近一次推送,从 NotificationDeliveryWatcher 取。
func destinationStatus(for destination: AccountDestination, config: ConfigStore, lastfmConnect: LastfmConnectController, mirrorInfo: LastfmMirrorStatus.Info?,
                       relayVerdict: RelayPushStatus.Verdict = .ok, lbInfo: ListenBrainzSubmitStatus.Info? = nil,
                       lbBacklog: Int = 0, lbSubmitting: Bool = true,
                       lastfmBacklog: Int = 0, lastfmScrobbling: Bool = true,
                       notifyLatest: [String: NotificationDeliveryLog.Entry] = [:]) -> DestinationStatus {
    switch destination {
    case .listenBrainz:
        // 引擎报令牌被拒压过「已连接」:提交全停在待重发队列里,绿标就是在撒谎(同 Last.fm 的「授权已失效」)。
        if config.isListenBrainzConfigured, lbInfo != nil { return .error(L10n.t("Token 已失效")) }
        // 待重发队列积压 30 分钟以上:提交一直交不上去(网络或服务异常),橙色。判据同 Last.fm 侧栏那一行(14 章决策 308)。
        // 暂停提交时不报:队列是用户自己停下的,不是交不上去(同 LastfmAccountAlert 的 scrobbling 判据)。
        if config.isListenBrainzConfigured, lbSubmitting, lbBacklog > 0 {
            return .warning(String(format: L10n.plural("收听提交失败，%@ 首待重发", count: lbBacklog), "\(lbBacklog)"))
        }
        // ListenBrainz 是可选账号(只想用悬浮歌词可以完全不配),未配置不算硬性错误,
        // 跟其它卡片一致用橙色"缺凭据"提示。
        if config.isListenBrainzReadable {
            return .active(String(format: L10n.t("已连接 · @%@"), config.listenbrainzUser))
        }
        // 有 Token、还没取到用户名(导入的配置、旧版本存的):提交照常在跑,页面上也没有用户名这一栏,不报缺东西;
        // 打开 ListenBrainz 页时校验会把用户名取回来。见 12 章决策 113。
        if config.isListenBrainzConfigured {
            return .active(L10n.t("已连接"))
        }
        return .notConfigured(L10n.t("未配置（可选）"))
    case .stateRelay:
        // 一个字段都没填 = 没碰过;填了地址没填令牌 = 真的缺东西,那个仍然报橙色。
        if config.isStateRelayUntouched { return .notConfigured(L10n.t("未配置（可选）")) }
        if let hint = config.stateRelayMissingHint() { return .missingCreds(hint) }
        // 填全了不等于推得出去:引擎报的推送结果压过「已配置」。
        guard let problem = relayPushProblem(relayVerdict) else { return .active() }
        return problem.isError ? .error(problem.text) : .warning(problem.text)
    case .lastfm:
        if case .failed(let msg) = lastfmConnect.state { return .error(msg) }
        // 徽标只报"连没连",不展开读/写两条链路各自的配置状态——那是内部架构,
        // 不是用户需要理解的东西,见 lastfmFields 顶部注释。
        if config.lastfmScrobbleSessionKey.isEmpty { return .notConfigured(L10n.t("未配置（可选）")) }
        // 引擎报告凭据已死——必须压过"已连接":本地攥着的凭据是废的,绿标就是在撒谎。key 被拒(要 Last.fm Pro)
        // 跟授权失效出路不同,分开说。
        if let mirrorInfo {
            if mirrorInfo.ownKeyNeedsRelogin { return .warning(L10n.t("需重新登录")) }
            if mirrorInfo.builtinKeyRejected { return .error(L10n.t("内置 API Key 未开通 Pro")) }
            return .error(mirrorInfo.keyRejected ? L10n.t("需要 Last.fm Pro") : L10n.t("授权已失效"))
        }
        // 待重发积压 30 分钟以上:同 ListenBrainz 那支,判据和说法同侧栏提示(LastfmAccountAlert 的 scrobbleBacklog);
        // Scrobble 关着时不报。
        if lastfmScrobbling, lastfmBacklog > 0 {
            return .warning(String(format: L10n.plural("Scrobble 发送失败，%@ 首待重发", count: lastfmBacklog), "\(lastfmBacklog)"))
        }
        let name = lastfmDisplayName(config: config)
        return .active(name.isEmpty ? nil : String(format: L10n.t("已连接 · %@"), name))
    case .bark:
        // 一个渠道都没有 = 没碰过;有渠道但都停用 / 没填齐不算出错(停用是用户自己选的),也不给徽标。
        if let hint = config.pushMissingHint() { return .notConfigured(hint) }
        // 渠道填齐了不等于推得出去:启用着的渠道最近一次推送没成,压过「已设置」。
        let failing = config.activeNotificationChannels.filter { notifyLatest[$0.id]?.ok == false }
        if let first = failing.first {
            return .warning(failing.count == 1
                ? String(format: L10n.t("「%@」上次推送失败"), first.displayName)
                : String(format: L10n.t("%d 个渠道上次推送失败"), failing.count))
        }
        return .active(notificationChannelSummary(config.activeNotificationChannels))
    case .discord:
        return discordDestinationStatus()
    }
}

/// 推送提醒的状态摘要:一个渠道写它的名字,几个写「N 个渠道」。
func notificationChannelSummary(_ channels: [NotificationChannel]) -> String {
    channels.count == 1 ? channels[0].displayName : String(format: L10n.t("%d 个渠道"), channels.count)
}

/// Discord 卡的状态。连接状态在 `DiscordPresenceController`,调用方要观察它,徽标才跟着变。
/// 没开 Discord 不算问题,跟没配的可选功能一样不给徽标。
@MainActor
private func discordDestinationStatus() -> DestinationStatus {
    guard AppSettings.shared.discordPresenceEnabled else { return .notConfigured(L10n.t("未开启")) }
    let status = DiscordPresenceController.shared.status
    switch status {
    case .connected: return .active(discordStatusText(status))
    case .refused: return .error(discordStatusText(status))
    case .off, .waiting: return .notConfigured(discordStatusText(status))
    }
}

/// Discord 连没连上、卡在哪一步,一句话。Discord 页开关下面那行和账号状态共用。
func discordStatusText(_ status: DiscordPresenceController.Status) -> String {
    switch status {
    case .connected(let user):
        return user.map { String(format: L10n.t("已连接 · @%@"), $0.username) } ?? L10n.t("已连接")
    case .refused:
        return L10n.t("Discord 拒绝连接")
    case .waiting(.notInstalled):
        return L10n.t("此 Mac 未安装 Discord")
    case .waiting(.notRunning):
        return L10n.t("Discord 未打开")
    case .off, .waiting(.connecting):
        return L10n.t("正在连接 Discord…")
    }
}

/// 网页推送推不出去时的那句话和轻重:配置错报红,一直连不上报橙;推送正常为 nil。侧边栏徽标和「网页推送」页
/// 那行说明共用。
@MainActor
func relayPushProblem(_ verdict: RelayPushStatus.Verdict) -> (text: String, isError: Bool)? {
    switch verdict {
    case .ok: return nil
    case .misconfigured(let problem): return (relayPushProblemText(problem), true)
    case .unreachable(let problem): return (relayPushProblemText(problem), false)
    }
}

@MainActor
private func relayPushProblemText(_ problem: RelayPushStatus.Problem) -> String {
    switch problem {
    case .token: return L10n.t("访问令牌无效，同步服务拒绝了推送")
    case .address: return L10n.t("同步服务地址有误")
    case .rejected(let code): return String(format: L10n.t("同步服务拒绝推送（%d）"), code)
    case .server(let code): return String(format: L10n.t("同步服务持续出错（%d），网页上的状态未更新"), code)
    case .network: return L10n.t("无法连接同步服务，网页上的状态未更新")
    case .quota(let until):
        return String(format: L10n.t("同步服务今日写入额度已用完，%@ 恢复推送"),
                      until.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
    }
}

// "账号连接"侧边栏的一行(图标+名称+状态徽标)——单独抽成一个 View,而不是内嵌在
// SettingsView 里当作普通 Label,因为它需要订阅 ConfigStore/LastfmConnectController
// 才能实时刷新状态徽标(比如保存后从"还没有配置"变成"已连接")。这一行跟"播放"
// "外观"等其它分类平级放在 SettingsView 外层同一个 List 的 Section("账号连接")里——
// 全窗口自始至终只有一层真正的侧边栏 List。
//
// 这一层不能再拆出第二层"看起来像侧边栏"的容器:嵌套 NavigationSplitView 会导致外层
// 侧边栏/工具栏在窗口级 chrome 上跟内层打架(外层侧边栏整个不渲染、内层列表行错位重叠);
// 手搭的 HStack+List(.listStyle(.sidebar)) 能绕开这个冲突,但拿不到 AppKit 只对"真正的
// 侧边栏列"做的窗口圆角遮罩,背景材质会在窗口角落露出一块方形黑影。全窗口只留一层真正的
// NavigationSplitView 侧边栏,"账号"这一级用 Section 分组变成这层真侧边栏里的普通行,
// 是唯一不会跟 AppKit 窗口级 chrome 打架的做法。
struct AccountSidebarRow: View {
    let destination: AccountDestination

    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var lastfmConnect = LastfmConnectController.shared
    // "授权已失效"红标的数据源。订阅观察器(而不是渲染时直接读文件)才能让红标在
    // 引擎自愈删掉状态文件后自己消失,见 LastfmMirrorStatusWatcher 注释。
    @ObservedObject private var mirrorStatus = LastfmMirrorStatusWatcher.shared
    // 「网页推送」推不出去时的红 / 橙徽标,订阅理由同上(见 RelayPushStatusWatcher)。
    @ObservedObject private var relayStatus = RelayPushStatusWatcher.shared
    @ObservedObject private var lbStatus = ListenBrainzSubmitStatusWatcher.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var notifyLog = NotificationDeliveryWatcher.shared
    // 只为了让这一行在手动切换语言时重新渲染——这个 View 本身已经嵌在 SettingsView
    // 的 List 里,父视图理论上会因为语言变化重新构造子行,这里独立再观察一份是保险,
    // 不依赖 ForEach 复用行为的具体细节。
    @ObservedObject private var languageSettings = AppSettings.shared
    // 跟旁边的分类行一个样:平时只有图标和名字,出了问题(红 / 橙)才在名字后面挂一个状态图标,
    // 配好了、正常的绿勾不显示(同「播放器」只在有警告时挂计数、「实验室」那一行只报要处理的)。
    // 具体是什么问题看详情页头部的状态胶囊。
    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(destination.title)
                if let attention {
                    attention.indicator
                }
            }
        } icon: {
            accountIconBadge(destination)
        }
    }

    private var attention: DestinationStatus? {
        let status = destinationStatus(for: destination, config: config, lastfmConnect: lastfmConnect,
                                       mirrorInfo: mirrorStatus.info, relayVerdict: relayStatus.verdict, lbInfo: lbStatus.info,
                                       lbBacklog: lbStatus.backlog, lbSubmitting: features.listenBrainzSubmit,
                                       lastfmBacklog: mirrorStatus.scrobbleBacklog, lastfmScrobbling: features.lastfmMirrorScrobble,
                                       notifyLatest: notifyLog.latestByChannel)
        switch status {
        case .error, .missingCreds, .warning: return status
        default: return nil
        }
    }
}

// 账号连接:回答"配好了没有"这个问题;每张账号卡片里也带对应的"要不要用这个功能"
// 开关(比如"推送状态到网页/徽章"),那是各个账号自己的开关,不是一个笼统的"功能开关"分类。
//
// 只负责渲染"某一个目的地"的详情/编辑区+底部保存栏,不管"当前选中哪个账号"——侧边栏
// (AccountSidebarRow)跟 SettingsView 的分类列表在同一个 List 里,"选中哪个目的地"这件事完全交给
// 外层,这个 View 只需要知道 destination 是谁。
//
// 完全不依赖 FeatureSettingsStore——只碰 ConfigStore,底部保存栏直接复用现成的
// ConfigStore.save()(持久化+异步重启+提交快照一步到位)。字段直接双向绑定 ConfigStore
// 的 @Published 属性(不是本地编辑缓冲区)——切换外层选中的账号不会丢失任何输入,因为
// 数据本来就活在共享的 ConfigStore 里,跟"当前显示哪个账号"完全无关。
struct AccountLinkingTab: View {
    let destination: AccountDestination
    /// 设置窗口看不见时停掉下面那条补记待补数的轮询(见 PreviewHostVisibility.swift)。
    @Environment(\.previewHostVisible) private var windowVisible
    /// 那条轮询上一次处理过的收听日志修改时间。存在视图状态里而不是循环的局部变量:窗口看不见时循环停掉,
    /// 重新看得见时要接着跟停之前那一次比,否则看不见期间追加的收听会被当成"已经看过"。
    /// 两层可选:外层 nil = 这一页还没记过;`.some(nil)` = 记过,当时日志文件不存在。
    @State private var listenLogSeen: Date??
    // 只用于同一个模块内"这个统计功能还依赖另一个账号"的跨账号跳转(比如 Last.fm 卡片
    // 里的"每周听歌小结"依赖推送提醒、"历史 Top10"依赖网页推送)——由 SettingsView 传入
    // 同一个改 selection 的闭包,点击后把侧边栏选中切到对应账号。
    var onJumpToAccount: (AccountDestination) -> Void = { _ in }

    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var spotifyLink = LastfmSpotifyLinkMonitor.shared
    @ObservedObject private var lbServices = ListenBrainzServicesMonitor.shared
    @ObservedObject private var lastfmHistory = ListenBrainzLastfmHistoryStore.shared
    @ObservedObject private var webImport = ListenBrainzWebImportStore.shared
    @ObservedObject private var lbBackfill = ListenBrainzBackfillService.shared
    @ObservedObject private var lastfmConnect = LastfmConnectController.shared
    @ObservedObject private var backfill = ScrobbleBackfillService.shared
    // "Last.fm 拒绝了写入"红条的数据源,订阅理由见 LastfmMirrorStatusWatcher 注释
    // (引擎自愈删文件后红条要自己消失,熔断落文件后开着的窗口也要自己冒出来)。
    @ObservedObject private var mirrorStatus = LastfmMirrorStatusWatcher.shared
    // 「网页推送」页那行推送状态说明的数据源(见 RelayPushStatusWatcher)。
    @ObservedObject private var relayStatus = RelayPushStatusWatcher.shared
    @ObservedObject private var lbStatus = ListenBrainzSubmitStatusWatcher.shared
    @ObservedObject private var notifyLog = NotificationDeliveryWatcher.shared
    // 默认展开:一进页面就直接看到清单,想收起自己点一下;清单自己限高滚动(见 pendingListensRow),
    // 攒到几十首也不会把整页顶开。不做成偏好持久化(只是这一次开窗的初始状态)。
    @State private var pendingListensExpanded = true
    /// ListenBrainz 页没连账号时「账号信息」卡里本机记录清单的展开,默认展开,同 pendingListensExpanded。
    @State private var lbLocalListensExpanded = true
    // 只为了让手动切换语言时这块详情页重新渲染,同 AccountSidebarRow 的理由。
    @ObservedObject private var languageSettings = AppSettings.shared
    @ObservedObject private var appSettings = AppSettings.shared
    @ObservedObject private var discord = DiscordPresenceController.shared

    @State private var isSaving = false
    /// 刚保存成功的时刻,过了 `AutosaveBar.savedHold` 清成 nil。
    @State private var lastSavedAt: Date?
    @ObservedObject private var savePreview = AutosaveBarPreviewStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // 开关校验采用"打开时才校验,没满足就弹窗"(而不是预先灰置+旁边常驻小字提示)。
    // missingPrereqAlert 非 nil 就弹一次;body 上只挂一个 .alert,所有开关共用同一套。
    private struct MissingPrereqAlert: Identifiable {
        let id = UUID()
        let message: String
        let jumpTarget: AccountDestination?
    }
    @State private var missingPrereqAlert: MissingPrereqAlert?
    @StateObject private var tokenCheck = ListenBrainzTokenCheck()
    /// ListenBrainz「账号 Token」那一行的草稿和它自己的校验:输入框只改草稿,校验通过才写进配置(`applyListenBrainzCommit`)。
    @State private var lbTokenEdit = ListenBrainzTokenEdit()
    /// 「更改 Token…」之后输入框该拿焦点并全选(`SecureFieldSelectAll` 做完置回 false)。
    @State private var lbTokenSelectAllPending = false
    @StateObject private var lbDraftCheck = ListenBrainzTokenCheck()
    @State private var showListenBrainzDisconnectConfirm = false
    @ObservedObject private var lbPreview = ListenBrainzLinkPreviewStore.shared
    // "连接 Last.fm"向导 sheet 开没开——见 lastfmFields 顶部注释,未连接时打开
    // scrobble 开关就是打开它。
    @State private var showLastfmWizard = false
    // 「断开」的确认框 —— 重连要重新走一遍浏览器授权,一次误点的代价不小,值得拦一下
    // (发散采纳)。
    @State private var showLastfmDisconnectConfirm = false
    // 连接向导第一步「准备密钥」是不是展开着(两个输入框)。打开向导时密钥没填全就展开。
    @State private var lastfmKeysEditing = false
    // 向导用内置 key(一键登录):没有「准备密钥」那一步。打开向导时按 lastfmPrefersBuiltin 定,向导里可以换成自己的 key。
    @State private var lastfmWizardBuiltin = false

    var body: some View {
        // 用跟其余设置分类同一套卡片组件(见 SettingsDesignSystem.swift);底部那条自动保存状态放在滚动区之外,
        // 出现时不跟着内容滚走,平时不占地方(autosaveStatusBar)。
        //
        // Last.fm 连接向导和 SecretFieldRow 没有拆成 SettingsRow:它们各自带着真实逻辑(密钥的展开/收起、
        // 三步授权状态机),硬塞进"图标+标题+尾部控件"这个模子要重写控件本身,而这是全 App 最不该冒风险
        // 重写的地方(授权流程一旦坏掉,用户连不上账号且不容易看出是 UI 改动导致的)。这些成组控件整块放进
        // SettingsRawRow,拿到跟其它行一致的内边距即可。
        VStack(spacing: 0) {
            SettingsPageCustomHeader {
                // 各目的地同一种居中页头:图标、名字、一句介绍、状态胶囊。连接状态只在胶囊里写;ListenBrainz、Last.fm 连着账号时
                // 账号名、主页、账号动作、提交开关和待补交也在胶囊这一块(accountHeaderStatus)。见 12 章决策 156、159、169。
                VStack(spacing: 6) {
                    accountIconBadge(destination, size: 52, cornerRadius: 12)
                        .accessibilityHidden(true)
                        .padding(.bottom, 2)
                    Text(destination.title)
                        .font(.system(size: 22, weight: .bold))
                    if let intro = cardIntroText {
                        Text(intro)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if destination == .discord {
                        discordAccountChip
                            .padding(.top, 4)
                    } else {
                        accountHeaderStatus
                            .padding(.top, 4)
                    }
                }
            } content: {
                fields
            }
        }
        // 浮在底部、不占布局:它出现和到点收起时,滚到底的内容不跟着挪。Discord 卡的设置当场写进偏好,没有要保存的东西。
        .overlay(alignment: .bottom) {
            if destination != .discord {
                autosaveStatusBar
            }
        }
        // 文本字段(Token/API Key/Secret/Webhook 地址等,由 ConfigStore 承载)自动保存:
        // 不用 .onChange(of:)逐字符/失焦触发,而是监听 config.objectWillChange(任何
        // @Published 字段变化都会发一次信号,包括 Last.fm 连接成功后自动写入的
        // lastfmScrobbleSessionKey/lastfmScrobbleUsername)做 1.2 秒防抖,避免每敲一个
        // 字符/每次切换字段就重启一次引擎,也不需要给每个字段分别写 onChange。
        // performAutoSave() 内部会先判断 isDirty,不会被 lastError 这类非表单内容变化
        // 误触发做无意义的写盘+重启。
        .onReceive(config.objectWillChange.debounce(for: .milliseconds(1200), scheduler: DispatchQueue.main)) {
            Task { await performAutoSave() }
        }
        // 启动那一下钥匙串没读出来时账号全显示成未连接:进这一页再读一次。上次没存成的也再存一次。
        .onAppear {
            config.reloadIfVaultWasUnreadable()
            Task { await config.retryFailedSave() }
        }
        // 兜底:防抖计时器还没到 1.2 秒、用户就切换到别的账号卡片(这个 View 会被销毁
        // 重建)或者关掉设置窗口,不能让这最后一段编辑内容悄悄丢掉不生效。
        .onDisappear {
            if config.isDirty {
                Task {
                    await performAutoSave()
                    await config.retryFailedSave()
                }
            }
        }
        .alert(
            L10n.t("需要先完成配置"),
            isPresented: Binding(
                get: { missingPrereqAlert != nil },
                set: { if !$0 { missingPrereqAlert = nil } }
            ),
            presenting: missingPrereqAlert
        ) { alert in
            if let target = alert.jumpTarget {
                Button(String(format: L10n.t("前往配置「%@」"), target.title)) { onJumpToAccount(target) }
                Button(L10n.t("取消"), role: .cancel) {}
            } else {
                Button(L10n.t("好"), role: .cancel) {}
            }
        } message: { alert in
            Text(alert.message)
        }
        // 跟 SettingsView.swift 里给每个 Form 加 .id(L10n.current) 同一次修复、同一个
        // 理由——这个详情页整体也绑一份,双重保险,详细机制见 DestinationStatus.label
        // 的注释。
        .id(L10n.current)
    }

    // 关闭永远放行;打开前先查前置条件——sameCardHint 非 nil 就是"这张卡自己的字段
    // 还没填好"(没有跳转,弹完窗留在原地填);crossCard 非 nil 才检查另一张卡,同样
    // 缺了就弹窗+带跳转按钮。两层都过了才真的调用 apply(true)。
    private func toggleGuarded(
        _ newValue: Bool,
        sameCardHint: String?,
        crossCard: (hint: String?, target: AccountDestination)? = nil,
        apply: (Bool) -> Void
    ) {
        guard newValue else { apply(false); return }
        if let sameCardHint {
            missingPrereqAlert = MissingPrereqAlert(message: String(format: L10n.t("请先在此卡片中填写：%@"), sameCardHint), jumpTarget: nil)
            return
        }
        if let crossCard, let hint = crossCard.hint {
            missingPrereqAlert = MissingPrereqAlert(message: String(format: L10n.t("需要先配置「%@」（%@）"), crossCard.target.title, hint), jumpTarget: crossCard.target)
            return
        }
        apply(true)
    }

    // 这两个 helper 按 lyrimuse-engine/digest.go 的 resolveDigestSource 同一套规则在 Swift 侧
    // 算一遍——两边各自独立实现(跑在不同进程/语言里),规则必须保持一致,改一处务必同步
    // 改另一处。
    //
    // resolvedDigestSource:preference 非空且对应账号确实配好了就用它(手选 Last.fm 读接口被拒也不换,那一档小块置灰);
    // 否则(跟随)按"Last.fm 配好且读得通→Last.fm,再看 ListenBrainz,都不行时配好的 Last.fm,都没配→空字符串
    // (交给调用方按'需要先配置'处理)"解析。读不通 = 个人 key 和内置 key 只读请求都被拒(引擎 lastfmReadsRejectedOnEveryKey)。
    private func resolvedDigestSource(preference: String) -> String {
        let lastfmOK = config.lastfmBridgeMissingHint() == nil
        // 数据源是要去**读**统计的,所以看 isListenBrainzReadable(token+用户名),
        // 不是 isListenBrainzConfigured(只有 token)—— 后者会让只填 token 的用户
        // 在这里看到 ListenBrainz 可选,而引擎那边永远跳过。
        let lbOK = config.isListenBrainzReadable
        switch preference {
        case "lastfm": if lastfmOK { return "lastfm" }
        case "listenbrainz": if lbOK { return "listenbrainz" }
        default: break
        }
        if lastfmOK, !lastfmReadsBlocked { return "lastfm" }
        if lbOK { return "listenbrainz" }
        if lastfmOK { return "lastfm" }
        return ""
    }

    /// Last.fm 只读请求能用的每把 key 都被拒(要 Pro、key 失效),读引擎记的结论。
    private var lastfmReadsBlocked: Bool {
        mirrorStatus.readBlock(ownKey: lastfmOwnKey).blocked
    }

    /// 「数据来源」分段里灰掉的 Last.fm 那一档悬停时的说明。只读请求只走内置 key 时说内置那把,否则说个人 key
    /// (`readBlock.builtin`,跟 Last.fm 页头 key 那行「内置 / 个人 API Key · 未开通 Pro」一致)。见 15 章决策 181。
    private var lastfmReadsBlockedHelp: String {
        mirrorStatus.readBlock(ownKey: lastfmOwnKey).builtin
            ? L10n.t("内置 API Key 未开通 Pro，听歌报告读不到 Last.fm 数据")
            : L10n.t("你的 API Key 未开通 Pro，听歌报告读不到 Last.fm 数据")
    }

    /// 这一档解析出来用 Last.fm、Last.fm 读不通:取不到数、推不出去(引擎 digestSourceFor 同一套判定)。小块整块置灰、开关点不了
    /// (开关的值不动,读得通后照原样生效),小字只写「需要 Last.fm Pro」。见 15 章决策 164。
    private func digestUnavailable(preference: String) -> Bool {
        resolvedDigestSource(preference: preference) == "lastfm" && lastfmReadsBlocked
    }

    /// 四档都不可用时,「每类列出」「推送时间」也置灰;「数据来源」不置灰,要能切到 ListenBrainz。
    private var allDigestsUnavailable: Bool {
        Self.digestSourceKeys.allSatisfy { digestUnavailable(preference: features[keyPath: $0]) }
    }

    // digestCrossCard:给 toggleGuarded 的 crossCard 参数用——按"这次实际会用哪个数据源"
    // 动态指向对应的账号卡片。source 为空(两个账号都没配)时仍需要给一个具体的 target(toggleGuarded
    // 的 tuple 里这个字段不是 Optional),这里选 ListenBrainz 卡片没有特殊含义,纯粹是两个都不满足时
    // 随便选一个当跳转目标。
    private func digestCrossCard(source: String) -> (hint: String?, target: AccountDestination) {
        switch source {
        case "lastfm": return (hint: config.lastfmBridgeMissingHint(), target: .lastfm)
        case "listenbrainz": return (hint: config.isListenBrainzReadable ? nil : L10n.t("缺少用户名"), target: .listenBrainz)
        default: return (hint: L10n.t("未配置"), target: .listenBrainz)
        }
    }

    // digestSourcePicked:两个"数据源" Picker 的 set 分支共用。
    //
    // get 读的是 resolvedDigestSource(**解析后**的值),所以 set 不能无条件写偏好:选一个还没配好的源
    // (比如 ListenBrainz 一个字段都没填)时,偏好会被静默写盘并触发 save()(重写配置文件、重启引擎),
    // Picker 却因为 get 把它解析回 Last.fm 立刻弹回去 —— 用户看到"点了没反应",等哪天真把那个账号配好,
    // 数据源会自己悄悄换过去。
    //
    // 所以没配好就不写偏好、也不重启引擎,复用开关那套 missingPrereqAlert("需要先配置「X」"+跳转到
    // 对应账号卡片)给出跟 toggleGuarded 一致的反馈。digestCrossCard 本来就是按 source 返回 (hint, target)
    // 的,直接拿它判断配好了没。已经落过一个用不了的偏好时,改选一个配好的源就能把它治回来。
    private func digestSourcePicked(_ picked: String, current: String, apply: (String) -> Void) {
        guard picked != current else { return }
        let cross = digestCrossCard(source: picked)
        if let hint = cross.hint {
            missingPrereqAlert = MissingPrereqAlert(
                message: String(format: L10n.t("需要先配置「%@」（%@）"), cross.target.title, hint),
                jumpTarget: cross.target
            )
            return
        }
        apply(picked)
    }

    /// 四档报告各自的数据源偏好(FeatureSettingsStore 里各存一份,引擎按档读)。
    private static let digestSourceKeys: [ReferenceWritableKeyPath<FeatureSettingsStore, String>] =
        [\.dailyDigestSource, \.weeklyDigestSource, \.monthlyDigestSource, \.yearlyDigestSource]

    /// 「听歌报告」卡顶上那一行「数据来源」显示的值:四档实际用的源里最多的那个(并列时取日报的)。
    /// 存储照旧是四档各一份,这一行只是一次改四份的入口;某一档右键单独换过的,那一行副标题会注明。
    private var sharedDigestSource: String {
        let resolved = Self.digestSourceKeys.map { resolvedDigestSource(preference: features[keyPath: $0]) }
        let lastfm = resolved.filter { $0 == "lastfm" }.count
        let lb = resolved.filter { $0 == "listenbrainz" }.count
        if lastfm == lb { return resolved[0] }
        return lastfm > lb ? "lastfm" : "listenbrainz"
    }

    /// 「数据来源」那一行:选了就把四档一起改成它。选了还没配好的源走 digestSourcePicked 的提示,不落盘。
    private var sharedDigestSourceBinding: Binding<String> {
        Binding(
            get: { sharedDigestSource },
            set: { picked in
                digestSourcePicked(picked, current: sharedDigestSource) { value in
                    for key in Self.digestSourceKeys { features[keyPath: key] = value }
                    Task { await features.save() }
                }
            }
        )
    }

    /// 某一档单独的数据源(右键那一行):显示「这次实际会用哪个」,选了还没配好的源走 digestSourcePicked 的提示,不落盘。
    private func digestSourceBinding(_ source: ReferenceWritableKeyPath<FeatureSettingsStore, String>) -> Binding<String> {
        Binding(
            get: { resolvedDigestSource(preference: features[keyPath: source]) },
            set: { picked in
                digestSourcePicked(picked, current: features[keyPath: source]) {
                    features[keyPath: source] = $0
                    Task { await features.save() }
                }
            }
        )
    }

    /// 一档报告的开关:打开前过 toggleGuarded(推送渠道没配、数据源账号没配好就弹提示)。
    private func digestEnabledBinding(
        _ enabled: ReferenceWritableKeyPath<FeatureSettingsStore, Bool>,
        source: ReferenceWritableKeyPath<FeatureSettingsStore, String>
    ) -> Binding<Bool> {
        Binding(
            get: { features[keyPath: enabled] },
            set: { newValue in
                let resolved = resolvedDigestSource(preference: features[keyPath: source])
                toggleGuarded(newValue,
                    sameCardHint: config.pushMissingHint(),
                    crossCard: digestCrossCard(source: resolved)
                ) { v in features[keyPath: enabled] = v; Task { await features.save() } }
            }
        )
    }

    private static func digestSourceName(_ source: String) -> String {
        source == "listenbrainz" ? "ListenBrainz" : "Last.fm"
    }

    /// 「听歌报告」卡里的一档(开关小块):图标、名字、什么时候推、开关。这一档的数据源跟「四档共用」那一项不一样时小字注明;
    /// 右键单独换这一档的数据源(绝大多数人四档用同一个源,单独换的入口不占地方)。有两个以上推送渠道时开关左边多一个
    /// 「推到哪些渠道」的小下拉(NotificationRoutePicker,event 是引擎的事件名,见 Core `NotificationRouting`)。
    private func digestTile(
        icon: String, title: String, schedule: String, event: String,
        enabled: ReferenceWritableKeyPath<FeatureSettingsStore, Bool>,
        source: ReferenceWritableKeyPath<FeatureSettingsStore, String>
    ) -> some View {
        let own = resolvedDigestSource(preference: features[keyPath: source])
        let unavailable = digestUnavailable(preference: features[keyPath: source])
        var subtitle = own.isEmpty || own == sharedDigestSource
            ? schedule
            : schedule + " · " + String(format: L10n.t("数据来源：%@"), Self.digestSourceName(own))
        if unavailable { subtitle = L10n.t("需要 Last.fm Pro") }
        // .disabled 要在 .contextMenu 里面:右键换这一档的来源是不可用时唯一的出路,不能跟着禁掉。
        return SettingsToggleTile(icon: icon, title: title, detail: subtitle, isOn: digestEnabledBinding(enabled, source: source)) {
            NotificationRoutePicker(config: config, event: event)
        }
        .disabled(unavailable)
        .contentShape(Rectangle())
        .contextMenu {
            if digestSourcesChoosable {
                Picker(L10n.t("这份报告的数据来源"), selection: digestSourceBinding(source)) {
                    Text("Last.fm").tag("lastfm").disabled(lastfmReadsBlocked)
                    Text("ListenBrainz").tag("listenbrainz")
                }
                .pickerStyle(.inline)
            }
        }
    }

    /// 听歌报告的数据源能不能选:Last.fm 与 ListenBrainz 都能读统计时才能(判据同 resolvedDigestSource)。
    private var digestSourcesChoosable: Bool {
        config.lastfmBridgeMissingHint() == nil && config.isListenBrainzReadable
    }

    // 每张卡片最上面这句"整体介绍"文案(描述整张卡是干什么的,不是某一个 Section 的)
    // 放在这里,在 detailHeader 和 Form 之间,不塞进任何一个 Section 的 header/footer——
    // footer 只能放纯文字且只描述那一个 Section,不适合放"整张卡"级别的介绍。
    private var cardIntroText: String? { destination.intro }

    @ViewBuilder
    private var fields: some View {
        switch destination {
        case .listenBrainz: listenBrainzPage
        case .lastfm: lastfmFields
        case .stateRelay: stateRelayFields
        case .bark: barkFields
        case .discord: discordFields
        }
    }

    // MARK: - ListenBrainz

    /// ListenBrainz 页的分段:「统计」(统计卡 + 最近记录 + 收听历史)、「榜单」、「足迹」、「规则」(提交规则),同 Last.fm 页的四段。
    /// 开关和待补交在页头、不随分段切换(同 Last.fm 页)。
    private enum ListenBrainzSection: String, CaseIterable, Identifiable {
        case stats, chart, footprint, settings
        var id: Self { self }
        var title: String {
            switch self {
            case .stats: return L10n.t("统计")
            case .chart: return L10n.t("榜单")
            case .footprint: return L10n.t("足迹")
            case .settings: return L10n.t("规则")
            }
        }

        var tab: ListenBrainzStatsSection.Tab {
            switch self {
            case .stats: return .stats
            case .chart: return .chart
            case .footprint: return .footprint
            case .settings: return .settings
            }
        }
    }

    @AppStorage(SettingsSearchCatalog.listenBrainzSectionKey)
    private var listenBrainzSectionRaw = SettingsSearchCatalog.listenBrainzSectionDefault
    private var listenBrainzSection: ListenBrainzSection { ListenBrainzSection(rawValue: listenBrainzSectionRaw) ?? .stats }

    /// 没连接、或在改 Token 时最上面是「账号信息」卡(Token 那一行);连着账号时没有这张卡,提交开关和待补交在页头
    /// (accountHeaderControls)。连上(已存的 Token 和用户名都在)之后下面是分段和分段内容(`ListenBrainzStatsSection`)。
    /// 见 12 章决策 126、169。Token 校验、补交计数和断开确认挂在整页这一层上:卡片连着账号时不画,挂在卡上就收不到。
    /// 这一层的间距同 `SettingsPageCustomHeader` 内容那一列(14),排出来跟直接列在那一列里一样。
    private var listenBrainzPage: some View {
        VStack(spacing: 14) {
            if listenBrainzFieldOpen {
                listenBrainzFields
            }
            listenBrainzSuggestionsGroup
            if config.isListenBrainzReadable, lbPreview.state?.hidesConnection != true {
                SettingsPageTabPicker(
                    selection: Binding(get: { listenBrainzSection }, set: { listenBrainzSectionRaw = $0.rawValue }),
                    options: ListenBrainzSection.allCases,
                    label: \.title
                )
                .padding(.bottom, 2)
                ListenBrainzStatsSection(selected: listenBrainzSection.tab)
                if listenBrainzSection == .settings {
                    listenBrainzRulesCard
                }
            }
        }
        .onAppear {
            checkListenBrainzToken()
            if lbPreview.state != nil { applyListenBrainzPreview() }
            lbServices.refreshIfStale()
            lbBackfill.refreshIfLogChanged()
        }
        .onChange(of: config.listenbrainzToken) { _, _ in checkListenBrainzToken() }
        .onChange(of: lbTokenEdit.draft) { _, _ in listenBrainzDraftChanged() }
        .onReceive(lbDraftCheck.$state) { listenBrainzDraftResolved($0, checkedToken: lbDraftCheck.checkedToken) }
        .onChange(of: lbPreview.revision) { _, _ in applyListenBrainzPreview() }
        // 页面开着时盯住收听日志:修改时刻变了才重数,补交进行中不数,同 Last.fm 页那段(5 秒)。
        .settingsPolling(every: 5) { lbBackfill.refreshIfLogChanged() }
        .alert(L10n.t("断开 ListenBrainz？"), isPresented: $showListenBrainzDisconnectConfirm) {
            Button(L10n.t("取消"), role: .cancel) {}
            Button(L10n.t("断开"), role: .destructive) { applyListenBrainzCommit(lbTokenEdit.disconnect()) }
        } message: {
            Text(L10n.t("不再向 ListenBrainz 提交收听；未提交的收听留在本机，重新连接后可补交"))
        }
    }

    /// ListenBrainz 页「规则」段那张卡:卡头「提交规则」、「提交收听的播放器」(跟 Last.fm 那份各管各的)、
    /// 「从 Last.fm 同步」(连着 Last.fm 时)、「从文件导入」。补交在页头(listenBrainzHeaderControls)。见 12 章决策 129、160、169、171。
    private var listenBrainzRulesCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("提交规则"))
            if features.listenBrainzSubmit {
                listenBrainzSubmitRules
            } else {
                SettingsNote { Text(L10n.t("上方的「提交收听到 ListenBrainz」已关闭，此处设置暂不生效")) }
            }
            if lastfmConnected {
                CardDivider()
                ListenSyncRow(direction: .lastfmToListenBrainz)
            }
            CardDivider()
            ListenImportRow()
        }
        .background { LastfmGlassGlow() }
    }

    /// 页头下面的「建议」分组(同 Last.fm 页 lastfmSuggestionsGroup):ListenBrainz 网站上的音乐服务连接造成重复或漏记时的提示,
    /// 和 Last.fm 上更早的收听怎么带过来(`ListenBrainzLastfmHistoryHintRow`);走着网站导入引导时换成引导那一行
    /// (`ListenBrainzWebImportGuideRow`),排最前。
    @ViewBuilder
    private var listenBrainzSuggestionsGroup: some View {
        let guide = listenBrainzSavedToken.isEmpty && webImport.debugPreview == nil ? nil : webImport.step
        let hints = listenBrainzSavedToken.isEmpty && webImport.debugPreview == nil ? [] : lbServices.hints
        let history = guide == nil ? lastfmHistory.hint() : nil
        if guide != nil || !hints.isEmpty || history != nil {
            accountSuggestionsGroup {
                if let guide {
                    ListenBrainzWebImportGuideRow(step: guide)
                }
                ForEach(Array(hints.enumerated()), id: \.element) { index, hint in
                    if index > 0 || guide != nil { CardDivider() }
                    ListenBrainzServicesHintRow(hint: hint)
                }
                if let history {
                    if !hints.isEmpty { CardDivider() }
                    ListenBrainzLastfmHistoryHintRow(hint: history)
                }
            }
        }
    }

    /// 「规则」卡上半截:写法、提交时机、短曲目、提交收听的播放器,跟 Last.fm「Scrobble 规则」那四行一一对应、各存一份
    /// (features.json 的 listenbrainz_* 键,引擎按 mtime 热重读)。见 12 章决策 133。
    @ViewBuilder
    private var listenBrainzSubmitRules: some View {
        SettingsRow(
            icon: "text.magnifyingglass",
            title: L10n.t("匹配模式"),
            subtitle: features.listenBrainzWriteMode.explanation
        ) {
            SettingsGlassTabPicker(
                selection: Binding(
                    get: { features.listenBrainzWriteMode },
                    set: { features.listenBrainzWriteMode = $0; Task { await features.save() } }
                ),
                options: LastfmMatchMode.allCases,
                label: \.displayName,
                compact: true
            )
        }
        .padding(.vertical, Self.lastfmRuleRowExtraPadding)
        // 「自定义」的歌名、歌手两行,跟 Last.fm「Scrobble 规则」卡同样只在选了自定义时挂,说明取自同一组枚举(12 章决策 165)。
        if features.listenBrainzWriteMode == .custom {
            SettingsSubRow(
                title: L10n.t("歌名"),
                subtitle: features.listenBrainzTrackRule.explanation
            ) {
                SettingsGlassTabPicker(
                    selection: Binding(
                        get: { features.listenBrainzTrackRule },
                        set: { features.listenBrainzTrackRule = $0; Task { await features.save() } }
                    ),
                    options: LastfmTrackRule.allCases,
                    label: \.displayName,
                    compact: true
                )
            }
            .padding(.vertical, Self.lastfmRuleRowExtraPadding)
            SettingsSubRow(
                title: L10n.t("歌手"),
                subtitle: features.listenBrainzArtistRule.explanation
            ) {
                SettingsGlassTabPicker(
                    selection: Binding(
                        get: { features.listenBrainzArtistRule },
                        set: { features.listenBrainzArtistRule = $0; Task { await features.save() } }
                    ),
                    options: LastfmArtistRule.allCases,
                    label: \.displayName,
                    compact: true
                )
            }
            .padding(.vertical, Self.lastfmRuleRowExtraPadding)
        }
        CardDivider()
        SettingsRow(
            icon: "hourglass",
            title: L10n.t("提交时机"),
            subtitle: features.listenBrainzScrobblePoint.explanation
        ) {
            SettingsGlassTabPicker(
                selection: Binding(
                    get: { features.listenBrainzScrobblePoint },
                    set: { features.listenBrainzScrobblePoint = $0; Task { await features.save() } }
                ),
                options: LastfmScrobblePoint.allCases,
                label: \.displayName,
                compact: true
            )
        }
        .padding(.vertical, Self.lastfmRuleRowExtraPadding)
        CardDivider()
        SettingsRow(
            icon: "timer",
            title: L10n.t("提交短于 30 秒的曲目"),
            subtitle: L10n.t("开启后播放过半即记录")
        ) {
            SettingsSwitch(isOn: Binding(
                get: { features.listenBrainzShortTracks },
                set: { features.listenBrainzShortTracks = $0; Task { await features.save() } }
            ))
        }
        .padding(.vertical, Self.lastfmRuleRowExtraPadding)
        CardDivider()
        PlayerBundleChipsRow(
            icon: "music.note.list",
            title: L10n.t("提交收听的播放器"),
            note: L10n.t("仅勾选的播放器会提交到 ListenBrainz；网页播放器按浏览器计算"),
            allOffSummary: L10n.t("不提交任何播放器"),
            glassButton: true,
            choices: playerBundleChoices,
            excluded: features.listenBrainzExcludedBundles
        ) { bundleID, on in
            Task { await features.updateListenBrainzExclusion(submitted: on ? [bundleID] : [], excluded: on ? [] : [bundleID]) }
        }
    }

    /// 页头「提交收听到 ListenBrainz」,同 Last.fm 页的「Scrobble 到 Last.fm」。关着时引擎不自动发,收听只记本机,
    /// 待补交随时能交(引擎 features.go ListenBrainzSubmit;补交不看开关,见 12 章决策 158)。开着而引擎报 Token 被拒时
    /// 下面小字写已暂停:被拒的收听留在待重发队列,换了 Token 引擎热重读后补发。只在连着账号时出现。
    private var listenBrainzSubmitToggle: some View {
        accountHeaderToggle(L10n.t("提交收听到 ListenBrainz"), isOn: Binding(
            get: { features.listenBrainzSubmit },
            set: { features.listenBrainzSubmit = $0; Task { await features.save() } }
        ))
    }

    private var listenBrainzSubmitNote: String? {
        !features.listenBrainzSubmit ? L10n.t("收听仅记录在本机，可随时补交")
            : lbStatus.info != nil ? L10n.t("已暂停：Token 已失效，更换 Token 后自动补发") : nil
    }

    /// 页头的待补交:胶囊写几次收听待补交,点开是清单浮层(`ListenBrainzBackfillListView`,日期范围、每行删除);旁边「补交」。
    /// 「提交收听到 ListenBrainz」关着时照样能点,同 Last.fm 页。浮层挂在胶囊上,胶囊在浮层开着时一直在
    /// (`listenBrainzBackfillShowsInHeader` 的 `listOpen`),删到一条不剩浮层停在空状态,不跟着锚点一起消失(12 章决策 167)。
    private func listenBrainzPendingControls(
        _ shown: (pending: Int?, running: Bool, progress: ListenBrainzBackfillService.Progress?, lastRun: ListenBrainzBackfillService.Outcome?)
    ) -> some View {
        let n = shown.pending ?? 0
        return HStack(spacing: 6) {
            Button { lbBackfill.listPresented = true } label: {
                accountHeaderPendingLabel(listenBrainzPendingPillText(shown), running: shown.running)
            }
            .hoverNote(lbBackfill.listPresented ? nil : L10n.t("本机记录未连接 Last.fm 时的收听和未提交到 ListenBrainz 的收听；更早的 Last.fm 收听可在「规则」中从文件导入"))
            .popover(isPresented: $lbBackfill.listPresented, arrowEdge: .bottom) {
                ListenBrainzBackfillListView(service: lbBackfill, summary: n > 0 && !shown.running ? listenBrainzBackfillSubtitle(shown) : nil)
            }
            if n > 0, !shown.running {
                Button(L10n.t("补交")) { lbBackfill.runBackfill() }
                    .disabled(lbBackfill.busy || lbBackfill.debugPreview != nil)
            }
        }
        .accountHeaderPendingStyle()
        .settingsSearchHighlight(title: L10n.t("待补交的收听"))
    }

    /// 待补交胶囊上的字:正在补交时报进度,有待补的报次数,删空了、刚补交完写没有待补的。
    private func listenBrainzPendingPillText(
        _ shown: (pending: Int?, running: Bool, progress: ListenBrainzBackfillService.Progress?, lastRun: ListenBrainzBackfillService.Outcome?)
    ) -> String {
        if shown.running { return listenBrainzBackfillSubtitle(shown) }
        guard let n = shown.pending, n > 0 else { return L10n.t("无待补交的收听") }
        return String(format: L10n.plural("%@ 次收听待补交", count: n), n.formatted())
    }

    /// 待补交胶囊下面那句:上一次补交的结果、没跑成。次数和进度在胶囊上,日期范围在浮层里。
    private func listenBrainzBackfillNote(
        _ shown: (pending: Int?, running: Bool, progress: ListenBrainzBackfillService.Progress?, lastRun: ListenBrainzBackfillService.Outcome?)
    ) -> String? {
        guard !shown.running else { return nil }
        if let run = shown.lastRun, let text = listenBrainzBackfillResultText(run, pending: shown.pending) { return text }
        if lbBackfill.lastRunFailed, lbBackfill.debugPreview == nil { return L10n.t("无法完成补交") }
        return nil
    }

    /// 上一次补交的结果:补上几次、被拒几次、为什么中断、还剩几次(同 Last.fm 的 backfillRunResultText);没有可报的给 nil。
    private func listenBrainzBackfillResultText(_ run: ListenBrainzBackfillService.Outcome, pending: Int?) -> String? {
        let reason = run.abortedReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let aborted = run.abortedReason != nil && run.remaining > 0
        guard aborted || run.accepted + run.alreadyThere + run.rejected > 0 || pending == 0 else { return nil }
        let rejected = run.rejected > 0
            ? [String(format: L10n.plural("%@ 次被 ListenBrainz 拒收", count: run.rejected), run.rejected.formatted())] : []
        if aborted, reason.isEmpty {
            return ([String(format: L10n.plural("补交已中断，剩余 %@ 次收听，可稍后继续", count: run.remaining), run.remaining.formatted())]
                    + rejected).joined(separator: L10n.clauseSeparator)
        }
        var parts = [String(format: L10n.plural("已补交 %@ 次收听", count: run.accepted), run.accepted.formatted())] + rejected
        if aborted {
            parts.append(String(format: L10n.t("已中断：%@"), reason))
            parts.append(String(format: L10n.plural("%@ 次收听待补交", count: run.remaining), run.remaining.formatted()))
        }
        return parts.joined(separator: L10n.clauseSeparator)
    }

    /// 页头的待补交胶囊出不出现:有待补交、正在补交或刚补交完时出现。`listOpen`:清单浮层开着时一直在,在浮层里删到一条不剩
    /// 胶囊也不收起,浮层不跟着锚点一起关掉(12 章决策 167)。
    static func listenBrainzBackfillShowsInHeader(
        _ shown: (pending: Int?, running: Bool, progress: ListenBrainzBackfillService.Progress?, lastRun: ListenBrainzBackfillService.Outcome?),
        listOpen: Bool
    ) -> Bool {
        listOpen || shown.running || (shown.pending ?? 0) > 0 || shown.lastRun != nil
    }

    private func listenBrainzBackfillSubtitle(
        _ shown: (pending: Int?, running: Bool, progress: ListenBrainzBackfillService.Progress?, lastRun: ListenBrainzBackfillService.Outcome?)
    ) -> String {
        if shown.running { return Self.backfillRunningText(shown.progress?.running ?? .starting) }
        if let run = shown.lastRun, let text = listenBrainzBackfillResultText(run, pending: shown.pending) { return text }
        if lbBackfill.lastRunFailed, lbBackfill.debugPreview == nil { return L10n.t("无法完成补交") }
        guard let n = shown.pending else { return L10n.t("正在统计…") }
        guard n > 0 else { return L10n.t("无待补交的收听") }
        let range = lbBackfill.debugPreview == nil ? lbBackfill.pending : nil
        return Self.pendingSummaryText(count: n, oldest: range?.oldest ?? 0, newest: range?.newest ?? 0)
    }

    /// 两页待补交胶囊正在补交时的字,按进度文件的 phase 分步(`ListenBrainzBackfillRunning`;Last.fm 补交没有读已有收听那一步)。
    static func backfillRunningText(_ state: ListenBrainzBackfillRunning) -> String {
        switch state {
        case .starting: return L10n.t("正在补交…")
        case let .reading(read): return String(format: L10n.t("正在读取 ListenBrainz 上的收听（%@）"), read.formatted())
        case let .lookingUp(done, total): return String(format: L10n.t("正在查找匹配条目（%1$@/%2$@）"), done.formatted(), total.formatted())
        case let .submitting(done, total): return String(format: L10n.t("正在补交（%1$@/%2$@）"), done.formatted(), total.formatted())
        }
    }

    /// 两页待补交浮层标题下那句:几次收听待补交、最早到最晚哪天(同一天只写一个);时间戳缺了(为 0)只写次数。
    static func pendingSummaryText(count: Int, oldest: Int64, newest: Int64) -> String {
        guard oldest > 0, newest > 0 else { return String(format: L10n.plural("%@ 次收听待补交", count: count), count.formatted()) }
        let range = ListenDateRange(oldest: oldest, newest: newest, locale: L10n.locale)
        guard let to = range.to else { return String(format: L10n.plural("%1$@ 次收听待补交（%2$@）", count: count), count.formatted(), range.from) }
        return String(format: L10n.plural("%1$@ 次收听待补交（%2$@ 至 %3$@）", count: count), count.formatted(), range.from, to)
    }

    private func checkListenBrainzToken() {
        tokenCheck.tokenChanged(config.listenbrainzToken, knownUser: config.listenbrainzUser) { user in
            // 用户名不让用户手填,配置里这个字段(听歌报告要用)由校验结果回填。
            if config.listenbrainzUser != user { config.listenbrainzUser = user }
        }
    }


    /// 页面当作的已存 Token:`debug/listenbrainz-link` 要当作没连接时是空的。
    private var listenBrainzSavedToken: String {
        lbPreview.state?.hidesConnection == true ? "" : config.listenbrainzToken
    }

    private var listenBrainzFieldOpen: Bool {
        lbTokenEdit.fieldOpen(savedToken: listenBrainzSavedToken)
    }

    /// 已存那个 Token 的校验结论,`debug/listenbrainz-link?state=saved-…` 可以盖掉。
    private var listenBrainzSavedState: ListenBrainzTokenState {
        lbPreview.state?.savedState ?? tokenCheck.state
    }

    /// 草稿那一格的校验结论,`debug/listenbrainz-link` 可以盖掉。
    private var listenBrainzDraftState: ListenBrainzTokenState {
        lbPreview.state?.draftState ?? lbDraftCheck.state
    }

    /// 草稿变了:已存那把里拼进了一整把新 Token 就只留新的(改了草稿会再来一次);跟已存的一样等于没改,不校验;
    /// 别的交给草稿自己的校验。调试预览时不发请求。见 12 章决策 166。
    private func listenBrainzDraftChanged() {
        if lbTokenEdit.dropSplicedSavedToken(savedToken: listenBrainzSavedToken) { return }
        guard lbPreview.state == nil else { return }
        if lbTokenEdit.draftUnchanged(savedToken: listenBrainzSavedToken) {
            lbDraftCheck.tokenChanged("") { _ in }
            return
        }
        lbDraftCheck.tokenChanged(lbTokenEdit.draft) { _ in }
    }

    /// 「更改 Token…」:输入框预填已存那把,拿焦点并全选,粘贴整个换掉。
    private func beginListenBrainzTokenChange() {
        lbTokenEdit.beginChange(savedToken: listenBrainzSavedToken)
        lbTokenSelectAllPending = true
    }

    /// 草稿的校验结论到了:有效、且校验的就是眼下的草稿才写进配置,无效、连不上的不存,原来那个 Token 照用
    /// (`ListenBrainzTokenEdit.resolve`)。`checkedToken` 是这个结论校验的那个 Token。
    private func listenBrainzDraftResolved(_ state: ListenBrainzTokenState, checkedToken: String) {
        guard let commit = lbTokenEdit.resolve(state, checkedToken: checkedToken, savedToken: listenBrainzSavedToken) else { return }
        applyListenBrainzCommit(commit)
    }

    /// ListenBrainz 页往配置里写 Token 的唯一入口(校验通过的新 Token、断开)。换了 Token 当场撤掉上一把被拒的红标和通知,
    /// 不等引擎删状态文件;连上打开「提交收听到 ListenBrainz」、断开关上(`Commit.submitSwitch`,同 Last.fm);调试预览只走收尾、
    /// 不写配置和开关。
    private func applyListenBrainzCommit(_ commit: ListenBrainzTokenEdit.Commit) {
        if lbPreview.state == nil {
            if let submit = commit.submitSwitch(savedToken: config.listenbrainzToken), features.listenBrainzSubmit != submit {
                features.listenBrainzSubmit = submit
                Task { await features.save() }
            }
            if !commit.token.isEmpty { tokenCheck.adopt(token: commit.token, user: commit.user) }
            config.listenbrainzToken = commit.token
            config.listenbrainzUser = commit.user
            Task { await performAutoSave() }
        }
        if commit.clearsRejection { lbStatus.dismissRejection() }
    }

    /// `debug/listenbrainz-link` 来了:把草稿摆成那个状态;`validated` 当场走一遍校验通过的收尾(不写配置)。
    private func applyListenBrainzPreview() {
        let preview = lbPreview.state
        var edit = ListenBrainzTokenEdit()
        if let preview, !preview.hidesConnection, preview.draftPlaceholder != nil || preview == .change {
            edit.beginChange(savedToken: listenBrainzSavedToken)
        }
        edit.paste(preview?.draftPlaceholder)
        lbTokenEdit = edit
        if preview == .change { lbTokenSelectAllPending = true }
        if preview == .validated {
            listenBrainzDraftResolved(.valid(user: config.listenbrainzUser.isEmpty ? "preview" : config.listenbrainzUser),
                                      checkedToken: lbTokenEdit.draft)
        }
    }

    // Token 校验的状态显示。
    //
    // 这里**没有**"用户名"输入框:用户名是服务端凭 Token 就能告诉我们的东西,让用户手抄一遍,抄错了
    // 只会在几天后的听歌报告里才暴露。填完 Token 当场校验,顺带把用户名取回来写进配置,这一行同时兼作
    // "连接成功了没"的反馈,见 ListenBrainzTokenCheck。
    @ViewBuilder
    private func listenBrainzTokenStatus(_ state: ListenBrainzTokenState) -> some View {
        switch state {
        case .empty:
            EmptyView()
        case .checking:
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text(L10n.t("正在验证…")).foregroundStyle(.secondary)
            }
        case .valid:
            // 连上了由页头胶囊报(`labsStatusChip`),这里不重复。
            EmptyView()
        case .invalid:
            Label(L10n.t("Token 无效，请重新拷贝"), systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
        case .unreachable:
            // 跟"Token 无效"分开说:连不上不代表 Token 有问题,说成无效会害人白白去重生成。
            Label(L10n.t("无法连接 ListenBrainz，稍后将自动重试"), systemImage: "wifi.slash")
                .foregroundStyle(.secondary)
        }
    }

    /// 「账号信息」卡里 Token 那一行下面草稿的校验结论(这一行只在输入框展开时有)。没连接时正在验证、Token 无效由页头胶囊报,
    /// 这里不再写一遍;改着已存的 Token 时胶囊报已存那个,草稿的结论写在这里。
    private var listenBrainzCardTokenState: ListenBrainzTokenState {
        let state = listenBrainzDraftState
        switch state {
        case .checking, .invalid:
            if listenBrainzSavedToken.isEmpty { return .empty }
        default:
            break
        }
        return state
    }

    /// 「账号 Token」那一行,只在没连接、或点了页头「更改 Token…」时有:输入框只改草稿,旁边「粘贴」(点了才读剪贴板:App 自己去读
    /// 会弹系统的粘贴板隐私确认),已有 Token 时还有「取消」。草稿没改动时按回车等于「取消」。
    private var listenBrainzTokenRow: some View {
        HStack {
            Text(L10n.t("账号 Token")).fixedSize()
            SecureField(L10n.t("账号 Token"), text: $lbTokenEdit.draft)
                .labelsHidden()
                .background(SecureFieldSelectAll(pending: $lbTokenSelectAllPending, probe: .listenBrainzToken))
                .namedForAccessibility(L10n.t("账号 Token"))
                .onSubmit {
                    if lbTokenEdit.draftUnchanged(savedToken: listenBrainzSavedToken) { lbTokenEdit.cancel() }
                }
                .settingsGlassTextField()
            Group {
                Button(L10n.t("粘贴")) { lbTokenEdit.paste(NSPasteboard.general.string(forType: .string)) }
                if !listenBrainzSavedToken.isEmpty {
                    Button(L10n.t("取消")) { lbTokenEdit.cancel() }
                }
            }
            .buttonBorderShape(.capsule)
            .settingsGlassButtons()
        }
    }

    /// 已存的 Token 用不了了(引擎提交被拒,或这一次校验判了无效):只有换一把才能恢复。连不上 ListenBrainz 不算。
    private var listenBrainzTokenNeedsChange: Bool {
        lbStatus.info != nil || listenBrainzSavedState == .invalid
    }

    /// 连着账号、没在改 Token 时页头胶囊旁的动作:「更改 Token…」展开卡里的输入框(Token 用不了时是主按钮),「断开…」走确认框。
    private var listenBrainzHeaderActions: some View {
        HStack(spacing: 8) {
            if listenBrainzTokenNeedsChange {
                Button(L10n.t("更改 Token…")) { beginListenBrainzTokenChange() }
                    .settingsProminentGlassButton(tint: .accentColor)
            } else {
                Button(L10n.t("更改 Token…")) { beginListenBrainzTokenChange() }
            }
            Button(L10n.t("断开…")) { showListenBrainzDisconnectConfirm = true }
        }
        .lineLimit(1)
        .fixedSize()
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
    }

    /// 连着账号时胶囊下面那行小字:已存的 Token 连不上时说一句(胶囊照旧报已连接),判了无效时给「获取 Token →」(胶囊已报无效)。
    @ViewBuilder
    private var listenBrainzHeaderDetail: some View {
        if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen {
            switch listenBrainzSavedState {
            case .unreachable:
                listenBrainzTokenStatus(.unreachable)
                    .font(.caption)
            case .invalid:
                Link(L10n.t("获取 Token →"), destination: ListenBrainzLinks.tokenPage)
                    .font(.caption)
            default:
                EmptyView()
            }
        }
    }

    /// 「账号信息」卡,只在没连接、或点了「更改 Token…」时出现(listenBrainzPage):卡里是 Token 那一行,没连接时还有功能介绍和
    /// 本机已记录的收听(listenBrainzLocalListensRow)。连着账号时账号名、主页、
    /// 「更改 Token…」「断开…」、提交开关和待补交都在页头(accountHeaderStatus)。见 12 章决策 159、169。
    private var listenBrainzFields: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("账号信息"))
            SettingsRawRow(insetToText: true, icon: "key.fill", centersIconOnFirstLine: true) {
                VStack(alignment: .leading, spacing: 8) {
                    listenBrainzTokenRow
                        .settingsIconLine()
                    HStack(spacing: 8) {
                        listenBrainzTokenStatus(listenBrainzCardTokenState)
                        Spacer(minLength: 0)
                        Link(L10n.t("获取 Token →"), destination: ListenBrainzLinks.tokenPage)
                    }
                    .font(.caption)
                    // 没连账号时照 Last.fm 欢迎卡列三行功能介绍(12 章决策 138)。
                    if listenBrainzSavedToken.isEmpty {
                        accountWelcomeFeatures(submitTitle: L10n.t("自动提交"))
                            .padding(.top, 6)
                    }
                }
            }
            // 没连账号、本机攒了收听时列出来,同 Last.fm 欢迎卡。改 Token 时不列:页头有待补交胶囊。
            if listenBrainzSavedToken.isEmpty, (lbBackfill.shown.pending ?? 0) > 0 {
                listenBrainzLocalListensRow
            }
        }
        .background { LastfmGlassGlow() }
    }

    // MARK: - 状态中继

    @ViewBuilder
    private var stateRelayFields: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("连接信息"))
            SettingsRawRow(insetToText: true, icon: "link", centersIconOnFirstLine: true) {
                // 标题和「?」常驻在框外:卡片不在 Form 里,TextField 自带的 label 不显示。
                HStack {
                    HStack(spacing: 4) {
                        Text(L10n.t("同步服务地址"))
                        HelpButton(
                            text: L10n.t("需自行部署同步服务；只连接 ListenBrainz 时网页同样能显示正在播放"),
                            docTitle: L10n.t("查看效果与教程 →"),
                            // 指向 Yudaotor/nowplaying-workers 仓库自己的 README(#readme 锚点,
                            // GitHub 会自动渲染仓库首页那份)。
                            docURL: URL(string: "https://github.com/Yudaotor/nowplaying-workers#readme")!
                        )
                    }
                    .fixedSize()
                    TextField(L10n.t("同步服务地址"), text: $config.stateRelayURL,
                              prompt: Text(L10n.t("例如 https://yourdomain.com/api/state")))
                        .labelsHidden()
                        .namedForAccessibility(L10n.t("同步服务地址"))
                        .settingsGlassTextField()
                }
            }
            CardDivider()
            SettingsRawRow(insetToText: true, icon: "key.fill", centersIconOnFirstLine: true) {
                SecretFieldRow(L10n.t("访问令牌"), value: $config.stateRelayToken)
            }
            if let note = relayPushNote {
                CardDivider()
                SettingsNote {
                    Label(note.text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(note.isError ? Color.red : Color.orange)
                }
            }
        }
        .background { LastfmGlassGlow() }
    }

    // MARK: - 实验室三页的页头胶囊

    /// 页头胶囊那一块。ListenBrainz、Last.fm 连着账号时胶囊打头是用户名和去主页的小图标(labsChipAccount),同一排是这时该有的
    /// 动作(accountHeaderActions)和提交开关(accountHeaderSubmitToggle),下面一行小字(accountHeaderDetail),再下面是待补交和
    /// 说明小字(accountHeaderControls):账号、Token、开关、补交都不占「账号信息」卡,连着账号时那张卡不出现,见 12 章决策 159、169、170。
    /// 别的页只有胶囊。一排放不下时从后往前折到下一行(`AccountHeaderWrapRow`)。
    private var accountHeaderStatus: some View {
        VStack(spacing: 6) {
            AccountHeaderWrapRow(spacing: 8, lineSpacing: 6) {
                labsStatusChip
                accountHeaderActions
                accountHeaderSubmitToggle
            }
            .settingsSearchHighlight(title: accountHeaderReplacesCard ? L10n.t("账号信息") : nil)
            accountHeaderDetail
            accountHeaderControls
        }
    }

    /// 页头第一排末尾的提交开关:ListenBrainz 连着、没在改 Token 时,Last.fm 连着时才有。
    @ViewBuilder
    private var accountHeaderSubmitToggle: some View {
        switch destination {
        case .listenBrainz:
            if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen { listenBrainzSubmitToggle }
        case .lastfm:
            if lastfmConnected { lastfmScrobbleToggle }
        default:
            EmptyView()
        }
    }

    /// 连着账号、「账号信息」卡不出现的时候:设置搜索搜到「账号信息」落在页头胶囊上。
    private var accountHeaderReplacesCard: Bool {
        switch destination {
        case .listenBrainz: return !listenBrainzSavedToken.isEmpty && !listenBrainzFieldOpen
        case .lastfm: return lastfmConnected
        default: return false
        }
    }

    /// 页头最下面:待补交一颗胶囊加「补交」(ListenBrainz 同一排再加收听历史胶囊,`ListenBrainzHeaderControls`),下面是说明小字
    /// (提交开关的那句、补交结果)。ListenBrainz 连着、没在改 Token 时,Last.fm 连着时才有;都没有时整块不出现,不留空白。
    @ViewBuilder
    private var accountHeaderControls: some View {
        switch destination {
        case .listenBrainz:
            if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen {
                let shown = lbBackfill.shown
                let pendingShown = Self.listenBrainzBackfillShowsInHeader(shown, listOpen: lbBackfill.listPresented)
                ListenBrainzHeaderControls(history: ListenBrainzStatsService.shared.history, pending: pendingShown,
                                           notes: [listenBrainzSubmitNote, listenBrainzBackfillNote(shown)].compactMap { $0 }) {
                    listenBrainzPendingControls(shown)
                }
            }
        case .lastfm:
            if lastfmConnected {
                let pendingShown = Self.lastfmPendingShowsInHeader(eligible: backfill.pending?.eligible ?? 0, running: backfill.shownProgress.running,
                                                                   listOpen: backfill.listPresented)
                AccountHeaderControlsBlock(pending: pendingShown, notes: lastfmHeaderNotes) {
                    lastfmPendingControls
                }
                if (backfill.pending?.unverifiable ?? 0) > 0 {
                    lastfmUnverifiableControls
                }
            }
        default:
            EmptyView()
        }
    }

    /// 页头的提交开关:一颗跟状态胶囊同底的胶囊,标题在左、小号开关在右。
    private func accountHeaderToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .lineLimit(1)
        .fixedSize()
        .padding(.vertical, 4)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .settingsCardBackground(cornerRadius: 15)
        .settingsSearchHighlight(title: title)
    }

    /// 待补交胶囊里的样子:图标(正在补交时转圈)、字、向下的小箭头(点开是清单浮层)。
    private func accountHeaderPendingLabel(_ text: String, running: Bool) -> some View {
        HStack(spacing: 5) {
            if running {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "tray.and.arrow.up")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(text)
                .monospacedDigit()
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
    }

    @ViewBuilder
    private var accountHeaderActions: some View {
        switch destination {
        case .listenBrainz:
            if !listenBrainzSavedToken.isEmpty, !listenBrainzFieldOpen { listenBrainzHeaderActions }
        case .lastfm:
            if lastfmConnected { lastfmProfileActions }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var accountHeaderDetail: some View {
        switch destination {
        case .listenBrainz:
            listenBrainzHeaderDetail
        case .lastfm:
            if lastfmConnected { lastfmHeaderKeyLine }
        default:
            EmptyView()
        }
    }

    /// ListenBrainz / Last.fm / 网页推送 / 推送提醒页头说明下面那枚状态胶囊,位置和样子同 Discord 页那枚(`discordAccountChip`):
    /// 一个状态点 + 一句话。状态跟侧栏徽标同一个来源(`destinationStatus`),ListenBrainz 另外先看这一次 Token 校验的结果。
    /// 连着账号时打头是用户名和去主页的小图标、后面接状态;状态正常时是次要色,出了问题照常色。连接状态只在这里写。
    private var labsStatusChip: some View {
        let chip = labsChipContent
        let calm = chip.tint == .green || chip.tint == .secondary
        return HStack(spacing: 6) {
            Circle()
                .fill(chip.tint)
                .frame(width: 6, height: 6)
            if let account = labsChipAccount {
                Text(verbatim: account.name)
                accountProfileLink(account.url, help: account.help)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(verbatim: "·")
                    .foregroundStyle(.tertiary)
                Text(chip.primary)
                    .foregroundStyle(calm ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            } else {
                Text(chip.primary)
                if let secondary = chip.secondary {
                    Text(verbatim: "·")
                        .foregroundStyle(.tertiary)
                    Text(secondary)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .settingsCardBackground(cornerRadius: 15)
        .help(labsChipHelp ?? "")
    }

    /// 胶囊打头的账号名、去主页的地址和悬停说明:ListenBrainz、Last.fm 连着账号、知道用户名时才有。
    private var labsChipAccount: (name: String, url: URL?, help: String)? {
        switch destination {
        case .listenBrainz:
            let user = config.listenbrainzUser
            guard !listenBrainzSavedToken.isEmpty, !user.isEmpty else { return nil }
            return ("@" + user, ListenBrainzLinks.profileURL(user: user), L10n.t("在 ListenBrainz 上查看"))
        case .lastfm:
            guard lastfmConnected, !lastfmDisplayName.isEmpty else { return nil }
            return (lastfmDisplayName, lastfmProfileURL, L10n.t("在 Last.fm 网站查看主页"))
        default:
            return nil
        }
    }

    /// 胶囊的悬停说明:Last.fm 拒绝写入时说原因和出路;别的状态没有。
    private var labsChipHelp: String? {
        guard destination == .lastfm, lastfmConnected, let info = mirrorStatus.info else { return nil }
        if info.ownKeyNeedsRelogin { return L10n.t("Last.fm 已拒绝你的 API Key。重新登录后将改用内置 API Key，未发送的记录会自动补发") }
        if info.builtinKeyRejected {
            return L10n.t("内置 API Key 还未开通 Pro，Last.fm 暂停接收 Scrobble。开通后自动恢复，Pro 会员可改用个人 API Key")
        }
        if info.keyRejected { return L10n.t("你的 API Key 没有开通 Pro，Last.fm 已停止接收。订阅 Pro 后自动恢复") }
        return L10n.t("Last.fm 拒绝写入，Scrobble 已暂停，授权可能已在网站上被撤销")
    }

    private var labsChipContent: (tint: Color, primary: String, secondary: String?) {
        // `debug/lastfm-link?state=disconnected` 盖着时整页按没连接画,胶囊跟着。
        if destination == .lastfm, mirrorStatus.connectionDebugHidden { return (.secondary, L10n.t("未配置（可选）"), nil) }
        if destination == .listenBrainz {
            // 还没连接时报草稿的校验;已连接时报已存那个的,改着的草稿判无效不影响「已连接」(没存,原来那个照用)。
            let unlinked = listenBrainzSavedToken.isEmpty
            switch unlinked ? listenBrainzDraftState : listenBrainzSavedState {
            case .checking: return (.secondary, L10n.t("正在验证…"), nil)
            case .invalid: return (.orange, L10n.t("Token 无效，请重新拷贝"), nil)
            default: break
            }
            if unlinked { return (.secondary, L10n.t("未配置（可选）"), nil) }
        }
        let status = destinationStatus(for: destination, config: config, lastfmConnect: lastfmConnect,
                                       mirrorInfo: mirrorStatus.info, relayVerdict: relayStatus.verdict, lbInfo: lbStatus.info,
                                       lbBacklog: lbStatus.backlog, lbSubmitting: features.listenBrainzSubmit,
                                       lastfmBacklog: mirrorStatus.scrobbleBacklog, lastfmScrobbling: features.lastfmMirrorScrobble,
                                       notifyLatest: notifyLog.latestByChannel)
        switch status {
        case .disabled:
            return (.secondary, L10n.t("未开启"), nil)
        case .notConfigured(let hint):
            return (.secondary, hint, nil)
        case .missingCreds(let hint), .warning(let hint):
            return (.orange, hint, nil)
        case .error(let message):
            return (.red, message, nil)
        case .active:
            switch destination {
            case .listenBrainz, .lastfm, .discord:
                // 用户名由胶囊打头那一段画(labsChipAccount)。
                return (.green, L10n.t("已连接"), nil)
            case .stateRelay:
                // 只说「已设置」不说推得出去:没出问题(`.ok`)也包括引擎刚启动还没推过、刚改了地址或令牌、连不上还不到 10 分钟。
                let host = URL(string: config.stateRelayURL)?.host ?? config.stateRelayURL
                return (.green, L10n.t("已设置"), host.isEmpty ? nil : host)
            case .bark:
                return (.green, notificationChannelSummary(config.activeNotificationChannels), L10n.t("已设置"))
            }
        }
    }

    /// 地址和令牌都填了、引擎却报推不出去时,「连接信息」卡底下那行说明;推送正常或还没填全时为 nil。
    private var relayPushNote: (text: String, isError: Bool)? {
        guard !config.isStateRelayUntouched, config.stateRelayMissingHint() == nil else { return nil }
        return relayPushProblem(relayStatus.verdict)
    }

    // MARK: - Last.fm(合并 iPhone 桥接 + Mac 镜像——都是同一个 Last.fm 账号)

    // 两个功能共用一套"账号信息"凭据:Last.fm 的只读接口(user.getrecenttracks 等)
    // 不校验签名,同一对 API Key/Secret 既能免签名供桥接读,也能签名走连接流程供
    // 镜像写,不需要在 Last.fm 后台建两个"应用"分别填。"读取"那一半(同步到 ListenBrainz)没有独立开关。
    //
    // 这一页 99% 的时间处于"已连接"态,配置期才需要的东西(API Key/Secret 两行、"前往申请")不该永久
    // 平铺着:
    //   - 已连接时页头只剩一行状态 + 一行开关;未连接时页头整张是欢迎卡,只有一颗连接按钮;
    //   - API Key/Secret 收进"连接向导"sheet,只在配置那一刻出现;
    //   - 连接成功自动开启 scrobble —— 不留"已连接但开关没开"这个死状态(用户以为连上就会记录,实际还差
    //     一个开关);断开时同步关掉;
    //   - 没有用户名输入框:授权成功返回的真实用户名自动回填(LastfmAuthFlow),桥接/周报读的就是它。

    // Last.fm 详情页按 tab 分段(跟「歌词显示」页同一个范式,见 SettingsView.LyricsSettingsTab.Section 的注释):
    // 统计 / 榜单 / 足迹 / 设置,一次只关心其中一件事时不用先滚过其它几件。
    //
    // 「统计」里同时画统计卡和最近记录(见 LastfmStatsSection.body 里 `.stats` 分支):这两个数字/列表是连着看的一件事。
    //
    // 「连接」**不是**一个 tab:Scrobble 开关/连接状态是这一页唯一"不看哪个 tab 都该一直看得见"的东西,
    // 塞进某一个 tab 里等于只有点开那个 tab 才碰得到它。它在页头(accountHeaderControls),没连账号时是 tab 选择器
    // **外面**的欢迎卡;下面这几段只负责"已连接之后想细看的几件事"。
    private enum LastfmSection: String, CaseIterable, Identifiable {
        case stats, chart, onThisDay
        /// 「规则」段(深链和存下来的值仍是 settings)。
        ///
        /// 装的是**跟 Last.fm 上送行为有关、但不是开关本身**的那些配置。为什么不摆在
        /// 页头:页头放的是"不看哪个 tab 都该一直看得见的东西"(Scrobble 开关、连接状态、待补交),
        /// 往里加设置项会把它撑满;而这些设置恰恰是"想调的时候才去找"的类型,归到一段里正合适。
        case settings
        var id: Self { self }
        var title: String {
            switch self {
            case .stats: return L10n.t("统计")
            case .chart: return L10n.t("榜单")
            case .onThisDay: return L10n.t("足迹") // 这一段是「收听足迹」+「那年今日」两张卡,足迹在上
            case .settings: return L10n.t("规则")
            }
        }
    }

    @AppStorage("np:lastfmDetailSection") private var lastfmSectionRaw = LastfmSection.stats.rawValue
    private var lastfmSection: LastfmSection { LastfmSection(rawValue: lastfmSectionRaw) ?? .stats }

    // 切换**不**包 withAnimation:「榜单」段的分段选择器(歌手/专辑/歌曲)和时段菜单都是 AppKit 桥接
    // 控件(NSSegmentedControl/NSPopUpButton),被 withAnimation 包住的状态变化会让
    // SwiftUI 用隐式的 opacity 过渡去插值这次 case 切换——这类控件在淡入过程里还没
    // 拿到最终 frame 就先合成了一帧,肉眼看到的就是"两个控件暂时叠在一起"。不包 withAnimation,
    // 切 tab 就是硬切,没有这个过渡窗口。
    private var lastfmSectionPicker: some View {
        SettingsPageTabPicker(
            selection: Binding(
                get: { lastfmSection },
                set: { next in lastfmSectionRaw = next.rawValue }
            ),
            options: LastfmSection.allCases,
            label: \.title
        )
        .padding(.bottom, 2)
    }

    /// `lastfmSection` 换算成 LastfmStatsSection 认的 tab——两边现在是同一套三段,
    /// 单独留这一层只是让 LastfmStatsSection 不用依赖 AccountLinkingTab 私有的
    /// LastfmSection 类型。
    private var lastfmStatsTab: LastfmStatsSection.Tab {
        switch lastfmSection {
        case .stats: return .stats
        case .chart: return .chart
        case .onThisDay: return .onThisDay
        case .settings: return .settings
        }
    }

    /// 没连账号时欢迎卡里本地已记录的收听清单,有待补内容就出现。连着账号时同一份清单在页头待补交胶囊的浮层里
    /// (lastfmPendingControls),那边带「补交」。
    ///
    /// 一颗玻璃胶囊(显示条数)+ 下面的清单,默认展开;清单最高 180pt、自己滚,攒到几十首也不会把整页顶开。
    ///
    /// 页头那颗的出现条件同样是「有待补内容」,不看 Scrobble 开关:**数据层**攒不攒歌看的是另一个谓词
    /// ——引擎侧 lastfmScrobblerIfEnabled 一见 `!features.LastfmMirrorScrobble`
    /// 就返回 nil,于是 `p.lfm == nil` 到 appendListen 开始写(lastfm.go / poller.go)。「已连接、但 Scrobble
    /// 开关关掉」同样在攒歌,两个谓词必须对齐,否则这条路径下用户看不到攒了什么。
    ///
    /// 保留的那条设计决定:回填**必须人工点一下**,不做连接成功自动弹窗。这一步往用户的
    /// Last.fm 写数据,而 scrobble 落进去基本删不掉(只能在网页上一条条手删);自动弹窗
    /// 容易被顺手点掉,而顺手的代价是永久污染自己的听歌历史。
    @ViewBuilder
    private var pendingListensRow: some View {
        let items = backfill.pending?.items ?? []
        VStack(spacing: 10) {
            localListensPill(count: items.count, expanded: $pendingListensExpanded)
            if let status = backfillStatusLine() {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if pendingListensExpanded {
                LastfmPendingList(service: backfill, maxHeight: 180)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.bottom, 14)
    }

    /// 没连账号时「账号信息」卡里的本机记录(ListenBrainz 页,同 Last.fm 欢迎卡的 pendingListensRow):胶囊「本机已记录 N 次收听」,
    /// 默认展开清单(`ListenBrainzPendingList`,每行能删,只删 ListenBrainz 这一边),下面一句上次补交的结果。没有「补交」:
    /// 没连账号交不出去。数据是页面出现时那次空跑,空跑不要 Token。见 12 章决策 181。
    @ViewBuilder
    private var listenBrainzLocalListensRow: some View {
        let shown = lbBackfill.shown
        let n = shown.pending ?? 0
        VStack(spacing: 10) {
            localListensPill(count: n, expanded: $lbLocalListensExpanded)
            if let note = listenBrainzBackfillNote(shown) {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if lbLocalListensExpanded {
                ListenBrainzPendingList(service: lbBackfill, maxHeight: 180)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
                    .transition(.opacity)
                    // 清单要单独空跑带 -list 读;条数变了(又记下一首、删了一条)且清单跟条数对不上时重读。
                    .task(id: n) {
                        if lbBackfill.listedItems?.count != n { lbBackfill.loadList() }
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.bottom, 14)
    }

    /// 欢迎卡里本机记录那颗胶囊(Last.fm 欢迎卡、ListenBrainz 没连账号时的「账号信息」卡):「本机已记录 N 次收听」,点了展开 / 收起清单。
    ///
    /// 展开/收起必须走**显式动画事务**:清单瞬间多出一百多 pt,外层 GlassEffectContainer
    /// (见 SettingsGlassContainer)的几何随之突变、玻璃折射区域被要求在同一帧内重算,
    /// 用户看到的就是"整个页面抖一下"。约定见 Animation.settingsCardReveal 的注释。
    private func localListensPill(count: Int, expanded: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.settingsCardReveal) { expanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                    Text(String(format: L10n.plural("本机已记录 %@ 次收听", count: count), count.formatted()))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded.wrappedValue ? 180 : 0))
                }
                .font(.system(size: 12))
            }
        }
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
    }

    // 不是 private——PendingListenRow(同文件里的独立 struct)和收听同步的清单(ListenSyncRow.swift)也要用同一份格式化。
    // 今天 / 昨天写成「今天 20:20」,更早的写日期;按界面语言排。
    static func listenTimeText(_ uts: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(uts)))
    }
    /// 待补交那块的小字(页头待补交胶囊下面、欢迎卡里清单胶囊下面)。nil = 没有额外要说的(最常见的情形)。
    ///
    /// 只把**确实还有信息量**的两种情况留了下来:刚跑完的结果、以及有多少条已经太旧。
    /// 次数在胶囊上,这里不写「没有待补的收听」。
    private func backfillStatusLine() -> String? {
        // 刚跑完就报这次的结果,比"还剩几条"更是用户此刻想知道的。
        if let result = backfillRunResultText() { return result }
        let tooOld = backfill.pending?.skippedTooOld ?? 0
        guard tooOld > 0 else { return nil }
        return String(format: L10n.t("另有 %@ 条记录过旧，Last.fm 不再接受"), "\(tooOld)")
    }

    /// 「补提交」跑完之后的那句结果。nil = 这一趟还没跑过。
    ///
    /// 这句话**必须在待补交胶囊消失之后仍然显示**:胶囊的出现条件是 `eligible > 0`——
    /// **全部补成功**(eligible 归 0)恰恰是唯一什么都看不到的情况,不单独持有这句结果的话,
    /// 点一下,胶囊连同结果一起从页头消失,跟没点过一样。所以页头小字不看胶囊在不在(lastfmHeaderNotes)。
    ///
    /// 同源的另外两种情况也要有一句话:
    /// - 子进程压根没跑成(spawn 失败/非零退出/输出解不出来)时 `lastRun` 是 nil,靠 `lastRunFailed` 跟
    ///   "还没跑过"区分开;
    /// - `abortedReason`(限流(29)、凭据失效、服务端拒收整批)要显示出来,不然用户同样什么都看不到。
    /// 补上几次、被拒几次、为什么中断、还剩几次的说法和次序同 ListenBrainz 的 listenBrainzBackfillResultText;隔离、核对两句是 Last.fm 独有的。
    private func backfillRunResultText() -> String? {
        let shown = backfill.shownLastRun
        if shown.failed { return L10n.t("无法完成补交") }
        guard let last = shown.run else { return nil }
        // 无条件先报「已补交 N 次收听」,0 也报。用户要的是"我点的那一下到底发生了什么",而"一次都没补上"同样是
        // 一个答案;别加"三项之和 > 0 才出声"的门槛,那样"什么都没发生"这种最需要解释的情况反而最安静。
        var parts = [String(format: L10n.plural("已补交 %@ 次收听", count: last.accepted), last.accepted.formatted())]
        if last.ignored > 0 {
            parts.append(String(format: L10n.plural("%@ 次被 Last.fm 拒收", count: last.ignored), last.ignored.formatted()))
        }
        // 隔离的条目常驻引擎会自己去 Last.fm 核对、确认没有就重交,不用再点;核对不了时(只读请求全被拒)它们在
        // 页头 lastfmUnverifiableControls 那一块,这里不说「稍后核对」。
        if last.quarantined > 0, (backfill.pending?.unverifiable ?? 0) == 0 {
            parts.append(String(format: L10n.t("%@ 条状态未知，稍后将自动与 Last.fm 核对"), "\(last.quarantined)"))
        }
        // 「仍然补交」途中只读接口恢复了:剩下的没交、留给引擎核对,那一行随即消失,这里说清不是点了没用。
        if last.leftToCheck > 0 {
            parts.append(String(format: L10n.t("已能与 Last.fm 核对，其余 %@ 条将自动核对"), "\(last.leftToCheck)"))
        }
        if let reason = last.abortedReason, !reason.isEmpty {
            parts.append(String(format: L10n.t("已中断：%@"), reason))
            let left = backfill.pending?.eligible ?? 0
            if left > 0 {
                parts.append(String(format: L10n.plural("%@ 次收听待补交", count: left), left.formatted()))
            }
        }
        return parts.joined(separator: L10n.clauseSeparator)
    }

    /// 核对不了的隔离收听:补交时结果不明(超时、中断)的收听隔离着,本该由引擎去 Last.fm 按时间戳核对,可只读请求
    /// 每把 key 都被拒(没订 Pro),核对发不出去。引擎不替用户定,一直隔离着;页头这一块报条数,用户点「仍然补交」才交
    /// (`runBackfill(unverifiable: true)`),当初其实已经落库的那几条会各多一条重复的。按钮不叫「补交」:待补交胶囊旁的
    /// 按钮叫「补交」,两处同时出现时分不清各交哪些。见 12 章决策 114。
    private var lastfmUnverifiableControls: some View {
        let count = backfill.pending?.unverifiable ?? 0
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Label(String(format: L10n.plural("%@ 条收听状态未知", count: count), count.formatted()), systemImage: "questionmark.circle")
                    .font(.system(size: 12))
                Button(L10n.t("仍然补交")) { backfill.runBackfill(unverifiable: true) }
                    .disabled(backfill.busy)
            }
            .accountHeaderPendingStyle()
            Text(L10n.t("无法与 Last.fm 核对，补交可能产生重复记录"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 页头的待补交(Last.fm):胶囊写几次收听待补交,点开是清单浮层(`LastfmBackfillListView`,每行删除);旁边「补交」。
    /// 「Scrobble 到 Last.fm」关着时照样能点(引擎回填不看这个开关)。回填必须人工点一下,不做连接成功自动弹窗:
    /// 这一步往用户的 Last.fm 写数据,scrobble 落进去基本删不掉,顺手点掉的代价是永久污染听歌历史。
    /// 浮层挂在胶囊上,浮层开着时胶囊一直在(`lastfmPendingShowsInHeader` 的 `listOpen`),删空了浮层停在空状态(12 章决策 167)。
    /// 悬停说明、浮层标题下的次数和日期范围、补交中藏起「补交」,同 ListenBrainz 那份(`listenBrainzPendingControls`,12 章决策 182)。
    private var lastfmPendingControls: some View {
        let items = backfill.pending?.items ?? []
        let shown = backfill.shownProgress
        return HStack(spacing: 6) {
            Button { backfill.listPresented = true } label: {
                accountHeaderPendingLabel(lastfmPendingPillText(count: items.count, shown: shown), running: shown.running)
            }
            .hoverNote(backfill.listPresented ? nil : L10n.t("本机记录未提交到 Last.fm 的收听；Last.fm 仅接受两周内的收听记录"))
            .popover(isPresented: $backfill.listPresented, arrowEdge: .bottom) {
                LastfmBackfillListView(service: backfill, summary: !items.isEmpty && !shown.running ? lastfmPendingSummary(items) : nil)
            }
            if !items.isEmpty, !shown.running {
                Button(L10n.t("补交")) { backfill.runBackfill() }
                    .disabled(backfill.busy)
            }
        }
        .accountHeaderPendingStyle()
        .settingsSearchHighlight(title: L10n.t("待补交的收听"))
    }

    /// Last.fm 待补交胶囊上的字:真补交时报在查匹配条目(发送前逐首取写法,按限速问 Last.fm 编目)还是在交、已有着落几条,
    /// 有待补的报次数,删空了写没有待补的。
    private func lastfmPendingPillText(count: Int, shown: (running: Bool, progress: ScrobbleBackfillService.Progress?)) -> String {
        if shown.running { return Self.backfillRunningText(shown.progress?.running ?? .starting) }
        guard count > 0 else { return L10n.t("无待补交的收听") }
        return String(format: L10n.plural("%@ 次收听待补交", count: count), count.formatted())
    }

    /// Last.fm 待补交浮层标题下那句,日期范围取清单里最早、最晚那次收听。
    private func lastfmPendingSummary(_ items: [ScrobbleBackfillService.Item]) -> String {
        let times = items.map(\.uts)
        return Self.pendingSummaryText(count: items.count, oldest: times.min() ?? 0, newest: times.max() ?? 0)
    }

    /// Last.fm 页头的待补交胶囊出不出现:有待补的、正在补交时出现;清单浮层开着时一直在,删到一条不剩浮层不跟着锚点关掉
    /// (12 章决策 167)。
    static func lastfmPendingShowsInHeader(eligible: Int, running: Bool, listOpen: Bool) -> Bool {
        listOpen || running || eligible > 0
    }

    /// Last.fm 页头待补交下面的小字:Scrobble 关着、被拒或授权失效时的那句,上一次补交的结果或过旧的条数。
    private var lastfmHeaderNotes: [String] {
        [lastfmScrobbleNote, backfillStatusLine()].compactMap { $0 }
    }

    /// 没连账号时的欢迎卡、「建议」常驻在 tab 选择器**外面**,不随下面几段切换——理由见 LastfmSection
    /// 头注:开关这种"一直该碰得到"的东西不该只在点开某一个 tab 时才看得见(连着账号时开关在页头)。排法同 ListenBrainz 页
    /// (listenBrainzPage),同样套一层同间距的 VStack 挂回调。
    ///
    /// refreshPending 必须挂在**整页这一层**上,不能挂在待补胶囊 / 清单那几处:它们的显示条件都是 `eligible > 0`,
    /// 而 eligible 又只有 refreshPending 跑过才不是 0 —— 挂在它们自己的 .onAppear 上,就成了"不显示 → 不刷新 →
    /// 永远是 0 → 永远不显示"。
    private var lastfmFields: some View {
        VStack(spacing: 14) {
            if !lastfmConnected {
                lastfmWelcomeCard
            }
            lastfmSuggestionsGroup
            if lastfmConnected {
                lastfmSectionPicker
                // LastfmStatsSection 自己的刷新逻辑靠的是这个 View 不因为切 tab 被卸载
                // 重建(见它的类型头注),这里整段只在断开时才不挂载,不随三段切换隐藏。
                LastfmStatsSection(selected: lastfmStatsTab)
                // 「设置」段的内容由这里画,不进 LastfmStatsSection —— 那个 View 管的是统计
                // 数据,这些设置读的是 FeatureSettingsStore,两回事。而它仍然常驻挂载(那一段
                // 只是画空),否则切过来一趟就会把已拉到的统计丢掉、回来重拉(见它的类型头注)。
                if lastfmSection == .settings {
                    lastfmScrobbleSettingsCard
                }
            }
            // 未连接时下面什么都不放:连上能看到什么,「账号信息」卡里的欢迎内容(lastfmWelcomeContent)已经说了。
        }
        .onAppear {
            backfill.refreshPending()
            // 上一趟留下的那句结果不跟着用户跑:重新进这一页不该还挂着"已补 12 条"。
            // (跑完那一刻用户必然就在这一页上 —— 按钮就在这儿 —— 所以不会漏看。)
            backfill.dismissLastRun()
            LastfmSpotifyLinkMonitor.shared.refreshIfStale()
            if AppActions.shared.pendingLastfmWizard {
                AppActions.shared.pendingLastfmWizard = false
                lastfmWizardBuiltin = lastfmPrefersBuiltin
                showLastfmWizard = true
            }
        }
        // 连接状态一变就重算:刚断开的那一刻要立刻列出本地已记的歌,刚连上的那一刻要立刻
        // 露出补提交那一行。只靠 .onAppear 的话,用户不离开这一页就什么都不会变。
        .onChange(of: lastfmConnected) { _, _ in backfill.refreshPending() }
        // Scrobble 开关一变也要重算 —— 关掉它就是"开始往本地攒"的那一刻(引擎侧
        // p.lfm 变 nil),这一页却完全不知道,得等用户离开再回来才刷新。
        .onChange(of: features.lastfmMirrorScrobble) { _, _ in backfill.refreshPending() }
        // 只读 key 结论一变也重算:「N 条收听状态未知」那一行看的是每把 key 是不是都被拒(引擎空跑时读同一份结论文件)。
        // 见 12 章决策 116。
        .onChange(of: LastfmKeyPolicy.verdictSignature(mirrorStatus.keyHealth)) { _, _ in backfill.refreshPending() }
        // 页面开着的这段时间里盯住收听日志:每攒进一首,待补数就该跟着涨。
        //
        // 上面两个 onChange 只在"状态翻转那一瞬"触发,而后续每首歌播完是引擎单方面往磁盘追加,界面这边
        // 没有任何信号 —— 停在这一页干等,数字就一直是旧的。
        //
        // 只 stat mtime、不无脑重跑:算待补数要 spawn 一个引擎子进程(dry-run),
        // 按秒轮询它太重;stat 一个文件几乎免费,变了才真去算。busy 时不推进 seen,
        // 下一拍还会再来一次(refreshPending 自己会因 busy 早退)。
        .task(id: windowVisible) {
            guard windowVisible else { return }
            if listenLogSeen == nil { listenLogSeen = .some(ScrobbleBackfillService.listenLogModifiedAt()) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { break }
                let now = ScrobbleBackfillService.listenLogModifiedAt()
                guard now != listenLogSeen, !backfill.busy else { continue }
                listenLogSeen = .some(now)
                backfill.refreshPending()
            }
        }
        .sheet(isPresented: $showLastfmWizard) { lastfmWizardSheet }
        .onReceive(AppActions.shared.lastfmWizardRequests) { _ in
            AppActions.shared.pendingLastfmWizard = false
            // 向导已经开着时 onAppear 不会再跑,展开密钥那一档在这里取走。
            if showLastfmWizard, AppActions.shared.takeLastfmWizardKeyEditing() {
                lastfmKeysEditing = true
                lastfmWizardBuiltin = false
            }
            if !showLastfmWizard { lastfmWizardBuiltin = lastfmPrefersBuiltin }
            showLastfmWizard = true
        }
        .onReceive(AppActions.shared.lastfmWizardDismissals) { _ in
            guard showLastfmWizard else { return }
            lastfmConnect.reset()
            showLastfmWizard = false
        }
        .alert(L10n.t("断开 Last.fm？"), isPresented: $showLastfmDisconnectConfirm) {
            Button(L10n.t("取消"), role: .cancel) {}
            Button(L10n.t("断开"), role: .destructive) { performLastfmDisconnect() }
        } message: {
            Text(L10n.t("重新连接需要再次在浏览器中授权"))
        }
    }

    /// 规则卡每一行在通用行距之外上下再各留的空隙:这张卡单独放在一段里,行距放松一点。
    private static let lastfmRuleRowExtraPadding: CGFloat = 3

    /// 「设置」段的内容:「Scrobble 规则」卡(匹配模式 / 时机 / 短曲目 / 播放器,各自的说明见卡里)。
    ///
    /// 单开一段装,不塞进页头:页头的定位是"不看哪个 tab 都该一直看得见的东西"(见
    /// LastfmSection.settings 的注释),不该长成什么都装的一块。
    ///
    /// 这一段**只在已连接时才挂载**(见 lastfmFields),所以这里不必再判 lastfmConnected;
    /// 但 Scrobble 开关关着时这些规则无从谈起(没有上送),那种情况给一句说明而不是一排
    /// 点了不影响任何事的控件。
    @ViewBuilder
    private var lastfmScrobbleSettingsCard: some View {
        SettingsCard(cornerRadius: 18) {
            // 卡头「Scrobble 规则」:卡里四行(匹配模式 / 时机 / 短曲目 / 播放器)各自回答
            // "什么才算一次 scrobble"的一个侧面,「规则」是它们的总称。三条边界:
            // ①本仓的中文界面不翻译 scrobble 这个词(「Scrobble 到 Last.fm」「Scrobble 已暂停」
            // 「总 scrobble」都是原样用);②卡头在这个仓的惯例是名词短语而不是「X设置」
            // (歌词来源 / 已信任的其它播放器 / 配置备份与搬家);③这张卡已经在「设置」那一段
            // 里了,标题再写一遍「设置」是重复。搜索目录(SettingsSearchCatalog)登记同一标题。
            SettingsCardHeader(title: L10n.t("Scrobble 规则"))
            if features.lastfmMirrorScrobble {
                SettingsRow(
                    icon: "text.magnifyingglass",
                    title: L10n.t("匹配模式"),
                    // 说明只写选中的那一档、只写效果:机制和写侧不可逆的论证在引擎 lastfmcatalog.go、resolveScrobbleTags
                    // 头注和 12 章 §4,这里不写推荐,也不写后果告警。
                    subtitle: features.lastfmMatchMode.explanation
                ) {
                    SettingsGlassTabPicker(
                        selection: Binding(
                            get: { features.lastfmMatchMode },
                            set: { features.lastfmMatchMode = $0; Task { await features.save() } }
                        ),
                        options: LastfmMatchMode.allCases,
                        label: \.displayName,
                        compact: true
                    )
                }
                .padding(.vertical, Self.lastfmRuleRowExtraPadding)
                // 「自定义」的两个维度:曲名一行、歌手一行。 只在选了自定义时才挂 ——
                // 另两档的值由档位本身决定(智能 = 都匹配条目、原始 = 都原样),那时显示两行
                // 点了也不生效的选项只会让人以为自己关掉了某件事。
                //
                // 用选项而不是开关:开关的标题只能写成「改写歌手」「改写曲名」,而这四个字
                // **没说出改成什么** —— 光看标题不知道会被改成哪一种写法,这行字实测看不懂。
                // 摊成「匹配条目 / 原始」两个选项之后,标题只剩字段名、改成什么写在选项上。
                // 「合唱只发第一位」也并进歌手这一维当一档:它本来就是"歌手这个字段怎么发"
                // 的一种答案,单开一行会让人以为它跟改写歌手是两件能叠加的事。
                if features.lastfmMatchMode == .custom {
                    SettingsSubRow(
                        title: L10n.t("歌名"),
                        subtitle: features.lastfmTrackRule.explanation
                    ) {
                        SettingsGlassTabPicker(
                            selection: Binding(
                                get: { features.lastfmTrackRule },
                                set: { features.lastfmTrackRule = $0; Task { await features.save() } }
                            ),
                            options: LastfmTrackRule.allCases,
                            label: \.displayName,
                            compact: true
                        )
                    }
                    .padding(.vertical, Self.lastfmRuleRowExtraPadding)
                    // 「只发第一位」不查编目、纯字符串截断,而且**只在没匹配到编目条目时**才
                    // 落地(匹配到的写法已经是编目认的那条,再截一刀就把它变成一个不存在的
                    // 条目)。判据在引擎 resolveScrobbleTags。
                    SettingsSubRow(
                        title: L10n.t("歌手"),
                        subtitle: features.lastfmArtistRule.explanation
                    ) {
                        SettingsGlassTabPicker(
                            selection: Binding(
                                get: { features.lastfmArtistRule },
                                set: { features.lastfmArtistRule = $0; Task { await features.save() } }
                            ),
                            options: LastfmArtistRule.allCases,
                            label: \.displayName,
                            compact: true
                        )
                    }
                    .padding(.vertical, Self.lastfmRuleRowExtraPadding)
                }
                CardDivider()
                // Scrobble 时机:一次收听听到哪里才记到
                // Last.fm。官方规则(曲长一半或 4 分钟)是下限,所以只给更严的档:75% / 90% / 曲终。
                // **只管 Last.fm**:引擎侧 ListenBrainz 那一路仍在官方阈值那一刻提交,Last.fm 那一路
                // 挂在会话上到点再发(poller.go recordLastfmListen / settleLastfmPending;「曲终」的判据
                // sessionEndedNaturally 容忍 crossfade 提前接歌)。文案照这张卡的惯例只写各档的效果。
                SettingsRow(
                    icon: "hourglass",
                    title: L10n.t("Scrobble 时机"),
                    subtitle: features.lastfmScrobblePoint.explanation
                ) {
                    SettingsGlassTabPicker(
                        selection: Binding(
                            get: { features.lastfmScrobblePoint },
                            set: { features.lastfmScrobblePoint = $0; Task { await features.save() } }
                        ),
                        options: LastfmScrobblePoint.allCases,
                        label: \.displayName,
                        compact: true
                    )
                }
                .padding(.vertical, Self.lastfmRuleRowExtraPadding)
                CardDivider()
                // 短曲目(默认关)。Last.fm 官方规则 "The track must be longer than 30 seconds" 是给客户端的,
                // 服务端不拒收;这里默认照规则办,用户显式打开才放行。**只管 Last.fm**:ListenBrainz 那一路看它自己的
                // 「提交短于 30 秒的曲目」(引擎 tooShortForLastfm / tooShortForLB)。
                // 文案照这张卡的惯例只写效果。
                SettingsRow(
                    icon: "timer",
                    title: L10n.t("Scrobble 短于 30 秒的曲目"),
                    subtitle: L10n.t("开启后播放过半即记录")
                ) {
                    SettingsSwitch(isOn: Binding(
                        get: { features.scrobbleShortTracks },
                        set: { features.scrobbleShortTracks = $0; Task { await features.save() } }
                    ))
                }
                .padding(.vertical, Self.lastfmRuleRowExtraPadding)
                CardDivider()
                // Scrobble 的播放器:按播放器决定放的歌要不要 scrobble 到 Last.fm(含它的 now-playing),默认全勾。
                // 取消的写进 features.json 的 lastfm_excluded_bundles,引擎开会话那一拍算一次标记,只挡 Last.fm 那一路
                // (poller.go recordLastfmListen / announce 的 now-playing 镜像,机制在 lastfmexclude.go 头注),
                // ListenBrainz / 网页 / 歌词不动 —— 跟这张卡上面三项同一口径。行和浮层跟 Discord 页「显示哪些播放器」
                // 是同一个组件,候选也是同一份 playerBundleChoices。浏览器按整个浏览器算:引擎侧不知道里面放的是
                // YouTube Music 还是 Spotify 网页版。
                PlayerBundleChipsRow(
                    icon: "music.note.list",
                    title: L10n.t("Scrobble 的播放器"),
                    note: L10n.t("仅勾选的播放器会 Scrobble；网页播放器按浏览器计算"),
                    allOffSummary: L10n.t("不 Scrobble 任何播放器"),
                    glassButton: true,
                    choices: playerBundleChoices,
                    excluded: features.lastfmExcludedBundles
                ) { bundleID, on in
                    Task { await features.updateLastfmExclusion(scrobbled: on ? [bundleID] : [], excluded: on ? [] : [bundleID]) }
                }
                .padding(.vertical, Self.lastfmRuleRowExtraPadding)
            } else {
                SettingsNote { Text(L10n.t("上方的「Scrobble 到 Last.fm」已关闭，此处设置暂不生效")) }
            }
            // 收听同步是一次性动作,Scrobble 关着时照样能点(同补交)。见 12 章决策 160。
            if config.isListenBrainzReadable {
                CardDivider()
                ListenSyncRow(direction: .listenBrainzToLastfm)
            }
        }
        // 玻璃要背后有东西才看得出来,垫一层跟足迹页同一份的淡色光。
        .background { LastfmGlassGlow() }
    }

    /// 「Scrobble 的播放器」「显示哪些播放器」两处芯片的候选:内置播放器跟「播放器联动」卡同一套(`PlayerLinkage.listed`:选中的,
    /// 选了 auto 时再加上装了的),后面接上信任列表里的 App / 浏览器(按 bundle id 排序,别让顺序随 Dictionary 遍历乱跳)。
    /// 两类摆在同一排,信任项别退回一人一行。
    private var playerBundleChoices: [PlayerBundleChoice] {
        let set = PlayerLinkage.listed(selectedPlayers: features.players, installed: InstalledPlayersCache.current())
        let builtIn = PlaybackPlayer.displayOrder.filter { set.contains($0) }
            .map { PlayerBundleChoice(id: $0.bundleIdentifier, name: $0.displayName, player: $0) }
        let trusted = features.trustedPlayers.keys.sorted()
            .map { PlayerBundleChoice(id: $0, name: trustedPlayerName($0), player: nil) }
        return builtIn + trusted
    }

    /// 已信任播放器的显示名:优先当初存下的那份,空串时现查,还查不到退回 bundle id(跟播放器页那张卡同一口径)。
    private func trustedPlayerName(_ bundleID: String) -> String {
        if let stored = features.trustedPlayers[bundleID], !stored.isEmpty { return stored }
        return FeatureSettingsStore.appDisplayName(forBundleID: bundleID) ?? bundleID
    }

    /// Last.fm 页没连账号时的「账号信息」卡:欢迎内容(lastfmWelcomeContent),本机攒了收听时下面是待补清单(pendingListensRow)。
    /// 连着账号时没有这张卡:用户名、主页、key、账号动作、「Scrobble 到 Last.fm」和待补交都在页头(accountHeaderStatus,
    /// 12 章决策 159、169)。待处理的建议不进这张卡,在卡下面单独一组(lastfmSuggestionsGroup)。
    private var lastfmWelcomeCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("账号信息"))
            lastfmWelcomeContent
            // 只要本地攒了东西就把它们列出来,理由见 pendingListensRow 的文档注释。
            if (backfill.pending?.eligible ?? 0) > 0 {
                pendingListensRow
            }
        }
        // 玻璃要背后有东西才看得出来,跟下面各段同一份淡色光(12 章决策 63)。
        .background { LastfmGlassGlow() }
    }

    /// 未连接时「账号信息」卡里的全部内容:三行说明、连接按钮(图标、名字和介绍在页头)。Scrobble 开关不画:没连账号时拨它只能
    /// 打开向导,跟按钮是同一个入口。没连账号时听的歌先记在本机(见下面的待补那一行),连上后补交。
    /// 说明行的图标用灰色单色,按钮用系统强调色,别加彩色方块或品牌红按钮。
    private var lastfmWelcomeContent: some View {
        VStack(spacing: 16) {
            // 一行放得下时每行不折、整块按最宽那行居中;放不下(德语等)时说明那列折行,不撑出卡片。
            accountWelcomeFeatures(submitTitle: L10n.t("自动 Scrobble"))
            lastfmWelcomeActions
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.top, 6)
        .padding(.bottom, 18)
    }

    /// 欢迎卡的按钮。构建里有内置 key:「登录 Last.fm」一键登录,旁边「使用自己的 key」走原来的向导。内置 key 用来登录被拒
    /// (`builtinKeyState == .rejected`:登录时 auth.getToken / getSession 被拒,或调试覆盖)时不给登录按钮,「使用自己的 key」
    /// 顶上来当主按钮;只读接口被拒(没开通 Pro)不影响登录,照常给。没有内置 key 的构建只有原来那一颗。见 12 章决策 110。
    @ViewBuilder
    private var lastfmWelcomeActions: some View {
        switch mirrorStatus.builtinKeyState {
        case .absent:
            Button(L10n.t("连接 Last.fm 账号")) { openLastfmWizard(builtin: false) }
                .controlSize(.large)
                .settingsProminentGlassButton(tint: .accentColor)
                .buttonBorderShape(.capsule)
        case .rejected:
            VStack(spacing: 10) {
                lastfmStatusDot(.red, L10n.t("内置 API Key 未开通 Pro"))
                    .foregroundStyle(.red)
                Text(L10n.t("内置 API Key 还未开通 Pro，Last.fm 暂停接收 Scrobble。开通后自动恢复，Pro 会员可改用个人 API Key").keepingLastfmTermsTogether)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
                Button(L10n.t("使用自己的 API Key")) { openLastfmWizard(builtin: false) }
                    .controlSize(.large)
                    .settingsProminentGlassButton(tint: .accentColor)
                    .buttonBorderShape(.capsule)
                lastfmProNote(builtinRejected: true)
            }
        case .ok, .unknown:
            VStack(spacing: 8) {
                Button(L10n.t("登录 Last.fm")) { startLastfmBuiltinLogin() }
                    .controlSize(.large)
                    .settingsProminentGlassButton(tint: .accentColor)
                    .buttonBorderShape(.capsule)
                Button(L10n.t("使用自己的 API Key")) { openLastfmWizard(builtin: false) }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                lastfmProNote(builtinRejected: false)
                    .padding(.top, 4)
            }
        }
    }

    /// Last.fm 要 Pro 的说明和赞助的入口,只在有内置 key 的构建里出现。内置 key 被拒时上面已经说过要 Pro、已经暂停,
    /// 标题和状态句都不写,只留赞助句。
    private func lastfmProNote(builtinRejected: Bool) -> some View {
        VStack(spacing: 6) {
            if !builtinRejected {
                Text(L10n.t("2026 年 12 月 1 日起，Scrobble 照常，统计类功能需要 Pro 会员的 API Key").keepingLastfmTermsTogether)
            }
            Text(lastfmSponsorBody(builtinRejected: builtinRejected).keepingLastfmTermsTogether)
            Button(L10n.t("赞助")) { openLyrimuseSponsorPage() }
                .buttonStyle(.link)
                .foregroundStyle(Color(nsColor: .linkColor))
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 400)
    }

    /// 欢迎卡的正文:内置 key 写入 / 登录没被拒时状态句(未开通 Pro 时统计类功能暂停)接赞助句,连成一段;
    /// 已经被拒时只留赞助句,状态由红字那行说。状态句的键带句号、译文带句末标点和空格,两句直接相接。见 12 章决策 104、110。
    private func lastfmSponsorBody(builtinRejected: Bool) -> String {
        let sponsor = L10n.t("Lyrimuse 免费开源，没有收入来支付订阅。如果你愿意支持赞助，Last.fm 相关功能将恢复正常，谢谢")
        return builtinRejected ? sponsor : L10n.t("内置开发者账号未开通 Pro 时，统计、榜单等功能暂停。") + sponsor
    }

    /// 内置 key 写入 / 登录被拒:引擎状态文件标的是内置那把,或用内置 key 登录被拒。页头的 key 标记按它;
    /// 只读请求被拒不算(那只说明没开通 Pro,页头标「未开通 Pro」)。
    private var lastfmBuiltinKeyRejected: Bool {
        mirrorStatus.info?.builtinKeyRejected == true || mirrorStatus.builtinKeyState == .rejected
    }

    /// 用户自己填的 key(写入用的那把优先)。
    private var lastfmOwnKey: String {
        config.lastfmScrobbleAPIKey.isEmpty ? config.lastfmAPIKey : config.lastfmScrobbleAPIKey
    }

    /// 页头标的是哪把 key 和它的 Pro 状态。`debug/lastfm-key-source` 盖着时只看它,不看自己填的 key。
    private var lastfmKeyBadge: LastfmKeyBadge {
        let forced = mirrorStatus.keySourceDebugOverride
        let info = mirrorStatus.info
        return LastfmKeyBadge.current(
            sessionSource: forced.map { $0 ? LastfmAppKeys.builtinSource : "" } ?? config.lastfmScrobbleKeySource,
            ownKey: forced == nil ? lastfmOwnKey : "",
            builtinKey: LastfmAppKeys.builtin?.key,
            builtinRejected: lastfmBuiltinKeyRejected,
            builtinPro: mirrorStatus.builtinPro,
            ownRejected: info?.keyRejected == true && info?.builtinKeyRejected != true,
            ownPro: mirrorStatus.ownPro(account: lastfmDisplayName, ownKey: lastfmOwnKey),
            builtinReadsRejected: mirrorStatus.builtinReadsRejected,
            ownReadsRejected: mirrorStatus.ownReadsRejected(ownKey: lastfmOwnKey))
    }

    /// 换了 key 种类、账号或个人 key 时页头 key 那行的 Pro 查询马上重来,不等下一个 60 秒。
    private var lastfmProQueryID: String {
        let kind: String
        if case .builtin = lastfmKeyBadge { kind = "builtin" } else { kind = "own" }
        return "\(kind)|\(lastfmDisplayName)|\(LastfmKeyPolicy.fingerprint(lastfmOwnKey))"
    }

    /// 内置 key 已开通 Pro 时页头写不写到期日(`LastfmBuiltinProTerm.display`);个人 key 一律不写。
    private var lastfmProTerm: LastfmBuiltinProTerm.Display {
        guard lastfmKeyBadge == .builtin(.pro) else { return .hidden }
        return LastfmBuiltinProTerm.display(mirrorStatus.builtinProTerm, account: LastfmAppKeys.builtinAccount, now: Date())
    }

    /// 页头胶囊下面那行小字(`LastfmHeaderKeyLine`),按标的那把 key 问对应账号的 Pro,换账号 / key 马上重问。
    private var lastfmHeaderKeyLine: some View {
        LastfmHeaderKeyLine(badge: lastfmKeyBadge, proTerm: lastfmProTerm)
            .task(id: lastfmProQueryID) {
                while !Task.isCancelled {
                    switch lastfmKeyBadge {
                    case .builtin: mirrorStatus.refreshBuiltinProIfStale()
                    case .own: mirrorStatus.refreshOwnProIfStale(account: lastfmDisplayName, ownKey: lastfmOwnKey)
                    }
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }

    /// 打开向导前定用哪种 key:内置 key 能用,且用户没有自己的 key、自己的被拒了、或现在的 session 本来就是内置 key 换的。
    private var lastfmPrefersBuiltin: Bool {
        guard LastfmAppKeys.builtin != nil, mirrorStatus.builtinKeyState != .rejected else { return false }
        if mirrorStatus.info?.ownKeyNeedsRelogin == true || config.lastfmScrobbleKeySource == LastfmAppKeys.builtinSource { return true }
        return !lastfmKeysReady
    }

    private func openLastfmWizard(builtin: Bool) {
        lastfmConnect.reset()
        lastfmWizardBuiltin = builtin
        showLastfmWizard = true
    }

    /// 一键登录:打开向导(内置 key 那一档)并直接去浏览器授权。
    private func startLastfmBuiltinLogin() {
        openLastfmWizard(builtin: true)
        lastfmConnect.startBuiltin()
    }

    /// 没连账号时的三行功能介绍(Last.fm 欢迎卡、ListenBrainz 账号卡 Token 那一行下面),第一行的名称两边各叫各的。
    /// 一行放得下时每行不折、整块按最宽那行排;放不下(德语等)时说明那列折行,不撑出卡片。
    private func accountWelcomeFeatures(submitTitle: String) -> some View {
        ViewThatFits(in: .horizontal) {
            lastfmWelcomeFeatures(submitTitle: submitTitle, wraps: false)
                .fixedSize()
            lastfmWelcomeFeatures(submitTitle: submitTitle, wraps: true)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 三行说明。三列各自对齐(图标 / 名称 / 说明):标题长短不一,用 HStack 各排各的,说明会参差不齐。
    /// `wraps` = 说明那列可以折行(名称不折),各行按首行基线对齐。
    private func lastfmWelcomeFeatures(submitTitle: String, wraps: Bool) -> some View {
        Grid(alignment: wraps ? .leadingFirstTextBaseline : .leading, horizontalSpacing: 10, verticalSpacing: 9) {
            lastfmWelcomeRow(symbol: "music.note", title: submitTitle,
                             detail: L10n.t("各播放器中收听的歌曲均会记录"), wraps: wraps)
            lastfmWelcomeRow(symbol: "chart.bar", title: L10n.t("统计与榜单"),
                             detail: L10n.t("今日、近 7 天，以及收听最多的歌手和歌曲"), wraps: wraps)
            lastfmWelcomeRow(symbol: "square.grid.3x3", title: L10n.t("收听足迹"),
                             detail: L10n.t("热力图、收听时段、那年今日"), wraps: wraps)
        }
    }

    private func lastfmWelcomeRow(symbol: String, title: String, detail: String, wraps: Bool) -> some View {
        GridRow {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .fixedSize()
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: false, vertical: wraps)
        }
    }

    /// 页头胶囊旁的动作,状态由胶囊报(labsChipContent,悬停看原因):
    ///  - 自己的 key 被拒、内置的能用:「重新登录」(内置 key 换 session,待重发的记录随后补交)+「断开…」;
    ///  - 内置 key 被拒:「使用自己的 API Key」+「断开…」;
    ///  - key 被拒(状态文件 reason 是 key_rejected):「了解 Last.fm Pro」+「断开…」。重新连接、更改 API Key 都不给:
    ///    用的还是同一个账号申请的 key,一样被拒(12 章决策 100、113);
    ///  - 授权失效(引擎落了 lyrimuse-lastfm-status.json):「重新连接…」;
    ///  - 其余:「断开…」(断开走确认框,理由见 showLastfmDisconnectConfirm)。
    /// 点了就能恢复的那一颗(重新登录、使用自己的 API Key、重新连接)是主按钮;「了解 Last.fm Pro」只是打开介绍页,不标。
    @ViewBuilder
    private var lastfmProfileActions: some View {
        Group {
            if mirrorStatus.info?.ownKeyNeedsRelogin == true {
                lastfmActionsWrapping {
                    Button(L10n.t("重新登录")) { startLastfmBuiltinLogin() }
                        .settingsProminentGlassButton(tint: .accentColor)
                    Button(L10n.t("断开…")) { showLastfmDisconnectConfirm = true }
                }
            } else if mirrorStatus.info?.builtinKeyRejected == true {
                lastfmActionsWrapping {
                    Button(L10n.t("使用自己的 API Key")) { openLastfmWizard(builtin: false) }
                        .settingsProminentGlassButton(tint: .accentColor)
                    Button(L10n.t("断开…")) { showLastfmDisconnectConfirm = true }
                }
            } else if mirrorStatus.info?.keyRejected == true {
                lastfmActionsWrapping {
                    Button(L10n.t("了解 Last.fm Pro")) { openLastfmPro() }
                    Button(L10n.t("断开…")) { showLastfmDisconnectConfirm = true }
                }
            } else if mirrorStatus.info != nil {
                Button(L10n.t("重新连接…")) { openLastfmWizard(builtin: lastfmPrefersBuiltin) }
                    .settingsProminentGlassButton(tint: .accentColor)
            } else {
                Button(L10n.t("断开…")) { showLastfmDisconnectConfirm = true }
            }
        }
        .lineLimit(1)
        // 跟下面规则卡的「选择…」、各段的玻璃胶囊同一种形状。
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
    }

    /// 两颗按钮一行放不下时竖着排、居中,按钮字不截断。
    private func lastfmActionsWrapping<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        let actions = actions()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions }
                .fixedSize()
            VStack(spacing: 6) { actions }
                .fixedSize()
        }
    }

    private func lastfmStatusDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text.keepingLastfmTermsTogether)
                .font(.system(size: 13))
        }
    }

    /// 页头「Scrobble 到 Last.fm」,同 ListenBrainz 页的「提交收听到 ListenBrainz」(listenBrainzSubmitToggle),只在连着账号时有。
    private var lastfmScrobbleToggle: some View {
        accountHeaderToggle(L10n.t("Scrobble 到 Last.fm"), isOn: Binding(
            get: { features.lastfmMirrorScrobble },
            set: { features.lastfmMirrorScrobble = $0; Task { await features.save() } }
        ))
    }

    /// 页头小字里开关的那句,同 ListenBrainz:关着时收听记本机,待补交的「补交」随时能点(引擎回填不看这个开关);开着而被拒、
    /// 授权失效时写暂停的原因。
    private var lastfmScrobbleNote: String? {
        if !features.lastfmMirrorScrobble { return L10n.t("收听仅记录在本机，可随时补交") }
        return mirrorStatus.info.map { info in
            (info.ownKeyNeedsRelogin ? L10n.t("已暂停：需重新登录 Last.fm")
             : info.builtinKeyRejected ? L10n.t("已暂停：内置 API Key 未开通 Pro，开通后自动补发")
             : info.keyRejected ? L10n.t("已暂停：需要 Last.fm Pro，订阅后自动补发") : L10n.t("已暂停：授权失效，重新连接后恢复"))
                .keepingLastfmTermsTogether
        }
    }

    /// 页头(没连账号时欢迎卡)下面的「建议」分组。只放 Spotify 那条:授权失效已经在页头的状态里。
    @ViewBuilder
    private var lastfmSuggestionsGroup: some View {
        if let hint = spotifyLink.hint {
            accountSuggestionsGroup {
                LastfmSpotifySuggestionRow(hint: hint)
            }
        }
    }

    /// Last.fm、ListenBrainz 两页页头下面同一种「建议」分组,分组标题在卡片外面(系统设置的写法),四段都看得到。
    private func accountSuggestionsGroup<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        let rows = rows()
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("建议"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, SettingsRowMetrics.horizontalPadding)
            SettingsCard {
                rows
            }
            // 标题离卡片只有 6pt,这张不堆节日的东西,免得压到字。
            .environment(\.settingsFestival, nil)
        }
    }

    /// `debug/lastfm-link?state=disconnected` 盖着时当作没连接(只改这一页的样子,不动配置)。
    private var lastfmConnected: Bool { !config.lastfmScrobbleSessionKey.isEmpty && !mirrorStatus.connectionDebugHidden }

    /// 断开的完整不变量集:清凭据、清"授权失效"红标(描述的是刚扔掉的旧钥匙)、
    /// 统计归零(数字/榜单/头像都是这个账号的,重连别人不该看到前任数据)、关掉
    /// scrobble 开关(断开后一定发不出去,不留假状态)。
    ///
    /// `lastfmUser` 也要清:它是**授权流程自己写的**(LastfmAuthFlow),加上任一 api key 就是一副完整可用的
    /// **只读**凭据(Last.fm 的读接口只要用户名 + key、不需要 session)。只清**写**那一侧(session key + 授权
    /// 返回的用户名)的话,`LastfmStatsService.credentials` 逐字段回退时拼出 (lastfmUser, scrobbleAPIKey),
    /// `isConnected` 仍为真 —— 下面 resetAll() 刚把统计清空,轮询下一拍就原样拉回来了。这对凭据也是引擎那条
    /// 桥接(手机播放镜像进 LB / 每日小结 / 艺人名归并)的唯一开关,不清等于「断开了 Last.fm,后台还在读你的 Last.fm」。
    /// 只清用户名、不动 api key:key 是应用级的,清了重连要重新配;没有用户名它已经拉不到任何东西。
    private func performLastfmDisconnect() {
        config.lastfmScrobbleSessionKey = ""
        config.lastfmScrobbleUsername = ""
        config.lastfmScrobbleKeySource = ""
        config.lastfmUser = ""
        LastfmMirrorStatus.clear()
        LastfmStatsService.shared.resetAll()
        features.lastfmMirrorScrobble = false
        Task {
            await config.save()
            await features.save()
        }
    }

    // 展示用的用户名。scrobbleUsername 是授权返回的权威值,但老用户的连接早于"授权返回
    // 用户名"这个功能(加的),它可能是空的——这时退回手填时代留下的
    // lastfmUser,别让老用户看到一行没有名字的"已连接"。
    private var lastfmDisplayName: String {
        config.lastfmScrobbleUsername.isEmpty ? config.lastfmUser : config.lastfmScrobbleUsername
    }

    private var lastfmConnectSucceeded: Bool {
        if case .success = lastfmConnect.state { return true }
        return false
    }

    /// 拿去连接用的密钥:去掉首尾空白,并把修剪后的值写回配置(修剪结果和签名用的是
    /// 同一份)。从网页拷贝 Key/Secret 极易带上换行/空格,不修剪的话换回来的是一句
    /// 晦涩的 "Invalid API key"。
    private func trimmedLastfmKeys() -> (key: String, secret: String) {
        let k = config.lastfmScrobbleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = config.lastfmScrobbleSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if k != config.lastfmScrobbleAPIKey { config.lastfmScrobbleAPIKey = k }
        if s != config.lastfmScrobbleSecret { config.lastfmScrobbleSecret = s }
        return (k, s)
    }

    /// 连接向导里第几步、到了哪一档。
    private enum LastfmWizardStepState { case pending, active, done }

    private var lastfmKeysReady: Bool {
        !config.lastfmScrobbleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !config.lastfmScrobbleSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var lastfmKeyStepState: LastfmWizardStepState {
        lastfmKeysEditing || !lastfmKeysReady ? .active : .done
    }

    private var lastfmAuthStepState: LastfmWizardStepState {
        guard lastfmWizardBuiltin || lastfmKeyStepState == .done else { return .pending }
        switch lastfmConnect.state {
        case .exchanging, .success: return .done
        default: return .active
        }
    }

    private var lastfmFinishStepState: LastfmWizardStepState {
        switch lastfmConnect.state {
        case .exchanging: return .active
        case .success: return .done
        case .idle: return lastfmConnected ? .done : .pending
        default: return .pending
        }
    }

    // 连接向导——整个 App 里唯一会见到 API Key/Secret 的地方。三步写成三张小卡:准备密钥 → 浏览器授权 → 完成,
    // 当前那一步高亮,要点的按钮就在那一步里。密钥填好了第一步收成一行「已就绪 · 更改」。
    private var lastfmWizardSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                accountIconBadge(.lastfm, size: 36, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lastfmWizardBuiltin ? L10n.t("登录 Last.fm") : L10n.t("连接 Last.fm")).font(.system(size: 16, weight: .bold))
                    Text((lastfmWizardBuiltin ? L10n.t("通过 Lyrimuse 内置 API Key 在浏览器中授权") : L10n.t("三个步骤，约需一分钟"))
                        .keepingLastfmTermsTogether)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    lastfmConnect.reset()
                    showLastfmWizard = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                // 玻璃小圆钮。
                .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
                .settingsCardBackground(cornerRadius: 12)
                .keyboardShortcut(.cancelAction)
                .iconButtonName(L10n.t("取消"))
            }
            .padding(.bottom, 4)
            if !lastfmWizardBuiltin {
                lastfmWizardStep(1, title: L10n.t("准备密钥"), state: lastfmKeyStepState) {
                    lastfmKeyStepHeaderTrailing
                } content: {
                    if lastfmKeyStepState == .active { lastfmKeyStepFields }
                }
            }
            let first = lastfmWizardBuiltin ? 1 : 2
            lastfmWizardStep(first, title: L10n.t("在浏览器中授权"), state: lastfmAuthStepState) {
                EmptyView()
            } content: {
                if lastfmAuthStepState == .active { lastfmAuthStepContent }
            }
            lastfmWizardStep(first + 1, title: L10n.t("完成，开始 Scrobble"), state: lastfmFinishStepState) {
                EmptyView()
            } content: {
                lastfmFinishStepContent
            }
            if lastfmWizardBuiltin, !lastfmConnectInFlight, !lastfmConnectSucceeded {
                Button(L10n.t("使用自己的 API Key")) {
                    lastfmConnect.reset()
                    lastfmWizardBuiltin = false
                    lastfmKeysEditing = !lastfmKeysReady
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            let editingRequested = AppActions.shared.takeLastfmWizardKeyEditing()
            lastfmKeysEditing = !lastfmKeysReady || editingRequested
            if editingRequested { lastfmWizardBuiltin = false }
        }
        // Esc / 点外面关掉 sheet 时状态机跟着复位,不然残留在 waitingForBrowserAuth,下次打开向导直接停在
        // 中间步骤,还带着一个已经作废的 token。成功自动关闭那条路里 reset 已经调用过,这里重复调用无害(幂等)。
        .onDisappear { lastfmConnect.reset() }
        .onChange(of: lastfmConnectSucceeded) { _, ok in
            guard ok else { return }
            // 连接成功 = 想要 scrobble,直接开,不让用户猜"还差一个开关"。
            features.lastfmMirrorScrobble = true
            Task { await features.save() }
            // 停一拍让"已连接"那行被看见,再收起向导。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                showLastfmWizard = false
                lastfmConnect.reset()
            }
        }
    }

    /// 向导里的一步:左边序号圆(做完了换成对勾),右边标题行 + 内容。当前那一步染强调色底和描边。
    private func lastfmWizardStep<Trailing: View, Content: View>(
        _ number: Int, title: String, state: LastfmWizardStepState,
        @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(state == .done ? Color.green : (state == .active ? Color.accentColor : Color.primary.opacity(0.12)))
                if state == .done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                } else {
                    Text("\(number)").font(.system(size: 11, weight: .bold))
                }
            }
            .foregroundStyle(state == .pending ? Color.secondary : Color.white)
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(state == .pending ? .secondary : .primary)
                    trailing()
                }
                .frame(minHeight: 22)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(shape.fill(state == .active ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.045)))
        .overlay(shape.strokeBorder(state == .active ? Color.accentColor.opacity(0.3) : .clear, lineWidth: 1))
    }

    /// 向导里接回车的按钮(每一步画面上只有一颗,就是那一步的主按钮)的动作都经这里:一直按着回车时系统连发的按键不算,
    /// 不然授权页会反复打开、一步接一步自己往下走。
    private func lastfmWizardReturnAction(_ action: @escaping () -> Void) -> () -> Void {
        {
            if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
            action()
        }
    }

    @ViewBuilder
    private var lastfmKeyStepHeaderTrailing: some View {
        if lastfmKeyStepState == .done {
            Text(L10n.t("已就绪"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.green)
            Spacer(minLength: 8)
            Button(L10n.t("更改")) { lastfmKeysEditing = true }
                .buttonStyle(.link)
                .disabled(lastfmConnectInFlight)
        } else {
            Spacer(minLength: 8)
            // 申请页在登录墙后面、不支持 URL 参数预填(实测:未登录 302 到 /login),帮用户填表做不到,
            // 能做的是把"该填什么"写在下面那条提示里。
            Button(L10n.t("前往 Last.fm 申请")) {
                ExternalOpener.open(URL(string: "https://www.last.fm/api/account/create")!)
            }
            .buttonStyle(.link)
            if lastfmKeysReady {
                Button(L10n.t("完成"), action: lastfmWizardReturnAction {
                    _ = trimmedLastfmKeys()
                    lastfmKeysEditing = false
                })
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.link)
            }
        }
    }

    /// 第一步展开时的两个输入框和怎么申请的提示。不给「查看已有应用」(Last.fm 的 /api/accounts):那份列表只显示
    /// API Key、不显示 Secret,缺 Secret 照样连不上,旧 Secret 丢了只能新建一个应用。
    @ViewBuilder
    private var lastfmKeyStepFields: some View {
        lastfmKeyField("API Key", text: $config.lastfmScrobbleAPIKey, prompt: L10n.t("粘贴 API Key"))
        lastfmKeyField("Secret", text: $config.lastfmScrobbleSecret, prompt: L10n.t("粘贴 Shared Secret"))
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("2026 年 12 月 1 日起，申请 API Key 和使用统计类功能需要订阅 Last.fm Pro，Scrobble 不受影响").keepingLastfmTermsTogether)
                Text(L10n.t("申请页只需填写「应用名称」，其余可留空。提交后页面将显示 API Key 和 Shared Secret；Secret 仅显示一次，之后无法找回，遗失时请重新创建应用").keepingLastfmTermsTogether)
            }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(L10n.t("拷贝名称")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("Lyrimuse", forType: .string)
            }
            .buttonStyle(.link)
            .font(.system(size: 11))
            .help(L10n.t("将「Lyrimuse」拷贝到剪贴板，用作申请页中的应用名称"))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func lastfmKeyField(_ label: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 8) {
            // 标题常驻在框外:框里的占位字一填上内容就没了,只剩一串圆点看不出是哪一项。
            Text(label)
                .font(.system(size: 12.5))
                .frame(width: 56, alignment: .leading)
            SecureField(label, text: text, prompt: Text(prompt))
                .labelsHidden()
                .namedForAccessibility(label)
                .settingsGlassTextField()
        }
    }

    /// 授权流程正在跑(拿令牌、等浏览器、换 session):这时不许改密钥,start() 已经把这一轮的密钥钉死了。
    private var lastfmConnectInFlight: Bool {
        switch lastfmConnect.state {
        case .requestingToken, .waitingForBrowserAuth, .exchanging: return true
        default: return false
        }
    }

    // 浏览器跳回 App 的回调(lyrimuse://)可能被浏览器或安全软件拦下,等浏览器授权那一档保留一颗手动「继续」。
    @ViewBuilder
    private var lastfmAuthStepContent: some View {
        switch lastfmConnect.state {
        case .requestingToken:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.t("正在获取授权令牌…")).font(.caption)
            }
        case .waitingForBrowserAuth:
            Text(L10n.t("已在浏览器中打开 Last.fm 授权页面。请点按「Yes, allow access」完成授权，完成后将自动返回 Lyrimuse；如浏览器未自动跳转，也可返回此处点按下方按钮"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // 三颗排不下一行时后面的整颗换行,不压折按钮里的字。
            SettingsFlowRow(spacing: 12, centersRowItems: true) {
                Button(L10n.t("我已完成授权，继续"), action: lastfmWizardReturnAction { lastfmConnect.confirmBrowserAuth() })
                    .keyboardShortcut(.defaultAction)
                    .settingsProminentGlassButton(tint: .accentColor)
                    .buttonBorderShape(.capsule)
                    .fixedSize()
                Button(L10n.t("重新打开授权页面")) { lastfmConnect.reopenBrowserAuth() }
                    .buttonStyle(.link)
                    .fixedSize()
                Button(L10n.t("取消")) { lastfmConnect.reset() }
                    .buttonStyle(.link).foregroundStyle(.secondary)
                    .fixedSize()
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.t("重试"), action: lastfmWizardReturnAction { lastfmConnect.reset() })
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.link)
        default:
            Text(L10n.t("将打开 Last.fm 授权页，点按「Yes, allow access」后自动返回此处"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // 已连着账号(从「授权已失效 · 重新连接…」进来)也直接重走授权:换到同一个账号的新 session 不清统计,
            // 见 LastfmConnectController.confirmBrowserAuth。
            Button(lastfmConnected ? L10n.t("重新授权") : L10n.t("打开授权页"), action: lastfmWizardReturnAction {
                if lastfmWizardBuiltin {
                    lastfmConnect.startBuiltin()
                } else {
                    let keys = trimmedLastfmKeys()
                    lastfmConnect.start(apiKey: keys.key, secret: keys.secret)
                }
            })
            .keyboardShortcut(.defaultAction)
            .settingsProminentGlassButton(tint: .accentColor)
            .buttonBorderShape(.capsule)
        }
    }

    @ViewBuilder
    private var lastfmFinishStepContent: some View {
        switch lastfmConnect.state {
        case .exchanging:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.t("正在确认授权，即将完成…")).font(.caption)
            }
        case .success(let username):
            HStack {
                Label(String(format: L10n.t("已连接 · %@"), username), systemImage: "checkmark.seal.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.green)
                Spacer()
                lastfmProfileLinkButton
            }
        case .idle where lastfmConnected:
            HStack {
                Label(
                    config.lastfmScrobbleUsername.isEmpty ? L10n.t("已连接 Last.fm 账号") : String(format: L10n.t("已连接 · %@"), config.lastfmScrobbleUsername),
                    systemImage: "checkmark.seal.fill"
                )
                .font(.system(size: 12.5))
                .foregroundStyle(.green)
                Spacer()
                lastfmProfileLinkButton
                Button(L10n.t("断开")) {
                    // 同一套不变量,复用主卡的方法。不弹确认:这里已经在
                    // 「重新连接」两层交互之下,误点概率低,sheet 上叠 alert 反而别扭。
                    performLastfmDisconnect()
                }
                .buttonStyle(.link)
            }
        default:
            EmptyView()
        }
    }

    // Last.fm 的公开主页地址就是 last.fm/user/<用户名>,不需要走已连接账号那一步——
    // 只填了用户名(还没走连接流程)也能跳转,用户名是这个链接唯一需要的信息。用户名
    // 本身没有格式校验(填错会跳转到一个不存在的 Last.fm 用户页,那是用户自己的输入
    // 问题,不是这个链接的责任),这里只做"清空首尾空白 + URL 转义",避免空白/特殊
    // 字符拼出一个明显打不开的地址。
    private var lastfmProfileURL: URL? {
        let trimmed = config.lastfmUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(string: "https://www.last.fm/user/\(encoded)")
    }

    /// Last.fm 去个人主页的小图标,连接向导最后一步跟在「已连接」后面(页头胶囊里那颗见 labsChipAccount,同一个地址和悬停说明)。
    private var lastfmProfileLinkButton: some View {
        accountProfileLink(lastfmProfileURL, help: L10n.t("在 Last.fm 网站查看主页"))
    }

    /// 用户名后面去个人主页的小图标(页头胶囊、Last.fm 连接向导),Last.fm、ListenBrainz 两页同一份;没有地址时不画。
    @ViewBuilder
    private func accountProfileLink(_ url: URL?, help: String) -> some View {
        if let url {
            Link(destination: url) {
                Image(systemName: "arrow.up.forward.square")
            }
            .help(help)
            .accessibilityLabel(help)
        }
    }

    // MARK: - 推送提醒

    // 推到哪(渠道列表、添加 / 编辑、测试、推送记录)在 Settings/NotificationChannelsSection.swift;具体 payload
    // 长什么样、怎么判断平台收没收下在 lyrimuse-engine/notify.go、notifyresult.go,这边 UI 完全不用关心。
    //
    // 听歌报告开关放在这里(而不是单独的"功能开关"tab),是因为开关跟着它依赖的账号
    // 模块走,不用去别处猜"这个开关归哪个账号管";还依赖 Last.fm 桥接(数据来源),缺了给
    // 一个跳转提示。实际推送的是 Top 歌手 / 专辑 / 歌曲各 N 条(「每类列出」,默认 3)+总播放次数(见 lyrimuse-engine/digest.go
    // 的 digestBody),别跟另一个不相关的功能"历史 Top10 歌手统计"搞混——那是网页上
    // 的常驻榜单,数据来源不同。
    /// 推送提醒页三张卡:推送渠道、听歌报告、推送记录。听歌报告卡上面是四档的开关小块(两列),下面一组「四档共用」的
    /// 数据来源、每类列出、推送时间。见 15 章决策 92。
    @ViewBuilder
    private var barkFields: some View {
        VStack(spacing: 14) {
            NotificationChannelsCard(config: config)

            // 数据源可选——Last.fm 的周榜接口(user.getWeekly*Chart)接受任意 from/to,不是只认官方周边界,所以每一档都能
            // 用自己的数据源。界面上合成「四档共用」里的「数据来源」(一次改四档),单独换某一档右键那一块,见 digestTile。
            SettingsCard(cornerRadius: 18) {
                SettingsCardHeader(title: L10n.t("听歌报告"))
                let time = DigestPushTime.clockText(features.digestPushMinutes)
                SettingsTileGrid(columns: 2) {
                    digestTile(icon: "sun.max", title: L10n.t("每日听歌报告"),
                               schedule: DigestPushTime.dailyCoversSameDay(features.digestPushMinutes)
                                   ? String(format: L10n.t("每天 %@ 推送当天的报告"), time)
                                   : String(format: L10n.t("每天 %@ 推送前一天的报告"), time),
                               event: NotificationRouting.dailyDigest, enabled: \.dailyDigest, source: \.dailyDigestSource)
                    digestTile(icon: "calendar", title: L10n.t("每周听歌小结"), schedule: String(format: L10n.t("一周结束后的 %@ 推送上一周的小结"), time),
                               event: NotificationRouting.weeklyDigest, enabled: \.weeklyDigest, source: \.weeklyDigestSource)
                    digestTile(icon: "calendar.badge.clock", title: L10n.t("每月听歌小结"), schedule: String(format: L10n.t("每月 1 日 %@ 推送上个月的小结"), time),
                               event: NotificationRouting.monthlyDigest, enabled: \.monthlyDigest, source: \.monthlyDigestSource)
                    digestTile(icon: "trophy", title: L10n.t("年度听歌小结"), schedule: String(format: L10n.t("每年 1 月 1 日 %@ 推送上一年的小结"), time),
                               event: NotificationRouting.yearlyDigest, enabled: \.yearlyDigest, source: \.yearlyDigestSource)
                }
                // 「数据来源」的分段宽,单独占一行;另两项并排。
                VStack(spacing: 6) {
                    SettingsTileGrid(title: L10n.t("所有报告共用"), columns: 1) {
                        SettingsControlCell(icon: "cylinder.split.1x2", title: L10n.t("数据来源")) {
                            // 两个账号都能读统计时才给选;只连了一个就直接写那个名字,不摆一个点了也换不过去的分段。
                            if digestSourcesChoosable {
                                SettingsGlassTabPicker(
                                    selection: sharedDigestSourceBinding,
                                    options: ["lastfm", "listenbrainz"],
                                    label: { Self.digestSourceName($0) },
                                    compact: true,
                                    isDisabled: { $0 == "lastfm" && lastfmReadsBlocked },
                                    disabledHelp: { _ in lastfmReadsBlockedHelp }
                                )
                            } else {
                                Text(sharedDigestSource.isEmpty ? L10n.t("未连接 Last.fm 或 ListenBrainz") : Self.digestSourceName(sharedDigestSource))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    SettingsTileGrid(columns: 2) {
                        // 引擎 digest.go 的 digestTopN。
                        SettingsControlCell(icon: "list.number", title: L10n.t("每类列出"), help: L10n.t("歌手、专辑、歌曲各列前几名")) {
                            DigestTopNStepper(value: Binding(
                                get: { features.digestTopN },
                                set: { value in
                                    let next = DigestTopN.resolved(value)
                                    guard next != features.digestTopN else { return }
                                    features.digestTopN = next
                                    Task { await features.save() }
                                }
                            ))
                        }
                        .disabled(allDigestsUnavailable)
                        DigestPushTimeCell()
                            .disabled(allDigestsUnavailable)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 10)
            }
            .environment(\.settingsOutlinedTiles, true)

            NotificationLogCard(config: config)
        }
        .background { LastfmGlassGlow() }
    }

    // MARK: - Discord

    /// 页头说明下面那一小块:连上时是 Discord 头像、名字、用户名和「已连接」,没连上时写卡在哪一步。
    /// 页头的账号胶囊,总开关「在 Discord 上显示」也在这里面:开着时左边写连接状态,关着时写开关的名字。
    private var discordAccountChip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if !appSettings.discordPresenceEnabled {
                    Text(L10n.t("在 Discord 上显示"))
                        .padding(.leading, 7)
                } else if case .connected(let user?) = discord.status {
                    DiscordAvatarImage(size: 20)
                    Text(user.displayName)
                    Text("@" + user.username)
                        .foregroundStyle(.secondary)
                    Text(verbatim: "·")
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("已连接"))
                        .foregroundStyle(.green)
                } else {
                    Circle()
                        .fill(discordChipTint)
                        .frame(width: 6, height: 6)
                        .padding(.leading, 7)
                    Text(discordStatusText(discord.status))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            SettingsChipToggle(
                title: L10n.t("在 Discord 上显示"),
                help: L10n.t("开启后，Discord 资料卡和好友列表中将显示正在收听的歌曲。如好友无法看到，请在 Discord 的「用户设置 › 活动隐私」中开启活动状态分享"),
                isOn: $appSettings.discordPresenceEnabled
            )
        }
        .padding(.vertical, 4)
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .settingsCardBackground(cornerRadius: 15)
    }

    private var discordChipTint: Color {
        switch discord.status {
        case .refused: return .red
        case .waiting(.connecting): return .orange
        default: return .secondary
        }
    }

    /// 没装、没打开 Discord,或者开着却一直连不上时,预览上面多一张卡:说清楚要什么,带一颗按钮直接去做。
    private var discordNeedsSetup: Bool {
        switch discord.status {
        case .waiting(.notInstalled), .waiting(.notRunning): return true
        case .waiting(.connecting): return discord.connectingStalled
        default: return false
        }
    }

    @ViewBuilder private var discordSetupRow: some View {
        switch discord.status {
        case .waiting(.notInstalled):
            SettingsRow(icon: "arrow.down.circle", title: L10n.t("需要 Discord 桌面版"),
                        subtitle: L10n.t("安装并登录后将自动连接；网页版和手机版不支持连接")) {
                Button(L10n.t("下载 Discord…")) {
                    if let url = DiscordPresence.downloadURL { ExternalOpener.open(url) }
                }
            }
        case .waiting(.notRunning):
            SettingsRow(icon: "arrow.up.forward.app", title: L10n.t("请打开 Discord"),
                        subtitle: L10n.t("打开并登录后将自动连接")) {
                Button(L10n.t("打开 Discord")) { discord.openDiscord() }
            }
        case .waiting(.connecting) where discord.connectingStalled:
            SettingsRow(icon: "exclamationmark.circle", title: L10n.t("Discord 尚未就绪"),
                        subtitle: L10n.t("请确认已登录 Discord；如仍无法连接，请退出 Discord 后重新打开")) {
                Button(L10n.t("重新连接")) { discord.reconnectNow() }
            }
        default:
            EmptyView()
        }
    }

    /// Discord 页的三段:页头账号胶囊里是总开关,预览下面一排胶囊 tab 切这几组。
    private enum DiscordSection: String, CaseIterable, Identifiable {
        case display, buttons, privacy
        var id: Self { self }
        var title: String {
            switch self {
            case .display: return L10n.t("显示内容")
            case .buttons: return L10n.t("按钮")
            case .privacy: return L10n.t("隐私")
            }
        }
    }

    /// 歌曲信息每一行下拉里的写法。
    private static func lineLabel(_ content: DiscordPresence.LineContent) -> String {
        switch content {
        case .title: return L10n.t("歌名")
        case .artist: return L10n.t("歌手")
        case .titleArtist: return L10n.t("歌名 - 歌手")
        case .artistTitle: return L10n.t("歌手 - 歌名")
        case .album: return L10n.t("专辑")
        case .lyric: return L10n.t("当前歌词")
        case .none: return L10n.t("不显示")
        }
    }

    private func discordLineRow(_ title: String, icon: String, help: String? = nil,
                                selection: Binding<DiscordPresence.LineContent>) -> some View {
        SettingsRow(icon: icon, title: title, help: help) {
            SettingsGlassMenuPicker(
                selection: selection,
                options: DiscordPresence.LineContent.allCases,
                label: Self.lineLabel,
                compact: true
            )
        }
    }

    @AppStorage(SettingsSearchCatalog.discordSectionKey) private var discordSectionRaw = SettingsSearchCatalog.discordSectionDefault
    private var discordSection: DiscordSection { DiscordSection(rawValue: discordSectionRaw) ?? .display }

    /// 没连上时要做的那一步排在最前面,预览很高,放它后面矮窗口里要滚才看得到。预览跟着页面一起滚,不钉住:钉住的预览很高,下面的设置项一滚就钻到它底下被挡住(见 12 章决策 65)。
    /// 总开关关着时 tab 和卡一起变灰。
    private var discordFields: some View {
        VStack(spacing: 14) {
            if appSettings.discordPresenceEnabled, discordNeedsSetup {
                SettingsCard(cornerRadius: 18) { discordSetupRow }
            }
            DiscordPresencePreview()
                .padding(.bottom, 6)
            VStack(spacing: 14) {
                SettingsGlassTabPicker(
                    selection: Binding(get: { discordSection }, set: { discordSectionRaw = $0.rawValue }),
                    options: DiscordSection.allCases,
                    label: \.title
                )
                switch discordSection {
                case .display: discordDisplayCard
                case .buttons: discordButtonsCard
                case .privacy: discordPrivacyCard
                }
            }
            .disabled(!appSettings.discordPresenceEnabled)
            .background { LastfmGlassGlow() }
        }
    }

    /// 「显示内容」:按改的是资料卡哪一块分三张卡 —— 歌曲信息(三行各写什么,一行一个下拉,互不牵连)、状态文字(「正在收听」
    /// 后面和用户名下方)、封面与进度。有一行写当前歌词时,第一张卡下面一句说明歌词那一行怎么跟、间奏时写什么。「隐私」里
    /// 选了「不显示是哪首歌」时,前两张整张变灰,上面一句说明为什么。见 12 章决策 68。
    private var discordDisplayCard: some View {
        let layout = discord.presenceLayout()
        let hidesSong = appSettings.discordHideSongInfo
        return VStack(spacing: 14) {
            if hidesSong {
                Text(L10n.t("已开启「隐藏歌曲信息」，与歌曲相关的选项暂不生效"))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            SettingsCard(cornerRadius: 18) {
                SettingsCardHeader(title: L10n.t("歌曲信息"))
                discordLineRow(L10n.t("第一行"), icon: "1.circle", selection: $appSettings.discordLine1)
                CardDivider()
                discordLineRow(L10n.t("第二行"), icon: "2.circle", selection: $appSettings.discordLine2)
                CardDivider()
                discordLineRow(L10n.t("第三行"), icon: "3.circle", help: L10n.t("指针悬停在封面上时也显示此行"),
                               selection: $appSettings.discordLine3)
                CardDivider()
                SettingsRow(icon: "character.textbox", title: L10n.t("为歌手和专辑添加前缀"),
                            help: L10n.t("在歌手前添加「演唱：」，在专辑前添加「专辑：」。歌名和歌手位于同一行时不添加")) {
                    SettingsSwitch(isOn: $appSettings.discordLabelArtistAlbum)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            .disabled(hidesSong)
            if layout.followsLyrics {
                Text(L10n.t("歌词行至少间隔 4 秒切换一句；无歌词时显示专辑"))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            // 两个选择器都显示实际生效的那一档(`effectiveListeningName` / `effectiveStatusLine`),存着的值不动。
            // 用户名下方:写不出来的那档变灰(`statusLines(for:layout:)`,档数不变,免得整排缩放)。
            SettingsCard(cornerRadius: 18) {
                SettingsCardHeader(title: L10n.t("状态文字"))
                SettingsRow(icon: "music.note", title: L10n.t("「正在收听」后面显示"),
                            help: L10n.t("资料卡「正在收听 ××」中的 ××。iOS 版和网页版 Discord 不支持此项，仍显示播放器名\n选择歌名或歌手时，用户名下方无法再选择「播放器」")) {
                    SettingsGlassTabPicker(
                        selection: Binding(
                            get: { DiscordPresence.effectiveListeningName(appSettings.discordListeningName, layout: layout) },
                            set: { appSettings.discordListeningName = $0 }
                        ),
                        options: DiscordPresence.ListeningName.allCases,
                        label: { name in
                            switch name {
                            case .player: return L10n.t("播放器")
                            case .title: return L10n.t("歌名")
                            case .artist: return L10n.t("歌手")
                            }
                        },
                        compact: true
                    )
                }
                CardDivider()
                SettingsRow(icon: "text.alignleft", title: L10n.t("用户名下方显示"),
                            help: L10n.t("Discord 仅支持将第一行、第二行或「正在收听」后的内容显示在用户名下方。歌名和歌手均不在这些位置时，对应选项不可用")) {
                    SettingsGlassTabPicker(
                        selection: Binding(
                            get: {
                                DiscordPresence.effectiveStatusLine(appSettings.discordStatusDisplay,
                                                                    listeningName: appSettings.discordListeningName,
                                                                    layout: layout)
                            },
                            set: { appSettings.discordStatusDisplay = $0 }
                        ),
                        options: DiscordPresence.StatusLine.allCases,
                        label: { line in
                            switch line {
                            case .title: return L10n.t("歌名")
                            case .artist: return L10n.t("歌手")
                            case .player: return L10n.t("播放器")
                            }
                        },
                        compact: true,
                        isDisabled: {
                            !DiscordPresence.statusLines(for: appSettings.discordListeningName, layout: layout).contains($0)
                        }
                    )
                }
            }
            .disabled(hidesSong)
            SettingsCard(cornerRadius: 18) {
                SettingsCardHeader(title: L10n.t("封面与进度"))
                SettingsRow(icon: "app.badge", title: L10n.t("封面角标")) {
                    SettingsGlassMenuPicker(
                        selection: $appSettings.discordBadge,
                        options: [DiscordPresence.Badge.lyrimuse, .player, .none],
                        label: { badge in
                            switch badge {
                            case .lyrimuse: return L10n.t("Lyrimuse")
                            case .player: return L10n.t("播放器")
                            case .none: return L10n.t("不显示")
                            }
                        },
                        compact: true
                    )
                }
                CardDivider()
                SettingsRow(icon: "slider.horizontal.below.rectangle", title: L10n.t("显示进度条"),
                            help: L10n.t("关闭后不显示进度条，Discord 将改为显示已播放时长，该计时无法关闭")) {
                    SettingsSwitch(isOn: $appSettings.discordShowProgress)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                CardDivider()
                SettingsRow(icon: "pause.circle", title: L10n.t("暂停后")) {
                    SettingsGlassMenuPicker(
                        selection: $appSettings.discordKeepWhenPaused,
                        options: [true, false],
                        label: { keep in
                            keep ? L10n.t("继续显示") : String(format: L10n.t("%d 秒后清除"), Int(DiscordPresence.pauseGrace))
                        },
                        compact: true
                    )
                }
            }
        }
    }

    /// 「按钮」:资料卡底下最多两个按钮(`DiscordPresence.maxButtons`),依次取自定义、「在 XX 上收听」、「获取 Lyrimuse」
    /// (`DiscordPresence.buttons`)。三个开关都能开,「获取 Lyrimuse」在另外两个都开着时让位、不显示(同 Music Presence 的
    /// 「Get this status」),那一行写着这一句。见 12 章决策 65。
    private var discordButtonsCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(icon: "hand.tap", title: L10n.t("自定义按钮")) {
                SettingsSwitch(isOn: $appSettings.discordCustomButtonEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if appSettings.discordCustomButtonEnabled {
                SettingsRawRow(insetToText: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        // 标签常驻在输入框前面:卡片不在 Form 里,TextField 自己的 label 不显示,填上内容后只剩框里的字、看不出是哪一栏。
                        // 标签列取两行里最宽的那个,两个输入框左边对齐(各语言标签长短不一)。
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                            GridRow {
                                Text(L10n.t("按钮文字")).fixedSize()
                                TextField(L10n.t("按钮文字"), text: $appSettings.discordCustomButtonLabel,
                                          prompt: Text(L10n.t("最多 32 个字")))
                                    .labelsHidden()
                                    .namedForAccessibility(L10n.t("按钮文字"))
                                    .settingsGlassTextField()
                            }
                            GridRow {
                                Text(L10n.t("链接")).fixedSize()
                                TextField(L10n.t("链接"), text: $appSettings.discordCustomButtonURL,
                                          prompt: Text(verbatim: "https://"))
                                    .labelsHidden()
                                    .namedForAccessibility(L10n.t("链接"))
                                    .settingsGlassTextField()
                            }
                        }
                        if !appSettings.discordCustomButtonURL.isEmpty,
                           !DiscordPresence.isUsableButtonURL(appSettings.discordCustomButtonURL) {
                            Text(L10n.t("链接需以 http:// 或 https:// 开头"))
                                .font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }
            }
            CardDivider()
            // 这个按钮会说出是哪首歌,选了「不显示是哪首歌」时不发(`DiscordPresence.activity`),这里跟着变灰。
            SettingsRow(icon: "play.circle", title: L10n.t("「在播放器上收听」"),
                        subtitle: appSettings.discordHideSongInfo ? L10n.t("已开启「隐藏歌曲信息」") : nil,
                        help: L10n.t("打开这首歌曲在当前播放器网站上的页面，与点按歌名效果相同。无对应页面时不显示")) {
                SettingsSwitch(isOn: $appSettings.discordButtonListen)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .disabled(appSettings.discordHideSongInfo)
            CardDivider()
            SettingsRow(icon: "arrow.down.app", title: L10n.t("「获取 Lyrimuse」"),
                        subtitle: L10n.t("另外两项均开启时不显示")) {
                SettingsSwitch(isOn: $appSettings.discordButtonGetLyrimuse)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    /// 「隐私」:不显示是哪首歌(影响最大,排第一),暂时隐藏,显示哪些播放器。卡片上显示哪些内容在「显示内容」。
    private var discordPrivacyCard: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsRow(icon: "theatermasks", title: L10n.t("隐藏歌曲信息"),
                        help: L10n.t("仅显示所用播放器和播放进度，不发送歌名、歌手、专辑、歌词、链接和「在播放器上收听」按钮")) {
                SettingsSwitch(isOn: $appSettings.discordHideSongInfo)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            CardDivider()
            discordHideRow
            CardDivider()
            discordPlayersRow
        }
    }

    /// 「暂时隐藏」:「隐藏…」菜单里直接选时长;隐藏着时写几点恢复,换成「恢复显示」。
    private var discordHideRow: some View {
        SettingsRow(
            icon: "eye.slash",
            title: L10n.t("暂时隐藏"),
            subtitle: discord.hiddenUntil.map {
                String(format: L10n.t("已隐藏，%@ 恢复"), DiscordPresenceController.restoreTimeText($0))
            }
        ) {
            if discord.hiddenUntil != nil {
                Button(L10n.t("恢复显示")) { discord.unhide() }
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            } else {
                SettingsGlassPopoverMenu(
                    title: L10n.t("隐藏…"),
                    items: DiscordPresence.hideDurations,
                    itemLabel: { DiscordPresenceController.hideDurationText(minutes: $0) },
                    height: 28
                ) { discord.hide(minutes: $0) }
            }
        }
    }

    /// 「显示哪些播放器」:行和浮层跟 Last.fm 页「Scrobble 的播放器」是同一个组件。
    private var discordPlayersRow: some View {
        PlayerBundleChipsRow(
            icon: "music.note.list",
            title: L10n.t("显示哪些播放器"),
            note: L10n.t("仅勾选的播放器会显示在 Discord 上；网页播放器按所在浏览器计算"),
            allOffSummary: L10n.t("全部不显示"),
            glassButton: true,
            choices: playerBundleChoices,
            excluded: appSettings.discordExcludedBundles
        ) { bundleID, on in
            if on {
                appSettings.discordExcludedBundles.remove(bundleID)
            } else {
                appSettings.discordExcludedBundles.insert(bundleID)
            }
        }
    }

    // MARK: - 底部状态栏

    // 文本字段已经自动保存(见 body 的 .onReceive),这里只保留状态展示:正在自动保存 / 刚保存完,别的时候整条不画
    // (Core `AutosaveBar`,12 章决策 222);保存失败由窗口底部的 `EngineApplyStatusBar` 报,那边有「重试」。外层 VStack 一直在:计时和动画挂在它上面,里面空着时高度是 0。
    private var autosaveStatusBar: some View {
        let bar = AutosaveBar.resolve(isSaving: isSaving || savePreview.state == .saving, justSaved: lastSavedAt != nil)
        return VStack(spacing: 0) {
            if let bar {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 8) {
                        switch bar {
                        case .saving:
                            ProgressView().controlSize(.small)
                            Text(L10n.t("正在自动保存…"))
                                .foregroundStyle(.secondary)
                        case .saved:
                            if let lastSavedAt {
                                Text(String(format: L10n.t("上次保存：%@"), lastSavedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale))))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .font(.caption)
                    // 两种状态同高(小号转圈是最高的那个),从「正在保存」换到「上次保存」时下沿不跳。
                    .frame(minHeight: 16)
                    .padding()
                }
                .background(.bar)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: bar)
        .task(id: lastSavedAt) {
            guard lastSavedAt != nil else { return }
            try? await Task.sleep(for: AutosaveBar.savedHold)
            if !Task.isCancelled { lastSavedAt = nil }
        }
        .onChange(of: savePreview.revision) { _, _ in
            if savePreview.state == .saved { lastSavedAt = Date() }
        }
    }

    private func performAutoSave() async {
        // 不能只看 isDirty:没存成时 lastError 一变又会走到这里,同一份内容反复存、反复报(14 章决策 394)。
        guard config.autoSaveHasFreshChanges, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        if await config.save() {
            lastSavedAt = Date()
        }
    }
}

/// 页头最下面那一块:胶囊那一排居中(待补交和旁边的按钮,ListenBrainz 再加收听历史胶囊),说明小字一句一行。`pending` 为真时
/// 那一排一直在同一个位置(外层条件也为真),浮层开着时待补交胶囊不重建、浮层不被关掉(12 章决策 167)。
private struct AccountHeaderControlsBlock<Items: View>: View {
    let pending: Bool
    let notes: [String]
    let items: Items

    init(pending: Bool, notes: [String], @ViewBuilder items: () -> Items) {
        self.pending = pending
        self.notes = notes
        self.items = items()
    }

    var body: some View {
        if pending || !notes.isEmpty {
            VStack(spacing: 6) {
                if pending {
                    items
                }
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)
        }
    }
}

/// ListenBrainz 页头最下面那一块:待补交胶囊在前、收听历史胶囊在后同一排,放不下时收听历史折到下一行(`AccountHeaderWrapRow`),
/// 待补交胶囊不挪位置。自己观察收听历史,整页不跟着它刷新。同步好了没有收听历史胶囊(12 章决策 176)。
private struct ListenBrainzHeaderControls<Pending: View>: View {
    @ObservedObject var history: ListenBrainzHistorySync
    let pending: Bool
    let notes: [String]
    let pendingItems: Pending

    init(history: ListenBrainzHistorySync, pending: Bool, notes: [String], @ViewBuilder pendingItems: () -> Pending) {
        self.history = history
        self.pending = pending
        self.notes = notes
        self.pendingItems = pendingItems()
    }

    var body: some View {
        let status = history.headerStatus
        AccountHeaderControlsBlock(pending: pending || status != nil, notes: notes) {
            AccountHeaderWrapRow(spacing: 8, lineSpacing: 6) {
                if pending {
                    pendingItems
                }
                if let status {
                    ListenBrainzHistoryHeaderPill(status: status) { history.ensureSynced(force: true) }
                }
            }
        }
    }
}

/// 页头的收听历史胶囊:转圈和状态(被限速时是沙漏、失败时是叹号),失败时旁边「重试」。字本身没说是收听历史的那几种前面加「收听历史 · 」。
private struct ListenBrainzHistoryHeaderPill: View {
    let status: ListenBrainzHistory.HeaderStatus
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                switch status {
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                case .rateLimited:
                    Image(systemName: "hourglass")
                        .foregroundStyle(.orange)
                default:
                    ProgressView().controlSize(.mini)
                }
                Text(Self.text(status))
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12))
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .settingsCardBackground(cornerRadius: 15)
            .help(status == .exporting ? "" : L10n.t("收听历史"))
            .hoverNote(status == .exporting ? L10n.t("完成后 ListenBrainz 会发一封导出邮件，无需处理") : nil)
            if status == .failed {
                Button(L10n.t("重试"), action: retry)
                    .accountHeaderPendingStyle()
            }
        }
    }

    static func text(_ status: ListenBrainzHistory.HeaderStatus) -> String {
        switch status {
        case .exporting:
            return L10n.t("正在导出收听历史")
        case let .paging(page, total, fellBack):
            let progress = total.map { String(format: L10n.t("首次同步历史中（%1$@/%2$@ 页）"), "\(page)", "\(max($0, page))") }
                ?? L10n.t("正在同步历史")
            return fellBack ? L10n.t("导出失败，改为逐页读取") + " · " + progress : progress
        case .starting:
            return L10n.t("收听历史") + " · " + L10n.t("正在同步…")
        case .rebuilding:
            return L10n.t("正在补入 ListenBrainz 上新增的收听")
        case .rateLimited:
            return L10n.t("收听历史") + " · " + L10n.t("请求过多，稍后将自动重试")
        case .failed:
            return L10n.t("收听历史") + " · " + L10n.t("同步失败")
        }
    }
}

/// 页头第一排(胶囊、账号动作、提交开关)和 ListenBrainz 待补交、收听历史那一排:按顺序往一行里排,排不下的从那一项起折到下一行,
/// 每行居中、行内各项竖直居中。
/// 用 Layout 而不是 `ViewThatFits`:换排法时子视图不重建,开关的动画和悬停状态不因窗口变宽变窄重来(12 章决策 170)。
private struct AccountHeaderWrapRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    /// 按理想宽度分行;一行只剩一项还放不下时按可用宽度再量这一项(账号动作两颗按钮竖着排),不撑出页面。
    private func arrange(_ subviews: Subviews, width: CGFloat?) -> (rows: [Range<Int>], sizes: [CGSize]) {
        var sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = lines(sizes, width: width)
        if let width, width > 0 {
            for row in rows where row.count == 1 && sizes[row.lowerBound].width > width {
                sizes[row.lowerBound] = subviews[row.lowerBound].sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
        }
        return (rows, sizes)
    }

    private func lineWidth(_ sizes: ArraySlice<CGSize>) -> CGFloat {
        sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0))
    }

    /// 各行的下标范围。没给宽度时排一行;提议宽度 0 是父布局在问最窄能到多少,每项各占一行。
    private func lines(_ sizes: [CGSize], width: CGFloat?) -> [Range<Int>] {
        guard !sizes.isEmpty else { return [] }
        guard let width else { return [0..<sizes.count] }
        var result: [Range<Int>] = []
        var start = 0
        for index in 1..<sizes.count where lineWidth(sizes[start...index]) > width {
            result.append(start..<index)
            start = index
        }
        result.append(start..<sizes.count)
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (rows, sizes) = arrange(subviews, width: proposal.width)
        guard !rows.isEmpty else { return .zero }
        let width = rows.map { lineWidth(sizes[$0]) }.max() ?? 0
        let height = rows.map { sizes[$0].map(\.height).max() ?? 0 }.reduce(0, +) + lineSpacing * CGFloat(rows.count - 1)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (rows, sizes) = arrange(subviews, width: proposal.width ?? bounds.width)
        var y = bounds.minY
        for row in rows {
            let rowHeight = sizes[row].map(\.height).max() ?? 0
            var x = bounds.midX - lineWidth(sizes[row]) / 2
            for index in row {
                subviews[index].place(at: CGPoint(x: x, y: y + rowHeight / 2), anchor: .leading, proposal: ProposedViewSize(sizes[index]))
                x += sizes[index].width + spacing
            }
            y += rowHeight + lineSpacing
        }
    }
}

/// 两页待补交胶囊的浮层外壳:标题,下面一行 `summary`(次数和日期范围;补交中、没有待补的时候不给),再下面是清单。
private struct PendingListenPopover<Content: View>: View {
    let summary: String?
    let content: Content

    init(summary: String?, @ViewBuilder content: () -> Content) {
        self.summary = summary
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("待补交的收听"))
                    .font(.system(size: 13, weight: .semibold))
                if let summary {
                    Text(summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        // 浮层继承它挂着的那颗胶囊的环境,胶囊写了只排一行(`accountHeaderPendingStyle`),这里放开,不然长句被截。
        .lineLimit(nil)
        .padding(14)
        .frame(width: 380, alignment: .leading)
    }
}

/// Last.fm 页头待补交胶囊的浮层:列出待补的收听(`LastfmPendingList`,每行能删),同 ListenBrainz 那份
/// (`ListenBrainzBackfillListView`)。删到一条不剩停在空状态。
private struct LastfmBackfillListView: View {
    @ObservedObject var service: ScrobbleBackfillService
    let summary: String?

    var body: some View {
        PendingListenPopover(summary: summary) {
            if service.pending?.items.isEmpty ?? true {
                Text(L10n.t("无待补交的收听")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                LastfmPendingList(service: service, maxHeight: 320)
            }
        }
    }
}

/// Last.fm 待补交清单:每行封面、歌名、歌手 · 专辑、时刻、删除(PendingListenRow),高度封顶、自己滚,底下一句两周的限制。
/// 没连账号时欢迎卡里那份和连着时页头浮层里那份共用。
private struct LastfmPendingList: View {
    @ObservedObject var service: ScrobbleBackfillService
    let maxHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // hover 状态是每一行自己的 @State(见 PendingListenRow),别提到外面共享:滚轮把行滑过光标时每一行都会
            // 写一次,牵连整页重算。
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(service.pending?.items ?? [], id: \.uts) { item in
                        PendingListenRow(item: item, busy: service.busy) {
                            service.deleteListen(uts: item.uts)
                        }
                    }
                }
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            // Last.fm 只接受约两周内的时间戳,更老的会被服务端静默 ignore
            // (backfill.go 的 backfillMaxAge = 13 天,留了一天余量)。
            Text(L10n.t("Last.fm 仅接受两周内的收听记录"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        }
    }
}

/// ListenBrainz 页头待补交胶囊的浮层:列出待补的收听(从新到旧),每行能删。删只从 ListenBrainz 的待补里拿掉,
/// Last.fm 那边的待补不动(PendingListenDeleteButton)。`summary` 是次数和日期范围,标题下面一行。
private struct ListenBrainzBackfillListView: View {
    @ObservedObject var service: ListenBrainzBackfillService
    let summary: String?

    var body: some View {
        PendingListenPopover(summary: summary) {
            ListenBrainzPendingList(service: service, maxHeight: 320)
        }
    }
}

/// ListenBrainz 待补交清单(`service.listedItems`,从新到旧):每行封面、歌名、歌手 · 专辑、时刻、删除(ListenBrainzBackfillListRow),
/// 高度封顶、自己滚。页头浮层里那份和没连账号时「账号信息」卡里那份共用,同 LastfmPendingList。
private struct ListenBrainzPendingList: View {
    @ObservedObject var service: ListenBrainzBackfillService
    let maxHeight: CGFloat

    var body: some View {
        if let items = service.listedItems {
            if items.isEmpty {
                Text(L10n.t("无待补交的收听")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items, id: \.uts) { item in
                            ListenBrainzBackfillListRow(item: item, busy: service.busy) {
                                service.deleteListen(uts: item.uts)
                            }
                        }
                    }
                }
                .frame(maxHeight: maxHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else if service.listFailed {
            ListenListRetryRow { service.loadList() }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }
}

/// 待补清单的一行:封面(`PendingListenCovers`)、歌名、歌手 · 专辑、收听时刻、删除。悬停状态是这一行自己的(同 PendingListenRow)。
/// 第二行写专辑不写播放器:专辑会随收听交给 ListenBrainz(`release_name`),补交前在这里看得出专辑名对不对,同 Last.fm 那份。
private struct ListenBrainzBackfillListRow: View {
    let item: ListenBrainzBackfillService.Outcome.Item
    let busy: Bool
    let onDelete: () -> Void
    @State private var isHovered = false
    @ObservedObject private var covers = PendingListenCovers.shared

    var body: some View {
        HStack(spacing: 10) {
            CachedImage(url: covers.url(artist: item.artist, title: item.title, album: item.album)) {
                ZStack {
                    Color.primary.opacity(0.08)
                    Image(systemName: "music.note")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: LastfmStatsSection.recentCoverSize, height: LastfmStatsSection.recentCoverSize)
            .clipShape(RoundedRectangle(cornerRadius: LastfmStatsSection.recentCoverRadius, style: .continuous))
            .task(id: PendingListenCovers.key(artist: item.artist, title: item.title)) {
                await covers.request(artist: item.artist, title: item.title, album: item.album)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Text([item.artist, item.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(AccountLinkingTab.listenTimeText(item.uts))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            PendingListenDeleteButton(rowHovered: isHovered, busy: busy, help: L10n.t("不再补交到 ListenBrainz"), action: onDelete)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onHover { inside in isHovered = inside }
        .pendingListenDeleteMenu(busy: busy, action: onDelete)
    }
}

/// 待补交清单(Last.fm 欢迎卡和页头浮层里的、ListenBrainz 页头浮层里的)每行末尾的删除:悬停这一行才出现。
/// 删只从这一页那个服务的待补里拿掉(引擎 dismiss-listen),另一边的待补和本机记录都在,12 章决策 167。
private struct PendingListenDeleteButton: View {
    let rowHovered: Bool
    let busy: Bool
    let help: String
    let action: () -> Void
    @ObservedObject private var reveal = PendingListenDeleteReveal.shared

    var body: some View {
        let shown = rowHovered || reveal.on
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .font(.caption)
        // 槽位常驻、只改 opacity:按钮跟着 hover 出现/消失的话,整行会跟着变宽
        // 变窄,鼠标扫过清单时每一行都在抖。
        .opacity(shown ? 1 : 0)
        // 藏起来的时候必须同时不接受点击 —— 否则清单右侧会有一条看不见却挡手
        // 的区域。
        .allowsHitTesting(shown && !busy)
        .iconButtonName(help)
    }
}

private extension View {
    /// 页头待补交那一组(胶囊、「补交」「仍然补交」)的按钮样子:玻璃胶囊,字不折不截。
    func accountHeaderPendingStyle() -> some View {
        lineLimit(1)
            .fixedSize()
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
    }

    /// 待补交清单一行的右键菜单:「删除」,跟行末的删除按钮同一个动作。
    func pendingListenDeleteMenu(busy: Bool, action: @escaping () -> Void) -> some View {
        actionContextMenu {
            Button(L10n.t("删除"), systemImage: "trash", role: .destructive, action: action)
                .disabled(busy)
        }
    }
}

/// `debug/pending-listen?reveal=1`:待补交清单每行的删除按钮不用悬停也显示(截图用),只在内存里。
@MainActor
final class PendingListenDeleteReveal: ObservableObject {
    static let shared = PendingListenDeleteReveal()
    @Published var on = false
    private init() {}
}

// 「待补提交」清单里的一行(LastfmPendingList),独立成
// struct 才能让 hover 状态变成这一行自己的本地 @State,不挂在整个 AccountLinkingTab
// 上的共享值:共享值会让鼠标划过时每一行的 .onHover 进出都触发 AccountLinkingTab.body
// 整体重算(连带整张 Last.fm 卡片、统计图表这些跟这份清单毫不相关的内容),列表越长
// 滚动越卡;下沉成组件自己的状态之后,hover 变化只会让这一行重新
// 求值,滚动跟其它 45 行/整个 tab 都没关系。
private struct PendingListenRow: View {
    let item: ScrobbleBackfillService.Item
    let busy: Bool
    let onDelete: () -> Void
    @State private var isHovered = false
    @ObservedObject private var covers = PendingListenCovers.shared

    var body: some View {
        HStack(spacing: 10) {
            // 待补条目本身不带图:本机缓存、Last.fm 统计查到过的、按需查 Apple Music 目录(PendingListenCovers)。
            // 查不到画中性灰的音符占位,不用按歌手着色的色块。
            CachedImage(url: covers.url(artist: item.artist, title: item.title, album: item.album)) {
                ZStack {
                    Color.primary.opacity(0.08)
                    Image(systemName: "music.note")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: LastfmStatsSection.recentCoverSize, height: LastfmStatsSection.recentCoverSize)
            .clipShape(RoundedRectangle(cornerRadius: LastfmStatsSection.recentCoverRadius, style: .continuous))
            .task(id: PendingListenCovers.key(artist: item.artist, title: item.title)) {
                await covers.request(artist: item.artist, title: item.title, album: item.album)
            }
            // 两行:歌名;歌手 · 专辑。专辑是**会被真提交给 Last.fm 的字段**(listenLogLine.AL 进 scrobble
            // 请求),这份清单的作用就是"连上之后会补交什么",提交前发现专辑名不对,这里是唯一的机会。
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Text([item.artist, item.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(AccountLinkingTab.listenTimeText(item.uts))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            PendingListenDeleteButton(rowHovered: isHovered, busy: busy, help: L10n.t("不再补交到 Last.fm"), action: onDelete)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onHover { inside in isHovered = inside }
        .pendingListenDeleteMenu(busy: busy, action: onDelete)
    }
}

extension AccountDestination {
    /// 页头说明下面那一句,「实验室」总览页每行的说明也用它。
    var intro: String {
        switch self {
        case .listenBrainz:
            // 只说这张卡是干什么的,跟 Last.fm 那句同一个句式。"建立完整听歌历史""也是网页展示/听歌报告的可选
            // 数据来源"那些是后果和别处的用法,不是这张卡要回答的问题,别堆在标题下面。
            return L10n.t("将播放记录同步到 ListenBrainz")
        case .stateRelay:
            return L10n.t("将当前播放状态推送到网页小组件和状态徽章")
        case .lastfm:
            // "读取"方向(同步到 ListenBrainz)没有独立开关:这个判定要求"Last.fm 桥接
            // 凭据 + ListenBrainz 都配好"(toggleGuarded 的 sameCardHint/crossCard 两层
            // 校验)才生效,单独留一个开关没有实际区分度。跟"网页推送"那两个字段"填好
            // 就是唯一的开关"是同一个思路(见 stateRelayFields 的 footer 注释)。
            return L10n.t("将播放记录同步到 Last.fm")
        case .bark:
            return L10n.t("将听歌报告推送到手机、群聊或自建服务")
        case .discord:
            return L10n.t("向 Discord 好友展示正在收听的歌曲")
        }
    }
}

/// Last.fm 页头胶囊下面那行小字:用的哪把 key 和它的 Pro 状态,「内置 API Key · 未开通 Pro  赞助」/「内置 API Key · [Pro]」/
/// 「个人 API Key · 未开通 Pro」/「个人 API Key · [Pro]」。个人 key 查的是已连接账号自己,没有「赞助」。
/// 内置 key 已开通、镜像上有到期日时是「内置 API Key · [Pro] 至 <日期>」,后面一直带「赞助」,日期只在读得到时写(`proTerm`)。
/// 这把 key 被拒时胶囊已报状态(内置的「内置 API Key 未开通 Pro」,个人的「需重新登录」/「需要 Last.fm Pro」),这里不写 Pro 状态;
/// 内置的被拒时 key 也不写,只留「赞助」。统计、榜单两段顶部有要 Pro 的说明卡时(`LastfmStatsService.keyRejected`)赞助入口在卡上,
/// 这里不带「赞助」(`LastfmKeyBadge.showsSponsorLink`),什么都不剩时整行不画。一行放不下时 Pro 状态和「赞助」换到第二行,字不截断。
/// 「赞助」前一颗小 ⓘ,悬停或点开说明为什么要赞助(`LastfmKeyBadge.sponsorNote`),跟「赞助」同进同出。
/// 单独成一个视图:只有它看统计服务,统计数据刷新不牵动整个账号页。见 12 章决策 104、159、174、208。
private struct LastfmHeaderKeyLine: View {
    let badge: LastfmKeyBadge
    let proTerm: LastfmBuiltinProTerm.Display
    @ObservedObject private var stats = LastfmStatsService.shared

    var body: some View {
        let showsKey = badge != .builtin(.rejected)
        let hasPro = badge.pro == .notPro || badge.pro == .pro
        let sponsors = badge.showsSponsorLink(statsNeedPro: stats.keyRejected)
        if showsKey || hasPro || sponsors {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    if showsKey { key }
                    if hasPro {
                        separator
                        proStatus
                    }
                    if sponsors { sponsorLink.padding(.leading, showsKey ? 4 : 0) }
                }
                .fixedSize()
                VStack(spacing: 2) {
                    if showsKey { key }
                    if hasPro || sponsors {
                        HStack(spacing: 4) {
                            if hasPro { proStatus }
                            if sponsors { sponsorLink.padding(.leading, hasPro ? 4 : 0) }
                        }
                    }
                }
                .fixedSize()
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private var key: some View {
        let isBuiltin: Bool
        if case .builtin = badge { isBuiltin = true } else { isBuiltin = false }
        return Text(isBuiltin ? L10n.t("内置 API Key") : L10n.t("个人 API Key"))
    }

    private var separator: some View {
        Text(verbatim: "·").foregroundStyle(.tertiary)
    }

    /// 这把 key 的 Pro 状态:未开通是一段字,已开通是「Pro」小标,有到期日时后面跟「至 <日期>」(按界面语言的日期格式)。
    @ViewBuilder
    private var proStatus: some View {
        switch badge.pro {
        case .notPro: Text(L10n.t("未开通 Pro"))
        case .pro:
            HStack(spacing: 4) {
                SettingsProBadge()
                if let until = untilText { Text(until) }
            }
        default: EmptyView()
        }
    }

    private var untilText: String? {
        untilDay.map { String(format: L10n.t("至 %@"), $0) }
    }

    /// 到期日按界面语言的日期格式;页头和 ⓘ 浮层共用。
    private var untilDay: String? {
        guard case let .until(y, m, d) = proTerm, let date = LastfmBuiltinProTerm.date(year: y, month: m, day: d) else { return nil }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale))
    }

    /// 整行是次要色,链接要自己带强调色才看得出能点。浮层里两颗按钮跟统计、榜单的 Pro 卡(`LastfmReadsNeedProRow`)同样的动作。
    private var sponsorLink: some View {
        HStack(spacing: 4) {
            if let note = badge.sponsorNote(statsNeedPro: stats.keyRejected) {
                GlassInfoButton(text: sponsorNoteText(note), diameter: 18, popoverWidth: 300) { close in
                    Button(L10n.t("了解 Last.fm Pro")) { close(); openLastfmPro() }
                    Button(L10n.t("赞助")) { close(); openLyrimuseSponsorPage() }
                        .settingsProminentGlassButton(tint: .accentColor)
                }
            }
            Button(L10n.t("赞助")) { openLyrimuseSponsorPage() }
                .buttonStyle(.link)
                .foregroundStyle(Color.accentColor)
        }
    }

    /// ⓘ 浮层的说明,一段一行。已开通时写 Last.fm 的要求、赞助付的订阅和到期日、到期没续会怎样;未开通写还没开通;
    /// 写入被拒时 Scrobble 也停了,不写「Scrobble 照常」那句,换成被拒的说明。
    private func sponsorNoteText(_ note: LastfmKeyBadge.SponsorNote) -> String {
        let rule = L10n.t("2026 年 12 月 1 日起，Scrobble 照常，统计类功能需要 Pro 会员的 API Key")
        let paid = L10n.t("内置 API Key 的 Pro 订阅靠赞助支付")
        let lines: [String]
        switch note {
        case .pro:
            lines = [rule, untilDay.map { String(format: L10n.t("内置 API Key 的 Pro 订阅靠赞助支付，有效期至 %@"), $0) } ?? paid,
                     L10n.t("到期未续订时统计类功能暂停")]
        case .notPro:
            lines = [rule, L10n.t("内置 API Key 还未开通 Pro，订阅费用靠赞助支付")]
        case .rejected:
            lines = [L10n.t("内置 API Key 还未开通 Pro，Last.fm 暂停接收 Scrobble。开通后自动恢复，Pro 会员可改用个人 API Key"), paid]
        }
        return lines.joined(separator: "\n")
    }
}
