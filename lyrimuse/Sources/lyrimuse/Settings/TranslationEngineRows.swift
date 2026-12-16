import LyrimuseCore
import SwiftUI

extension TranslationEngine {
    /// 品牌名照各家自己的写法。
    var displayName: String {
        switch self {
        case .apple: return L10n.t("Apple 翻译")
        case .microsoft: return TranslationService.microsoft.displayName
        case .deepl: return TranslationService.deepl.displayName
        case .niutrans: return TranslationService.niutrans.displayName
        case .google: return TranslationService.google.displayName
        case .bergamot: return "Bergamot"
        case .mymemory: return "MyMemory"
        }
    }
}

extension TranslationEngineList.Reach {
    /// 「无译文时自动翻译」的副标题:歌词会不会发到网上、先走哪边。设置页和菜单栏面板共用。
    var summary: String {
        switch self {
        case .none: return L10n.t("未开启任何翻译来源")
        case .localOnly: return L10n.t("只在本机翻译")
        case .localFirst: return L10n.t("优先在本机翻译，无法翻译时再联网翻译")
        case .online: return L10n.t("歌词会发给联网翻译")
        }
    }
}

/// 设置 › 歌词 › 语言 › 译文:翻译来源列表。每行一把拖动把手、序号、名字、「本机 / 联网」、开关和上下箭头;能填密钥的几家多一颗
/// 钥匙按钮,密钥在这一行正下方展开填。必须填密钥的没填时点开关不打开,展开密钥那几行并把光标放进输入框;Google 的密钥可选,开关照常。
/// Apple 翻译开着时它下面挂「翻译语言包」,Bergamot 开着时它下面挂「Bergamot 翻译模型」。
///
/// 拖拽的几何跟歌词来源的顺序列表同一套(Core `ReorderDrag`):行中线和指针位移都在这个列表的命名坐标空间里量,开拖那一刻
/// 一次性快照。一行连同上面的分隔线和下面挂着的几段是一个整体(`unit`),一起量、一起挪;各段高矮不一,让位挪被拖那一段的高度,
/// 不按邻行中线差挪(见 10 章决策 98)。
struct TranslationEngineRows: View {
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var model = TranslationServiceModel.shared
    @State private var drag: DragState?
    @State private var rowFrames: [TranslationEngine: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "translation-engine-list"

    private struct DragState {
        var source: Int
        var target: Int
        var translation: CGFloat
        var rowMidYs: [CGFloat]
        /// 被拖那一段的高度(含它上面的分隔线),被越过的各段挪这么多。
        var sourceSpan: CGFloat
    }

    private var keyPanel: TranslationService? { model.preview?.service ?? model.expanded }

    var body: some View {
        let engines = features.visibleTranslationEngines
        VStack(spacing: 0) {
            SettingsRow(icon: "list.number", title: L10n.t("翻译来源"), subtitle: L10n.t("从上到下依次尝试")) {
                EmptyView()
            }
            VStack(spacing: 0) {
                ForEach(Array(engines.enumerated()), id: \.element) { index, engine in
                    unit(engine, index: index, engines: engines)
                }
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(TranslationEngineFramesKey.self) { rowFrames = $0 }
            .onChange(of: engines.count) { _, _ in drag = nil }
        }
        // 引擎写和删状态文件都不在 SwiftUI 的观察体系里,这几行在屏上时定时重读。
        .task {
            while !Task.isCancelled {
                model.refreshStatus()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /// 一行和挂在它下面的几段。拖动时整段跟着走;下面几段别放到 ForEach 外面,放在外面就不在这一行正下方了。
    private func unit(_ engine: TranslationEngine, index: Int, engines: [TranslationEngine]) -> some View {
        let isDragged = drag?.source == index
        let offset: CGFloat = {
            guard let drag else { return 0 }
            if isDragged { return drag.translation }
            return ReorderDrag.displacement(row: index, source: drag.source, target: drag.target, sourceSpan: drag.sourceSpan)
        }()
        return VStack(spacing: 0) {
            CardDivider()
            row(engine, index: index, engines: engines)
            if let service = engine.keyService, keyPanel == service {
                CardDivider()
                TranslationServiceKeyPanel(service: service)
            }
            attachment(engine)
        }
        .offset(y: offset)
        .scaleEffect(isDragged ? 1.015 : 1)
        .zIndex(isDragged ? 1 : 0)
        .animation(isDragged || reduceMotion ? nil : .easeOut(duration: 0.15), value: drag?.target)
        // 放在 .offset 之后,量到的才是静止位置。
        .background(GeometryReader { geo in
            Color.clear.preference(key: TranslationEngineFramesKey.self, value: [engine: geo.frame(in: .named(Self.space))])
        })
    }

    /// 只给本机那两家下载入口,这一家关着时不显示。
    ///
    /// 系统翻译按语言分别下载语言包,下载弹窗只有 SwiftUI 的 `.translationTask` 建出来的 session 才有权拉起,
    /// 引擎那个无界面子进程刻意不碰,所以入口必须在设置里。闸是 macOS 15:`LanguageAvailability` 与 `.translationTask`
    /// 15 起就有,端上翻译在 15…25 上同样能跑。
    @ViewBuilder
    private func attachment(_ engine: TranslationEngine) -> some View {
        switch engine {
        case .apple:
            if #available(macOS 15.0, *), features.isTranslationEngineOn(.apple) {
                CardDivider()
                LanguagePackSection()
            }
        case .bergamot:
            if BergamotModelStore.isAvailable, features.isTranslationEngineOn(.bergamot) {
                CardDivider()
                BergamotModelSection()
            }
        default:
            EmptyView()
        }
    }

    private func row(_ engine: TranslationEngine, index: Int, engines: [TranslationEngine]) -> some View {
        let on = features.isTranslationEngineOn(engine)
        return SettingsRawRow {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .environment(\.locale, Locale(identifier: "en"))
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
                    .help(L10n.t("拖动调整顺序"))
                    .accessibilityLabel(L10n.t("拖动调整顺序"))
                    .gesture(dragGesture(index: index, engines: engines))
                Text("\(index + 1)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 14, alignment: .trailing)
                Text(engine.displayName)
                    .font(.system(size: 12.5))
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                SettingsTagBadge(text: engine.isLocal ? L10n.t("本机") : L10n.t("联网"))
                if on, let service = engine.keyService, let failure = model.rejection(service) {
                    let text = failure.text(for: service)
                    Text(verbatim: text)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(text)
                }
                Spacer(minLength: 4)
                if let service = engine.keyService {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { model.toggleKeyPanel(service) }
                    } label: {
                        Image(systemName: "key")
                    }
                    .buttonStyle(.glassIcon(isOpen: keyPanel == service))
                    .help("API Key")
                    .accessibilityLabel("\(engine.displayName) API Key")
                }
                Toggle(engine.displayName, isOn: Binding(get: { on }, set: { setOn(engine, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    // 没填密钥时点下去开关不翻,但系统控件自己已经画成打开:换一个新的才回到关。
                    .id(engine.needsKey ? model.keyRequests : 0)
                // 箭头是键盘 / 旁白的通路,把手是图片不是按钮。
                Button { move(engine, to: index - 1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.glassIcon())
                    .disabled(index == 0)
                    .opacity(index == 0 ? 0.3 : 1)
                    .accessibilityLabel(L10n.t("上移"))
                Button { move(engine, to: index + 1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.glassIcon())
                    .disabled(index == engines.count - 1)
                    .opacity(index == engines.count - 1 ? 0.3 : 1)
                    .accessibilityLabel(L10n.t("下移"))
            }
        }
    }

    private func setOn(_ engine: TranslationEngine, _ on: Bool) {
        if on, engine.needsKey, let service = engine.keyService, config.translationKey(service).isEmpty {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { model.requestKey(service) }
            return
        }
        features.setTranslationEngine(engine, on: on)
        Task { await features.save() }
    }

    private func move(_ engine: TranslationEngine, to index: Int) {
        guard features.moveTranslationEngine(engine, toVisibleIndex: index) else { return }
        Task { await features.save() }
    }

    private func dragGesture(index: Int, engines: [TranslationEngine]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if drag == nil {
                    let frames = engines.compactMap { rowFrames[$0] }
                    guard frames.count == engines.count, engines.indices.contains(index) else { return }
                    drag = DragState(source: index, target: index, translation: 0, rowMidYs: frames.map(\.midY),
                                     sourceSpan: frames[index].height)
                }
                guard var next = drag, next.source == index else { return }
                next.translation = ReorderDrag.clampedTranslation(value.location.y - value.startLocation.y,
                                                                  source: next.source, rowMidYs: next.rowMidYs)
                next.target = ReorderDrag.targetIndex(rowMidYs: next.rowMidYs, source: next.source, current: next.target,
                                                      draggedMidY: next.rowMidYs[next.source] + next.translation)
                drag = next
            }
            .onEnded { _ in
                guard let done = drag, done.source == index else { return }
                var changed = false
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    drag = nil
                    if engines.indices.contains(done.source) {
                        changed = features.moveTranslationEngine(engines[done.source], toVisibleIndex: done.target)
                    }
                }
                if changed { Task { await features.save() } }
            }
    }
}

private struct TranslationEngineFramesKey: PreferenceKey {
    static let defaultValue: [TranslationEngine: CGRect] = [:]
    static func reduce(value: inout [TranslationEngine: CGRect], nextValue: () -> [TranslationEngine: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}
