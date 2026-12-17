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
        case .llm: return L10n.t("大模型")
        }
    }
}

extension TranslationLLM.Preset {
    /// 国内几家在中文界面用中文名,其余语言用各家的外文名;别的预设名不翻译。
    /// 分两站的按 `TranslationLLM.siteMark` 在名字后面标「国际」或「中国大陆」,见 10 章决策 115。
    var displayName: String {
        switch TranslationLLM.siteMark(self, chineseUI: UILanguage.isChineseFamilyTag(L10n.current)) {
        case .none: return brandName
        case .mainland: return String(format: L10n.t("%@（中国大陆）"), brandName)
        case .international: return String(format: L10n.t("%@（国际）"), brandName)
        }
    }

    /// 国际站在中文界面用大陆站的中文名,在外文界面用自己的 `name`。
    private var brandName: String {
        if let twin = TranslationLLM.mainlandTwin(of: self) {
            return UILanguage.isChineseFamilyTag(L10n.current) ? twin.brandName : name
        }
        switch id {
        case "qwen": return L10n.t("通义千问")
        case "zhipu": return L10n.t("智谱")
        case "siliconflow": return L10n.t("硅基流动")
        case "doubao": return L10n.t("豆包")
        default: return name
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
        case .model: return L10n.t("地址或模型名有误")
        case .region: return L10n.t("此服务在当前网络所在地区不可用")
        case .format: return L10n.t("模型未按要求的格式回复")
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
    /// 大模型「模型」那一项的候选列表拉到哪一步了。
    @Published private(set) var modelList: ModelList = .idle
    /// 预览大模型时输入框里的模型名,只在内存里。
    @Published private(set) var previewLLMModel = ""

    enum ModelList: Equatable {
        case idle, loading
        case listed([String])
        case failed(TranslationServiceFailure)
    }

    /// 拉到过的模型列表,按地址和密钥记,只在内存里(App 开着期间)。
    private var modelCache: [TranslationLLM.ModelsAccount: [String]] = [:]
    private var modelListAccount: TranslationLLM.ModelsAccount?
    private var modelListGeneration = 0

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
        previewLLMModel = ""
        switch preview?.state {
        case nil, .empty?, .saved?, .live?: test = .idle
        case .testing?: test = .running
        case .ok?: test = .ok
        case .failed(let failure)?: test = .failed(failure)
        }
        if let preview, preview.state != .live, let endpoint = preview.endpoint {
            runTest(.init(service: preview.service, key: Self.debugKey, endpoint: endpoint,
                          llmModel: preview.service == .llm ? "lyrimuse-debug-model" : nil))
        }
    }

    /// 大模型填写区正在画预览(`debug/translation-service?service=llm&endpoint=<回环地址>`,live 除外):地址就是那个回环地址,
    /// 模型名只记在内存,地址和模型名都不写进设置;拉模型列表用假密钥。
    var llmPreviewing: Bool { preview.map { $0.service == .llm && $0.state != .live && $0.endpoint != nil } ?? false }
    /// 大模型填写区此刻显示的地址、模型名。
    var llmEndpoint: String { llmPreviewing ? preview?.endpoint ?? "" : ConfigStore.shared.translateLLMEndpoint }
    var llmModel: String { llmPreviewing ? previewLLMModel : ConfigStore.shared.translateLLMModel }

    /// 填写区里改了模型名(手填或从候选里选)。
    func setLLMModel(_ value: String) {
        guard !llmPreviewing else {
            previewLLMModel = value
            return
        }
        commitLLM { ConfigStore.shared.translateLLMModel = value }
    }

    /// 填写区里改了地址。预览时不改。
    func setLLMEndpoint(_ value: String) {
        guard !llmPreviewing else { return }
        commitLLM { ConfigStore.shared.setTranslateLLMEndpoint(value) }
    }

    /// 拉模型列表用的地址和密钥;凑不齐(地址不合规、发往别处没填密钥)是 nil。
    private var llmModelsAccount: TranslationLLM.ModelsAccount? {
        TranslationLLM.modelsAccount(endpoint: llmEndpoint, key: llmPreviewing ? Self.debugKey : ConfigStore.shared.translateLLMKey)
    }

    /// 地址和密钥凑齐了,能拉模型列表。
    var canListLLMModels: Bool { llmModelsAccount != nil }

    /// 此刻的地址和密钥对应的拉取状态:`modelList` 是上一次拉的那一份的,地址或密钥换了就不算数,改看缓存。
    var currentModelList: ModelList {
        guard let account = llmModelsAccount else { return .idle }
        if account == modelListAccount { return modelList }
        return modelCache[account].map { .listed($0) } ?? .idle
    }

    /// 按此刻的地址和密钥拉一次模型列表(点开模型候选、点「刷新」时):拉到过的直接用,正在拉的不重复拉,`force` 时重拉。
    /// 只读,不碰翻译的冷却和状态(引擎 translate_llm_models.go)。
    func loadLLMModels(force: Bool = false) {
        guard let account = llmModelsAccount else { return }
        if !force, account == modelListAccount, modelList == .loading { return }
        if !force, let cached = modelCache[account] {
            modelListAccount = account
            modelList = .listed(cached)
            return
        }
        modelListGeneration += 1
        let ticket = modelListGeneration
        modelListAccount = account
        modelList = .loading
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                TranslationLLM.ModelLister.run(account, engine: LyrimusePaths.bundledEnginePath,
                                               environment: LyrimusePaths.engineProcessEnvironment())
            }.value
            guard ticket == self.modelListGeneration else { return }
            switch outcome {
            case .listed(let models):
                self.modelCache[account] = models
                self.modelList = .listed(models)
            case .failed(let failure):
                self.modelList = .failed(failure)
            }
        }
    }

    /// 「模型」选单里的候选(`TranslationLLM.candidateModels`)。
    var candidateModels: [String] {
        guard case .listed(let models) = currentModelList else {
            return TranslationLLM.candidateModels(listed: nil, endpoint: llmEndpoint, current: llmModel)
        }
        return TranslationLLM.candidateModels(listed: models, endpoint: llmEndpoint, current: llmModel)
    }

    private static let debugKey = "lyrimuse-debug-key"

    /// 大模型那一级的「测试」:发的是设置里存着的三项。
    func testLLM() {
        let config = ConfigStore.shared
        runTest(.init(service: .llm, key: config.translateLLMKey, endpoint: liveEndpoint,
                      llmEndpoint: config.translateLLMEndpoint, llmModel: config.translateLLMModel),
                dismissesRejection: liveEndpoint == nil)
    }

    /// 改大模型的地址、模型名或密钥:`change` 改内存里的值,这里存盘;凑不齐了就关掉这一级,凑齐了打开(用户手动关过的不开,
    /// `TranslationLLM.autoToggle`),别的改动不动开关。没存成就把这几项换回改之前的样子、开关不动:留着的话界面上是没存进去的值,
    /// 之后每次保存都会再被拒一遍(同 saveTranslationKey)。等存盘期间又改过的不换,那一次自己会存。
    func commitLLM(_ change: () -> Void) {
        let config = ConfigStore.shared, features = FeatureSettingsStore.shared
        let before = config.llmSettings, wasReady = config.translationLLMReady
        change()
        let after = config.llmSettings, ready = config.translationLLMReady
        reset(.llm)
        Task {
            guard await config.save() else {
                if config.llmSettings == after { config.restoreLLMSettings(before) }
                return
            }
            guard let on = TranslationLLM.autoToggle(wasReady: wasReady, ready: ready, userOff: config.translateLLMUserOff) else { return }
            features.setTranslationEngine(.llm, on: on)
            await features.save()
        }
    }

    private var modelListDebug: String {
        switch currentModelList {
        case .idle: return "idle"
        case .loading: return "loading"
        case .listed(let models): return "listed:\(models.count)"
        case .failed(let failure): return "failed:\(failure.rawValue)"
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
                "llmReady": ConfigStore.shared.translationLLMReady,
                "llmLocal": TranslationLLM.isLocalEndpoint(ConfigStore.shared.translateLLMEndpoint),
                "llmKeyPresets": ConfigStore.shared.translationLLMKeySummary.presets,
                "llmKeyCustom": ConfigStore.shared.translationLLMKeySummary.custom,
                "llmModelList": modelListDebug, "llmPreviewModel": llmPreviewing ? previewLLMModel : NSNull(),
                "test": String(describing: test), "rejected": service.flatMap(rejection)?.rawValue ?? NSNull(),
                "status": status.map { ["service": $0.service, "kind": $0.kind, "since": $0.since] as [String: Any] } ?? NSNull(),
                "modelDownloads": BergamotModelStore.isAvailable ? BergamotModelStore.shared.progress : [:]]
    }
}

