import SwiftUI
import LyrimuseCore

extension TranslationService {
    /// 品牌名照各家自己的写法;小牛翻译的外文名是 Niutrans。
    var displayName: String {
        switch self {
        case .off: return L10n.t("不使用")
        case .microsoft: return "Microsoft Translator"
        case .deepl: return "DeepL"
        case .niutrans: return L10n.t("小牛翻译")
        }
    }
}

extension TranslationServiceFailure {
    func text(for service: TranslationService) -> String {
        switch self {
        case .auth: return service == .microsoft ? L10n.t("API Key 或区域有误") : L10n.t("API Key 无效")
        case .quota: return L10n.t("额度已用完")
        case .authOrQuota: return L10n.t("API Key 无效或额度已用完")
        case .rate: return L10n.t("请求过于频繁，请稍后重试")
        case .language: return L10n.t("此服务不支持当前译文语言")
        case .unreachable: return L10n.t("无法连接")
        case .service: return L10n.t("服务暂时不可用")
        }
    }
}

/// 「使用自己的翻译服务」的测试结果和引擎报的被拒。被拒来自引擎的状态文件(`TranslationServiceStatus`):这一级失败时
/// 后面的翻译服务接手、歌词照样有译文,不在这里报用户看不出自己填的那家没在用。
@MainActor
final class TranslationServiceModel: ObservableObject {
    static let shared = TranslationServiceModel()

    enum TestState: Equatable {
        case idle, running, ok
        case failed(TranslationServiceFailure)
    }

    @Published private(set) var test: TestState = .idle
    @Published private(set) var status: TranslationServiceStatus.Info?
    /// `debug/translation-service` 盖上去的样子;nil = 照真的画。
    @Published private(set) var preview: TranslationServicePreview?

    /// 换了密钥时撤掉的那一次被拒:引擎热重读到新密钥才删文件,之前读到的还是同一次。
    private var dismissedSince: Int64?
    private var generation = 0
    private let file = MTimeCachedFile(url: LyrimusePaths.configFile(TranslationServiceStatus.fileName),
                                       parse: TranslationServiceStatus.parse)
    private let reads = SingleFlightBackgroundRead<TranslationServiceStatus.Info?>()

    private init() {}

    func refreshStatus() {
        let file = self.file
        reads.start(read: { file.read() }) { [weak self] next in
            guard let self, next != self.status else { return }
            self.status = next
        }
    }

    func rejection(_ service: TranslationService) -> TranslationServiceFailure? {
        TranslationServiceStatus.shown(status, service: service, dismissedSince: dismissedSince)
    }

    /// 换了服务、密钥或区域:上一次的测试结果和被拒都不再算数。
    func reset() {
        generation += 1
        test = .idle
        dismissedSince = status?.since
    }

    func runTest(_ request: TranslationServiceTester.Request) {
        generation += 1
        let ticket = generation
        test = .running
        Task {
            let failure = await Task.detached(priority: .userInitiated) {
                TranslationServiceTester.run(request, engine: LyrimusePaths.bundledEnginePath,
                                             environment: LyrimusePaths.engineProcessEnvironment())
            }.value
            guard ticket == self.generation else { return }
            self.test = failure.map(TestState.failed) ?? .ok
        }
    }

    func setDebugPreview(_ preview: TranslationServicePreview?) {
        generation += 1
        self.preview = preview
        switch preview?.state {
        case nil, .empty?, .saved?, .live?: test = .idle
        case .testing?: test = .running
        case .ok?: test = .ok
        case .failed(let failure)?: test = .failed(failure)
        }
        if let preview, preview.state != .live, let endpoint = preview.endpoint {
            runTest(.init(service: preview.service, key: "lyrimuse-debug-key", endpoint: endpoint))
        }
    }

    /// `live` 预览带的回环地址:「测试」把存着的密钥发到那里。
    var liveEndpoint: String? { preview?.state == .live ? preview?.endpoint : nil }

    /// 不带密钥,只说填没填。
    var debugState: [String: Any] {
        let service = preview?.service ?? FeatureSettingsStore.shared.lyricsTranslationService
        return ["service": service.rawValue, "preview": preview?.state.rawValue ?? NSNull(),
                "keySaved": !ConfigStore.shared.translationKey(service).isEmpty,
                "test": String(describing: test), "rejected": rejection(service)?.rawValue ?? NSNull()]
    }
}

/// 设置 › 歌词 › 语言 › 译文:联网翻译时先问哪一家用户自己填了密钥的服务。选了一家才出现密钥(和 Azure 区域)那几行。
struct TranslationServiceRows: View {
    @ObservedObject private var features = FeatureSettingsStore.shared
    @ObservedObject private var model = TranslationServiceModel.shared

