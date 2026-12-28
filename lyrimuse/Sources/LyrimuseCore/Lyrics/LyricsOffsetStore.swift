import Combine
import Foundation
import CryptoKit
import OSLog
import LyrimuseCoreBase

// 用户亲手改动时间轴校正的留痕。歌词不同步类的报障里,第一个要排除的就是"这首歌被
// 调过" —— 而校正值存在 UserDefaults 里,不看日志根本不知道它什么时候被谁改成了多少。
private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "lyrics-offset")

// 单曲歌词时间轴微调——记住"这首歌的这份歌词该提前/延后多少毫秒",按 trackKey 持久化,
// 下次播放同一首歌、同一份歌词内容时自动生效,不用每次重新调。
//
// key 故意不是单纯的"歌手|歌名"(那样同一首歌换了一份歌词内容——重新匹配到别的源、
// 手动在「歌词管理」编辑过、酷狗/QQ/网易云来回切换——校正值会被错误地继续套用在新歌词
// 上,新歌词的时间轴基准很可能完全不一样)。key 额外拼上这份歌词内容(lyrics+逐字 yrc
// 两个字段一起)算出来的一段短哈希,内容变了 key 自然跟着变,旧的校正值不会被误用到新
// 内容上——不需要显式失效旧记录,只是查不到而已(旧记录留在字典里不清,量很小,
// 跟 EnrichCacheReader 那份"设计上永久不清理"的既有取舍一致)。
//
// 故意跟 EnrichCacheStore(歌词内容缓存)彻底分开存——那份缓存的"清空全部缓存"清的是
// 解析出来的歌词内容,这里存的是用户自己手动校准出来的时间校正值,是更宝贵的个人偏好,
// 不该被"清缓存"这类操作连带清掉。
//
// 跟 AppSettings.customColorThemes 同样的持久化选择:字典编码成 JSON 字符串存进
// UserDefaults(不是裸 Data blob),`defaults read` 还能看懂内容方便调试。
@MainActor
// ObservableObject 只为下面那个**全局**偏移:设置页要能实时显示它。按曲目那份字典不
// 对外发通知 —— 它的消费方是 LocalPlaybackSource,那边已经有自己的 @Published 往外推。
public final class LyricsOffsetStore: ObservableObject {
    public static let shared = LyricsOffsetStore()

    /// 存在哪。线上永远是标准域。
    private static var storage = UserDefaults.standard

    /// **只给 selftest 用**:换到一份内存里的偏好。要在头一次用 `shared` 之前调;自测的标准域几个组共用、跨次留着,
    /// 往里写真歌的键会让别的组数出来的条数不对。
    public static func redirectForTesting(to defaults: UserDefaults) { storage = defaults }

    private static let defaultsKey = "np:lyricsOffsetsByTrackJSON"
    private static let globalDefaultsKey = "np:lyricsGlobalOffsetMs"
    // 「按播放器」那层的键。**故意不复用** 那个 np:lyricsPlayerOffsetsJSON:
    // 那一版是为了补"Spotify 时钟恒偏快",而那个偏差后来查明是自然切歌锚点超前、已由
    // naturalAdvanceCorrection 按曲精确校正,于是 08-20 连值一起清掉了(见 init)。复用同一个
    // 键会把那些为已修好的 bug 调出来的旧值重新激活,反把歌词拖慢;换个新键从零开始。
    private static let playerDefaultsKey = "np:lyricsOffsetsByPlayerJSON"
    /// 第四层「电台」那份。见 radioOffsets 的注释。
    private static let radioDefaultsKey = "np:lyricsRadioOffsetsJSON"

    private var offsets: [String: Int]
    private var radioOffsets: [String: Int]

    private init() {
        // 存量 key 归一化(见 migratedOffsetKeys):trackKey 的形态变过一次,
        // 老记录留在旧形态下会永久查不到。搬完立刻落盘,不留"内存已修、磁盘还旧"的中间态。
        let loaded = Self.load()
        offsets = Self.migratedOffsetKeys(loaded)
        let didMigrateKeys = offsets != loaded
        trackOffsetCount = Self.nonZeroCount(offsets)
        // 没存过就是 0(integer(forKey:) 对缺失键返回 0),正好是"不偏移"。
        globalOffsetMs = Self.storage.integer(forKey: Self.globalDefaultsKey)
        playerOffsets = Self.loadPlayerOffsets()
        radioOffsets = Self.loadRadioOffsets()
        radioOffsetCount = radioOffsets.count
        // 那一版「按播放器偏移」(np:lyricsPlayerOffsetsJSON)的存量值继续清掉。
        // 它是内部补偿、界面上看不见也重置不了,而它要补的偏差已经被根修(见
        // LocalPlaybackSource.naturalAdvanceCorrection);重新引入的这一层是**用户
        // 显式配置**、在设置页看得见改得动,换了新键,跟那些旧值互不相干。
        Self.storage.removeObject(forKey: "np:lyricsPlayerOffsetsJSON")
        // persist() 是实例方法,得等所有存储属性都初始化完才能调 —— 所以搬迁结果在这里
        // 才落盘,而不是紧跟上面那次搬迁。
        if didMigrateKeys { persist() }
    }

    // MARK: - 全局偏移

