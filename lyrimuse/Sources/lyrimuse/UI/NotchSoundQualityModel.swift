import Combine
import CoreAudio
import Foundation
import LyrimuseCore

// 声音面板顶行的音质信息:Apple Music 的音质徽标、本地文件播放器在放的文件格式、当前输出设备的采样率。只在面板开着时读,
// 面板收起(内容视图释放)就停。规则在 Core `NotchSoundQuality`,见 05 章决策 199。

/// 面板开着期间的音质读数。Apple Music 每次换歌、打开面板先读一次,再按 `NotchSoundQuality.rereadDelay` 补读到面板收起:
/// 流媒体开播先报有损、二三十秒内才升档。本地文件按路径读一次。设备采样率挂 CoreAudio 监听,换设备、改采样率都跟上。
@MainActor
final class NotchSoundQualityModel: ObservableObject {
    @Published private(set) var badge: NotchSoundQuality.AudioBadge?
    @Published private(set) var fileText: String?
    @Published private(set) var deviceRate: Double?

    /// 面板开着时的那一份,`debug/state` 读。
    private(set) static weak var live: NotchSoundQualityModel?
    /// 最近一首读到的徽标,面板再打开时先挂上(有损不记)。
    private static var memory = NotchSoundQuality.BadgeMemory()
    /// 最近一次读到的文件格式,同一个文件不重读。
    private static var lastFile: (path: String, text: String?)?
    /// 读 helper、读文件都在这条串行队列上。
    nonisolated private static let readQueue = DispatchQueue(label: "me.yudaotor.lyrimuse.sound-quality", qos: .utility)

    private var source: NotchSoundQuality.Source = .none
    private var trackKey = ""
    /// 换歌、换来源时加一:之前发出去的读数回来时对不上就丢掉。
    private var generation = 0
    private var readIndex = 0
    private(set) var appleMusicReads = 0
    private var rereadWork: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []
    private var rateWatcher: OutputSampleRateWatcher?

