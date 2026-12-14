import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// ListenBrainz 网站 Last.fm 导入的引导状态:导出网站下拉给不给第三项(`offered`)、引导走到哪一步(`step`)。
/// 判据在 Core `ListenBrainzWebImport`;输入取 `ListenBrainzServicesMonitor`(连着的服务、导入进度)、提交开关、
/// `ListenBrainzBackfillService`(待补交)、统计的收听总数。引导按账号记(`guideUserKey`),走完、换账号就不算在引导。
/// 见 12 章决策 180。
@MainActor
final class ListenBrainzWebImportStore: ObservableObject {
    static let shared = ListenBrainzWebImportStore()

    /// 此刻在第几步;nil = 没在引导。
    @Published private(set) var step: ListenBrainzWebImport.Step?
    /// 导出网站下拉里给不给「ListenBrainz 网站导入…」。
    @Published private(set) var offered = false
    /// `debug/listenbrainz-web-import` 盖着的输入;nil = 照真的。只在内存里。
    @Published private(set) var debugPreview: ListenBrainzWebImportPreview?

    private var observers: [AnyCancellable] = []

    private init() {
        let monitor = ListenBrainzServicesMonitor.shared
        let pings: [AnyPublisher<Void, Never>] = [
            monitor.$lastCheck.map { _ in () }.eraseToAnyPublisher(),
            monitor.$latestImport.map { _ in () }.eraseToAnyPublisher(),
            FeatureSettingsStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            ConfigStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            ListenBrainzBackfillService.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            ListenBrainzStatsService.shared.$overview.map { _ in () }.eraseToAnyPublisher(),
        ]
        // objectWillChange 在改之前发,延一拍再读。
        observers.append(Publishers.MergeMany(pings)
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] in self?.refresh() })
        // 别在 init 里同步调 refresh():它读 monitor.services,services 又读 Self.shared,单例还没建完就递归 dispatch_once 崩
        Task { @MainActor [weak self] in self?.refresh() }
    }

    /// 当前 ListenBrainz 账号(小写);没连、没令牌时 nil。
    private var account: String? {
        guard !ConfigStore.shared.listenbrainzToken.isEmpty, ListenBrainzLinkPreviewStore.shared.state?.hidesConnection != true,
              let user = ListenBrainzStatsService.shared.endpoint?.user, !user.isEmpty else { return nil }
        return user.lowercased()
    }

    var guiding: Bool {
        if let debugPreview { return debugPreview.inputs.guiding }
        guard let account else { return false }
        return UserDefaults.standard.string(forKey: ListenBrainzWebImport.guideUserKey) == account
    }

    /// 提交开关此刻的值(盖着调试状态时取那一份)。
    var submitting: Bool { debugPreview?.inputs.submitting ?? FeatureSettingsStore.shared.listenBrainzSubmit }

    /// 网站导入进度(盖着调试状态时取那一份)。
    var latestImport: ListenBrainzServices.LatestImport? {
        debugPreview.map(\.inputs.status) ?? ListenBrainzServicesMonitor.shared.latestImport
    }

    /// 点了下拉第三项:记下在引导,跳到「建议」分组那一行。
    func start() {
        guard let account, debugPreview == nil else { return }
        UserDefaults.standard.set(account, forKey: ListenBrainzWebImport.guideUserKey)
        UserDefaults.standard.removeObject(forKey: ListenBrainzWebImport.guideLinkedKey)
        refresh()
        ListenBrainzServicesMonitor.shared.recheckWhenBack()
        SettingsSearchRouter.shared.flash(titles: [Self.highlightTitle])
    }

    /// 「结束引导」,或走完了。
    func finish() {
        guard debugPreview == nil else { return }
        UserDefaults.standard.removeObject(forKey: ListenBrainzWebImport.guideUserKey)
        UserDefaults.standard.removeObject(forKey: ListenBrainzWebImport.guideLinkedKey)
        refresh()
    }

    func setSubmitting(_ on: Bool) {
        guard debugPreview == nil else { return }
        let features = FeatureSettingsStore.shared
        features.listenBrainzSubmit = on
        Task { await features.save() }
    }

    func setDebugPreview(_ preview: ListenBrainzWebImportPreview?) {
        debugPreview = preview
        ListenBrainzServicesMonitor.shared.webImportPreviewChanged()
        refresh()
    }

    /// 引导那一行挂的设置搜索高亮标题:点第三项后滚过去、点亮。
    static var highlightTitle: String { L10n.t("ListenBrainz 网站导入…") }

    func refresh() {
        let monitor = ListenBrainzServicesMonitor.shared
        let backfill = ListenBrainzBackfillService.shared
        let inputs = debugPreview?.inputs
        let services = inputs?.services ?? monitor.services
        let linked = services.map { $0.contains(ListenBrainzServices.lastfm) }
        let guiding = self.guiding
        var seenLinked = inputs?.seenLinked ?? UserDefaults.standard.bool(forKey: ListenBrainzWebImport.guideLinkedKey)
        if guiding, inputs == nil, linked == true, !seenLinked {
            UserDefaults.standard.set(true, forKey: ListenBrainzWebImport.guideLinkedKey)
            seenLinked = true
        }
        var next: ListenBrainzWebImport.Step?
        if guiding {
            next = ListenBrainzWebImport.step(submitting: submitting, linked: linked, seenLinked: seenLinked, status: latestImport,
                                              backfillPending: inputs?.backfillPending ?? backfill.pending?.eligible,
                                              backfillRunning: inputs == nil && backfill.running)
            if next == nil, inputs == nil {
                UserDefaults.standard.removeObject(forKey: ListenBrainzWebImport.guideUserKey)
                UserDefaults.standard.removeObject(forKey: ListenBrainzWebImport.guideLinkedKey)
            }
        }
        let total = inputs?.listenCount ?? ListenBrainzStatsService.shared.overview?.total
        let nextOffered = ListenBrainzWebImport.offered(listenBrainzLinked: inputs != nil || account != nil, listenCount: total,
                                                        websiteImportsLastfm: linked == true, guiding: guiding)
        if next != step { step = next }
        if nextOffered != offered { offered = nextOffered }
    }
}