    /// 全局歌词时间轴偏移(毫秒),对**所有**歌生效。
    ///
    /// 跟上面那份按曲目存的校正值是两件事,分层是有意的:
    ///  - **全局**:设备侧的固定延迟 —— 蓝牙耳机、外接音响、声卡缓冲。它跟"哪首歌"
    ///    无关,换一首照样偏,不该逼用户对每首歌各调一遍。
    ///  - **单曲**:这一份歌词文件本身的时间轴不准,只对这份内容有意义(所以 key 里
    ///    还拼了内容指纹,换一份歌词就自然失效)。
    ///
    /// 实际生效的是两者之**和**(见 effectiveOffset)。分开存也就意味着「重置这首歌」
    /// 只清微调、不动设备侧那份基准 —— 后者正是用户最不希望被连带清掉的东西。
    ///
    /// 用裸 Int 存,不跟上面那份字典合流:它不属于任何一首歌,塞进字典就得编一个假 key,
    /// 而那个 key 会跟着 JSON 一起被"按曲目"的逻辑扫到。
    @Published public private(set) var globalOffsetMs: Int

    public func setGlobalOffset(_ ms: Int) {
        guard ms != globalOffsetMs else { return }
        globalOffsetMs = ms
        Self.storage.set(ms, forKey: Self.globalDefaultsKey)
    }

    // MARK: - 按播放器偏移

    /// bundle id → 偏移(毫秒)。第三层,按加回来 —— 但语义跟 08-18 那版
    /// **不是一回事**:那版是代码内部为 Spotify 写死的补偿(用户看不见、重置不了,后来被根修
    /// 取代),这版是设置页那个下拉框里用户自己选播放器、自己调的值。
    ///
    /// **语义是「要么全部、要么单个」,不是相加**:某个播放器单独配过,
    /// 那它就**只用**自己这一档,「全部播放器」那档对它完全不生效;没单独配过才用「全部」。
    /// 「配过」看字典里有没有这个键,值可以是 0(「全部」非零时单独设成不偏移);撤掉单独设置、重新跟随「全部」
    /// 只走 `removePlayerOffset`(设置页那颗 ×)。
    ///
    /// 为什么这层有存在价值(而"全局 + 单曲"两层不够):偏差的成因分三类,各自的作用域不同 ——
    ///  - **设备侧**(蓝牙耳机/声卡缓冲):跟播放器、歌都无关 → 全局那层;
    ///  - **播放器侧**:某个 App 报的播放位置本身就系统性地不准。最硬的例子是浏览器:
    ///    Arc/Chrome 这类只在切歌时报一次锚点、之后 elapsedTime 再也不刷新
    ///    (`PositionSourceTier.cleanExtrapolated`),我们只能按墙钟外推,而那一次锚点的
    ///    时间戳本身只有整秒精度(见 MediaControlClient.estimatedAnchorInstant)。这类偏差
    ///    **换首歌照旧、换个播放器就没了**,正好落在"播放器"这个维度上;
    ///  - **这份歌词自己**的时间轴不准 → 单曲那层(key 里带内容指纹)。
    ///
    /// 字典里留着的就是"用户单独配过的播放器"(含配成 0 的),设置页据此把它们全列出来 —— 哪怕这个 App
    /// 已经不在受信任名单里了,也不能让一个单独设置变成看不见、改不动的隐形值。
    ///
    /// 按报上来的 bundle id 查时别直接下标取:Safari 播网页报的是媒体进程的 id,一律走 `playerSettingKey(for:)`。
    @Published public private(set) var playerOffsets: [String: Int]

    /// 这个 bundle id 的偏移存在哪个键下(`LyricsOffsetScope.settingKey`)。下面的读和写都先过它,调用方传
    /// 报上来的 id 或设置页那一行的 id 都行。
    public func playerSettingKey(for bundleID: String) -> String {
        LyricsOffsetScope.settingKey(for: bundleID) { playerOffsets[$0] != nil }
    }

    /// 这个播放器单独配过没有(含配成 0)。
    public func hasPlayerOffset(forBundleID bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return playerOffsets[playerSettingKey(for: bundleID)] != nil
    }

    /// 这个播放器**自己那一档的原始值**(设置页显示/编辑的就是它),没配过是 0。
    ///
    /// 这不是"生效值" —— 生效的基准走 `baseOffsetMs(forBundleID:)`(二选一)。两者的区别在
    /// "没配过"这种情况上:这里返回 0,而生效基准会退回「全部播放器」那档。
    public func playerOffset(forBundleID bundleID: String?) -> Int {
        guard let bundleID, !bundleID.isEmpty else { return 0 }
        return playerOffsets[playerSettingKey(for: bundleID)] ?? 0
    }

    /// 给这个播放器单独设一档,0 也存(存了就不再跟随「全部」)。
    public func setPlayerOffset(_ ms: Int, forBundleID bundleID: String) {
        guard !bundleID.isEmpty else { return }
        let key = playerSettingKey(for: bundleID)
        guard playerOffsets[key] != ms else { return }
        playerOffsets[key] = ms
        persistPlayerOffsets()
    }

