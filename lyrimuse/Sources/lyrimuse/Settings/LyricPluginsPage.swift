import AppKit
import LyrimuseCore
import SwiftUI
import UniformTypeIdentifiers

// 「实验室 › 自定义歌词来源」:实验室页的入口卡、列表页、添加 / 更新面板、详情面板(就地测试)、删除确认。
// 数据在 LyricPluginStore;引擎接口见 09 章「歌词源插件」,界面规格见 14 章。

/// 名字后面那枚「自定义」小标:样子同「Beta」小标。歌词管理、搜索面板这些写来源名的地方都跟在插件名字后面。
struct LyricPluginCustomBadge: View {
    var body: some View {
        SettingsTagBadge(text: L10n.t("自定义"))
    }
}

/// 「自定义歌词来源」这个功能的图标:紫色实色花括号块。实验室页的入口行、空状态、添加面板抬头用它;
/// 指某个已装来源的地方用 `LyricPluginSourceIcon`。见 14 章决策 290。
func lyricPluginFeatureIcon(size: CGFloat) -> some View {
    iconBadge("curlybraces", tint: settingsHex(0xAF52DE), top: settingsHex(0xBD68E8), size: size, cornerRadius: size * 0.25)
}

/// 一个已装来源的图标:名字的首字(`LyricPluginMonogram.letter`)写在按 id 取色的淡彩底上,取不到字时是同色底的花括号。
/// 浅色:该色 15% 的底、28% 的描边、字用该色;深色:34% 的底、上端色 55% 的描边、字用白 92%。不加渐变和阴影。
struct LyricPluginSourceIcon: View {
    let id: String
    let name: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    /// 这个来源的颜色(首字母块的底色):「歌词 › 来源」格子里它那颗勾填这个色。
    static func tint(_ id: String) -> Color {
        settingsHex(LyricPluginMonogram.palette[LyricPluginMonogram.colorIndex(id)].tint)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        let pair = LyricPluginMonogram.palette[LyricPluginMonogram.colorIndex(id)]
        let tint = settingsHex(pair.tint), top = settingsHex(pair.top)
        let dark = scheme == .dark
        Group {
            if let letter = LyricPluginMonogram.letter(name) {
                Text(verbatim: letter)
                    .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
            } else {
                Image(systemName: "curlybraces")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .environment(\.locale, Locale(identifier: "en"))
            }
        }
        .foregroundStyle(dark ? Color.white.opacity(0.92) : tint)
        .frame(width: size, height: size)
        .background {
            shape.fill(tint.opacity(dark ? 0.34 : 0.15))
                .overlay(shape.strokeBorder(top.opacity(dark ? 0.55 : 0.28), lineWidth: max(0.5, size / 40)))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 实验室页的入口卡

/// 实验室总览页上的那张卡:一行入口,跟同页外部服务那组是同一种入口行(`LabsEntryRow`),行尾是摘要和「›」
/// (摘要放不下时挪到说明下面),整行点了进列表页。
/// 这里没有开关:整套功能没有总开关,来源各自的开关是「歌词 › 来源」格子里的勾。见 14 章决策 274、304。
struct LyricPluginsLabsCard: View {
    let openList: () -> Void
    @ObservedObject private var store = LyricPluginStore.shared

    var body: some View {
        SettingsCard {
            LabsEntryRow(title: L10n.t("自定义歌词来源"), intro: L10n.t("通过自行添加的脚本获取歌词"),
                         statusWrapsBelow: true, action: openList) {
                lyricPluginFeatureIcon(size: 28)
            } status: {
                LyricPluginsSummaryLabel()
            }
        }
        .settingsPolling(every: 3, runsOnAppear: true) { store.refresh() }
    }
}

// MARK: - 摘要、「歌词 › 来源」页的加号

/// 自定义歌词来源的一句摘要(`LyricPluginStore.summary`):「尚未添加」或「已启用 N 个」,有异常时再跟橙色的「N 个异常」。
/// 实验室那一行入口的行尾画的就是它,别另写一份。
struct LyricPluginsSummaryLabel: View {
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var store = LyricPluginStore.shared

    var body: some View {
        Group {
            switch store.summary {
            case .noneAdded:
                Text(L10n.t("尚未添加")).foregroundStyle(.secondary)
            case .inUse(let inUse, let problems):
                HStack(spacing: 0) {
                    Text(String(format: L10n.plural("已启用 %@ 个", count: inUse), inUse.formatted()))
                        .foregroundStyle(.secondary)
                    if problems > 0 {
                        Text(verbatim: " · ").foregroundStyle(.secondary)
                        Text(String(format: L10n.plural("%@ 个异常", count: problems), problems.formatted()))
                            .foregroundStyle(.orange)
                    }
                    // 有新版等着装的来源个数:跟前半句同一种灰,不抢眼。
                    let updates = store.updatesAvailableCount
                    if updates > 0 {
                        Text(verbatim: " · ").foregroundStyle(.secondary)
                        Text(String(format: L10n.plural("%@ 个可更新", count: updates), updates.formatted()))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
    }
}

/// 「歌词 › 来源」来源网格的最后一格:一个加号,点了进自定义歌词来源列表页,来源的列表和添加都在那一页。
/// 底是虚线框:开着的来源格是玻璃、关着的是细实线,加号别画成其中任何一种,读着会像又一个来源。
/// 悬停说明走 `hoverNote`,别再挂 `.help`(同来源格)。见 14 章决策 261、14 章决策 268。
struct LyricPluginsAddTile: View {
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button {
            AppActions.shared.requestSettings(.lyricPlugins)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background {
            ZStack {
                shape.strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                shape.fill(Color.primary.opacity(hovering ? 0.05 : 0))
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .onHover { hovering = $0 }
        .hoverNote(L10n.t("添加自定义歌词来源"))
        .accessibilityLabel(L10n.t("添加自定义歌词来源"))
        // 开着「歌词 › 来源」页时跟上插件仓库的变化。见 14 章决策 279。
        .settingsPolling(every: 3, runsOnAppear: true) { LyricPluginStore.shared.refresh() }
    }
}

/// 「歌词 › 来源」格子里一个自定义歌词来源的那一格,排在内置来源后面、加号前面。底跟内置来源格同一套:开着是玻璃,关着是细线,
/// 悬停叠淡底。没有测试小图标:「测试全部」只测内置来源。开着却没在用(需要完成设置、被自动停用、没加载)时尾部一颗橙色感叹号,
/// 悬停是原因,点了开它的详情面板。悬停状态在格子自己身上,别挪到设置页那一级(一格悬停会让整页重算)。
/// 开没开存在 `FeatureSettingsStore` 里,两个 store 都要观察,只看 `LyricPluginStore` 的话勾了之后底不跟着换。见 14 章决策 304。
struct LyricPluginSourceTile: View {
    let plugin: InstalledLyricPlugin
    @ObservedObject private var store = LyricPluginStore.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 4) {
            LyricPluginSourceCheckbox(plugin: plugin)
            Spacer(minLength: 0)
            if let note = store.priorityListNote(plugin.id) {
                Button {
                    AppActions.shared.requestSettings(.lyricPlugins)
                    store.open(.detail(id: plugin.id))
                } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.orange)
                }
                .buttonStyle(.glassIcon())
                .frame(width: 16, height: 16)
                .hoverNote(note)
                .accessibilityLabel(note)
            }
        }
        .padding(.leading, 2)
        .padding(.trailing, 5)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            ZStack {
                if store.isShownOn(plugin.id) {
                    Color.clear.settingsCardBackground(cornerRadius: 10)
                } else {
                    shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                }
                shape.fill(Color.primary.opacity(hovering ? 0.05 : 0))
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .onHover { hovering = $0 }
    }
}

/// 一个自定义歌词来源的勾:样子同内置来源(`LyricSourceCheckLabel`),圆点填它首字母块的颜色。勾就是它在
/// features `lyric_plugins.plugins` 名单里的开关:读 `isShownOn`、写经 `toggle`,被自动停用的勾是空的、再勾上是恢复。
/// 开满时勾不上,响一声,悬停说明换成上限那一句。格子和顺序优先列表共用。
/// 名单在 `FeatureSettingsStore` 里:要观察它,不然勾了不重画;按下时现读开没开,别用上一次画的时候记下的值。见 14 章决策 304。
struct LyricPluginSourceCheckbox: View {
    let plugin: InstalledLyricPlugin
    @ObservedObject private var store = LyricPluginStore.shared
    @ObservedObject private var features = FeatureSettingsStore.shared

    var body: some View {
        let on = store.isShownOn(plugin.id)
        let note = store.canToggle(plugin.id)
            ? String(format: L10n.t("由你添加的脚本「%@」提供"), plugin.displayName)
            : LyricPluginsPage.enableLimitText
        Button {
            guard store.canToggle(plugin.id) else {
                NSSound.beep()
                return
            }
            store.toggle(plugin.id, !store.isShownOn(plugin.id))
        } label: {
            LyricSourceCheckLabel(name: plugin.displayName, color: LyricPluginSourceIcon.tint(plugin.id), on: on)
        }
        .buttonStyle(.plain)
        .hoverNote(note)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint(note)
    }
}

// MARK: - 列表页

/// 列表页各行的尺寸,同实验室页的入口行 `LabsEntryRow`:28pt 图标块、图标与文字间距 12、左右 14 上下 10。见 14 章决策 286。
private enum LyricPluginsPageMetrics {
    static let iconSize: CGFloat = 28
    static let verticalPadding: CGFloat = 10
    /// 分隔线从文字的左边起,不切到图标块那一列。
    static var textLeadingInset: CGFloat {
        SettingsRowMetrics.horizontalPadding + iconSize + SettingsRowMetrics.iconTextSpacing
    }
}

/// 列表页的一行:图标块、名字和说明、行尾控件,三者垂直居中。来源行、「自动检查更新」「编写说明」都用它。
/// `labelAction` 给了时,名字和说明合成一个可按的辅助功能元素(点一行开详情只靠手势,旁白按不到);行尾控件仍各自独立。
/// 别改成整行 `.accessibilityElement(children: .contain)` 加动作:macOS 上那样不出分组,动作挂不上。
private struct LyricPluginsPageRow<Icon: View, Label: View, Trailing: View>: View {
    var labelAction: (() -> Void)?
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let label: () -> Label
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: SettingsRowMetrics.iconTextSpacing) {
            icon()
            labelColumn
            Spacer(minLength: 8)
            HStack(spacing: 10) { trailing() }
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, LyricPluginsPageMetrics.verticalPadding)
    }

    @ViewBuilder private var labelColumn: some View {
        let column = VStack(alignment: .leading, spacing: 2) { label() }
        if let labelAction {
            column
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { labelAction() }
        } else {
            column
        }
    }
}

private struct LyricPluginsPageDivider: View {
    var body: some View {
        Divider().padding(.leading, LyricPluginsPageMetrics.textLeadingInset)
    }
}

/// 列表页里非来源行的实色图标块(「自动检查更新」绿、「编写说明」橙),`tint` / `top` 是色块的下端和上端。
private func lyricPluginsPageIcon(_ systemName: String, tint: UInt32, top: UInt32) -> some View {
    iconBadge(systemName, tint: settingsHex(tint), top: settingsHex(top),
              size: LyricPluginsPageMetrics.iconSize, cornerRadius: LyricPluginsPageMetrics.iconSize * 0.25)
}

/// 整行是一个链接的行(「编写说明」):行尾 ↗ 表示在浏览器里打开,悬停淡灰。
private struct LyricPluginsLinkRowStyle: ButtonStyle {
    let systemImage: String
    let tint: UInt32
    let top: UInt32

    func makeBody(configuration: Configuration) -> some View {
        LyricPluginsPageRow {
            lyricPluginsPageIcon(systemImage, tint: tint, top: top)
        } label: {
            configuration.label
                .font(.system(size: 13))
                .foregroundStyle(.primary)
        } trailing: {
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .settingsHoverRow(cornerRadius: 10)
        .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct LyricPluginsPage: View {
    @ObservedObject private var store = LyricPluginStore.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    @State private var window: NSWindow?

    var body: some View {
        SettingsPage(title: L10n.t("自定义歌词来源"), subtitle: L10n.t("实验性功能，脚本接口可能在后续版本中变更")) {
            SettingsCard {
                // 划界那一句是「来源」的卡头说明:有没有来源都在,紧挨着添加的入口。
                SettingsCardHeader(title: L10n.t("来源"), subtitle: L10n.t("脚本由你自行选择和添加，Lyrimuse 不对其进行审核")) {
                    if !store.installed.isEmpty { addButton }
                }
                if let banner = store.banner {
                    bannerRow(banner)
                }
                if store.installed.isEmpty { emptyState } else {
                    ForEach(Array(store.installed.enumerated()), id: \.element.id) { index, plugin in
                        if index > 0 || store.banner != nil { LyricPluginsPageDivider() }
                        LyricPluginRow(plugin: plugin)
                    }
                    switchesHint
                }
            }
            optionsCard
        }
        .settingsPolling(every: 2, runsOnAppear: true) { store.refresh() }
        .sheet(item: $store.pendingSheet) { sheet in
            switch sheet {
            case .add(let request): LyricPluginAddSheet(request: request)
            case .detail(let id): LyricPluginDetailSheet(id: id)
            }
        }
        .background(LyricPluginWindowCapture { window = $0 })
        // 离开列表页或关掉设置窗口:没处理完的面板一并丢掉,下次进来不再弹。
        .onDisappear { store.pendingSheet = nil }
        .onChange(of: store.pendingDelete) { _, request in
            guard let request else { return }
            store.pendingDelete = nil
            presentDeleteAlert(request)
        }
        .onChange(of: store.pendingFilePicker, initial: true) { _, wanted in
            guard wanted else { return }
            store.pendingFilePicker = false
            store.chooseFile()
        }
        .id(L10n.current)
    }

    static var enableLimitText: String {
        String(format: L10n.plural("最多同时启用 %@ 个来源，请先停用一个", count: LyricPluginSource.maxEnabled),
               LyricPluginSource.maxEnabled.formatted())
    }

    /// 来源卡下面那张卡:「自动检查更新」开关和「编写说明」链接,没装来源时也在。
    /// 「自动检查更新」默认开。每个开着、有更新地址的来源每天最多查一次,查到新版只在列表和详情里提示,
    /// 更新仍要用户在更新面板里确认(`LyricPluginUpdateChecker`)。「编写说明」用浏览器开 GitHub 上给脚本作者的说明。
    private var optionsCard: some View {
        SettingsCard {
            LyricPluginsPageRow {
                lyricPluginsPageIcon("arrow.triangle.2.circlepath", tint: 0x2DB84D, top: 0x40C860)
            } label: {
                Text(L10n.t("自动检查更新"))
                    .font(.system(size: 13))
                Text(L10n.t("每天检查一次，发现新版本后由你决定是否更新"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                Toggle(L10n.t("自动检查更新"), isOn: Binding(get: { store.autoUpdateCheck }, set: { store.setAutoUpdateCheck($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            .settingsSearchHighlight(title: L10n.t("自动检查更新"))
            LyricPluginsPageDivider()
            Button(L10n.t("编写说明")) { ExternalOpener.open(LyricPluginGuideLink.url(language: L10n.current)) }
                .buttonStyle(LyricPluginsLinkRowStyle(systemImage: "book.fill", tint: 0xFF8A00, top: 0xFFA126))
        }
    }

    /// 来源卡最后一行:开关不在这一页,指到「歌词 › 来源」,点了翻过去(那一页停在「来源」段)。只在有来源时出。见 14 章决策 304。
    private var switchesHint: some View {
        Button {
            UserDefaults.standard.set(SettingsSearchCatalog.lyricsSectionDefault, forKey: SettingsSearchCatalog.lyricsSectionKey)
            AppActions.shared.requestSettings(.tab(.lyrics))
        } label: {
            HStack(spacing: 3) {
                Text(L10n.t("在「歌词 › 来源」中启用或停用"))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, LyricPluginsPageMetrics.textLeadingInset)
        .padding(.trailing, SettingsRowMetrics.horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, 10)
    }

    /// 「添加…」点开两条路:选本机文件,或粘贴一个地址。没有来源时空状态里两条路各是一颗按钮。
    private var addButton: some View {
        SettingsGlassActionMenu(title: L10n.t("添加…"), systemImage: "plus", entries: [
            .action(L10n.t("选择文件…")) { store.chooseFile() },
            .action(L10n.t("粘贴地址…")) { store.pasteAddress() },
        ])
        .disabled(!store.canAdd)
    }

    private func bannerRow(_ banner: LyricPluginBanner) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(banner.text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.08))
    }

    /// 一个来源都没有时:这一页是做什么的,和两条添加的路,各是一颗按钮、不收进菜单。
    private var emptyState: some View {
        VStack(spacing: 0) {
            lyricPluginFeatureIcon(size: 40)
            Text(L10n.t("尚无自定义来源"))
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 10)
            Text(L10n.t("通过自行添加的脚本获取歌词"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
            HStack(spacing: 8) {
                addPathButton(L10n.t("选择文件…"), systemImage: "doc") { store.chooseFile() }
                addPathButton(L10n.t("粘贴地址…"), systemImage: "link") { store.pasteAddress() }
            }
            .disabled(!store.canAdd)
            .opacity(store.canAdd ? 1 : 0.45)
            .padding(.top, 14)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, 22)
        .padding(.horizontal, 16)
    }

    /// 空状态里的一颗添加按钮,外观同卡头的「添加…」(`SettingsGlassActionMenu`):悬停淡底在标签后面,玻璃底挂在按钮外面。
    private func addPathButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12))
                .padding(.horizontal, 12)
                .frame(height: 28)
                .contentShape(Capsule())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle())
        .settingsCardBackground(cornerRadius: 14)
        .fixedSize()
    }

    private func presentDeleteAlert(_ request: LyricPluginDeleteRequest) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: L10n.t("删除「%@」？"), request.name)
        alert.informativeText = L10n.t("脚本及其存储的数据将从这台 Mac 上删除")
        alert.addDestructiveButton(L10n.t("删除"))
        alert.addCancelButton()
        if let count = request.count, count > 0 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(format: L10n.plural("同时清除该来源获取的歌词（%@ 首）", count: count), count.formatted())
            alert.suppressionButton?.state = .off
        }
        let id = request.id
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            let purge = alert.suppressionButton?.state == .on && alert.showsSuppressionButton
            Task { await LyricPluginStore.shared.remove(id, purge: purge) }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(alert.runModal())
        }
    }
}

/// 列表里的一行:图标块、名字和版本、副标题(主机和能提供;停用 / 出问题时换成原因,退避中带倒数),行尾「⋯」。
/// 点一行开详情面板。「⋯」里的几项跟右键菜单同一份,看得见的入口不只靠右键。
/// 这一行没有开关,状态只读:开关是「歌词 › 来源」格子里的勾(`LyricPluginSourceCheckbox`),卡底那一行指过去。见 14 章决策 304。
private struct LyricPluginRow: View {
    let plugin: InstalledLyricPlugin
    @ObservedObject private var store = LyricPluginStore.shared
    /// 状态句按名单算(`rowState`),名单在这里:「歌词 › 来源」里勾了之后这一行跟着换。
    @ObservedObject private var features = FeatureSettingsStore.shared

    var body: some View {
        let state = store.rowState(plugin)
        LyricPluginsPageRow(labelAction: showDetail) {
            LyricPluginSourceIcon(id: plugin.id, name: plugin.displayName, size: LyricPluginsPageMetrics.iconSize)
                .opacity(state.isOff ? 0.45 : 1)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(plugin.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(state.isOff ? .secondary : .primary)
                    .lineLimit(1)
                if let version = plugin.meta?.version, !version.isEmpty {
                    Text(verbatim: version)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                if store.pendingUpdate(plugin) != nil { LyricPluginTag(text: L10n.t("有新版本"), tint: .accentColor) }
            }
            LyricPluginStateLine(plugin: plugin, state: state, listStyle: true)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)
        } trailing: {
            if state.fixable {
                Button(L10n.t("重新确认…")) { store.reconfirm(plugin) }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
            SettingsGlassActionMenu(systemImage: "ellipsis", height: 22, help: L10n.t("更多"), entries: LyricPluginActionMenu(plugin, store: store, showDetail: showDetail).glassEntries)
                .accessibilityLabel(L10n.t("更多"))
        }
        .settingsHoverRow(cornerRadius: 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: showDetail)
        .actionContextMenu { LyricPluginActionMenu(plugin, store: store, showDetail: showDetail).contextMenuItems }
    }

    private func showDetail() { store.pendingSheet = .detail(plugin.id) }
}

/// 一个来源的动作菜单:列表行的「⋯」、列表行的右键菜单、详情面板底部的「⋯」都从这里取,三处的项和顺序一样。
/// `showDetail` 给了时第一项是「详情…」(列表行给,详情面板自己不给)。「检查更新」只在有更新地址时有,已经查到新版时写「更新…」,
/// 点了同样开更新面板(同详情信息表地址后面那颗按钮)。「删除…」是破坏性的一项,两种菜单里都画红字。
/// `beforeDelete` 在「删除…」请求删除之前跑:详情面板用它先收起自己,删除确认挂在设置窗口上。
@MainActor
struct LyricPluginActionMenu {
    enum Item {
        case action(String, symbol: String, destructive: Bool, () -> Void)
        case divider
    }

    let items: [Item]

    init(_ plugin: InstalledLyricPlugin, store: LyricPluginStore, showDetail: (() -> Void)? = nil,
         beforeDelete: @escaping () -> Void = {}) {
        var items: [Item] = []
        if let showDetail {
            items.append(.action(L10n.t("详情…"), symbol: "info.circle", destructive: false, showDetail))
        }
        if store.canCheckForUpdate(plugin) {
            let title = store.pendingUpdate(plugin) != nil ? L10n.t("更新…") : L10n.t("检查更新")
            let symbol = store.pendingUpdate(plugin) != nil ? "arrow.down.circle" : "arrow.triangle.2.circlepath"
            items.append(.action(title, symbol: symbol, destructive: false) { store.checkForUpdate(plugin.id) })
        }
        items.append(.action(L10n.t("在访达中显示"), symbol: "folder", destructive: false) { store.revealInFinder(plugin) })
        items.append(.divider)
        items.append(.action(L10n.t("删除…"), symbol: "trash", destructive: true) {
            beforeDelete()
            store.requestDelete(plugin.id)
        })
        self.items = items
    }

    /// 玻璃「⋯」浮层里的几项。
    var glassEntries: [SettingsGlassMenuEntry] {
        items.map { item in
            switch item {
            case let .action(title, symbol, destructive, perform):
                destructive ? .destructiveAction(title, symbol: symbol, perform) : .action(title, symbol: symbol, perform)
            case .divider: .divider
            }
        }
    }

    /// 右键菜单里的几项。
    @ViewBuilder var contextMenuItems: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            switch item {
            case let .action(title, symbol, destructive, perform):
                Button(title, systemImage: symbol, role: destructive ? .destructive : nil, action: perform)
            case .divider:
                Divider()
            }
        }
    }
}

/// 面板(详情、添加、更新)里的一张卡:设计系统的 `SettingsCard`(默认圆角,画 sheet 里的替身);给了 `title` 时卡头是
/// `SettingsCardHeader`,跟列表页「来源」卡同一种写法,`trailing` 放在卡头右边;内容按 `SettingsRawRow` 的内边距排。
/// 面板里的卡都经它画,别再自己写圆角、内边距和卡头。见 14 章决策 289。
private struct LyricPluginPanelCard<Trailing: View, Content: View>: View {
    var title: String?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsCard(inSheet: true) {
            if let title {
                SettingsCardHeader(title: title) { trailing() }
            }
            SettingsRawRow { content() }
                .padding(.top, title == nil ? 0 : -4)
        }
        // 卡头的搜索高亮只给设置窗口里的行用,面板里的卡头不参与。
        .environment(\.settingsSearchHighlightedTitles, [])
    }
}

extension LyricPluginPanelCard where Trailing == EmptyView {
    init(title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

/// 一个来源此刻的状态那一句。列表行里正常时写主机和能提供,详情面板里写「已加载」;退避中按秒倒数。
private struct LyricPluginStateLine: View {
    let plugin: InstalledLyricPlugin
    let state: LyricPluginRowState
    let listStyle: Bool

    var body: some View {
        switch state.kind {
        case .normal, .unknown:
            if listStyle {
                Text(LyricPluginText.subtitle(plugin)).foregroundStyle(.secondary)
            } else if state.kind == .normal {
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(L10n.t("已加载"))
                }
            } else {
                Text(verbatim: "—").foregroundStyle(.secondary)
            }
        case .disabled:
            Text(L10n.t("已停用")).foregroundStyle(.secondary)
        case .enableBlocked:
            Text(LyricPluginsPage.enableLimitText).foregroundStyle(.orange)
        case .autoDisabled(let text):
            Text(text).foregroundStyle(.orange)
        case .problem(let text):
            let tint: Color = state.severe ? .red : .orange
            if let until = state.retryAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(LyricPluginRowState.retryText(until: until, now: context.date).map { text + " · " + $0 } ?? text)
                        .foregroundStyle(tint)
                }
            } else {
                Text(text).foregroundStyle(tint)
            }
        }
    }
}

// MARK: - 添加 / 更新面板

/// 添加、更新共用的面板。脚本内容有三条来路(本机文件、粘贴的地址、检查更新),取到之后都走同一套:plugin-validate、
/// 预览、确认,用户按了主按钮才写入。检查更新取到的新内容没有多要东西时不用重新勾选(14 章决策 259)。
struct LyricPluginAddSheet: View {
    let request: LyricPluginAddRequest
    @ObservedObject private var store = LyricPluginStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .checking
    @State private var acknowledged = false
    @State private var installError = false
    @State private var address = ""
    @State private var addressProblem: LyricPluginFetchFailure?
    @State private var payload: LyricPluginPayload?
    /// 本机文件这条来路的脚本内容(验签名要用);别的来路用 `payload.data`。
    @State private var fileData: Data?
    @State private var download: Task<Void, Never>?
    /// 「文件夹」一行里选好的文件夹,按了主按钮才存;`folderProblem` 是选的位置用不了时的那句话。
    @State private var folderChoice: String?
    @State private var folderProblem: LyricPluginFolderRule.Problem?
    @FocusState private var addressFocused: Bool

    enum Phase: Equatable {
        /// 粘贴地址:等用户填。
        case addressInput
        /// 下载中 / 检查更新中。
        case fetching
        /// 检查更新没取到。
        case fetchFailed(LyricPluginFetchFailure)
        case upToDate
        case checking
        case validated(LyricPluginValidation)
        case couldNotRun
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch phase {
            case .addressInput:
                addressBody(busy: false)
            case .fetching:
                if request.origin == .address {
                    addressBody(busy: true)
                } else {
                    progress(L10n.t("正在检查更新…"))
                    buttons(primary: nil)
                }
            case .fetchFailed(let failure):
                LyricPluginProblemBox(title: L10n.t("无法检查更新"), subtitle: LyricPluginText.fetchFailure(failure), code: nil, detail: nil)
                buttons(primary: nil)
            case .upToDate:
                upToDateBox
                buttons(primary: nil)
            case .checking:
                progress(L10n.t("检查中…"))
                buttons(primary: nil)
            case .couldNotRun:
                LyricPluginProblemBox(title: request.isUpdateCheck ? L10n.t("无法检查更新") : L10n.t("暂时无法添加脚本"),
                                      subtitle: nil, code: nil, detail: nil)
                buttons(primary: nil, reselect: true)
            case .validated(let validation):
                validatedBody(validation)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task(id: request.id) { await start() }
        // 回到地址输入这一步(下载没成、从报错页返回)时把光标放回输入框:下载期间输入框是停用的,停用会让它丢掉焦点。
        // 放到下一轮再设,这一轮里输入框还没恢复可用。
        .onChange(of: phase) { _, now in
            guard now == .addressInput else { return }
            DispatchQueue.main.async { addressFocused = true }
        }
        .onDisappear {
            download?.cancel()
            store.discard(payload)
        }
    }

    private var isBusy: Bool { phase == .checking || phase == .fetching }

    /// 检查更新时是那个装着的来源;别的来路是校验出来的 id 对上的那个(已装 = 更新)。
    private var existing: InstalledLyricPlugin? {
        if case .update(let id, _) = request.origin { return store.installed.first { $0.id == id } }
        guard case .validated(let v) = phase, let id = v.manifest?.id else { return nil }
        return store.installed.first { $0.id == id }
    }

    /// 面板里这份脚本的全文。
    private var scriptData: Data { payload?.data ?? fileData ?? Data() }

    /// 标题下那一行:文件名,或者内容取自的地址。
    private var sourceLine: String? {
        switch request.origin {
        case .file(let url, _): return url.lastPathComponent
        case .address: return payload?.sourceURL
        case .update(_, let feed): return feed?.lastPathComponent ?? existing.flatMap { LyricPluginUpdate.address(meta: $0.meta) }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let existing {
                LyricPluginSourceIcon(id: existing.id, name: existing.displayName, size: 30)
            } else {
                lyricPluginFeatureIcon(size: 30)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(existing.map { String(format: L10n.t("更新「%@」"), $0.displayName) } ?? L10n.t("添加自定义歌词来源"))
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let sourceLine {
                    Text(verbatim: sourceLine)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(sourceLine)
                }
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 80)
    }

    private var upToDateBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            Text(L10n.t("已是最新版本"))
            if let version = existing?.meta?.version, !version.isEmpty {
                Text(verbatim: version).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, minHeight: 60)
    }

    /// 粘贴地址那一步。占位文字是中性的示例写法,面板里不出现任何真实地址。
    @ViewBuilder
    private func addressBody(busy: Bool) -> some View {
        LyricPluginPanelCard(title: L10n.t("脚本地址")) {
        VStack(alignment: .leading, spacing: 6) {
            TextField(text: $address, prompt: Text(verbatim: "https://example.com/source.js")) { Text(L10n.t("脚本地址")) }
                .labelsHidden()
                .namedForAccessibility(L10n.t("脚本地址"))
                .disabled(busy)
                .focused($addressFocused)
                .settingsGlassTextField(inSheet: true, focused: addressFocused)
                // 地址一改,上一次的报错就不再说的是它:当场清掉,不等再按「继续」。
                .onChange(of: address) { addressProblem = nil }
                .onSubmit { startDownload() }
                .accessibilityIdentifier("lyric-plugin-address")
            if let addressProblem {
                Text(LyricPluginText.fetchFailure(addressProblem))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        }

        HStack(spacing: 8) {
            if busy {
                ProgressView().controlSize(.small)
                Text(L10n.t("下载中…")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.t("取消")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L10n.t("继续")) { startDownload() }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .settingsProminentGlassButton(tint: .accentColor, inSheet: true)
        }
        .settingsGlassButtons(inSheet: true)
    }

    @ViewBuilder
    private func validatedBody(_ validation: LyricPluginValidation) -> some View {
        if case .update(let id, _) = request.origin {
            switch LyricPluginUpdate.outcome(installedID: id, meta: existing?.meta, validation: validation, script: scriptData) {
            case .upToDate:
                upToDateBox
                buttons(primary: nil)
            case .differentSource:
                LyricPluginProblemBox(title: L10n.t("无法更新此来源"), subtitle: L10n.t("更新地址上的脚本属于其他来源"), code: nil, detail: nil)
                buttons(primary: nil)
            case .rejected(let reason):
                rejectedBody(reason)
            case .invalid:
                failedBody(validation)
            case .ready(let diff):
                if let manifest = validation.manifest { readyBody(validation, manifest: manifest, diff: diff) }
            }
        } else if validation.ok, let manifest = validation.manifest {
            // 本机文件、粘贴地址、重新确认:同一个 id 装着、记着公钥的,同样要是那把钥签的。
            if case .rejected(let reason) = LyricPluginSigning.check(script: scriptData, manifestKey: manifest.publicKey, pinnedKey: existing?.meta?.publicKey) {
                rejectedBody(reason)
            } else {
                readyBody(validation, manifest: manifest, diff: nil)
            }
        } else {
            failedBody(validation)
        }
    }

    /// 签名过不去:不出主按钮。换了公钥、去掉了公钥的再补一句怎么才能用上新版。
    @ViewBuilder
    private func rejectedBody(_ reason: LyricPluginSigning.Reason) -> some View {
        if existing == nil {
            LyricPluginProblemBox(title: L10n.t("脚本签名验证未通过"), subtitle: nil, code: nil, detail: nil)
        } else {
            let reinstall = reason == .keyChanged || reason == .keyRemoved
            LyricPluginProblemBox(title: L10n.t("无法更新此来源"),
                                  subtitle: LyricPluginText.signingRejection(reason) + (reinstall ? "\n" + LyricPluginText.reinstallHint : ""),
                                  code: nil, detail: nil)
        }
        buttons(primary: nil, reselect: !request.isUpdateCheck)
    }

    @ViewBuilder
    private func failedBody(_ validation: LyricPluginValidation) -> some View {
        let failure = LyricPluginValidationText.failure(validation)
        LyricPluginProblemBox(title: failure.title, subtitle: failure.subtitle, code: failure.code, detail: failure.detail)
        buttons(primary: nil, reselect: !validation.isHostProblem)
    }

    /// `diff` 只有检查更新时有:新清单比确认过的多要了什么。不空才出那张清单和勾选;别的来路一律要勾选。
    @ViewBuilder
    private func readyBody(_ validation: LyricPluginValidation, manifest: LyricPluginManifest, diff: LyricPluginUpdateDiff?) -> some View {
        let old = existing
        let oldHosts = Set(old?.meta?.hosts ?? [])
        let needsConsent = diff?.needsConsent ?? true
        LyricPluginPanelCard(title: L10n.t("此脚本将访问以下主机")) {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(manifest.hosts.enumerated()), id: \.offset) { index, host in
                let rule = manifest.hostRules?.indices.contains(index) == true ? manifest.hostRules?[index] : nil
                LyricPluginTaggedText(alignment: .center, tags: LyricPluginTag.shown(
                    (rule?.scheme == "http", L10n.t("未加密连接"), .orange),
                    (rule?.private == true, L10n.t("本机或局域网"), .secondary),
                    (old != nil && !oldHosts.contains(host), L10n.t("新"), .accentColor))) {
                    Text(verbatim: LyricPluginText.host(host))
                        .font(.system(size: 14, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        }

        LyricPluginPanelCard {
            LyricPluginFacts(rows: facts(validation, manifest: manifest, old: old))
        }

        let warnings = validation.warnings.compactMap(LyricPluginValidationText.warning)
        if !warnings.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(warnings, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if let diff, diff.needsConsent {
            LyricPluginPanelCard {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("此次更新申请了更多权限"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                ForEach(LyricPluginText.updateDiff(diff, manifest: manifest), id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "•").foregroundStyle(.secondary)
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        if needsConsent {
            LyricPluginPanelCard {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(LyricPluginText.consentLines, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "•").foregroundStyle(.secondary)
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 12))
                Toggle(L10n.t("我已了解以上内容，并自行承担添加和使用此脚本的责任"), isOn: $acknowledged)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        if installError {
            Text(L10n.t("无法注册此来源"))
                .font(.system(size: 11.5))
                .foregroundStyle(.red)
        }
        buttons(primary: old == nil ? L10n.t("添加") : L10n.t("立即更新"),
                enabled: !needsConsent || acknowledged) { install(validation) }
    }

    private func facts(_ validation: LyricPluginValidation, manifest: LyricPluginManifest, old: InstalledLyricPlugin?) -> [LyricPluginFacts.Row] {
        var rows: [LyricPluginFacts.Row] = []
        if let old {
            let from = old.meta?.version ?? ""
            rows.append(.init(label: L10n.t("版本"), value: from.isEmpty || from == manifest.version ? manifest.version : from + " → " + manifest.version))
        } else {
            rows.append(.init(label: L10n.t("名称"), value: manifest.name, trailing: manifest.version))
        }
        if let author = manifest.author, !author.isEmpty { rows.append(.init(label: L10n.t("作者"), value: author)) }
        let provides = manifest.provides.compactMap(LyricPluginText.provide).joined(separator: " · ")
        if !provides.isEmpty { rows.append(.init(label: L10n.t("提供的歌词类型"), value: provides)) }
        if manifest.rounds == "onDemand" { rows.append(.init(label: L10n.t("使用时机"), value: L10n.t("仅在播放和搜索歌词时使用"))) }
        if let row = LyricPluginFacts.trackIDRow(manifest.externalIds) { rows.append(row) }
        if let row = LyricPluginFacts.peerIDRow(manifest.peerIds) { rows.append(row) }
        if let row = LyricPluginFacts.settingsRow(manifest.settings, confirmed: old?.meta?.settings) { rows.append(row) }
        if let folder = manifest.folder {
            // 已经选过文件夹的(更新、重新确认)照旧用那个,这里不再让选。
            let kept = old.flatMap { store.settings($0.id).folder }
            rows.append(LyricPluginFacts.folderRow(
                folder, isNew: old != nil && old?.meta?.folder == nil, chosen: kept ?? folderChoice ?? request.folder, problem: folderProblem,
                choose: kept != nil ? nil : {
                    guard let path = store.chooseFolder() else { return }
                    pickFolder(path)
                }))
        }
        let limits = LyricPluginText.raisedLimits(manifest.raisedLimits ?? [], limits: manifest.limits)
        if !limits.isEmpty { rows.append(.init(label: L10n.t("限额"), value: limits.joined(separator: " · "))) }
        if let signature = LyricPluginText.signatureValue(publicKey: manifest.publicKey) {
            rows.append(.init(label: L10n.t("签名"), value: signature.value, detail: signature.detail))
        }
        if let sha = validation.sha256 {
            let oldSha = old?.meta?.sha256 ?? ""
            let value = oldSha.isEmpty || oldSha == sha ? LyricPluginText.shortHash(sha)
                : LyricPluginText.shortHash(oldSha) + " → " + LyricPluginText.shortHash(sha).replacingOccurrences(of: "sha256 ", with: "")
            rows.append(.init(label: L10n.t("校验值"), value: value, monospaced: true))
        }
        return rows
    }

    /// 没有主按钮时只有一颗收起面板的按钮。`reselect`:给一条回头路,本机文件重新选,粘贴的地址回到输入框。
    @ViewBuilder
    private func buttons(primary: String?, reselect: Bool = false, enabled: Bool = true, action: @escaping () -> Void = {}) -> some View {
        HStack {
            if reselect, case .file = request.origin {
                Button(L10n.t("重新选择…")) {
                    dismiss()
                    store.chooseFile(force: true)
                }
            } else if reselect, request.origin == .address {
                Button(L10n.t("返回")) { backToAddress() }
            }
            Spacer()
            if let primary {
                Button(L10n.t("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(primary, action: action)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!enabled)
                    .settingsProminentGlassButton(tint: .accentColor, inSheet: true)
            } else if isBusy {
                Button(L10n.t("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button(L10n.t("好")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .settingsProminentGlassButton(tint: .accentColor, inSheet: true)
                    .background { escapeDismiss }
            }
        }
        .settingsGlassButtons(inSheet: true)
    }

    /// 「好」已经占了回车,一颗按钮只认一个快捷键:Esc 由这颗看不见的接。
    private var escapeDismiss: some View {
        Button("") { dismiss() }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.plain)
            .opacity(0)
            .focusable(false)
            .accessibilityHidden(true)
    }

    // MARK: 流程

    private func start() async {
        acknowledged = false
        installError = false
        setPayload(nil)
        fileData = nil
        switch request.origin {
        case .file(let url, let sourceURL):
            fileData = FileIO.read(url)
            if let given = request.validation {
                phase = .validated(given)
                return
            }
            phase = .checking
            await validate(url, sourceURL: sourceURL)
        case .address:
            addressProblem = nil
            phase = .addressInput
        case .update(let id, let feed):
            await checkForUpdate(id: id, feed: feed)
        }
    }

    private func setPayload(_ next: LyricPluginPayload?) {
        store.discard(payload)
        payload = next
    }

    private func validate(_ file: URL, sourceURL: String?) async {
        switch await LyricPluginEngine.validate(file, sourceURL: sourceURL) {
        case .success(let validation): phase = .validated(validation)
        case .failure: phase = .couldNotRun
        }
    }

    /// 取到的内容落成临时文件再核对;`recorded` 是装上后要记的来源地址,`known` 是核对时带给引擎的那个。
    private func validateFetched(_ data: Data, recorded: String?, known: String?) async {
        guard !Task.isCancelled else { return }
        guard let next = store.scratch(data, sourceURL: recorded) else {
            phase = .couldNotRun
            return
        }
        setPayload(next)
        if let given = request.validation {
            phase = .validated(given)
            return
        }
        phase = .checking
        await validate(next.file, sourceURL: known)
        // 面板在核对期间关掉了:临时文件这时才能收。这期间已经换成别的一份时只删自己这份,别删掉正在用的那份。
        if Task.isCancelled {
            if payload == next { setPayload(nil) } else { store.discard(next) }
        }
    }

    private func startDownload() {
        guard phase == .addressInput else { return }
        let url: URL
        switch LyricPluginAddress.parse(address) {
        case .failure(.notHTTPS):
            addressProblem = .notHTTPS
            return
        case .failure(.malformed):
            addressProblem = .malformed
            return
        case .success(let parsed):
            url = parsed
        }
        addressProblem = nil
        phase = .fetching
        let fetcher = store.fetcher
        download = Task {
            let result = await fetcher.fetch(url, purpose: .add)
            guard !Task.isCancelled, phase == .fetching else { return }
            switch result {
            case .failure(let failure):
                addressProblem = failure
                phase = .addressInput
            case .success(let data):
                await validateFetched(data, recorded: url.absoluteString, known: url.absoluteString)
            }
        }
    }

    private func backToAddress() {
        setPayload(nil)
        acknowledged = false
        installError = false
        phase = .addressInput
    }

    private func checkForUpdate(id: String, feed: URL?) async {
        guard let plugin = store.installed.first(where: { $0.id == id }) else {
            phase = .fetchFailed(.unreachable)
            return
        }
        phase = .fetching
        // 手动查的也记一笔:自动检查同一天不再查这个来源,详情面板的「上次检查」跟着更新。
        store.noteUpdateAttempt(id)
        let fetched: Result<Data, LyricPluginFetchFailure>
        if let feed {
            fetched = LyricPluginStore.readFeed(feed)
        } else if let address = LyricPluginUpdate.address(meta: plugin.meta) {
            fetched = await store.fetcher.fetch(address, purpose: .update)
        } else {
            fetched = .failure(.malformed)
        }
        switch fetched {
        case .failure(let failure):
            phase = .fetchFailed(failure)
            store.noteUpdateCheck(id, .failed(failure), checked: plugin)
        case .success(let data):
            if LyricPluginUpdate.isCurrent(data, meta: plugin.meta) {
                phase = .upToDate
                store.noteUpdateCheck(id, .upToDate, checked: plugin)
            } else {
                await validateFetched(data, recorded: nil, known: plugin.meta?.sourceURL)
                switch phase {
                case .validated(let validation):
                    let outcome = LyricPluginUpdate.outcome(installedID: id, meta: plugin.meta, validation: validation, script: data)
                    store.noteUpdateCheck(id, .of(outcome, validation: validation), checked: plugin)
                case .couldNotRun:
                    store.noteUpdateCheck(id, .couldNotCheck, checked: plugin)
                default:
                    break
                }
            }
        }
    }

    /// 添加面板里选了一个文件夹:位置能用就记下,等按主按钮时存;用不了就说明原因、不记。
    private func pickFolder(_ path: String) {
        folderProblem = LyricPluginFolderRule.problem(path: path, home: NSHomeDirectory(), dataDir: LyrimusePaths.configDir.path)
        if folderProblem == nil { folderChoice = path }
    }

    private func install(_ validation: LyricPluginValidation) {
        do {
            switch request.origin {
            case .file(let url, _):
                try store.install(script: Data(contentsOf: url), validation: validation)
            case .address:
                guard let payload else { throw LyricPluginInstallError.notValidated }
                try store.install(script: payload.data, validation: validation, sourceURL: payload.sourceURL)
            case .update:
                guard let payload else { throw LyricPluginInstallError.notValidated }
                try store.install(script: payload.data, validation: validation, fromUpdateCheck: true)
            }
            if let id = validation.manifest?.id, validation.manifest?.folder != nil, store.settings(id).folder == nil,
               let chosen = folderChoice ?? request.folder {
                store.setFolder(id, path: chosen)
            }
            dismiss()
            // 还差配置(必填的设置项空着、必须有的文件夹没选):接着开这个来源的详情面板,去填的地方就在里面。
            if let id = validation.manifest?.id, let plugin = store.installed.first(where: { $0.id == id }), store.needsSetup(plugin) {
                store.pendingSheet = .detail(id)
            }
        } catch {
            installError = true
        }
    }
}

/// 文字后面那枚小标(主机的明文连接、本机或局域网、新,设置项的凭据、必填)。
private struct LyricPluginTag: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.13)))
            .fixedSize()
    }

    /// 按条件留下要显示的那几枚,顺序照写的。
    static func shown(_ candidates: (Bool, String, Color)...) -> [LyricPluginTag] {
        candidates.filter(\.0).map { LyricPluginTag(text: $0.1, tint: $0.2) }
    }
}

/// 一段文字后面跟几枚小标:一行放得下就并排;放不下时文字占满整行、小标在它下面另起一行,文字比整行还宽才折行。
/// `text` 自己带折行保护(`fixedSize(horizontal: false, vertical: true)`)。别写回 `HStack`:小标不让宽,
/// 放不下时被挤窄的是文字。见 14 章决策 276。
private struct LyricPluginTaggedText<Label: View>: View {
    let alignment: VerticalAlignment
    let tags: [LyricPluginTag]
    let text: Label

    init(alignment: VerticalAlignment = .firstTextBaseline, tags: [LyricPluginTag], @ViewBuilder text: () -> Label) {
        self.alignment = alignment
        self.tags = tags
        self.text = text()
    }

    var body: some View {
        if tags.isEmpty {
            text
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: alignment, spacing: 6) {
                    text
                    tagRow
                }
                VStack(alignment: .leading, spacing: 3) {
                    text
                    tagRow
                }
            }
        }
    }

    private var tagRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(tags.enumerated()), id: \.offset) { $0.element }
        }
    }
}

/// 面板里的一张两列信息表。
private struct LyricPluginFacts: View {
    struct Row: Identifiable {
        let id = UUID()
        var label: String
        var value: String
        var trailing: String? = nil
        var detail: String? = nil
        var monospaced = false
        var tint: Color? = nil
        /// 有值时第二列显示它,不用 value / trailing / detail。
        var content: AnyView? = nil
    }

    /// 「曲目 ID」一行:脚本要接收的平台曲目 ID 的键原样列在下面;一个都没有时不出这一行。添加面板按清单声明的列,
    /// 详情按添加时确认过的列(`meta.json`),引擎只把这几种交给脚本。
    static func trackIDRow(_ keys: [String]?) -> Row? {
        guard let keys, !keys.isEmpty else { return nil }
        return Row(label: L10n.t("曲目 ID"), value: L10n.t("将接收播放器提供的曲目 ID"), detail: keys.joined(separator: ", "))
    }

    /// 「其他来源的 ID」一行:脚本要接收的、别的歌词来源为这首歌找到的曲目 ID 的键原样列在下面;一个都没有时不出这一行。
    /// 添加面板按清单声明的列,详情按添加时确认过的列(`meta.json`)。
    static func peerIDRow(_ keys: [String]?) -> Row? {
        guard let keys, !keys.isEmpty else { return nil }
        return Row(label: L10n.t("其他来源的 ID"), value: L10n.t("将接收其他歌词来源为这首歌曲找到的曲目 ID"), detail: keys.joined(separator: ", "))
    }

    /// 「文件夹」一行:脚本要读用户选的一个文件夹。一句话说它读什么、读到的能发到哪,小标另起一行(跟那句话并排会把它挤成窄窄一列);
    /// `isNew` 是更新时原来不要、现在要了;
    /// `chosen` 是选好的路径;`choose` 非空时带「选择…」按钮(添加时可以先不选,之后在详情面板里选)。
    static func folderRow(_ decl: LyricPluginFolderDecl, isNew: Bool, chosen: String?, problem: LyricPluginFolderRule.Problem?,
                          choose: (() -> Void)?) -> Row {
        Row(label: L10n.t("文件夹"), value: "", content: AnyView(
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("脚本可读取所选文件夹中的 .lrc、.ttml、.txt 文件，并可将内容发送至它访问的主机"))
                    .fixedSize(horizontal: false, vertical: true)
                if decl.isRequired || isNew {
                    HStack(spacing: 6) {
                        if decl.isRequired { LyricPluginTag(text: L10n.t("必填"), tint: .secondary) }
                        if isNew { LyricPluginTag(text: L10n.t("新"), tint: .accentColor) }
                    }
                }
                if chosen != nil || choose != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        LyricPluginFolderPath(path: chosen)
                        Spacer(minLength: 8)
                        if let choose {
                            Button(L10n.t("选择…"), action: choose)
                                .controlSize(.small)
                                .settingsGlassButtons(inSheet: true)
                        }
                    }
                }
                if let problem {
                    Text(LyricPluginText.folderProblem(problem))
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        ))
    }

    /// 「设置」一行:清单声明要用户填的设置项,一项一行写它的标题,凭据项、必填项各跟一个小标(放不下时小标另起一行);有凭据项时下面一句说明
    /// 凭据存在哪、发给谁。`confirmed` 是已装的那一份确认过的设置项(更新时给):没在里面的凭据项标「新」。一项都没声明时
    /// 不出这一行。
    static func settingsRow(_ decls: [LyricPluginSettingDecl]?, confirmed: [LyricPluginSettingDecl]?) -> Row? {
        guard let decls, !decls.isEmpty else { return nil }
        let known = confirmed.map { Set($0.filter(\.isSecret).map(\.name)) }
        return Row(label: L10n.t("设置"), value: "", content: AnyView(
            VStack(alignment: .leading, spacing: 4) {
                ForEach(decls) { decl in
                    LyricPluginTaggedText(tags: LyricPluginTag.shown(
                        (decl.isSecret, L10n.t("凭据"), .secondary),
                        (decl.isRequired, L10n.t("必填"), .secondary),
                        (decl.isSecret && known?.contains(decl.name) == false, L10n.t("新"), .accentColor))) {
                        Text(verbatim: decl.label).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if decls.contains(where: \.isSecret) {
                    Text(L10n.t("凭据保存在钥匙串中，仅发送至此脚本访问的主机，不交给脚本"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        ))
    }

    let rows: [Row]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .gridColumnAlignment(.trailing)
                    if let content = row.content {
                        content
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(row.value)
                                    .font(row.monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12))
                                    .foregroundStyle(row.tint ?? .primary)
                                    .fixedSize(horizontal: row.monospaced, vertical: true)
                                if let trailing = row.trailing, !trailing.isEmpty {
                                    Text(verbatim: trailing)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let detail = row.detail {
                                Text(verbatim: detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 出了问题时那一块:一句人话、一句补充,下面灰框里放引擎的代码和英文说明。
private struct LyricPluginProblemBox: View {
    let title: String
    let subtitle: String?
    let code: String?
    let detail: String?

    var body: some View {
        LyricPluginPanelCard {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if code != nil || detail != nil {
                LyricPluginCodeBox(code: code, detail: detail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 引擎原样给的代码和英文说明,等宽、可选中。
private struct LyricPluginCodeBox: View {
    let code: String?
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let code { Text(verbatim: code).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let detail, !detail.isEmpty { Text(verbatim: detail).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.system(size: 11, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - 详情面板

struct LyricPluginDetailSheet: View {
    let id: String
    @ObservedObject private var store = LyricPluginStore.shared
    /// 「状态」那一句按名单算(`rowState`),面板开着时名单变了(调试深链拨开关)跟着换。
    @ObservedObject private var features = FeatureSettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    /// 「文件夹」卡里刚选的位置用不了时的原因。
    @State private var folderProblem: LyricPluginFolderRule.Problem?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let plugin = store.installed.first(where: { $0.id == id }) {
                content(plugin)
            } else {
                Text(L10n.t("已删除的自定义来源"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
                HStack {
                    Spacer()
                    Button(L10n.t("完成")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .settingsGlassButtons(inSheet: true)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    @ViewBuilder
    private func content(_ plugin: InstalledLyricPlugin) -> some View {
        let state = store.rowState(plugin)
        let byline = [plugin.meta?.version, plugin.meta?.author, plugin.id].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(spacing: 10) {
            LyricPluginSourceIcon(id: plugin.id, name: plugin.displayName, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: byline)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(byline)
            }
            Spacer(minLength: 0)
        }

        // 中间这几张卡放进限高的滚动区:设置项、文件夹两张卡一多,整张面板会比屏幕高,面板的抬头和底下那排按钮就出了屏幕。
        LyricPluginFittedScroll(maxHeight: LyricPluginDetailSheet.cardsMaxHeight(visibleHeight: NSScreen.main?.visibleFrame.height)) {
        VStack(alignment: .leading, spacing: 14) {
        LyricPluginPanelCard {
        VStack(alignment: .leading, spacing: 10) {
            // 状态并进信息表,跟其余各行共用一列标签、同样靠右对齐
            LyricPluginFacts(rows: [LyricPluginFacts.Row(label: L10n.t("状态"), value: "", content: AnyView(
                LyricPluginStateLine(plugin: plugin, state: state, listStyle: false)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            ))] + facts(plugin))
            if state.isProblem, state.code != nil || state.detail != nil {
                LyricPluginCodeBox(code: state.code, detail: state.detail)
            }
        }
        }

        settingsCard(plugin)

        folderCard(plugin)

        independentRow(plugin)

        LyricPluginTestSection(id: plugin.id)
        }
        }

        // 底部左边一颗「⋯」,项跟列表行的「⋯」、右键菜单同一份(`LyricPluginActionMenu`);删除前先收起面板。
        HStack(spacing: 8) {
            SettingsGlassActionMenu(systemImage: "ellipsis", height: 24, help: L10n.t("更多"), inSheet: true,
                                    entries: LyricPluginActionMenu(plugin, store: store, beforeDelete: { dismiss() }).glassEntries)
                .accessibilityLabel(L10n.t("更多"))
            if state.fixable {
                Button(L10n.t("重新确认…")) { store.reconfirm(plugin) }
            }
            Spacer()
            Button(L10n.t("完成")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .settingsGlassButtons(inSheet: true)
    }

    /// 中间那几张卡最多占多高:屏幕可用高度减去面板抬头、底下那排按钮、面板自己的留白和它上方的窗口标题栏。
    /// 再矮的屏幕也留 `cardsMinHeight`。
    static func cardsMaxHeight(visibleHeight: CGFloat?) -> CGFloat {
        max(cardsMinHeight, (visibleHeight ?? 800) - cardsChrome)
    }

    static let cardsChrome: CGFloat = 250
    static let cardsMinHeight: CGFloat = 280

    /// 「文件夹」:清单声明要一个文件夹时出这张卡。显示选的是哪个、此刻能不能用,在这里选、换、清。见 14 章决策 273。
    @ViewBuilder
    private func folderCard(_ plugin: InstalledLyricPlugin) -> some View {
        if let decl = plugin.meta?.folder {
            let state = store.folderState(plugin)
            LyricPluginPanelCard(title: L10n.t("文件夹")) {
                if decl.isRequired, state == .notSet { LyricPluginTag(text: L10n.t("必填"), tint: .orange) }
            } content: {
            VStack(alignment: .leading, spacing: 8) {
                if let description = decl.description, !description.isEmpty {
                    Text(verbatim: description)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    LyricPluginFolderPath(path: store.settings(plugin.id).folder)
                    Spacer(minLength: 8)
                    Button(L10n.t("选择…")) {
                        guard let path = store.chooseFolder() else { return }
                        folderProblem = store.setFolder(plugin.id, path: path)
                    }
                    if state != .notSet {
                        Button(L10n.t("清除")) {
                            folderProblem = nil
                            store.setFolder(plugin.id, path: nil)
                        }
                    }
                }
                .controlSize(.small)
                .settingsGlassButtons(inSheet: true)
                if let folderProblem {
                    Text(LyricPluginText.folderProblem(folderProblem))
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if state == .unavailable {
                    Text(L10n.t("文件夹无法访问"))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                Text(L10n.t("脚本可读取所选文件夹中的 .lrc、.ttml、.txt 文件，并可将内容发送至它访问的主机"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            }
        }
    }

    /// 「设置」:清单声明的设置项各一行,在这里填、改、清。凭据填过之后只显示「已设置」,值不回显。见 14 章决策 271。
    @ViewBuilder
    private func settingsCard(_ plugin: InstalledLyricPlugin) -> some View {
        let decls = plugin.meta?.settings ?? []
        if !decls.isEmpty {
            LyricPluginPanelCard(title: L10n.t("设置")) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(decls) { decl in
                    LyricPluginSettingRow(pluginID: plugin.id, decl: decl)
                }
                if decls.contains(where: \.isSecret) {
                    Text(L10n.t("凭据保存在钥匙串中，仅发送至此脚本访问的主机，不交给脚本"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            }
        }
    }

    /// 「独立来源」:用户声明这个来源的歌词是它自己的。存在设置里(`lyric_plugins.independent`),脚本和清单改不了;
    /// 停用着也能改,更新脚本后照旧。见 14 章决策 263。
    private func independentRow(_ plugin: InstalledLyricPlugin) -> some View {
        LyricPluginPanelCard(title: L10n.t("独立来源")) {
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.t("开启后可与其他歌词源互相印证，适用于歌词由它自己提供、并非转发其他歌词源的来源"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Toggle(L10n.t("独立来源"), isOn: Binding(get: { store.isIndependent(plugin.id) }, set: { store.setIndependent(plugin.id, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    private func facts(_ plugin: InstalledLyricPlugin) -> [LyricPluginFacts.Row] {
        var rows: [LyricPluginFacts.Row] = []
        let hosts = (plugin.meta?.hosts ?? []).map(LyricPluginText.host)
        if !hosts.isEmpty { rows.append(.init(label: L10n.t("访问主机"), value: hosts.joined(separator: "\n"))) }
        let provides = (plugin.meta?.provides ?? []).compactMap(LyricPluginText.provide).joined(separator: " · ")
        if !provides.isEmpty { rows.append(.init(label: L10n.t("提供的歌词类型"), value: provides)) }
        if let row = LyricPluginFacts.trackIDRow(plugin.meta?.externalIds) { rows.append(row) }
        if let row = LyricPluginFacts.peerIDRow(plugin.meta?.peerIds) { rows.append(row) }
        let limits = LyricPluginText.raisedLimits(plugin.meta?.raisedLimits ?? [], limits: plugin.meta?.limits)
        if !limits.isEmpty { rows.append(.init(label: L10n.t("限额"), value: limits.joined(separator: " · "))) }
        if let sha = plugin.meta?.sha256, !sha.isEmpty {
            rows.append(.init(label: L10n.t("校验值"), value: LyricPluginText.shortHash(sha), monospaced: true))
        }
        if let signature = LyricPluginText.signatureValue(publicKey: plugin.meta?.publicKey) {
            rows.append(.init(label: L10n.t("签名"), value: "", content: AnyView(signatureCell(signature.value, detail: signature.detail, full: signature.full))))
        } else {
            rows.append(.init(label: L10n.t("签名"), value: L10n.t("未签名")))
        }
        if let date = plugin.meta?.installedDate {
            rows.append(.init(label: L10n.t("添加时间"), value: date.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: L10n.locale))))
        }
        rows += sourceRows(plugin)
        if let row = lastCheckRow(plugin) { rows.append(row) }
        return rows
    }

    /// 「签名」一行的值:「已签名」,下面是公钥指纹的缩写,悬停看全文。
    private func signatureCell(_ value: String, detail: String, full: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 12))
            Text(verbatim: detail)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help(full)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 「上次检查」:上一次检查更新(手动的、自动的)查完的时刻和结论。有更新地址、查完过一次才有这一行;结论说的不是
    /// 现在装着的这一份(之后更新过)时只写时刻。
    private func lastCheckRow(_ plugin: InstalledLyricPlugin) -> LyricPluginFacts.Row? {
        guard store.canCheckForUpdate(plugin), let record = store.updateRecords[plugin.id], let date = record.checkedDate else { return nil }
        let when = date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: L10n.locale))
        guard let finding = record.finding(installedSHA256: plugin.meta?.sha256) else {
            return .init(label: L10n.t("上次检查"), value: when)
        }
        var tint: Color?
        switch finding {
        case .rejected, .invalid, .differentSource: tint = .orange
        default: tint = nil
        }
        return .init(label: L10n.t("上次检查"), value: LyricPluginText.updateFinding(finding), detail: when, tint: tint)
    }

    /// 「来源地址」:粘贴地址装的写那个地址,本机文件装的写「本机文件」;清单另给了更新地址时多一行「更新地址」。
    /// 「检查更新」跟在取更新的那个地址后面,两样都没有时不出。
    private func sourceRows(_ plugin: InstalledLyricPlugin) -> [LyricPluginFacts.Row] {
        let source = plugin.meta?.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let update = LyricPluginUpdate.address(meta: plugin.meta)
        var rows: [LyricPluginFacts.Row] = []
        if source.isEmpty {
            rows.append(.init(label: L10n.t("来源地址"), value: L10n.t("本机文件")))
        } else {
            rows.append(.init(label: L10n.t("来源地址"), value: "", content: AnyView(addressValue(source, plugin: update == source ? plugin : nil))))
        }
        if let update, update != source {
            rows.append(.init(label: L10n.t("更新地址"), value: "", content: AnyView(addressValue(update, plugin: plugin))))
        }
        return rows
    }

    /// 一个地址;`plugin` 给了就在后面跟一颗「检查更新」。
    private func addressValue(_ address: String, plugin: InstalledLyricPlugin?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: address)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(address)
            Spacer(minLength: 0)
            if let plugin {
                // 已经查到新版时这颗按钮写「更新…」,点了同样是重新取一次、开更新面板。
                Button(store.pendingUpdate(plugin) != nil ? L10n.t("更新…") : L10n.t("检查更新")) { store.checkForUpdate(plugin.id) }
                    .controlSize(.small)
                    .settingsGlassButtons(inSheet: true)
                    .buttonBorderShape(.capsule)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LyricPluginScrollKey: EnvironmentKey {
    static let defaultValue: @MainActor (String) -> Void = { _ in }
}

private extension EnvironmentValues {
    /// 把 `LyricPluginFittedScroll` 里带这个 id 的视图滚到顶。
    var lyricPluginScroll: @MainActor (String) -> Void {
        get { self[LyricPluginScrollKey.self] }
        set { self[LyricPluginScrollKey.self] = newValue }
    }
}

/// 高度跟着内容走、到 `maxHeight` 为止,再多就滚动。附着式面板按内容定高,里面直接放 ScrollView 会塌成最小高度,
/// 所以量出内容的高度再定框。
/// 卡片的投影(`settingsCardBackground(inSheet:)`,半径 16)要落在滚动区里面,不然被滚动区的边界齐刷刷切掉、卡间留下横带:
/// 内容四周先留出 `inset`,滚动区再用同样多的负边距扩回去,卡片位置和面板排版不变。横向扩到面板边上(面板留白 20),
/// 竖向扩到抬头和底下那排按钮跟前(面板各段间距 14),不压到它们上面。放得下时不裁,跟没有滚动区一样;要滚时上下这圈留白渐隐,
/// 常显的滚动条从右边留白里让出宽度,卡片宽度不变。见 14 章决策 288。
private struct LyricPluginFittedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle

    static var inset: EdgeInsets { EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20) }

    var body: some View {
        ScrollViewReader { reader in
            scroller.environment(\.lyricPluginScroll) { id in withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(id, anchor: .top) } }
        }
    }

    private var scroller: some View {
        let inset = Self.inset
        let limit = maxHeight + inset.top + inset.bottom
        let overflows = contentHeight > limit
        let scroller = overflows && scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return ScrollView {
            content
                .padding(EdgeInsets(top: inset.top, leading: inset.leading, bottom: inset.bottom, trailing: max(0, inset.trailing - scroller)))
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: LyricPluginContentHeightKey.self, value: proxy.size.height)
                })
        }
        .scrollClipDisabled(!overflows)
        // 放得下时遮罩比滚动区四周各大出一圈,投影照常画在外面;要滚时上下各 `inset` 渐隐,滚动条那一列不遮。
        .mask {
            ZStack {
                Rectangle().padding(-40).opacity(overflows ? 0 : 1)
                ScrollerSafeMask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: inset.top)
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: inset.bottom)
                    }
                }
                .opacity(overflows ? 1 : 0)
            }
        }
        .frame(height: min(max(contentHeight, 1), limit))
        .padding(EdgeInsets(top: -inset.top, leading: -inset.leading, bottom: -inset.bottom, trailing: -inset.trailing))
        .onPreferenceChange(LyricPluginContentHeightKey.self) { contentHeight = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
    }
}

private struct LyricPluginContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 选好的文件夹的路径:家目录写成 `~`,太长从中间省略,悬停看全;没选时是「尚未选择文件夹」。
private struct LyricPluginFolderPath: View {
    let path: String?

    var body: some View {
        if let path {
            Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
                .textSelection(.enabled)
        } else {
            Text(L10n.t("尚未选择文件夹"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

/// 详情面板「设置」卡里的一项:标题、说明、输入框和「保存」。text 项的输入框里是存着的值;凭据项填过之后只显示
/// 「已设置」和「更改…」「清除」,要改就重新输入,存着的值不读回来。
private struct LyricPluginSettingRow: View {
    let pluginID: String
    let decl: LyricPluginSettingDecl
    @ObservedObject private var store = LyricPluginStore.shared
    @State private var draft = ""
    @State private var replacing = false
    @State private var saving = false
    @State private var failure: LyricPluginStore.SettingSaveFailure?
    @FocusState private var fieldFocused: Bool

    private var saved: String { decl.isSecret ? "" : store.settings(pluginID).values[decl.name] ?? "" }
    private var filled: Bool { store.settings(pluginID).isFilled(decl) }
    private var typed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !saving && (decl.isSecret ? !typed.isEmpty : typed != saved) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LyricPluginTaggedText(tags: LyricPluginTag.shown(
                (decl.isSecret, L10n.t("凭据"), .secondary),
                (decl.isRequired && !filled, L10n.t("必填"), .orange))) {
                Text(verbatim: decl.label)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let description = decl.description, !description.isEmpty {
                Text(verbatim: description)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if decl.isSecret, filled, !replacing {
                    Text(L10n.t("已设置"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.t("更改…")) {
                        draft = ""
                        replacing = true
                    }
                    Button(L10n.t("清除")) { save(nil) }
                        .disabled(saving)
                } else {
                    Group {
                        if decl.isSecret {
                            SecureField(decl.placeholder ?? "", text: $draft).namedForAccessibility(decl.label)
                        } else {
                            TextField(decl.placeholder ?? "", text: $draft).namedForAccessibility(decl.label)
                        }
                    }
                    .focused($fieldFocused)
                    .settingsGlassTextField(inSheet: true, focused: fieldFocused)
                    .font(.system(size: 12))
                    .onSubmit { if canSave { save(draft) } }
                    // 改了输入,上一次保存的报错(太长等)当场清掉。
                    .onChange(of: draft) { failure = nil }
                    if replacing {
                        Button(L10n.t("取消")) {
                            draft = ""
                            replacing = false
                            failure = nil
                        }
                    }
                    Button(L10n.t("保存")) { save(draft) }
                        .disabled(!canSave)
                }
            }
            .controlSize(.small)
            .settingsGlassButtons(inSheet: true)
            if let failure {
                Text(failure.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
        }
        .onAppear { draft = saved }
        .onChange(of: saved) { _, value in if !decl.isSecret { draft = value } }
    }

    private func save(_ value: String?) {
        saving = true
        Task {
            failure = await store.saveSetting(pluginID, decl: decl, value: value)
            saving = false
            guard failure == nil else { return }
            replacing = false
            if decl.isSecret { draft = "" }
        }
    }
}

// MARK: - 测试

/// 详情面板里的「测试」:歌名、歌手默认填正在播放的那首,结果就地展开。测试不看开关;输出不写日志。
private struct LyricPluginTestSection: View {
    let id: String
    @ObservedObject private var store = LyricPluginStore.shared
    @State private var title = ""
    @State private var artist = ""
    @State private var running = false
    @State private var result: Result<LyricPluginTestReport, LyricPluginEngine.Failure>?
    @State private var showRequests = false
    @FocusState private var focus: Field?
    @Environment(\.lyricPluginScroll) private var scrollTo

    private enum Field { case title, artist }

    private static let scrollID = "lyric-plugin-test"

    var body: some View {
        LyricPluginPanelCard(title: L10n.t("测试")) {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 8) {
                labeled(L10n.t("歌名")) {
                    TextField(L10n.t("歌名"), text: $title)
                        .namedForAccessibility(L10n.t("歌名"))
                        .focused($focus, equals: .title)
                        .settingsGlassTextField(inSheet: true, focused: focus == .title)
                }
                labeled(L10n.t("歌手（可选）")) {
                    TextField(L10n.t("歌手（可选）"), text: $artist)
                        .namedForAccessibility(L10n.t("歌手（可选）"))
                        .focused($focus, equals: .artist)
                        .settingsGlassTextField(inSheet: true, focused: focus == .artist)
                }
                Button(L10n.t("测试")) { run() }
                    .disabled(running || title.trimmingCharacters(in: .whitespaces).isEmpty)
                    .settingsGlassButtons(inSheet: true)
            }
            .font(.system(size: 12))
            .controlSize(.small)
            if running {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("测试中…")).foregroundStyle(.secondary)
                }
                .font(.system(size: 12))
            } else if let result {
                switch result {
                case .success(let report): LyricPluginTestResultView(report: report, showRequests: $showRequests)
                case .failure: Text(L10n.t("无法运行测试")).font(.system(size: 12.5, weight: .semibold))
                }
            }
        }
        }
        // 滚动的落点比卡片高出一截:滚动区顶上那一圈是渐隐的,卡片顶贴着边会被遮淡。
        .overlay(alignment: .top) {
            Color.clear.frame(width: 1, height: 16)
                .id(Self.scrollID)
                .alignmentGuide(.top) { $0[.bottom] }
                .allowsHitTesting(false)
        }
        .onAppear {
            let now = PlaybackCoordinator.shared
            if title.isEmpty { title = now.title }
            if artist.isEmpty { artist = now.artist }
            if let report = store.debugTestReports[id] { result = .success(report) }
        }
        .onChange(of: store.debugTestReports[id]) { _, report in
            if let report { finish(.success(report)) }
        }
    }

    /// 结果排在面板最底下,出来之后滚到测试卡,不用自己往下翻。等面板按新高度排完再滚。
    private func finish(_ outcome: Result<LyricPluginTestReport, LyricPluginEngine.Failure>) {
        result = outcome
        running = false
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            scrollTo(Self.scrollID)
        }
    }

    /// 输入框正上方的标签:框里预填了正在播放的那首时占位文字看不见,靠它分清哪个框填什么。字号、颜色、跟输入框的间距
    /// 同「设置」卡里设置项的标题;两个框各占一半宽度并排,标签只排一行,放不下先缩一点再尾部省略。
    private func labeled(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
                .help(label)
            field()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func run() {
        if let report = store.debugTestReports[id] {
            finish(.success(report))
            return
        }
        running = true
        let title = title.trimmingCharacters(in: .whitespaces), artist = artist.trimmingCharacters(in: .whitespaces)
        Task {
            finish(await LyricPluginEngine.test(id: id, title: title, artist: artist))
        }
    }
}

private struct LyricPluginTestResultView: View {
    let report: LyricPluginTestReport
    @Binding var showRequests: Bool

    var body: some View {
        let text = LyricPluginTestText(report: report)
        VStack(alignment: .leading, spacing: 8) {
            Text(text.headline)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(text.headlineTint)
            if let note = text.note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let picked = text.picked {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(L10n.t("匹配结果")).foregroundStyle(.secondary)
                    Text(verbatim: picked)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(picked)
                }
                .font(.system(size: 12))
            }
            if let preview = report.lyrics?.preview, !preview.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    LyricPluginCodeBox(code: nil, detail: preview.joined(separator: "\n"))
                    Text(L10n.t("仅显示前几行"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            if !text.limits.isEmpty {
                Text(String(format: L10n.t("已达限额：%@"), text.limits))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let logs = report.logs, !logs.isEmpty, report.outcome?.status == "PLUGIN_ERROR" {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("脚本日志")).font(.system(size: 11)).foregroundStyle(.secondary)
                    LyricPluginCodeBox(code: nil, detail: logs.suffix(6).joined(separator: "\n"))
                }
            }
            if let error = text.error {
                LyricPluginCodeBox(code: error.code, detail: error.detail)
            }
            if !text.stats.isEmpty {
                Text(text.stats)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if let requests = report.requests, !requests.isEmpty {
                DisclosureGroup(isExpanded: $showRequests) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(requests.enumerated()), id: \.offset) { _, request in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: request.method ?? "GET").foregroundStyle(.secondary)
                                Text(verbatim: request.url ?? "").lineLimit(1).truncationMode(.middle).help(request.url ?? "")
                                Spacer(minLength: 4)
                                Text(verbatim: request.statusLabel)
                                    .foregroundStyle(request.error == nil ? Color.secondary : Color.orange)
                                if let ms = request.elapsedMs { Text(verbatim: "\(ms) ms").foregroundStyle(.secondary) }
                            }
                            .font(.system(size: 10.5, design: .monospaced))
                        }
                        Text(L10n.t("请求地址可能包含令牌，分享截图前请注意遮盖"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                    .padding(.top, 4)
                } label: {
                    Text(L10n.t("请求详情")).font(.system(size: 11.5))
                }
            }
        }
    }
}

/// 一份 plugin-test 输出在结果卡上的几句话。
struct LyricPluginTestText {
    let report: LyricPluginTestReport

    var status: String { report.outcome?.status ?? "" }

    var headline: String {
        switch status {
        case "FOUND":
            let lyrics = report.lyrics
            let kind = lyrics?.word == true ? L10n.t("逐字") : lyrics?.synced == true ? L10n.t("逐行") : L10n.t("纯文本")
            var parts = [L10n.t("已找到歌词"), kind]
            if let lines = lyrics?.lines, lines > 0 { parts.append(String(format: L10n.t("%@ 行"), lines.formatted())) }
            return parts.joined(separator: " · ")
        case "INSTRUMENTAL": return L10n.t("此歌曲被标记为纯音乐")
        case "NOT_FOUND": return L10n.t("未找到此歌曲")
        case "NO_LYRICS": return L10n.t("已找到此歌曲，但该歌曲无歌词")
        case "SKIPPED": return L10n.t("脚本已跳过此歌曲")
        case "PLUGIN_ERROR": return L10n.t("脚本运行出错")
        case "RATE_LIMITED": return L10n.t("服务已限制请求频率")
        case "NEEDS_SETUP": return L10n.t("脚本尚未完成配置")
        case "AUTH_FAILED": return L10n.t("服务拒绝了脚本的凭据")
        case "TIMEOUT":
            let secs = max(1, Int(((Double(report.elapsedMs ?? 0)) / 1000).rounded()))
            return String(format: L10n.t("查询超时（%@ 秒）"), secs.formatted())
        case "UNAVAILABLE": return L10n.t("无法连接到服务")
        case "BAD_RESPONSE": return L10n.t("服务的响应格式不符合脚本预期")
        default: return L10n.t("无法运行测试")
        }
    }

    var headlineTint: Color {
        switch report.kind {
        case .found: return .primary
        case .notFound: return .primary
        case .limited: return .orange
        case .failed: return status.isEmpty ? .red : .orange
        }
    }

    var note: String? {
        switch status {
        case "NOT_FOUND":
            guard report.itemTotal > 0 else { return L10n.t("服务未返回任何结果") }
            let head = String(format: L10n.plural("返回 %@ 条结果，均未通过校验", count: report.itemTotal), report.itemTotal.formatted())
            let reasons = report.rejectionCounts.compactMap { item -> String? in
                let format: String
                switch item.reason {
                case "title": format = L10n.t("歌名不符 %@")
                case "artist": format = L10n.t("歌手不符 %@")
                case "version": format = L10n.t("版本不符 %@")
                case "language": format = L10n.t("语言不符 %@")
                case "duration": format = L10n.t("时长不符 %@")
                default: return nil
                }
                return String(format: format, item.count.formatted())
            }
            return reasons.isEmpty ? head : String(format: L10n.t("%1$@：%2$@"), head, reasons.joined(separator: " · "))
        case "RATE_LIMITED":
            var parts: [String] = []
            if let secs = report.outcome?.retryAfterSecs, secs > 0 { parts.append(String(format: L10n.t("需等待 %@ 秒"), secs.formatted())) }
            if report.cooldown?.active == true, let ms = report.cooldown?.remainingMs {
                parts.append(String(format: L10n.t("冷却中，剩余 %@ 秒"), max(1, (ms + 999) / 1000).formatted()))
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case "NEEDS_SETUP": return L10n.t("请按脚本说明填写地址或令牌")
        case "AUTH_FAILED": return L10n.t("请检查令牌或账号")
        case "":
            guard let issue = report.errors?.first else { return nil }
            if issue.code == "sha256_mismatch" { return L10n.t("脚本文件已被修改，未加载") }
            return LyricPluginValidationText.failure(issue: issue).subtitle ?? LyricPluginValidationText.failure(issue: issue).title
        default: return nil
        }
    }

    var picked: String? {
        guard ["FOUND", "INSTRUMENTAL", "NO_LYRICS"].contains(status), let p = report.picked else { return nil }
        var text = [p.title, p.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        if let secs = p.durationSecs, secs > 0 {
            let total = Int(secs.rounded())
            text += String(format: " · %d:%02d", total / 60, total % 60)
        }
        return text.isEmpty ? nil : text
    }

    var limits: String {
        (report.limitsHit ?? []).map(LyricPluginText.limitHit).joined(separator: L10n.t("、"))
    }

    var error: (code: String, detail: String?)? {
        guard status.isEmpty, let issue = report.errors?.first else { return nil }
        return ([issue.stage, issue.code].joined(separator: " · "), issue.detail)
    }

    var stats: String {
        guard !status.isEmpty else { return "" }
        var parts: [String] = []
        let searches = report.searches?.count ?? 0
        if searches > 0 { parts.append(String(format: L10n.plural("搜索 %@ 次", count: searches), searches.formatted())) }
        if report.itemTotal > 0 {
            parts.append(String(format: L10n.t("返回 %1$@ 条结果，%2$@ 条通过校验"),
                                report.itemTotal.formatted(), report.acceptedTotal.formatted()))
        }
        if let count = report.requestCount, count > 0 { parts.append(String(format: L10n.plural("%@ 个请求", count: count), count.formatted())) }
        if let ms = report.elapsedMs {
            parts.append(String(format: L10n.t("%@ 秒"), (Double(ms) / 1000).formatted(.number.precision(.fractionLength(1)).locale(L10n.locale))))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 校验结果的文案

enum LyricPluginValidationText {
    struct Failure: Equatable {
        var title: String
        var subtitle: String?
        var code: String?
        var detail: String?
    }

    static func failure(_ validation: LyricPluginValidation) -> Failure {
        guard let issue = validation.errors.first else { return Failure(title: L10n.t("脚本无法加载")) }
        return failure(issue: issue)
    }

    static func failure(issue: LyricPluginIssue) -> Failure {
        let code = [issue.stage, issue.code, issue.field == issue.code ? nil : issue.field].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        var out = Failure(title: L10n.t("脚本清单有一项不符合规范"), code: code, detail: issue.detail)
        switch (issue.stage, issue.code) {
        case ("host", let c):
            out.title = L10n.t("暂时无法添加脚本")
            if c == "host_unavailable" {
                out.subtitle = L10n.t("当前版本的 Lyrimuse 缺少脚本运行组件")
            } else if c.hasPrefix("sandbox_") {
                out.subtitle = L10n.t("无法在沙箱中运行脚本，出于安全考虑不予加载")
            } else if c == "launch_failed" || c == "handshake_failed" {
                out.subtitle = L10n.t("脚本进程启动失败")
            } else {
                out.subtitle = L10n.t("脚本进程意外退出")
            }
        case ("load", let c):
            out.title = L10n.t("脚本无法加载")
            if c == "SYNTAX_ERROR" {
                out.subtitle = L10n.t("脚本存在语法错误")
            } else if c == "BAD_EXPORTS" || (issue.detail ?? "").contains("does not export lyrics.search") {
                out.subtitle = L10n.t("脚本未导出 lyrics.search")
            } else if issue.limit == "memory" {
                out.subtitle = L10n.t("加载时内存占用过高")
            } else if issue.detail == "no response" {
                out.subtitle = L10n.t("加载超时")
            } else {
                out.subtitle = L10n.t("脚本初始化出错")
            }
        case ("file", "file_size"), ("manifest", "file_size"):
            out.title = L10n.t("无法读取此文件")
            out.subtitle = String(format: L10n.t("文件大小超过 %@"), ByteCountFormatter.string(fromByteCount: 512 << 10, countStyle: .binary))
        case ("file", "encoding"), ("manifest", "encoding"):
            out.title = L10n.t("无法读取此文件")
            out.subtitle = L10n.t("文件不是 UTF-8 编码的文本")
        case ("file", _), ("usage", _):
            out.title = L10n.t("无法读取此文件")
        case ("manifest", "header"):
            out.title = L10n.t("此文件不是 Lyrimuse 歌词来源脚本")
            out.subtitle = L10n.t("文件开头缺少 @lyrimuse-plugin 清单注释")
        case ("manifest", "json"):
            out.subtitle = L10n.t("清单注释不是有效的 JSON")
        case ("manifest", "api_version"):
            let quoted = quotedValues(issue.detail ?? "")
            if quoted.count >= 2, !quoted[1].isEmpty {
                out.title = L10n.t("此脚本适用于其他版本的实验接口")
                out.subtitle = String(format: L10n.t("脚本要求接口版本 %1$@，当前版本的 Lyrimuse 为 %2$@"), quoted[1], quoted[0])
            }
        case ("manifest", "min_lyrimuse"):
            if (issue.detail ?? "").hasPrefix("needs Lyrimuse") { out.title = L10n.t("此脚本需要更高版本的 Lyrimuse") }
        case ("manifest", "hosts_private_port"):
            out.subtitle = L10n.t("本机或局域网主机须指定端口")
        case ("install", "sha256_mismatch"):
            out.title = L10n.t("脚本文件已被修改，未加载")
        case (LyricPluginSigning.validateStage, let c):
            out.title = L10n.t("脚本签名验证未通过")
            out.subtitle = c == LyricPluginSigning.validateMissingCode ? L10n.t("清单声明了公钥，但文件末尾缺少签名行")
                : L10n.t("签名与脚本内容或清单中的公钥不符")
        default:
            break
        }
        return out
    }

    /// 清单警告一条一句;不认识的警告不显示。
    static func warning(_ issue: LyricPluginIssue) -> String? {
        switch issue.code {
        case "provides_unbacked":
            guard let what = quotedValues(issue.detail ?? "").first, let name = LyricPluginText.provide(what) else { return nil }
            return String(format: L10n.t("清单声明提供%@，但脚本中未找到对应输出"), name)
        case "unknown_field", "unknown_limit":
            return String(format: L10n.t("清单包含无法识别的字段，已忽略：%@"), issue.field ?? "")
        case "unknown_external_id":
            let key = quotedValues(issue.detail ?? "").first ?? ""
            return String(format: L10n.t("清单包含无法识别的字段，已忽略：%@"), key.isEmpty ? (issue.field ?? "") : "externalIds." + key)
        default:
            return nil
        }
    }

    /// 引擎英文说明里用双引号括起来的值,按出现次序。
    static func quotedValues(_ text: String) -> [String] {
        var out: [String] = []
        var current: String?
        for ch in text {
            if ch == "\"" {
                if let value = current { out.append(value); current = nil } else { current = "" }
            } else if current != nil {
                current?.append(ch)
            }
        }
        return out
    }
}

// MARK: - 取宿主窗口

/// 删除确认的 NSAlert 要挂在设置窗口上。
private struct LyricPluginWindowCapture: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(nsView.window) }
    }
}
