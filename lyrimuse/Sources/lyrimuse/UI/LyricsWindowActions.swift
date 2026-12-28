import LyrimuseCore
import SwiftUI

// 歌词窗口右下角「搜索歌词 / 重新自动匹配 / 用外部编辑器改歌词」三颗图标,和它们上方那句说明(07 章决策 112);
// 完整尺寸左栏有封面卡时,箭头弹出的小菜单里多一项「动态封面」开关(07 章决策 223)。
// 状态都放在下面两个单例里,只有胶囊和说明条订阅:重新匹配跑着时进度一直在变,不能让整扇窗跟着重估。

/// 右下那排按钮发起的动作说的那一句(重新匹配的结论、外部编辑器的回执),几秒后自己收掉。引擎给了 undo_id 时那一句带「撤销」,
/// 停 `LyricsEditUndo.offerSeconds`;别的一句顶掉它、换歌、关窗都作废(见 11 章决策 178)。
@MainActor
final class LyricsWindowActionNotes: ObservableObject {
    static let shared = LyricsWindowActionNotes()

    enum Tone {
        case info, success, warning, failure
    }

    struct Note: Equatable, Identifiable {
        let id = UUID()
        /// 说的是哪一首;已经换了歌时这一句前面带上歌名。
        let title: String
        let text: String
        let symbol: String
        let tint: Color
    }

    /// 那一句上「撤销」撤的那一笔。
    struct Undo {
        let id: String
        /// 撤销成功之后要做的(单曲偏移搬回去、外部编辑器按放回去的那份重新对齐)。
        var undone: (@MainActor () -> Void)?
    }

    @Published private(set) var note: Note?
    /// 只对此刻的 `note` 有效;post 一句新的就换掉。
    @Published private(set) var undo: Undo?
    @Published private(set) var undoing = false

    private init() {}

    func post(title: String, text: String, symbol: String, tint: Color, seconds: Double, undo: Undo? = nil) {
        let note = Note(title: title, text: text, symbol: symbol, tint: tint)
        self.note = note
        self.undo = undo
        let shown = undo == nil ? seconds : max(seconds, LyricsEditUndo.offerSeconds)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(shown))
            guard let self, self.note?.id == note.id, !self.undoing else { return }
            self.note = nil
            self.undo = nil
        }
        guard let undo else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LyricsEditUndo.offerSeconds))
            guard let self, self.undo?.id == undo.id, !self.undoing else { return }
            self.undo = nil
        }
    }

    func post(_ tone: Tone, title: String, text: String, undo: Undo? = nil) {
        switch tone {
        case .info: post(title: title, text: text, symbol: "info.circle", tint: .secondary, seconds: 6, undo: undo)
        case .success: post(title: title, text: text, symbol: "checkmark.circle.fill", tint: .green, seconds: 6, undo: undo)
        case .warning: post(title: title, text: text, symbol: "exclamationmark.circle.fill", tint: .orange, seconds: 10, undo: undo)
        case .failure: post(title: title, text: text, symbol: "exclamationmark.triangle.fill", tint: .orange, seconds: 10, undo: undo)
        }
    }

    /// 「撤销」作废(换歌、关窗),那一句照留。
    func dropUndo() {
        if undo != nil, !undoing { undo = nil }
    }

    /// 「撤销」:引擎核对那一笔之后没被动过,原样放回(见 11 章决策 177、178);成功说「已撤销」,失败说原因。
    func performUndo() async {
        guard let undo, !undoing, let title = note?.title else { return }
        undoing = true
        let result = await EnrichCacheStore.shared.undoEdit(undoID: undo.id)
        undoing = false
        self.undo = nil
        guard result.ok else {
            post(.failure, title: title, text: LyricsEditUndo.failureText(result))
            return
        }
        undo.undone?()
        post(.success, title: title, text: L10n.t("已撤销"))
    }

    /// 快捷键回声(`GlobalHotkeys.flashHint`):不带歌名,`seconds` 秒后收掉。见 07 章决策 132。
    func flashHint(_ text: String, symbol: String, seconds: Double) {
        post(title: "", text: text, symbol: symbol, tint: .secondary, seconds: seconds)
    }

    func dismiss() {
        guard !undoing else { return }
        note = nil
        undo = nil
    }
}