    /// 撤掉这个播放器的单独设置,重新跟随「全部播放器」。只删这个键自己的,不换宿主:设置页哪一行的 × 就只撤哪一行。
    public func removePlayerOffset(forBundleID bundleID: String) {
        guard playerOffsets.removeValue(forKey: bundleID) != nil else { return }
        persistPlayerOffsets()
    }

    /// 这一刻该用的**基准**偏移:这个播放器单独配过就用它那档,否则用「全部播放器」那档。
    ///
    /// 二选一、**不相加**(语义)。"字典里没有这个 key"就是"没单独配过",退回「全部」;
    /// 单独配成 0 的就是 0。
    ///
    /// `bundleID` 为 nil / 空串(relay 中继模式没有播放器身份、或者还没拿到第一份快照)时用
    /// 「全部」那档 —— 那是唯一有意义的兜底:绝不能"猜一个播放器",把浏览器的补偿套到
    /// Apple Music 上去。
    public func baseOffsetMs(forBundleID bundleID: String?) -> Int {
        if let bundleID, !bundleID.isEmpty, let own = playerOffsets[playerSettingKey(for: bundleID)] { return own }
        return globalOffsetMs
    }

    /// 这首歌实际该用的偏移 = 基准(全部 / 这个播放器,二选一) + 这首歌的微调。
    ///
    /// 唯一的合成点。调用方(LocalPlaybackSource.applyOffsets)只认它,不要在别处
    /// 自己写 `global + track` —— 多处各加一次就是双倍校正,而那种 bug 只在
    /// "两条路径都跑过"的特定顺序下才露出来。
    /// - radioKey: 放电台时那首歌在这个台上的 key(见 radioOffsets);空串/nil = 不是电台,这一层按 0 算。
    /// - siblings: 同一首歌别的写法,单曲那层按它读穿(见 offset(forKey:siblings:))。
    public func effectiveOffset(forKey key: String, bundleID: String? = nil, radioKey: String? = nil,
                                siblings: LyricsOffsetSiblings) -> Int {
        baseOffsetMs(forBundleID: bundleID) + offset(forKey: key, siblings: siblings) + radioOffset(forKey: radioKey ?? "")
    }

    // MARK: - 按「电台 + 曲目」偏移

    /// `台标哈希|歌手|歌名|指纹` → 偏移(毫秒)。**只在放电台时生效**,正常播放这首歌完全不受影响。
    ///
    /// # 为什么必须单独一层
    ///
    /// 电台上系统只在元数据切换那一刻告诉我们"换歌了",而那一刻**晚于声音真正开始**。实测
    /// (/11)我们这一侧已经压到几十毫秒(起表时刻改用事件到达时刻,见 RadioTrackClock),
    /// 剩下的滞后 δ 完全在苹果那一侧,而且:
    ///
    ///  - **每首歌不一样** —— 实测"同一个电台不同的歌也不太一样",所以钉一个常数没用;
    ///  - **同一首歌可复现** —— 同一档节目重放两次,边界位置只差 0.50s / 0.71s(kiss me、Touch It),
    ///    所以"这首歌在这个台上调一次、以后一直对"是成立的;
    ///  - **系统里量不出来** —— MediaRemote 的 NowPlayingInfo 全部 18 个字段(pyatv 从协议逆出来的)
    ///    里没有任何一个表示"当前曲目在这条流里的起点";media-control 读的那个 `startTime` 键
    ///    Music.app 在电台上不填。ShazamKit 那条自动路要 `com.apple.developer.shazamkit` 授权,
    ///    ad-hoc 签名拿不到(实测报 `Code=202 Missing entitlements` + 401)。
    ///
    /// 所以只能靠用户的耳朵校一次。而它**绝不能落进按曲目那一层**:实测同一首歌正常播放是准的,
    /// 把电台上量出来的 δ 套到正常播放会反过来把对的搞错。
    ///
    /// # 为什么 key 里带台标哈希
    ///
    /// δ 是"这首歌在这档节目里的投递延迟",换个台未必一样,所以**只适用于这个电台里播放的歌**。
    /// 扣错一个偏移比不扣更糟(不扣只是照旧慢一点,扣错是往反方向错)。
    ///
    /// # 跟按曲目那层是**相加**,不是二选一
    ///
    /// 两者成因不同:按曲目那层修的是"这份歌词文件自己的时间轴不准"(换个播放器照样不准),
    /// 这一层修的是"电台的元数据比声音晚"。同一首歌可能两样都占,所以相加(见 effectiveOffset)。
    ///
    /// 零值不落盘 —— 字典里留着的就是"用户真的调过的"。
    @Published public private(set) var radioOffsetCount: Int

    /// 拼 key。台标哈希或曲目 key 缺一就返回空串 = "这一层不适用",调用方据此跳过。
    /// 台标哈希里不含 `|`(实测形如 `CgkIBRoF0aDTpxkQBA`),所以四段拼法无歧义。
    public nonisolated static func radioKey(stationHash: String, trackKey: String) -> String {
        let station = stationHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !station.isEmpty, !station.contains("|"),
              !trackKey.replacingOccurrences(of: "|", with: "").isEmpty
        else { return "" }
        return "\(station)|\(trackKey)"
    }

    public func radioOffset(forKey key: String) -> Int {
        guard !key.isEmpty else { return 0 }
        return radioOffsets[key] ?? 0
    }