/// 翻译来源列表里某一行正下方展开的一段:这一家的密钥(和 Azure 区域)、署名和获取密钥的链接。
/// 大模型那一家多出服务、地址、模型名三行,「测试」在服务那一行。
struct TranslationServiceKeyPanel: View {
    let service: TranslationService
    @ObservedObject private var config = ConfigStore.shared

    var body: some View {
        if service == .llm { llmPanel } else { keyPanel }
    }

    private var llmPanel: some View {
        VStack(spacing: 0) {
            TranslationLLMPresetRow()
            CardDivider()
            TranslationLLMFieldRow(field: .endpoint)
            CardDivider()
            TranslationLLMFieldRow(field: .model)
            CardDivider()
            TranslationServiceKeyRow(service: service)
            SettingsNote {
                HStack(spacing: 10) {
                    Text(L10n.t("译文质量取决于所选模型"))
                        .fixedSize(horizontal: false, vertical: true)
                    if let url = TranslationLLM.preset(for: TranslationServiceModel.shared.llmEndpoint)?.keyPageURL {
                        Link(L10n.t("获取 API Key"), destination: url)
                    }
                }
            }
        }
        .id(service)
    }

    private var keyPanel: some View {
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
        if service == .llm { return llmNote }
        guard filled else { return (service.keyRequired ? L10n.t("未填写时不使用此服务") : L10n.t("未填写时使用免费接口"), nil) }
        switch model.test {
        case .running: return (L10n.t("测试中…"), nil)
        case .ok: return (L10n.t("连接正常"), .green)
        case .failed(let failure): return (failure.text(for: service), .red)
        case .idle: return model.rejection(service).map { ($0.text(for: service), .red) }
        }
    }