/// 歌词窗口此刻能不能显示快捷键回声:有一扇开着、看得见(被整扇盖住、最小化不算)就算。完整那扇和迷你面板各有一份
/// controller,各报各的,关窗只撤自己那一条;设置页预览那份不报。见 07 章决策 132。
@MainActor
enum LyricsWindowHintSurface {
    /// 报了「看得见」的 controller。弱引用:controller 放掉了就自动不算。
    private static let visibleOwners = NSHashTable<AnyObject>.weakObjects()

    static var visible: Bool { !visibleOwners.allObjects.isEmpty }

    static func report(_ visible: Bool, from owner: AnyObject) {
        if visible { visibleOwners.add(owner) } else { visibleOwners.remove(owner) }
    }
}

/// 箭头往上弹的那颗小菜单开没开、有几项。胶囊开关它、报项数,说明条据此往上让开。
@MainActor
final class LyricsWindowActionMenu: ObservableObject {
    static let shared = LyricsWindowActionMenu()

    @Published var isOpen = false
    /// 菜单里有没有「动态封面」那一项(左栏封面卡在时才有)。
    @Published var showsMotionCover = false

    /// 菜单开着时说明条往上让的高度:每项 30、项间 2、上下内边距各 3、跟胶囊之间 8。
    var captionLift: CGFloat {
        guard isOpen else { return 0 }
        return showsMotionCover ? 76 : 44
    }

    private init() {}
}

/// 歌词窗口里那颗「重新自动匹配」:绑在点下去那一刻在放的那首(缓存 key),跟歌词管理、搜索面板同一个
/// `LyricsRematchRunner`。手动改过、标了纯音乐、调过单曲时间轴的先问一句。
@MainActor
final class LyricsWindowRematch: ObservableObject {
    static let shared = LyricsWindowRematch()

    struct Round: Equatable {
        let id: String
        let key: String
        let title: String
        var done = 0
        var total = 0
    }

    struct Confirm: Equatable, Identifiable {
        let id = UUID()
        let key: String
        let title: String
        let reasons: [String]
    }

    @Published private(set) var round: Round?
    /// 要先确认的那一轮;胶囊上的确认框绑它。
    @Published var confirm: Confirm?

    private init() {}

    /// 在跑就叫停;没在跑就对当前这首开一轮(要确认的先确认)。
    func toggle() {
        if let round {
            stop(round)
            return
        }
        guard let target = prepare() else { return }
        if target.reasons.isEmpty {
            start(key: target.key, title: target.title)
        } else {
            confirm = target
        }
    }

    /// 当前这首开一轮之前要先确认什么(`reasons` 为空 = 不用确认);查不到条目时发一句说明、返回 nil。
    /// 菜单栏面板也走这里,它在面板里行内确认,不经 `confirm`(那个绑着歌词窗口里的确认框)。
    func prepare() -> Confirm? {
        let playback = PlaybackCoordinator.shared
        let title = playback.title
        guard !title.isEmpty else { return nil }
        guard let stored = EnrichCacheReader.storedEntry(artist: playback.artist, title: title, album: playback.album) else {
            // 歌词库正在重读时查不到不代表没有记录。
            if EnrichCacheReader.isCurrent {
                LyricsWindowActionNotes.shared.post(.warning, title: title,
                                                    text: L10n.t("歌词库中尚无这首歌曲的记录，可先通过「搜索歌词」查找"))
            } else {
                EnrichCacheReader.refreshIfNeeded()
                LyricsWindowActionNotes.shared.post(.info, title: title, text: L10n.t("歌词库正在刷新，请稍后重试"))
            }
            return nil
        }
        var reasons: [String] = []
        if stored.manualLyrics {
            reasons.append(L10n.t("这首歌曲的歌词经过手动修改或选定，更换后将被覆盖"))
        }
        if stored.instrumental {
            reasons.append(L10n.t("这首歌曲已标为纯音乐，找到歌词后将取消该标记"))
        } else if playback.trackLyricsOffsetMs != 0 {
            reasons.append(String(format: L10n.t("这首歌曲调整过歌词时间轴（%@），更换歌词后该校准可能失效"),
                                  AppSettings.signedSeconds(ms: playback.trackLyricsOffsetMs) + "s"))
        }
        return Confirm(key: stored.key, title: title, reasons: reasons)
    }