    /// 在现有值上累加。**不碰 LyricsPinStore** —— 钉住的语义是"这份歌词内容是用户认过的",
    /// 而这一层调的是钟、不是歌词内容,钉它会让引擎不再自动更新这首歌的歌词源,
    /// 那是另一件事的副作用。
    @discardableResult
    public func nudgeRadio(by deltaMs: Int, forKey key: String) -> Int {
        TelemetryActivity.shared.noteAction(.offsetAdjusted)
        let newValue = radioOffset(forKey: key) + deltaMs
        setRadioOffset(newValue, forKey: key)
        return newValue
    }

    public func setRadioOffset(_ ms: Int, forKey key: String) {
        guard !key.isEmpty else { return }
        guard radioOffsets[key] ?? 0 != ms else { return }
        if ms == 0 {
            radioOffsets.removeValue(forKey: key)
        } else {
            radioOffsets[key] = ms
        }
        radioOffsetCount = radioOffsets.count
        persistRadioOffsets()
    }

    /// 清掉**全部**电台校准。跟另外三层各自独立 —— 理由同 clearAllTrackOffsets 那段。
    public func clearAllRadioOffsets() {
        guard !radioOffsets.isEmpty else { return }
        logger.notice("cleared all \(self.radioOffsets.count, privacy: .public) radio offsets")
        radioOffsets = [:]
        radioOffsetCount = 0
        persistRadioOffsets()
    }

    private func persistRadioOffsets() {
        guard
            let data = try? JSONEncoder().encode(radioOffsets),
            let json = String(data: data, encoding: .utf8)
        else { return }
        Self.storage.set(json, forKey: Self.radioDefaultsKey)
    }

    private static func loadRadioOffsets() -> [String: Int] {
        guard
            let json = Self.storage.string(forKey: radioDefaultsKey),
            let data = json.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([String: Int].self, from: data)
        else { return [:] }
        return decoded.filter { $0.value != 0 }
    }

    // 统一在这里拼 key,调用方(LocalPlaybackSource)不用各自实现一遍哈希
    // 逻辑。歌词内容(lyrics/lyricsYRC)都还没解析出来时——新歌/纯音乐/还没轮到 enrich——
    // 指纹段留空,key 退化成"歌手|歌名|",不影响生成一个可用但"内容未知"的 key。
    // 故意标 nonisolated——纯函数,不碰 offsets 这份实例状态,不需要 MainActor 隔离,
    // 也方便 selftest(跑在 main.swift 顶层、非 async 上下文)直接调用。
    public nonisolated static func trackKey(artist: String, title: String, lyrics: String, lyricsYRC: String) -> String {
        // 前两段必须走 EnrichCacheKeys 那套归一化(跟 enrich 缓存 key 同一套),不能原样
        // 拼播放器报的字符串。
        //
        // 修的真 bug:播放侧传进来的是**播放器原始**歌手/歌名,而「歌词管理」传
        // 进来的是缓存 key 拆出来的(已归一化)那两段 —— 同一首歌于是有两个身份。实测这台
        // 机器 2483 首里 111 首(4.5%)落在这个差异上(歌名结尾带译名括号、`(with X)` 之类):
        // 在管理页敲的偏移播放时查不到,菜单栏调的值在管理页也看不见、「重置」还清不掉。
        //
        // 放在这个唯一构造点里做,而不是去改两个调用方:调用方各自记得归一化=迟早又漏一处,
        // 而漏掉的表现只在那 4.5% 的歌上出现,极难归因。归一化是幂等的,管理页那边传已经
        // 归一化过的值进来再过一遍也是同一个结果。
        // 歌名先剥时长变体位(`歌名~dur2`):「歌词管理」拿的是缓存 key 里的歌名,播放侧拿的是播放器报的,不剥就是两个身份。
        "\(EnrichCacheKeys.cleanTag(artist))|\(EnrichCacheKeys.normalizedTitle(EnrichCacheKeys.strippingDurationVariantTitle(title)))|\(contentFingerprint(lyrics: lyrics, lyricsYRC: lyricsYRC))"
    }

    /// 把存量记录的 key 搬到归一化形态。纯函数,selftest 直接覆盖。
    ///
    /// 只动前两段、指纹段原样保留 —— 所以**不需要知道歌词内容**,启动时一次性搬完即可,
    /// 不用等播到那首歌才修(那样"管理页敲了不生效"会一直挂着直到用户碰巧放到它)。
    ///
    /// 撞车规则:两条旧记录归一化后可能落到同一个 key(同一首歌的两种歌名拼法,而指纹相同
    /// 说明内容也是同一份)。让**本来就是归一化形态**的那条赢 —— 它是新形态下唯一查得到的
    /// 身份,用旧形态的值盖掉它等于把用户正在用的校正值换成一个更旧的。都不是自映射时按
    /// key 排序取第一条,保证结果确定(Dictionary 遍历顺序每次进程启动都不一样)。
    public nonisolated static func migratedOffsetKeys(_ stored: [String: Int]) -> [String: Int] {
        var out: [String: Int] = [:]
        out.reserveCapacity(stored.count)
        var lockedBySelfMapping = Set<String>()
        for key in stored.keys.sorted() {
            guard let value = stored[key] else { continue }
            let target = normalizedTrackKey(key)
            if lockedBySelfMapping.contains(target) { continue }
            if out[target] == nil || target == key { out[target] = value }
            if target == key { lockedBySelfMapping.insert(target) }
        }
        return out
    }