    private var service: TranslationService { model.preview?.service ?? features.lyricsTranslationService }

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow(icon: "key", title: L10n.t("使用自己的翻译服务"), subtitle: L10n.t("联网翻译时优先使用")) {
                SettingsGlassMenuPicker(
                    selection: Binding(
                        get: { service },
                        set: { next in
                            model.reset()
                            features.lyricsTranslationService = next
                            Task { await features.save() }
                        }
                    ),
                    options: TranslationService.allCases,
                    label: \.displayName,
                    compact: true
                )
            }
            if service != .off {
                CardDivider()
                TranslationServiceKeyRow(service: service)
                    .id(service)
                if service == .microsoft {
                    CardDivider()
                    TranslationServiceRegionRow()
                }
                SettingsNote {
                    HStack(spacing: 10) {
                        Text(TranslationService.attribution(template: L10n.t("译文由 %@ 提供"), name: service.displayName))
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = service.keyPageURL {
                            Link(L10n.t("获取 API Key"), destination: url)
                        }
                    }
                }
            }
        }
        // 引擎写和删状态文件都不在 SwiftUI 的观察体系里,这几行在屏上时定时重读。
        .task {
            while !Task.isCancelled {
                model.refreshStatus()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

/// 密钥:填过之后只显示「已设置」,要改就重新输入,存着的值不读回输入框。
private struct TranslationServiceKeyRow: View {
    let service: TranslationService
    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var model = TranslationServiceModel.shared
    @State private var draft = ""
    @State private var replacing = false
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var focused: Bool

    private var filled: Bool {
        if let preview = model.preview, preview.state != .live { return preview.state != .empty }
        return !config.translationKey(service).isEmpty
    }
    private var typed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var note: (text: String, tint: Color?)? {
        if let saveError { return (saveError, .red) }
        guard filled else { return (L10n.t("未填写时不使用此服务"), nil) }
        switch model.test {
        case .running: return (L10n.t("测试中…"), nil)
        case .ok: return (L10n.t("连接正常"), .green)
        case .failed(let failure): return (failure.text(for: service), .red)
        case .idle: return model.rejection(service).map { ($0.text(for: service), .red) }
        }
    }

    var body: some View {
        SettingsRow(icon: "key.fill", title: "API Key", subtitle: note?.text, subtitleTint: note?.tint, trailingWrapsBelow: true) {
            HStack(spacing: 8) {
                if filled, !replacing {
                    Text(L10n.t("已设置"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button(L10n.t("测试")) {
                        model.runTest(.init(service: service, key: config.translationKey(service), region: config.translateMicrosoftRegion,
                                            endpoint: model.liveEndpoint))
                    }
                    .disabled(model.test == .running)
                    Button(L10n.t("更改…")) {
                        draft = ""
                        replacing = true
                        focused = true
                    }
                    Button(L10n.t("清除")) { save("") }
                        .disabled(saving)
                } else {
                    SecureField("", text: $draft, prompt: Text(L10n.t("粘贴 API Key")))
                        .font(.system(size: 12))
                        .frame(width: 170)
                        .focused($focused)
                        .settingsGlassTextField(focused: focused)
                        .onSubmit { if !typed.isEmpty { save(typed) } }
                        .onChange(of: draft) { saveError = nil }
                        .accessibilityLabel("API Key")
                    if replacing {
                        Button(L10n.t("取消")) {
                            draft = ""
                            replacing = false
                            saveError = nil
                        }
                    }
                    Button(L10n.t("保存")) { save(typed) }
                        .disabled(typed.isEmpty || saving)
                }
            }
            .controlSize(.small)
            .settingsGlassButtons()
        }
    }

    private func save(_ value: String) {
        saving = true
        Task {
            let ok = await config.saveTranslationKey(service, value)
            saving = false
            saveError = ok ? nil : config.lastError
            guard ok else { return }
            model.reset()
            replacing = false
            draft = ""
        }
    }
}

/// Azure 资源所在的区域。失焦或回车时存。
private struct TranslationServiceRegionRow: View {
    @ObservedObject private var config = ConfigStore.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        SettingsRow(icon: "mappin.and.ellipse", title: L10n.t("区域"), subtitle: L10n.t("密钥属于全局资源时可留空")) {
            TextField("", text: $text, prompt: Text(verbatim: "eastasia"))
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 130)
                .focused($focused)
                .controlSize(.small)
                .settingsGlassTextField(focused: focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                .accessibilityLabel(L10n.t("区域"))
        }
        .onAppear { text = config.translateMicrosoftRegion }
        .onDisappear(perform: commit)
        .onChange(of: config.translateMicrosoftRegion) { _, value in text = value }
    }

    private func commit() {
        let value = TranslationService.normalizedRegion(text)
        text = value
        guard value != config.translateMicrosoftRegion else { return }
        config.translateMicrosoftRegion = value
        TranslationServiceModel.shared.reset()
        Task { await config.save() }
    }
}