    init() {
        Self.live = self
        let coordinator = PlaybackCoordinator.shared
        // @Published 在赋值之前发出,下一拍再按当时的状态重判。
        coordinator.$title.combineLatest(coordinator.$artist).map { _ in () }
            .merge(with: NowPlayingLocalFileModel.shared.$current.map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.refresh() } }
            .store(in: &cancellables)
        let watcher = OutputSampleRateWatcher { [weak self] rate in self?.deviceRate = rate }
        rateWatcher = watcher
        AudioOutputMonitor.shared.$defaultID.removeDuplicates()
            .sink { watcher.watch($0) }
            .store(in: &cancellables)
        refresh()
    }

    /// 按此刻在放的播放器和曲目重判来源;来源或曲目变了就从头读。
    private func refresh() {
        let coordinator = PlaybackCoordinator.shared
        let next = NotchSoundQuality.source(playerBundleID: LocalPlaybackSource.shared.lastResolvedBundleID,
                                            simulating: PlaybackSimulation.isActive,
                                            localFile: NowPlayingLocalFileModel.shared.current)
        let key = coordinator.artist + "\u{1}" + coordinator.title
        guard next != source || key != trackKey else { return }
        source = next
        trackKey = key
        generation += 1
        readIndex = 0
        rereadWork?.cancel()
        rereadWork = nil
        switch next {
        case .appleMusic:
            fileText = nil
            badge = Self.memory.badge(for: key)
            readAppleMusic()
        case let .localFile(path):
            badge = nil
            if let last = Self.lastFile, last.path == path {
                fileText = last.text
            } else {
                fileText = nil
                readFile(path)
            }
        case .none:
            badge = nil
            fileText = nil
        }
    }

    private func readAppleMusic() {
        let generation = generation, key = trackKey
        let bundleID = PlaybackPlayer.appleMusic.bundleIdentifier
        Self.readQueue.async { [weak self] in
            let report = NowPlayingClientsProbe.activeFormat(forBundleID: bundleID).flatMap(NotchSoundQuality.decodeActiveFormat)
            DispatchQueue.main.async { self?.applyAppleMusic(report, generation: generation, key: key) }
        }
    }

    private func applyAppleMusic(_ report: NotchSoundQuality.ActiveFormatReport?, generation: Int, key: String) {
        guard generation == self.generation else { return }
        appleMusicReads += 1
        // helper 没答上(nil 或 `{}`)时不动已显示的;报的歌名对不上(读的那一下刚好换歌)时同样不动,等下一次读。
        if let report, NotchSoundQuality.reportAnswers(report),
           NotchSoundQuality.reportMatches(reportTitle: report.title, currentTitle: PlaybackCoordinator.shared.title) {
            let next = report.format?.badge
            if badge != next { badge = next }
            Self.memory.record(next, trackKey: key)
        }
        let delay = NotchSoundQuality.rereadDelay(afterRead: readIndex)
        readIndex += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self, generation == self.generation else { return }
            self.readAppleMusic()
        }
        rereadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func readFile(_ path: String) {
        let generation = generation
        let separator = L10n.locale.decimalSeparator ?? "."
        Self.readQueue.async { [weak self] in
            let text = LocalAudioFileFormat.read(path: path).map { NotchSoundQuality.fileFormatText($0, decimalSeparator: separator) }
            DispatchQueue.main.async {
                Self.lastFile = (path, text)
                guard let self, generation == self.generation else { return }
                self.fileText = text
            }
        }
    }

    /// `debug/state` 的 `notch.soundQuality`:面板没开着为 nil。
    static var debugState: [String: Any]? {
        guard let model = live else { return nil }
        let source: String
        switch model.source {
        case .appleMusic: source = "appleMusic"
        case .localFile: source = "localFile"
        case .none: source = "none"
        }
        return ["source": source, "badge": model.badge?.rawValue ?? NSNull(), "fileFormat": model.fileText ?? NSNull(),
                "deviceRate": NotchSoundQuality.deviceRateText(model.deviceRate) ?? NSNull(),
                "appleMusicReads": model.appleMusicReads]
    }
}

/// 一台输出设备的标称采样率,变了就推过来(CoreAudio 属性监听,同 `AudioOutputMonitor` 不轮询)。持有者释放时摘掉监听。
final class OutputSampleRateWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.output-sample-rate", qos: .userInitiated)
    /// 下面两项只在 `queue` 上读写。
    private var device: AudioDeviceID?
    private var listener: AudioObjectPropertyListenerBlock?
    private let onChange: @MainActor (Double?) -> Void

    init(onChange: @escaping @MainActor (Double?) -> Void) {
        self.onChange = onChange
    }

    deinit {
        let (device, listener) = queue.sync { (self.device, self.listener) }
        guard let device, let listener else { return }
        var address = AudioOutputDeviceManager.sampleRateAddress
        AudioObjectRemovePropertyListenerBlock(device, &address, queue, listener)
    }

    /// 改盯这台设备(nil = 没有默认输出),先报一次当前值。
    func watch(_ id: AudioDeviceID?) {
        queue.async { [weak self] in
            guard let self else { return }
            if let old = self.device, let listener = self.listener, old != id {
                var address = AudioOutputDeviceManager.sampleRateAddress
                AudioObjectRemovePropertyListenerBlock(old, &address, self.queue, listener)
                self.listener = nil
            }
            self.device = id
            if let id, self.listener == nil {
                let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.publish(id) }
                var address = AudioOutputDeviceManager.sampleRateAddress
                if AudioObjectAddPropertyListenerBlock(id, &address, self.queue, listener) == noErr { self.listener = listener }
            }
            self.publish(id)
        }
    }

    private func publish(_ id: AudioDeviceID?) {
        let rate = id.flatMap(AudioOutputDeviceManager.nominalSampleRate)
        let onChange = onChange
        DispatchQueue.main.async { MainActor.assumeIsolated { onChange(rate) } }
    }
}
