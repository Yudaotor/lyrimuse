import Combine
import Foundation
import OSLog
import LyrimuseCoreBase

// 「已校准」名单的变动留痕:钉住的歌引擎不再自动重选歌词源,所以"这首歌为什么
// 一直不升级"和"我调好的怎么又被换了"两头都要靠它回答。
private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "lyrics-pin")

/// 「已校准」名单:用户手动调过歌词时间轴的曲目,引擎不再自动给它们重选歌词源。
///
/// 为什么需要它:单曲校正值的 key 里含**歌词内容指纹**(见 LyricsOffsetStore.trackKey),
/// 后台一旦把这首歌的歌词换成另一份,指纹就变了,用户一句句听出来的那几百毫秒当场作废、
/// 界面上还毫无痕迹。不是理论风险:那台机器 14 条校正记录里 13 条
/// 已经因为"内容换过"或"条目没了"而失联;而 qq 与 kugou 的分差常年只有 9 分(约 1330
/// 分里的 0.7%,时间戳行数完全相同),任何一次后台重搜都可能翻盘换源。
///
/// 语义上跟引擎的 `manual_lyrics`(用户手改过歌词内容)并列:两者都是"用户已经
/// 亲手把这首歌弄对了,后台别再自作主张"。区别只在保护的东西不同 —— 那个保护内容本身,
/// 这个保护绑在内容上的那个校正值。
///
/// **key 用 EnrichCacheKeys.normalizedKey(归一化 artist|title|album)**,跟 enrich 缓存
/// 同一套,刻意**不是** LyricsOffsetStore 那个含内容指纹的 key:pin 要保护的是"这首歌",
/// 而内容指纹恰恰是会变的那一半,拿它当身份等于"内容一换 pin 也失效",正好把要防的事情
/// 放过去。
///
/// 落在 数据目录里的 `lyrimuse-lyrics-pins.json` 这份独立小文件里,**不**塞进
/// enrich 缓存:引擎在内存里持有整份 enrich 缓存并会整份写回,往那个 JSON 里加字段
/// 会被下一次 saveEnrichCache 覆盖,想安全就得重启引擎(理由见 EnrichCacheStore
/// .delete 的长注释)—— 而校正值是在菜单栏里按一下就变一次的东西,每按一次重启一遍
/// 引擎不可接受。引擎那边按 mtime 自己重读(见 lyrimuse-engine/lyricspins.go),
/// 所以这里每次写完立刻生效,不需要 kickstart。
@MainActor
public final class LyricsPinStore: ObservableObject {
    public static let shared = LyricsPinStore()

    /// 落盘格式。`pins` 的值是记下这条 pin 的 unix 秒 —— 纯给人看(`cat` 一眼能看出哪首
    /// 是什么时候校准的),引擎只关心键在不在。刻意**不**在这里存校正毫秒数:那份值
    /// 的权威源是 UserDefaults(LyricsOffsetStore),复制一份到这里只会多一处会漂的状态。
    private struct File: Codable {
        var version: Int
        var pins: [String: Int]
        /// 每条 pin 的校正值对着哪一份歌词(单曲偏移键里的歌词指纹,LyricsOffsetStore.fingerprint(ofKey:))。引擎按它判
        /// 同一首歌的别的写法能不能跟着这份歌词、读穿这个偏移(lyrimuse-engine/songentityshare.go)。旧文件没有这一项。
        var content: [String: String]?
    }

    private static let fileVersion = 1

    private static let defaultURL = LyrimusePaths.configFile("lyrimuse-lyrics-pins.json")

    /// 实际落盘位置。生产环境永远是上面那个;selftest 会把它指到临时目录。
    private static var url = defaultURL

    /// **只给 selftest 用**:把落盘位置改到临时目录,并按新位置重新读一遍。
    ///
    /// 为什么必须有这个口子:这份文件的路径是绝对的、跟正在运行的 App 共用同一份,而
    /// selftest 要覆盖的断言里恰好包含 removeAll()(「清空全部时间轴校正」那条路径)——
    /// 不隔离的话,跑一次 selftest 就会把用户真实的已校准名单整份抹掉。生产代码里没有
    /// 任何调用点(改路径这件事本身也不该有第二个理由)。
    public static func redirectForTesting(to url: URL) {
        Self.url = url
        (shared.pins, shared.contents) = load()
    }

    /// 整份字典对外只读。发布出去是为了让「歌词管理」列表行上的小标记和详情页的标签跟着变 ——
    /// 改动只来自用户动作(调偏移/重置/清空),频率低,不存在 LyricsOffsetStore 那边
    /// "20Hz 热路径重渲染"那类顾虑。
    @Published public private(set) var pins: [String: Int]
    /// 见 File.content。只有钉着的键。
    private var contents: [String: String]