extension ListenBrainzWebImport.Progress {
    /// 导入进度那一句。
    var text: String {
        switch self {
        case .waiting:
            return L10n.t("等待网站开始导入，可能要排队")
        case let .importing(count, latest?):
            let day = Date(timeIntervalSince1970: TimeInterval(latest))
                .formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale))
            return String(format: L10n.plural("已导入 %1$@ 次收听，导到 %2$@", count: count), count.formatted(), day)
        case let .importing(count, nil):
            return String(format: L10n.plural("已导入 %@ 次收听", count: count), count.formatted())
        case let .synced(count):
            return String(format: L10n.plural("已追上，共导入 %@ 次收听", count: count), count.formatted())
        case let .failed(message):
            return message.isEmpty ? L10n.t("网站导入出错") : String(format: L10n.t("网站导入出错：%@"), message)
        }
    }
}

extension ListenBrainzWebImport.Step {
    /// 全部步骤浮层里这一步的一句话。
    static func summary(number: Int) -> String {
        switch number {
        case 1: return L10n.t("暂停提交到 ListenBrainz")
        case 2: return L10n.t("在网站关联 Last.fm，「Start import from」留空")
        case 3: return L10n.t("等网站显示「Synced」")
        case 4: return L10n.t("在网站断开 Last.fm")
        default: return L10n.t("恢复提交，补交本机记录")
        }
    }
}

/// ListenBrainz 页「建议」分组里的网站导入引导:标题报第几步,说明写这一步做什么(第 3、4 步带导入进度),按钮只做这一步的事;
/// 旁边的小圆钮点开全部五步。按钮点了才改,提交开关就是页头那一颗。见 12 章决策 180。
struct ListenBrainzWebImportGuideRow: View {
    let step: ListenBrainzWebImport.Step
    @ObservedObject private var store = ListenBrainzWebImportStore.shared
    @ObservedObject private var backfill = ListenBrainzBackfillService.shared

    var body: some View {
        LastfmSuggestionRowLayout(icon: "square.and.arrow.down.on.square", tint: .purple,
                                  title: String(format: L10n.t("ListenBrainz 网站导入：第 %@ 步，共 5 步"), step.number.formatted()),
                                  detail: detail) {
            switch step {
            case .pause:
                Button(L10n.t("暂停提交到 ListenBrainz")) { store.setSubmitting(false) }
                    .help(L10n.t("收听仅记录在本机，可随时补交"))
            case .connect, .waitSync, .disconnect:
                Button(L10n.t("前往 ListenBrainz…")) { openMusicServices() }
            case .resume:
                Button(L10n.t("恢复提交")) { store.setSubmitting(true) }
            case .backfill:
                Button(L10n.t("补交")) { backfill.runBackfill() }
                    .disabled(backfill.busy || store.debugPreview != nil)
            }
            SettingsGlassPopoverButton(systemImage: "list.number", label: L10n.t("全部步骤")) { allSteps }
            Button(L10n.t("结束引导")) { store.finish() }
        }
        .settingsSearchHighlight(title: ListenBrainzWebImportStore.highlightTitle)
        .onAppear { backfill.refreshIfLogChanged() }
    }

    private var detail: String {
        let progress = ListenBrainzWebImport.progress(store.latestImport)
        switch step {
        case .pause: return L10n.t("先暂停提交，收听照样记录在本机，最后补交")
        case .connect: return ListenBrainzWebImport.Step.summary(number: 2)
        case .waitSync: return ListenBrainzWebImport.Step.summary(number: 3) + "\n" + progress.text
        case .disconnect: return progress.text + "\n" + L10n.t("在网站断开 Last.fm，不断开会一直重复记录")
        case .resume: return L10n.t("已断开，恢复提交到 ListenBrainz")
        case .backfill: return L10n.t("补交暂停期间的收听，已在 ListenBrainz 上的会跳过")
        }
    }

    private var allSteps: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(1...ListenBrainzWebImport.stepCount, id: \.self) { number in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(number.formatted() + ".")
                        .monospacedDigit()
                    Text(ListenBrainzWebImport.Step.summary(number: number))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12, weight: number == step.number ? .semibold : .regular))
                .foregroundStyle(number < step.number ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            }
            Text(L10n.t("在网站断开 Last.fm，不断开会一直重复记录"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(12)
        .frame(width: 300, alignment: .leading)
    }

    /// ListenBrainz 网站上管音乐服务连接的那一页;回到这里时重查连没连着和导入进度。
    private func openMusicServices() {
        ListenBrainzServicesMonitor.shared.recheckWhenBack()
        NSWorkspace.shared.open(ListenBrainzLinks.musicServicesPage)
    }
}