    /// `歌手|歌名|指纹` → 前两段归一化后的同形 key,歌名的时长变体位(`~dur2`)跟 trackKey 一样剥掉。
    /// 段数不对(不是这个仓库写出来的 key)就原样返回,不猜。歌手/歌名本身不含 `|`(enrichKey 那套 SplitN 3 的既有约定),所以
    /// 从右边切出指纹段、再从左边切出歌手段是安全的。
    private nonisolated static func normalizedTrackKey(_ key: String) -> String {
        guard let lastSep = key.lastIndex(of: "|") else { return key }
        let fingerprint = key[key.index(after: lastSep)...]
        let head = key[key.startIndex..<lastSep]
        guard let firstSep = head.firstIndex(of: "|") else { return key }
        let artist = String(head[head.startIndex..<firstSep])
        let title = String(head[head.index(after: firstSep)...])
        return "\(EnrichCacheKeys.cleanTag(artist))|\(EnrichCacheKeys.normalizedTitle(EnrichCacheKeys.strippingDurationVariantTitle(title)))|\(fingerprint)"
    }

    /// 开头的 BOM(U+FEFF)不算内容:两条读缓存的路对它处理不一样 —— 播放侧 EnrichCacheReader 用
    /// JSONDecoder,原样保留;「歌词管理」用 JSONSerialization,会把字符串值开头的 BOM 吞掉。不剥的话同一首歌
    /// 两边算出两个指纹,在管理页敲的偏移播放时查不到。酷狗源开头常带它(这台机器 9017 条里 1251 条)。
    private nonisolated static func strippingLeadingBOM(_ s: String) -> String {
        guard s.unicodeScalars.first == "\u{FEFF}" else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.drop(while: { $0 == "\u{FEFF}" })))
    }

    private nonisolated static func contentFingerprint(lyrics: String, lyricsYRC: String) -> String {
        rawContentFingerprint(lyrics: strippingLeadingBOM(lyrics), lyricsYRC: strippingLeadingBOM(lyricsYRC))
    }

    /// 剥 BOM 之前那套算法。只给 `adoptLegacyKey` 找旧 key 用。
    private nonisolated static func rawContentFingerprint(lyrics: String, lyricsYRC: String) -> String {
        let combined = lyrics + "\u{1}" + lyricsYRC
        guard combined != "\u{1}" else { return "" }
        let digest = SHA256.hash(data: Data(combined.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(12))
    }

    /// 已经调过校正值的曲目数。
    ///
    /// 只发布**数量**、不发布整份字典:字典的消费方是 LocalPlaybackSource,那边有自己的
    /// @Published 往外推(见类型上方的注释);而这个数字是「歌词管理」侧栏「⋯」菜单要实时
    /// 显示的("已校准 N 首"+清空入口),清空之后必须当场变 0,不能等下次开窗。
    @Published public private(set) var trackOffsetCount: Int

    /// 这条写法**自己**键下的值。自动钉 / 解钉(syncPinToOffset)和改字后搬偏移只看它;显示、生效、在现有值上加减用
    /// offset(forKey:siblings:)。
    public func offset(forKey key: String) -> Int {
        guard isValid(key) else { return 0 }
        return offsets[key] ?? 0
    }

    /// 这条写法这份歌词实际用的单曲偏移:自己键下有记录(含为了不借别人的而记的 0)就用它,没有就按 siblings 的顺序借
    /// 同一份歌词指纹下第一个非零的。同一首歌、同一份歌词,时间轴本来就该一样(见 LyricsOffsetSiblings)。
    public func offset(forKey key: String, siblings: LyricsOffsetSiblings) -> Int {
        guard isValid(key) else { return 0 }
        return offsets[key] ?? inheritedOffset(forKey: key, siblings: siblings)
    }

    /// siblings 在 key 那份歌词下第一个非零的值,不看这条自己。
    private func inheritedOffset(forKey key: String, siblings: LyricsOffsetSiblings) -> Int {
        inheritedEntry(forKey: key, siblings: siblings)?.value ?? 0
    }

    /// 这条写法这份歌词的单曲偏移是借来的时,借的是哪条写法(单曲偏移键的前两段 `歌手|歌名`);自己键下有记录、没得借时 nil。
    public func borrowedOffsetSource(forKey key: String, siblings: LyricsOffsetSiblings) -> String? {
        guard isValid(key), offsets[key] == nil, let found = inheritedEntry(forKey: key, siblings: siblings) else { return nil }
        guard let sep = found.key.lastIndex(of: "|") else { return nil }
        return String(found.key[..<sep])
    }

    private func inheritedEntry(forKey key: String, siblings: LyricsOffsetSiblings) -> (key: String, value: Int)? {
        for k in siblings.keys(for: key) {
            if let v = offsets[k], v != 0 { return (k, v) }
        }
        return nil
    }

    private nonisolated static func nonZeroCount(_ table: [String: Int]) -> Int {
        table.values.reduce(0) { $1 != 0 ? $0 + 1 : $0 }
    }

    // 三个写入口都要求传 pinKey(归一化的 enrich key),不给默认值:调过时间轴的歌要
    // 顺手钉进 LyricsPinStore、让引擎不再自动换歌词源(理由见那个类型的注释)。
    // 给默认值等于允许某条路径静默漏掉这件事,而漏掉的表现是"用户校准过的歌过一阵自己
    // 又不准了",极难归因 —— 这个仓库在 offset key 上已经栽过一次同类的坑(见
    // currentLyricsOffsetMs 的注释)。拿不到 enrich key 时显式传空串,setPinned 会跳过。
    // siblings 同理不给默认值:漏传的路径会从 0 而不是从读穿来的值上加减,重置也会被读穿抵掉。
    @discardableResult
    /// 返回存下之后的值:歌词还没出来(键里没有指纹)时不存,返回的还是原值。
    public func nudge(by deltaMs: Int, forKey key: String, pinKey: String, siblings: LyricsOffsetSiblings) -> Int {
        TelemetryActivity.shared.noteAction(.offsetAdjusted)
        let newValue = offset(forKey: key, siblings: siblings) + deltaMs
        set(newValue, forKey: key, pinKey: pinKey, siblings: siblings)
        return offset(forKey: key, siblings: siblings)
    }

    public func reset(forKey key: String, pinKey: String, siblings: LyricsOffsetSiblings) {
        TelemetryActivity.shared.noteAction(.offsetAdjusted)
        set(0, forKey: key, pinKey: pinKey, siblings: siblings)
    }

    // 直接赋一个绝对值——供"歌词管理"里那个输入框用(用户自己敲一个具体的秒数),跟
    // nudge() 的"在现有值上累加"是两种不同的调用方式,内部走的还是同一个 set()。
    public func setOffset(_ ms: Int, forKey key: String, pinKey: String, siblings: LyricsOffsetSiblings) {
        TelemetryActivity.shared.noteAction(.offsetAdjusted)
        set(ms, forKey: key, pinKey: pinKey, siblings: siblings)
    }

    /// 只改了字、时间轴没动的保存:这条写法的单曲偏移从旧正文的 key 搬到新正文下(新正文下自己已经有值就不动)。旧正文下的
    /// 值是从同一首歌别的写法读穿来的,照样记到这条写法新正文下,别的写法那条不动。旧正文下自己那条在有同一首歌别的写法时
    /// 留着:它们还用着那份歌词、正借着这个值,删了就悄悄差回去。
    public func carryOffset(from oldKey: String, to newKey: String, pinKey: String, siblings: LyricsOffsetSiblings) {
        let own = offset(forKey: oldKey)
        let ms = offset(forKey: oldKey, siblings: siblings)
        guard ms != 0, oldKey != newKey, offset(forKey: newKey) == 0 else { return }
        if own != 0, siblings.names.isEmpty { set(0, forKey: oldKey, pinKey: "", siblings: .none) }
        set(ms, forKey: newKey, pinKey: pinKey, siblings: siblings)
    }

    /// 播放到这首歌时,把它的"已校准"钉住状态跟当前校正值重新对一遍——维护的是 set() 里
    /// 那条同一个不变式(非零校正值与钉住),不是只补不清的单向操作。
    ///
    /// 为什么必须双向:这里原来叫 backfillPinIfNeeded、只会钉不会
    /// 解钉——pin 只有在 set() 被调用的那一刻才会跟着改,可 set() 不是校正值变回 0 的
    /// 唯一路径(key 含歌词内容指纹,内容一换,旧 key 下的非零校正值就查不到了、新 key
    /// 默认是 0,而这个函数一旦在内容变化前用旧值钉过一次,之后再也没人告诉它去解钉)。
    /// 实测这台机器 16 条已校准记录里 9 条就是这么飘出来的:校正值早就是 0,pin 却一直
    /// 挂着,「仅人工修正」筛选把它们当成"实测弄对过",而这首歌现在其实跟没调过没有
    /// 任何区别。改成无条件同步(该钉就钉、该解就解)之后,这类飘移会在下次播放到时自愈,
    /// 不需要用户手动发现再去解钉。
    ///
    /// 仍然是"播放到它才同步"而不是启动时全量扫一遍:offset 的 key 含歌词内容指纹,离开
    /// 播放上下文根本算不出对应的 pinKey(得先知道这首歌当下那份歌词内容是什么)。
    ///
    /// 解钉之前先试一次**接管**:这首歌钉着、当前内容下查不到校正值,而同一首歌(歌手|歌名相同)恰好只有另一条
    /// 内容下的校正值 —— 钉住期间引擎不自动换源,内容还是变了只可能是它自己的无损改写(清洗 YRC 空白、
    /// 修 QRC 残留、重挂时间轴),时间轴跟着没变,那条校正值照样对得上。挪过来,pin 也就保住了;不挪的话这里读到
    /// 0 会顺手解钉,pin 本来要保护的东西反倒被拆掉。用户亲手归零时那条记录已经删掉,没有可挪的,照常解钉;
    /// 同一首歌有两条以上候选时挪钉住记着的那一份,没记或不在其中时猜不出,不动。
    public func syncPinToOffset(forKey key: String, pinKey: String) {
        // 指纹段为空 = 这一刻还拿不到正文:查出来的 0 不代表「校正值没了」,钉住状态先不动,等内容到了再对。
        guard !pinKey.isEmpty, key.last != "|" else { return }
        if offset(forKey: key) == 0, LyricsPinStore.shared.isPinned(pinKey) {
            carryOverOffset(to: key, pinnedContent: LyricsPinStore.shared.content(forKey: pinKey))
        }
        LyricsPinStore.shared.setPinned(offset(forKey: key) != 0, forKey: pinKey, content: Self.fingerprint(ofKey: key))
    }

    /// 单曲偏移键的第三段(歌词指纹);没有就是空串。
    nonisolated static func fingerprint(ofKey key: String) -> String {
        guard let sep = key.lastIndex(of: "|") else { return "" }
        return String(key[key.index(after: sep)...])
    }

    /// 校准名单里还没记校准对着哪份歌词的 pin,按现有的单曲偏移补上:这首歌(`歌手|歌名`)只在一份歌词下有非零值时记那一份,
    /// 有几份的猜不出是哪份、不记。App 启动时调一次;记下之后播放到它时 syncPinToOffset 照常更新。
    public func backfillPinContent() {
        let pins = LyricsPinStore.shared
        for key in pins.pins.keys where pins.content(forKey: key) == nil {
            let prefix = LyricsOffsetSiblings.name(ofWritingKey: key) + "|"
            let found = offsets.filter {
                $0.value != 0 && $0.key.hasPrefix(prefix) && !$0.key.dropFirst(prefix.count).contains("|")
            }
            guard found.count == 1, let only = found.first?.key else { continue }
            pins.setPinned(true, forKey: key, content: Self.fingerprint(ofKey: only))
        }
    }

    /// 有几份候选时,钉住记着校准对着的那份(pinnedContent)在里面就挪它:改字时旧正文下那条为同一首歌别的写法留着(carryOffset),
    /// 钉住记的是新正文。
    private func carryOverOffset(to key: String, pinnedContent: String?) {
        // 指纹段为空 = 这一刻还拿不到正文(换歌那一下缓存正好在重建):不是内容变了,别把真正那条挪到空指纹上。
        guard isValid(key), key.last != "|", let lastSep = key.lastIndex(of: "|") else { return }
        let prefix = key[...lastSep]
        // 同一首歌 = 前两段(歌手|歌名)相同、只有第三段指纹不同。
        var candidates = offsets.keys.filter {
            $0 != key && $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("|") && offsets[$0] != 0
        }
        if candidates.count > 1, let pinnedContent, !pinnedContent.isEmpty {
            candidates = candidates.filter { Self.fingerprint(ofKey: $0) == pinnedContent }
        }
        guard candidates.count == 1, let old = candidates.first, let value = offsets[old] else { return }
        offsets[key] = value
        offsets.removeValue(forKey: old)
        trackOffsetCount = Self.nonZeroCount(offsets)
        persist()
        logger.notice("offset carried over to rewritten lyrics: \(value, privacy: .public)ms")
    }

    /// 旧版指纹(没剥开头的 BOM)下存的校正值,挪到新 key 上。只有播放侧那条路存下过这种 key(它读到的正文带
    /// BOM),所以由播放侧在算出当前 key 时顺手调一次;新 key 已经有值就不覆盖,只把旧的删掉。
    public func adoptLegacyKey(artist: String, title: String, lyrics: String, lyricsYRC: String) {
        let old = "\(EnrichCacheKeys.cleanTag(artist))|\(EnrichCacheKeys.normalizedTitle(title))|\(Self.rawContentFingerprint(lyrics: lyrics, lyricsYRC: lyricsYRC))"
        let new = Self.trackKey(artist: artist, title: title, lyrics: lyrics, lyricsYRC: lyricsYRC)
        guard old != new, let value = offsets[old] else { return }
        if offsets[new] == nil { offsets[new] = value }
        offsets.removeValue(forKey: old)
        trackOffsetCount = Self.nonZeroCount(offsets)
        persist()
        logger.notice("offset key migrated off the BOM fingerprint: \(value, privacy: .public)ms")
    }

    /// 清掉**全部**单曲校正值(「歌词管理」侧栏「⋯」里那个入口)。
    ///
    /// 刻意只清单曲这一层:全局基准描述的是设备侧固定延迟,跟"哪首歌的歌词准不准"是
    /// 两件事,它在设置页有自己的重置入口,被一个叫"清空歌词时间轴校正"的按钮连带抹掉
    /// 属于意外伤害(同 reset(forKey:pinKey:) 那段注释的取舍)。
    public func clearAllTrackOffsets() {
        if !offsets.isEmpty {
            logger.notice("cleared all \(self.offsets.count, privacy: .public) track offsets")
            offsets.removeAll()
            trackOffsetCount = 0
            persist()
        }
        // 校正值都清了就没有要保护的东西,pin 一并抹掉 —— 留着只会让这些歌永久失去后台
        // 升级歌词的机会。无条件调用(不放进上面那个 if):万一两边漂了(比如 pin 机制
        // 上线之前留下的记录),以"清空"为准。
        LyricsPinStore.shared.removeAll()
    }

    // key 是 "歌手|歌名|内容指纹" 拼出来的,三段都是空字符串时(还没拿到过任何曲目信息)
    // 这个 key 毫无意义,不该被当成一个真实的"歌曲"持久化下去。
    private func isValid(_ key: String) -> Bool {
        !key.replacingOccurrences(of: "|", with: "").isEmpty
    }

    private func set(_ ms: Int, forKey key: String, pinKey: String, siblings: LyricsOffsetSiblings) {
        // 指纹段为空 = 还拿不到歌词正文(「搜索歌词中…」):校正值对不上任何一份歌词,也不该钉住这首。
        guard isValid(key), !Self.fingerprint(ofKey: key).isEmpty else { return }
        if ms == 0, inheritedOffset(forKey: key, siblings: siblings) == 0 {
            offsets.removeValue(forKey: key)
        } else {
            // 归零时同一首歌别的写法在这份歌词下还有值:记一个 0,不然读穿又把它借回来,「重置」等于没按。
            offsets[key] = ms
        }
        trackOffsetCount = Self.nonZeroCount(offsets)
        persist()
        logger.notice("offset set to \(ms, privacy: .public)ms key=\(key, privacy: .public)")
        // 校正值非零 = 用户已经亲手把这首歌调准了 → 钉住它,引擎不再自动重选歌词源
        // (换一份内容就等于让这个校正值静默作废,见 LyricsPinStore)。归零就解钉。
        //
        // 注意 pinKey 跟上面那个 key 是**两套身份**:key 含歌词内容指纹(内容一换就查不到,
        // 这是刻意的),pinKey 是归一化的 enrich key(只认"这首歌")。用 key 当 pin 的身份
        // 会让"内容一换 pin 也失效",正好把要防的事情放过去。
        // pinKey 为空(拿不到 enrich key / selftest 只测偏移那几条)时连单例都不碰 ——
        // LyricsPinStore 一被访问就会去读真实路径那份文件,不该为一次空操作付这个代价。
        if !pinKey.isEmpty {
            LyricsPinStore.shared.setPinned(ms != 0, forKey: pinKey, content: Self.fingerprint(ofKey: key))
        }
    }

    private func persistPlayerOffsets() {
        guard
            let data = try? JSONEncoder().encode(playerOffsets),
            let json = String(data: data, encoding: .utf8)
        else { return }
        Self.storage.set(json, forKey: Self.playerDefaultsKey)
    }

    private static func loadPlayerOffsets() -> [String: Int] {
        decodedPlayerOffsets(Self.storage.string(forKey: playerDefaultsKey))
    }

    /// 落盘那份 JSON(bundle id → 毫秒)读回字典。值为 0 的是单独配成不偏移,照样留着;读不懂就是空。
    public nonisolated static func decodedPlayerOffsets(_ json: String?) -> [String: Int] {
        guard
            let data = json?.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([String: Int].self, from: data)
        else { return [:] }
        return decoded
    }

    /// 单曲偏移每落一次盘加一:开着的界面(歌词管理的输入框)据它跟上菜单、快捷键改的值。
    @Published public private(set) var revision = 0

    private func persist() {
        revision += 1
        guard
            let data = try? JSONEncoder().encode(offsets),
            let json = String(data: data, encoding: .utf8)
        else { return }
        Self.storage.set(json, forKey: Self.defaultsKey)
    }

    private static func load() -> [String: Int] {
        guard
            let json = Self.storage.string(forKey: defaultsKey),
            let data = json.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([String: Int].self, from: data)
        else {
            return [:]
        }
        return decoded
    }
}