    private init() {
        (pins, contents) = Self.load()
    }

    public var count: Int { pins.count }

    public func isPinned(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return pins[key] != nil
    }

    /// 这条 pin 的校正值对着哪一份歌词(见 File.content);没记过是 nil。
    public func content(forKey key: String) -> String? {
        contents[key]
    }

    /// 钉住/解钉一首歌。幂等:状态没变就连盘都不写(菜单栏连点「提前」时,第一下之后
    /// 每一下都是"已经钉住了")。content 是校正值对着的那份歌词的指纹,钉着时跟记下的不一样才改;空串不动记下的。
    public func setPinned(_ pinned: Bool, forKey key: String, content: String = "", now: Date = Date()) {
        guard !key.isEmpty else { return }
        if pinned {
            let added = pins[key] == nil
            let moved = !content.isEmpty && contents[key] != content
            guard added || moved else { return }
            if added { pins[key] = Int(now.timeIntervalSince1970) }
            if moved { contents[key] = content }
        } else {
            guard pins.removeValue(forKey: key) != nil else { return }
            contents.removeValue(forKey: key)
        }
        persist()
    }

    /// 删掉这些歌的 pin ——「歌词管理」里删除条目时连带调用:条目都没了,再钉着它没有
    /// 意义,而且留着会让"这首歌重新解析出来的新歌词"莫名其妙一上来就不许后台升级。
    public func remove(keys: Set<String>) {
        let before = pins.count
        for key in keys {
            pins.removeValue(forKey: key)
            contents.removeValue(forKey: key)
        }
        guard pins.count != before else { return }
        persist()
        logger.notice("unpinned \(before - self.pins.count, privacy: .public) of \(keys.count, privacy: .public) requested")
    }

    /// 清空整份名单。跟 LyricsOffsetStore.clearAllTrackOffsets 成对使用 —— 校正值都清了
    /// 就没有要保护的东西了。
    public func removeAll() {
        guard !pins.isEmpty else { return }
        logger.notice("cleared the whole pinned list (\(self.pins.count, privacy: .public) entries)")
        pins.removeAll()
        contents.removeAll()
        persist()
    }

    /// 把一份外来名单**并进来**(恢复歌词库备份时用)。
    ///
    /// 合并而不是替换:本机自己钉的那些也是用户一句句听出来的,不能因为"恢复了一份备份"就
    /// 被抹掉。同一个 key 两边都有时保留**更早**那个时间戳 —— 这个数只用来记"什么时候钉的",
    /// 早的那个才是真的那一次。
    ///
    /// 返回真正新增的条数,给恢复结果那句话报数用。
    @discardableResult
    public func merge(_ incoming: [String: Int]) -> Int {
        var added = 0
        for (key, ts) in incoming where !key.isEmpty {
            if let existing = pins[key] {
                if ts < existing { pins[key] = ts }
            } else {
                pins[key] = ts
                added += 1
            }
        }
        guard added > 0 || !incoming.isEmpty else { return 0 }
        persist()
        return added
    }

    private func persist() {
        let file = File(version: Self.fileVersion, pins: pins, content: contents.isEmpty ? nil : contents)
        guard let data = try? JSONEncoder().encode(file) else { return }
        // 目录理应早就存在(引擎的配置就在这儿),但"用户刚导入过配置/换过机器"这种
        // 情况下第一次写可能撞上目录不在,补一次 createDirectory 比丢掉这次写入划算。
        FileIO.createDirectory(Self.url.deletingLastPathComponent())
        // .atomic:引擎会在任意时刻读这份文件,不能让它读到写一半的内容。
        FileIO.write(data, to: Self.url)
    }

    /// 文件在、却解不开(坏了,或者是以后的版本换了格式):挪到旁边(`<名>.corrupt-<unix 秒>`)再从空开始。
    /// 不挪的话下一次 persist 会拿只含新 pin 的字典整份覆盖它,原来的已校准名单就没了。
    private static func load() -> (pins: [String: Int], contents: [String: String]) {
        guard let data = FileIO.read(url) else { return ([:], [:]) }
        if let file = FileIO.decodeJSON(File.self, from: data, source: url) {
            return (file.pins, (file.content ?? [:]).filter { file.pins[$0.key] != nil && !$0.value.isEmpty })
        }
        let aside = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".corrupt-\(Int(Date().timeIntervalSince1970))")
        FileIO.move(url, to: aside)
        logger.error("pins file could not be decoded, moved aside as \(aside.lastPathComponent, privacy: .public)")
        return ([:], [:])
    }
}