    func start(key: String, title: String) {
        guard round == nil else { return }
        let id = UUID().uuidString
        round = Round(id: id, key: key, title: title)
        Task {
            let line = await LyricsRematchRunner.run(key: key, id: id, isCurrent: { round?.id == id }) { done, total in
                guard var progress = round, progress.id == id, progress.done != done || progress.total != total else { return }
                progress.done = done
                progress.total = total
                round = progress
            }
            guard let line, round?.id == id else { return }
            round = nil
            if LyricsRematchRunner.rewroteLyrics(line) { PlaybackCoordinator.shared.refreshLyricsForCurrentTrack() }
            // 这一轮改了歌词选择时引擎在结论里给 undo_id,那一句带「撤销」。
            let undo = LyricsRematch.undoID(of: LyricsRematch.current, id: id).map { LyricsWindowActionNotes.Undo(id: $0) }
            LyricsWindowActionNotes.shared.post(
                title: title, text: LyricsRematchRunner.text(line), symbol: LyricsRematchRunner.icon(line.tone),
                tint: LyricsRematchRunner.tint(line.tone), seconds: line.tone == .changed ? 6 : 10, undo: undo)
        }
    }

    private func stop(_ round: Round) {
        LyricsRematch.cancel(id: round.id)
        self.round = nil
        LyricsWindowActionNotes.shared.post(.info, title: round.title, text: L10n.t("已停止重新匹配"))
    }
}

/// 控制条上「动态封面」那一格拨的开关:就是设置里「动态封面」那个总开关(`np:motionCoverEnabled`)。
/// PlaybackCoordinator 订阅着它,关掉当场撤下动态封面、退回静态封面,打开当场重算。
@MainActor
enum LyricsWindowMotionCover {
    static func set(_ on: Bool) {
        AppSettings.shared.motionCoverEnabled = on
    }

    static func toggle() {
        set(!AppSettings.shared.motionCoverEnabled)
    }
}

/// 三颗图标的胶囊,摆在翻译钮左边。只有图标,意思靠悬停提示和辅助功能名称。
struct LyricsWindowActionsCapsule: View {
    let onArtwork: Bool
    /// 广告、电台串场这类不是一首歌的时候三颗都不能点。
    let enabled: Bool
    let onSearch: () -> Void
    /// 「控件大小」的倍数(`LyricsWindowControlScale.factor(percent:)`),图标、格子、胶囊高一起放大。
    var scale: CGFloat = 1
    /// 左栏封面卡在不在(动态封面只在那张卡上播)。在就在箭头弹出的小菜单里摆「动态封面」那一项,这首有没有动态封面都摆:
    /// 开关关着时判不出这首有没有,按有没有藏的话一关就再也打不开。
    var showsMotionCover = false
    @ObservedObject private var rematch = LyricsWindowRematch.shared
    @ObservedObject private var menu = LyricsWindowActionMenu.shared
    /// 指针在箭头上 / 在弹出的小菜单上。两处都离开一会儿才收,从箭头往上挪到菜单的半路不收。
    @State private var overArrow = false
    @State private var overMenu = false
    @State private var hoverTask: Task<Void, Never>?

    private var iconColor: Color { onArtwork ? .white.opacity(0.9) : .primary.opacity(0.75) }
    private var rim: Color { onArtwork ? Color.white.opacity(0.28) : Color.primary.opacity(0.10) }

