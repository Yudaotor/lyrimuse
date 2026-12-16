import SwiftUI
import LyrimuseCore

extension TranslationService {
    /// 品牌名照各家自己的写法;小牛翻译的外文名是 Niutrans。
    var displayName: String {
        switch self {
        case .microsoft: return "Microsoft Translator"
        case .deepl: return "DeepL"
        case .niutrans: return L10n.t("小牛翻译")
        case .google: return L10n.t("Google 翻译")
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

/// 翻译来源里要填密钥的几家:哪一家的密钥展开着、测试结果和引擎报的被拒。被拒来自引擎的状态文件(`TranslationServiceStatus`):这一级失败时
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
    /// 哪一家的密钥正展开在它那一行下面。
    @Published private(set) var expanded: TranslationService?
    /// 没填密钥就点开关的次数:每点一次,密钥输入框拿一次光标。
    @Published private(set) var keyRequests = 0

    /// 换了密钥时撤掉的那一次被拒:引擎热重读到新密钥才删文件,之前读到的还是同一次。
    private var dismissedSince: Int64?
    private var generation = 0
    private var handledKeyRequests = 0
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

    func toggleKeyPanel(_ service: TranslationService) {
        show(expanded == service ? nil : service)
    }

    func requestKey(_ service: TranslationService) {
        show(service)
        keyRequests += 1
    }

    /// 有没有还没给过光标的一次请求;问过就算给过。
    func takeKeyRequest() -> Bool {
        defer { handledKeyRequests = keyRequests }
        return handledKeyRequests != keyRequests
    }

    private func show(_ service: TranslationService?) {
        guard service != expanded else { return }
        // 测试结果是上一家的。被拒按家分,不动。
        generation += 1
        test = .idle
        expanded = service
    }

    /// 换了 service 的密钥或区域:上一次的测试结果不再算数;状态文件记的正是这一家时被拒也撤掉,记的是别家就留着。
    func reset(_ service: TranslationService) {
        generation += 1
        test = .idle
        if let status, status.service == service.rawValue {
            dismissedSince = status.since
        }
    }

    /// `dismissesRejection`:测的是存着的密钥、发往官方地址;测通了就撤掉这一家的被拒(dismissRejection)。
    func runTest(_ request: TranslationServiceTester.Request, dismissesRejection: Bool = false) {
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
            if failure == nil, dismissesRejection { self.dismissRejection(request.service) }
        }
    }

    /// 状态文件记的正是这一家就撤掉并删文件;引擎看到它写的文件没了,解除这一家因被拒而起的冷却,下一首照常走这一家。
    /// 删之前重读一遍:读到的已经换成别家的就不动。
    private func dismissRejection(_ service: String) {
        let url = LyrimusePaths.configFile(TranslationServiceStatus.fileName)
        guard let current = FileIO.read(url).flatMap(TranslationServiceStatus.parse),
              current.service == service else { return }
        dismissedSince = current.since
        FileIO.remove(url)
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
        let features = FeatureSettingsStore.shared
        let service = preview?.service ?? expanded
        return ["engines": features.visibleTranslationEngines.map { "\($0.rawValue):\(features.isTranslationEngineOn($0) ? "on" : "off")" },
                "reach": String(describing: features.translationReach),
                "service": service?.rawValue ?? NSNull(), "preview": preview?.state.rawValue ?? NSNull(),
                "keySaved": TranslationService.allCases.filter { !ConfigStore.shared.translationKey($0).isEmpty }.map(\.rawValue),
                "test": String(describing: test), "rejected": service.flatMap(rejection)?.rawValue ?? NSNull(),
                "status": status.map { ["service": $0.service, "kind": $0.kind, "since": $0.since] as [String: Any] } ?? NSNull(),
                "modelDownloads": BergamotModelStore.isAvailable ? BergamotModelStore.shared.progress : [:]]
    }
}

/// 翻译来源列表里某一行正下方展开的一段:这一家的密钥(和 Azure 区域)、署名和获取密钥的链接。
struct TranslationServiceKeyPanel: View {
    let service: TranslationService

    var body: some View {
        VStack(spacing: 0) {
            TranslationServiceKeyRow(service: service)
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
        .id(service)
    }
}

/// 密钥:填过之后只显示「已设置」,要改就重新输入,存着的值不读回输入框。
private struct TranslationServiceKeyRow: View {
    let service: TranslationService
    private let features = FeatureSettingsStore.shared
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
        guard filled else { return (service.keyRequired ? L10n.t("未填写时不使用此服务") : L10n.t("未填写时使用免费接口"), nil) }
        switch model.test {
        case .running: return (L10n.t("测试中…"), nil)
        case .ok: return (L10n.t("连接正常"), .green)
        case .failed(let failure): return (failure.text(for: service), .red)
        case .idle: return model.rejection(service).map { ($0.text(for: service), .red) }
        }
    }

    var body: some View {
        SettingsRow(icon: "key.fill", title: "\(service.displayName) API Key", subtitle: note?.text, subtitleTint: note?.tint, trailingWrapsBelow: true) {
            HStack(spacing: 8) {
                if filled, !replacing {
                    Text(L10n.t("已设置"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button(L10n.t("测试")) {
                        model.runTest(.init(service: service, key: config.translationKey(service), region: config.translateMicrosoftRegion,
                                            endpoint: model.liveEndpoint), dismissesRejection: model.liveEndpoint == nil)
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
            // 按钮不许被压窄:排不下时整块挪到标题下面。
            .fixedSize(horizontal: true, vertical: false)
        }
        // 点开关引过来的,光标直接进输入框;点钥匙按钮展开的不抢焦点。
        .onAppear { if model.takeKeyRequest(), !filled { focused = true } }
        .onChange(of: model.keyRequests) { if model.takeKeyRequest(), !filled { focused = true } }
    }

    /// 头一次填上密钥就打开这一家,清掉密钥就关掉(密钥可选的 Google 清掉不关);换密钥不动开关。
    private func save(_ value: String) {
        let wasEmpty = config.translationKey(service).isEmpty
        saving = true
        Task {
            let ok = await config.saveTranslationKey(service, value)
            saving = false
            saveError = ok ? nil : config.lastError
            guard ok else { return }
            model.reset(service)
            replacing = false
            draft = ""
            guard wasEmpty || value.isEmpty, !value.isEmpty || service.keyRequired,
                  let engine = TranslationEngine(rawValue: service.rawValue) else { return }
            features.setTranslationEngine(engine, on: !value.isEmpty)
            await features.save()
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
        TranslationServiceModel.shared.reset(.microsoft)
        Task { await config.save() }
    }
}