/// 同一首歌(歌曲实体)别的写法,按单曲偏移键的前两段 `歌手|歌名`(已归一化)列:歌词同步来的那条排最前,其余按写法键排,
/// 不含这条自己。单曲偏移在这条写法自己的键下没有值时,按这个顺序借它们**同一份歌词指纹**下的值(EnrichCacheReader
/// .offsetSiblings 给;见 18 章决策 27)。电台那一层不读穿。
public struct LyricsOffsetSiblings: Equatable, Sendable {
    public let names: [String]

    public init(names: [String]) { self.names = names }

    public static let none = LyricsOffsetSiblings(names: [])

    /// 这几条写法在 key 那份歌词下的单曲偏移键。指纹段为空(还拿不到正文)时没有。
    func keys(for key: String) -> [String] {
        guard let sep = key.lastIndex(of: "|") else { return [] }
        let fingerprint = key[key.index(after: sep)...]
        guard !fingerprint.isEmpty else { return [] }
        return names.map { "\($0)|\(fingerprint)" }.filter { $0 != key }
    }

    /// 缓存的写法键(`歌手|歌名|专辑`,歌名段可能带时长变体位)→ 它的单曲偏移键前两段。
    /// 歌名段要跟 `trackKey` 同一套归一化(剥结尾的译名括号):缓存 key 里是完整歌名,不剥的话这类写法永远读不穿。
    public nonisolated static func name(ofWritingKey key: String) -> String {
        let parts = EnrichCacheKeys.strippingDurationVariant(key).split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return key }
        return "\(parts[0])|\(EnrichCacheKeys.normalizedTitle(String(parts[1])))"
    }
}