    var body: some View {
        HStack(spacing: 2) {
            slot(symbol: "magnifyingglass", label: L10n.t("搜索歌词…"), shortcut: "f", action: onSearch)
                // 自动匹配在飞时不开搜索面板:在面板里采纳的那份会让这一轮作废,结论跟面板里的回声说的不是一件事。
                .disabled(rematch.round != nil)
            rematchSlot
            arrowSlot
        }
        .padding(.horizontal, 3)
        .frame(height: 36 * scale)
        .clearGlassCapsule(rim: rim)
        // 小菜单挂在胶囊外面(挂进去就是玻璃套玻璃,采样不到背景),右缘对齐胶囊,正好居中在箭头上方。
        .overlay(alignment: .bottomTrailing) {
            if menu.isOpen {
                menuPanel
                    .offset(y: -36 * scale)
                    .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottom)))
            }
        }
        // ⌘E 不用先打开小菜单。
        .background {
            Button("", action: openEditor)
                .keyboardShortcut("e", modifiers: .command)
                .opacity(0)
                .focusable(false)
                .accessibilityHidden(true)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onDisappear { menu.isOpen = false }
        .onAppear { menu.showsMotionCover = showsMotionCover }
        .onChange(of: showsMotionCover) { _, shows in menu.showsMotionCover = shows }
        .alert(rematch.confirm.map { String(format: L10n.t("重新匹配《%@》的歌词？"), $0.title) } ?? "",
               isPresented: Binding(get: { rematch.confirm != nil }, set: { if !$0 { rematch.confirm = nil } }),
               presenting: rematch.confirm) { confirm in
            Button(L10n.t("重新自动匹配")) { rematch.start(key: confirm.key, title: confirm.title) }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: { confirm in
            Text(confirm.reasons.joined(separator: "\n"))
        }
    }

    private func slot(symbol: String, label: String, shortcut: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14 * scale, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 30 * scale, height: 30 * scale)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .help(label)
        .accessibilityLabel(label)
        .keyboardShortcut(shortcut, modifiers: .command)
    }

    /// 第三格是个朝上的箭头:指针停上去一会儿、或点一下,往上弹出一颗小菜单(「动态封面」开关、「用外部编辑器改歌词」),
    /// 箭头转成朝下;再点一下收起。
    private var arrowSlot: some View {
        // 左栏「⋯」那颗叫「更多」,这里别重名,旁白里分不出是哪一颗。
        let label = menu.isOpen ? L10n.t("收起") : L10n.t("更多歌词操作")
        return Button {
            setMenu(!menu.isOpen)
        } label: {
            Image(systemName: "chevron.up")
                .font(.system(size: 14 * scale, weight: .semibold))
                .foregroundStyle(iconColor)
                .rotationEffect(.degrees(menu.isOpen ? 180 : 0))
                .frame(width: 30 * scale, height: 30 * scale)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .help(label)
        .accessibilityLabel(label)
        .onHover { inside in
            overArrow = inside
            hoverChanged()
        }
    }

    private var menuPanel: some View {
        VStack(spacing: 2) {
            // 拨完不收菜单:图标当场换成另一态,一眼看得出拨成了什么。
            if showsMotionCover {
                LyricsWindowMotionCoverSlot(iconColor: iconColor, scale: scale)
            }
            Button {
                setMenu(false)
                openEditor()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 14 * scale, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 30 * scale, height: 30 * scale)
                    .contentShape(Circle())
            }
            .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
            .help(L10n.t("在外部编辑器中编辑歌词"))
            .accessibilityLabel(L10n.t("在外部编辑器中编辑歌词"))
        }
        .padding(3)
        .clearGlassCapsule(rim: rim)
        // 菜单跟胶囊之间那 8pt 也算菜单的悬停区,指针从箭头往上挪时不会半路收掉。
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onHover { inside in
            overMenu = inside
            hoverChanged()
        }
    }

    /// 指针在箭头上停 0.15 秒才弹(只是路过不弹);箭头和菜单都离开 0.3 秒才收。
    private func hoverChanged() {
        hoverTask?.cancel()
        if overArrow || overMenu {
            guard overArrow, !menu.isOpen, enabled else { return }
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, overArrow else { return }
                setMenu(true)
            }
        } else if menu.isOpen {
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, !overArrow, !overMenu else { return }
                setMenu(false)
            }
        }
    }

    private func setMenu(_ open: Bool) {
        if !open { overMenu = false }
        withAnimation(.easeOut(duration: 0.15)) { menu.isOpen = open }
    }

    private func openEditor() {
        let playback = PlaybackCoordinator.shared
        LyricsExternalEditor.shared.open(artist: playback.artist, title: playback.title, album: playback.album)
    }

    /// 跑着时换成进度圈 + 停止方块,再点一下叫停。
    private var rematchSlot: some View {
        let label = rematch.round == nil ? L10n.t("重新自动匹配") : L10n.t("停止重新匹配")
        return Button { rematch.toggle() } label: {
            Group {
                if let round = rematch.round {
                    ZStack {
                        Circle().stroke(iconColor.opacity(0.25), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: round.total > 0 ? max(0.08, CGFloat(round.done) / CGFloat(round.total)) : 0.08)
                            .stroke(iconColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "stop.fill")
                            .font(.system(size: 7 * scale, weight: .bold))
                            .foregroundStyle(iconColor)
                    }
                    .frame(width: 17 * scale, height: 17 * scale)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .foregroundStyle(iconColor)
                }
            }
            .frame(width: 30 * scale, height: 30 * scale)
            .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .help(label)
        .accessibilityLabel(label)
        .keyboardShortcut("r", modifiers: .command)
    }
}