    private var wantsFocus: Bool {
        guard service == .llm else { return !filled }
        return TranslationLLM.focusField(endpoint: config.translateLLMEndpoint, model: config.translateLLMModel,
                                         key: config.translateLLMKey) == .key
    }

    /// 大模型的测试结果报在服务那一行,这里只说要不要填、密钥被拒。
    private var llmNote: (text: String, tint: Color?)? {
        guard filled else {
            return (TranslationLLM.isLocalEndpoint(model.llmEndpoint) ? L10n.t("本机地址无需填写") : L10n.t("使用云端服务时必填"), nil)
        }
        guard model.test == .idle, let failure = model.rejection(service), failure == .auth || failure == .quota else { return nil }
        return (failure.text(for: service), .red)
    }

    var body: some View {
        SettingsRow(icon: "key.fill", title: service == .llm ? "API Key" : "\(service.displayName) API Key", subtitle: note?.text,
                    subtitleTint: note?.tint, trailingWrapsBelow: true) {
            HStack(spacing: 8) {
                if filled, !replacing {
                    Text(L10n.t("已设置"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if service != .llm {
                        Button(L10n.t("测试")) {
                            model.runTest(.init(service: service, key: config.translationKey(service), region: config.translateMicrosoftRegion,
                                                endpoint: model.liveEndpoint), dismissesRejection: model.liveEndpoint == nil)
                        }
                        .disabled(model.test == .running)
                    }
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
        // 点开关引过来的,光标直接进输入框;点钥匙按钮展开的不抢焦点。大模型只在地址、模型名都填好了还缺密钥时才轮到这里。
        .onAppear { if wantsFocus, model.takeKeyRequest() { focused = true } }
        .onChange(of: model.keyRequests) { if wantsFocus, model.takeKeyRequest() { focused = true } }
        // 换了地址,密钥换成了新主机的那一把:输入到一半的丢掉,别存到新主机名下。
        .onChange(of: config.translateLLMEndpoint) {
            guard service == .llm else { return }
            draft = ""
            replacing = false
            saveError = nil
        }
    }

    /// 头一次填上密钥就打开这一家,清掉密钥就关掉(密钥可选的 Google 清掉不关);换密钥不动开关。大模型按三项凑没凑齐算,
    /// 用户手动关过的凑齐了也不开(`TranslationLLM.autoToggle`)。
    private func save(_ value: String) {
        let wasEmpty = config.translationKey(service).isEmpty, wasReady = config.translationLLMReady
        saving = true
        Task {
            let ok = await config.saveTranslationKey(service, value)
            saving = false
            saveError = ok ? nil : config.lastError
            guard ok else { return }
            model.reset(service)
            replacing = false
            draft = ""
            if service == .llm {
                guard let on = TranslationLLM.autoToggle(wasReady: wasReady, ready: config.translationLLMReady,
                                                         userOff: config.translateLLMUserOff) else { return }
                features.setTranslationEngine(.llm, on: on)
                await features.save()
                return
            }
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

/// 大模型:选一家预设就把地址和建议的模型名填上;「自定义」清空地址,留给用户填。预设不单独存,由地址认回来。
/// 「测试」和测试结果在这一行。
private struct TranslationLLMPresetRow: View {
    @ObservedObject private var config = ConfigStore.shared
    @ObservedObject private var model = TranslationServiceModel.shared
    private static let custom = "custom"

    private var ready: Bool {
        if let preview = model.preview, preview.state != .live { return preview.state != .empty }
        return config.translationLLMReady
    }

    private var note: (text: String, tint: Color?)? {
        switch model.test {
        case .running: return (L10n.t("测试中…"), nil)
        case .ok: return (L10n.t("连接正常"), .green)
        case .failed(let failure): return (failure.text(for: .llm), .red)
        case .idle:
            if let failure = model.rejection(.llm), failure != .auth, failure != .quota { return (failure.text(for: .llm), .red) }
            if ready { return nil }
            return (keyMissing ? L10n.t("填好 API Key 后使用") : L10n.t("填好地址和模型名后使用"), nil)
        }
    }

    /// 地址和模型名都好了,只差密钥(换到一家还没存过密钥的主机时就是这样)。
    private var keyMissing: Bool {
        if let preview = model.preview, preview.state != .live { return false }
        return TranslationLLM.focusField(endpoint: config.translateLLMEndpoint, model: config.translateLLMModel,
                                         key: config.translateLLMKey) == .key
    }

    private var selection: Binding<String> {
        Binding(get: { TranslationLLM.preset(for: model.llmEndpoint)?.id ?? Self.custom }, set: pick)
    }

    var body: some View {
        SettingsRow(icon: "sparkles", title: L10n.t("服务"), subtitle: note?.text, subtitleTint: note?.tint, trailingWrapsBelow: true) {
            HStack(spacing: 8) {
                SettingsGlassMenuPicker(selection: selection, options: TranslationLLM.menu(chineseUI: UILanguage.isChineseFamilyTag(L10n.current)).map(\.id) + [Self.custom],
                                        label: { id in TranslationLLM.presets.first { $0.id == id }?.displayName ?? L10n.t("自定义") },
                                        compact: true, showsAllItems: true)
                Button(L10n.t("测试")) { model.testLLM() }
                    .disabled(!ready || model.test == .running)
            }
            .controlSize(.small)
            .settingsGlassButtons()
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    /// 换一家时模型名也换成那家建议的(上一家的模型名在这家多半不认);没有建议值的清空,等用户填。
    private func pick(_ id: String) {
        guard id != selection.wrappedValue, !model.llmPreviewing else { return }
        let preset = TranslationLLM.presets.first { $0.id == id }
        TranslationServiceModel.shared.commitLLM {
            config.setTranslateLLMEndpoint(preset?.endpoint ?? "")
            if let preset { config.translateLLMModel = preset.model }
        }
    }
}

/// 大模型的地址、模型名。失焦或回车时存。模型名旁边有候选浮层:点开时拉一次这家的模型列表,拉不到用预设的建议值,
/// 输入框照旧能手填(见 10 章决策 108)。
private struct TranslationLLMFieldRow: View {
    enum Field { case endpoint, model }
    let field: Field
    @ObservedObject private var config = ConfigStore.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    @ObservedObject private var model = TranslationServiceModel.shared

    private var stored: String { field == .endpoint ? model.llmEndpoint : model.llmModel }

    /// 点开关引过来的:光标进头一个没填好的框。
    private var wantsFocus: Bool {
        TranslationLLM.focusField(endpoint: config.translateLLMEndpoint, model: config.translateLLMModel,
                                  key: config.translateLLMKey) == (field == .endpoint ? .endpoint : .model)
    }

    private var subtitle: (text: String, tint: Color?)? {
        guard field == .endpoint, !stored.isEmpty, TranslationLLM.chatEndpoint(stored) == nil else { return nil }
        return (L10n.t("需以 https:// 开头，或是本机地址"), .red)
    }

    var body: some View {
        SettingsRow(icon: field == .endpoint ? "link" : "cpu", title: field == .endpoint ? L10n.t("地址") : L10n.t("模型"),
                    subtitle: subtitle?.text, subtitleTint: subtitle?.tint) {
            HStack(spacing: 6) {
                TextField("", text: $text, prompt: Text(verbatim: field == .endpoint ? "https://api.example.com/v1" : "model-name"))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: field == .endpoint ? 240 : 170)
                    .focused($focused)
                    .controlSize(.small)
                    .settingsGlassTextField(focused: focused)
                    .onSubmit(commit)
                    .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                    .accessibilityLabel(field == .endpoint ? L10n.t("地址") : L10n.t("模型"))
                if field == .model { suggestions }
            }
        }
        .onAppear {
            text = stored
            if wantsFocus, model.takeKeyRequest() { focused = true }
        }
        .onChange(of: model.keyRequests) { if wantsFocus, model.takeKeyRequest() { focused = true } }
        .onDisappear(perform: commit)
        .onChange(of: stored) { _, value in text = value }
    }

    private var suggestions: some View {
        let state = model.currentModelList
        return SettingsGlassSuggestionMenu(
            items: model.candidateModels, selection: stored, note: note(for: state), loading: state == .loading,
            searchPrompt: L10n.t("搜索模型"), emptyText: L10n.t("无匹配的模型"), accessibilityLabel: L10n.t("选择模型"),
            onOpen: { model.loadLLMModels() },
            onRefresh: model.canListLLMModels ? { model.loadLLMModels(force: true) } : nil
        ) { picked in
            text = picked
            model.setLLMModel(picked)
        }
    }

    /// 候选上面那行说明。拉到了就不写;拉不到时下面列的是预设的建议值(有的话)。
    private func note(for state: TranslationServiceModel.ModelList) -> String? {
        switch state {
        case .loading: return L10n.t("正在获取模型列表…")
        case .failed(let failure): return String(format: L10n.t("未能获取模型列表：%@"), failure.text(for: .llm))
        case .listed(let models): return models.isEmpty ? L10n.t("服务未列出可用的模型") : nil
        case .idle: return model.canListLLMModels ? nil : L10n.t("填好地址和 API Key 后可获取模型列表")
        }
    }

    private func commit() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = value
        guard value != stored else { return }
        if field == .endpoint { model.setLLMEndpoint(value) } else { model.setLLMModel(value) }
    }
}