/// 小菜单里「动态封面」那一项:开着是 `livephoto`,关着是带斜杠、调暗的 `livephoto.slash`。单独成一个视图订阅设置,
/// 别的设置变了不连带整颗胶囊重估。
private struct LyricsWindowMotionCoverSlot: View {
    let iconColor: Color
    let scale: CGFloat
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let on = settings.motionCoverEnabled
        let label = on ? L10n.t("关闭动态封面") : L10n.t("开启动态封面")
        Button { LyricsWindowMotionCover.toggle() } label: {
            Image(systemName: on ? "livephoto" : "livephoto.slash")
                .font(.system(size: 14 * scale, weight: .semibold))
                .foregroundStyle(on ? iconColor : iconColor.opacity(0.55))
                .frame(width: 30 * scale, height: 30 * scale)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(pressScale: 0.9))
        .help(label)
        .accessibilityLabel(label)
    }
}

/// 胶囊上方那句:重新匹配跑着时是进度,跑完是结论;「听声音对齐」的进度和结论;外部编辑器的回执。点一下收掉。
struct LyricsWindowActionCaption: View {
    /// 窗口此刻在放的那首;说明说的是别的歌(换了歌)时前面带《歌名》。
    let currentTitle: String
    let onArtwork: Bool
    @ObservedObject private var rematch = LyricsWindowRematch.shared
    @ObservedObject private var notes = LyricsWindowActionNotes.shared
    @ObservedObject private var menu = LyricsWindowActionMenu.shared
    @ObservedObject private var aligner = SongLyricsAligner.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let round = rematch.round {
                row(text: titled(round.title, round.total > 0
                                 ? String(format: L10n.t("正在重新匹配…（%1$@/%2$@）"), "\(round.done)", "\(round.total)")
                                 : L10n.t("正在重新匹配…"))) {
                    ProgressView().controlSize(.small)
                }
            } else if let text = SongAlignText.caption(aligner.status, pack: aligner.pack) {
                row(text: text) {
                    SongAlignCaptionIcon(status: aligner.status)
                } trailing: {
                    SongAlignCaptionButton(aligner: aligner)
                }
                .onTapGesture { aligner.dismissResult() }
            } else if let note = notes.note {
                row(text: titled(note.title, note.text)) {
                    Image(systemName: note.symbol).foregroundStyle(note.tint)
                } trailing: {
                    if notes.undo != nil {
                        LyricsEditUndoButton(disabled: notes.undoing || rematch.round != nil) {
                            Task { await notes.performUndo() }
                        }
                    }
                }
                .onTapGesture { notes.dismiss() }
            }
        }
        // 换了歌,那一句说的那首不能再撤。
        .onChange(of: currentTitle) { _, _ in notes.dropUndo() }
        .animation(.easeOut(duration: 0.15), value: rematch.round == nil)
        .animation(.easeOut(duration: 0.15), value: notes.note?.id)
        .animation(.easeOut(duration: 0.15), value: aligner.status)
        // 箭头弹出的小菜单开着时让到它上面去。
        .padding(.bottom, menu.captionLift)
        .animation(.easeOut(duration: 0.15), value: menu.isOpen)
    }

    private func titled(_ title: String, _ text: String) -> String {
        title.isEmpty || title == currentTitle ? text : String(format: L10n.t("《%1$@》：%2$@"), title, text)
    }

    private func row<Icon: View>(text: String, @ViewBuilder icon: () -> Icon) -> some View {
        row(text: text, icon: icon) { EmptyView() }
    }

    private func row<Icon: View, Trailing: View>(text: String, @ViewBuilder icon: () -> Icon,
                                                 @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            icon()
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            // 迷你面板从不是 key,玻璃按钮跟着窗口走就一直画成没激活的淡字。
            trailing().environment(\.controlActiveState, .key)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .lyricsWindowFloatingPanelBackground(cornerRadius: 12, compact: true)
        .environment(\.colorScheme, onArtwork ? .dark : colorScheme)
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }
}
