import AppKit
import LyrimuseCore
import SwiftUI

/// 已经解好码的图片的内存缓存。
///
/// URLCache 只缓存**字节**:命中它省掉的是下载,省不掉"异步取出 + 解码"这一段,而
/// AsyncImage 无论如何都要先画一帧占位符再异步加载。于是每次视图重建(切换歌手/专辑/
/// 歌曲分段、卡片展开、列表翻页)都要闪一下默认头像 —— 图其实早在本地了(
/// 现象是"每次点到歌手 tab 都会先出默认头像")。
///
/// 这里存的是 NSImage,配合 CachedImage 在**构造时**同步取,命中就直接画,第一帧就是
/// 真图,一次占位符都不闪。
@MainActor
final class ImageMemoryCache {
    static let shared = ImageMemoryCache()

    /// 按用途分档:列表里 26~40pt 的小图和歌词窗口的高清封面
    /// 原来共用同一个"按原图存"的缓存 —— 一张网易云原生大图(3000² ≈ 36MB 解码后)
    /// 就能吃掉 48MB 预算的大半,把几百张列表缩略图挤出去,表现成列表滚动时缩略图
    /// 反复换入换出闪占位符。缩略档在解码时就降采样到 ≤256px(Retina 下 40pt 行高
    /// 也远够),cost 直接小两个数量级;原图档留给真需要分辨率的消费方(高清封面替代),
    /// 同样在解码时封顶 1024px:最大的消费面是歌词窗口 460pt 的封面卡,2 倍屏 920px。网易云图床去掉尺寸参数后
    /// 原图最大 3000²(解码 36MB),封顶后 4MB;这张图挂到图层上,WindowServer 还要再存一份同样大小的。
    /// 小于 1024 的图原样解码。见 03 章决策 58。
    enum Variant: String {
        case thumbnail // ≤256px,列表/头像/小封面
        case original  // ≤1024px,高清封面替代

        var maxPixel: CGFloat { self == .thumbnail ? 256 : 1024 }

        /// 按这一档解码下载回来的字节:超过 maxPixel 的在解码期就降采样(CGImageSource 缩略图管线,不把原图整张解出来
        /// 再缩),拿不到缩略图(罕见格式)退回整图解码。
        nonisolated func decode(_ data: Data) -> NSImage? {
            if let src = CGImageSourceCreateWithData(data as CFData, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: maxPixel,
               ] as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return NSImage(data: data)
        }
    }

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        // 缩略档单张 ≤256²×4 ≈ 256KB,48MB 能容下整个列表的量;原图档偶尔一两张大图
        // 挤占时,NSCache 按 cost 淘汰的也是"贵"的那几张,列表小图不再被连坐。
        c.countLimit = 400
        c.totalCostLimit = 48 << 20
        return c
    }()

    /// 失败负缓存:失效/缺图的 URL 原来在每次视图重建时都重发一次真实
    /// 网络请求(URLCache 不缓存失败)。记一个短 TTL 的失败时刻,窗口内不再重试 ——
    /// 图源偶发抖动过后仍能自愈。
    private var failedAt: [URL: Date] = [:]
    private static let failureTTL: TimeInterval = 10 * 60
    private static let failureCap = 512

    /// 正在下载中的 URL → 共享的加载任务。没有它的话同一个 URL 出现在 N 行就是 N 个
    /// 并发请求 + N 次解码:URLCache 不合并并发的同 URL 请求(第一个还没写回,后面全 miss),
    /// 冷缓存时是真发 N 次网络(审阅坐实)。
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private static func key(_ url: URL, _ variant: Variant) -> NSString {
        (variant.rawValue + "|" + url.absoluteString) as NSString
    }

    func image(for url: URL, variant: Variant = .thumbnail) -> NSImage? {
        cache.object(forKey: Self.key(url, variant))
    }

    func store(_ image: NSImage, for url: URL, variant: Variant = .thumbnail) {
        // cost 用解码后的估算字节数(宽×高×4),NSCache 才有依据按字节淘汰。 按**像素**算,不是
        // NSImage.size 的点数:带 DPI 标签的 JPEG(Spotify 图床原图是 797 dpi)2000² 像素的图 size 只有
        // 181 点,按点算会把一张 16MB 的解码图记成 131KB,整个 48MB 预算形同虚设。
        let cost = max(1, image.pixelWidth * image.pixelHeight * 4)
        cache.setObject(image, forKey: Self.key(url, variant), cost: cost)
        failedAt[url] = nil
    }

    /// 取图:命中内存直接返回;否则同一个 URL+档位只发一次请求,其余调用方等同一个任务。
    func load(_ url: URL, variant: Variant = .thumbnail) async -> NSImage? {
        if let hit = image(for: url, variant: variant) { return hit }
        if let failed = failedAt[url], Date().timeIntervalSince(failed) < Self.failureTTL {
            return nil
        }
        let flightKey = Self.key(url, variant) as String
        if let running = inFlight[flightKey] { return await running.value }
        let task = Task<NSImage?, Never> {
            await CachedImage<EmptyView>.loadForPrewarm(url, maxPixel: variant.maxPixel)
        }
        inFlight[flightKey] = task
        let result = await task.value
        inFlight[flightKey] = nil
        if let result {
            store(result, for: url, variant: variant)
        } else {
            if failedAt.count >= Self.failureCap { failedAt.removeAll() } // 粗暴够用:防无界增长
            failedAt[url] = Date()
        }
        return result
    }

    /// 预热:把一批 URL 提前解码进内存(缩略档 —— 预热的对象就是列表)。给"启动后不久、
    /// 页面还没打开"这个空窗用 —— 冷启动时 URLCache 里有字节但内存里没有解码结果,首屏
    /// 第一帧仍会闪一下占位符(现象是的另一半:"首次打开时会有一段时间默认")。
    /// 提前热好,页面打开时就是同步命中。
    ///
    /// 并发压到 4:这些都是本地磁盘缓存命中,不该跟别的启动工作抢带宽/CPU;真要有几张
    /// 没缓存的会走网络,慢一点也无所谓 —— 它只是预热,失败没有任何后果。
    ///
    /// 按传入顺序取图(去重后保序),排在前面的先下。取消返回的任务后不再开始新的下载;已经在下的照常下完、
    /// 写进缓存(同一地址的请求是共享的,别的调用方可能也在等)。
    @discardableResult
    func prewarm(_ urls: [URL]) -> Task<Void, Never>? {
        var seen = Set<URL>()
        let missing = urls.filter { image(for: $0) == nil && seen.insert($0).inserted }
        guard !missing.isEmpty else { return nil }
        return Task { [weak self] in
            await withTaskGroup(of: (URL, NSImage?).self) { group in
                var index = 0
                func addNext() {
                    guard index < missing.count, !Task.isCancelled else { return }
                    let url = missing[index]
                    index += 1
                    group.addTask { [weak self] in
                        (url, await self?.load(url))
                    }
                }
                for _ in 0..<min(4, missing.count) { addNext() }
                for await (_, _) in group {
                    // load 内部已经写好缓存,这里只是把并发放到下一个
                    addNext()
                }
            }
        }
    }
}

/// AsyncImage 的替代品:内存里已有解码结果就**同步**画出来,否则退回异步加载(那一步
/// 仍然吃 URLCache 的磁盘缓存,不会重复下载)。
///
/// 跟 AsyncImage 的关键差别在 init:`_image` 用缓存里的值做初值,所以命中时连一帧
/// 占位符都不会出现。AsyncImage 做不到这件事 —— 它的加载永远从 nil 开始。
///
/// 默认缩略档(所有列表/头像调用点要的都是小图);要原图的消费方显式传 .original。
/// 封面、头像是装饰,连占位一起对读屏隐藏;名字由旁边的文字或外面的按钮给。
struct CachedImage<Placeholder: View>: View {
    private let url: URL?
    private let variant: ImageMemoryCache.Variant
    private let placeholder: () -> Placeholder
    @State private var image: NSImage?

    init(url: URL?, variant: ImageMemoryCache.Variant = .thumbnail,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.variant = variant
        self.placeholder = placeholder
        _image = State(initialValue: url.flatMap { ImageMemoryCache.shared.image(for: $0, variant: variant) })
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder()
            }
        }
        .accessibilityHidden(true)
        // id: url —— 行被复用到另一首歌时要重新取。取的这段时间先留着旧图(不闪占位),取不到就换回占位:
        // 别在取不到时直接 return,那会把上一首的图一直挂着(见 03 章决策 75)。
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            // 缓存命中时把它写回 @State 再早退:同一视图身份下 url 换成一张已在缓存的图时,image 里还是旧 url 的图。
            // @State 的 setter 不比较引用,同一个对象再赋一次会多一次 body 求值,用 !== 挡住。
            if image != nil, let hit = ImageMemoryCache.shared.image(for: url, variant: variant) {
                if image !== hit { image = hit }
                return
            }
            let loaded = await ImageMemoryCache.shared.load(url, variant: variant)
            // 迟到的结果如果对应的已经不是当前这个 url(行被复用了),就丢掉
            guard !Task.isCancelled else { return }
            if image !== loaded { image = loaded }
        }
    }

    /// 给 ImageMemoryCache 用的入口(同一份加载逻辑,不另写一遍)。
    nonisolated static func loadForPrewarm(_ url: URL, maxPixel: CGFloat?) async -> NSImage? {
        await load(url, maxPixel: maxPixel)
    }

    /// 下载并解码。走 URLSession.shared —— 它吃 URLCache.shared(见 AppDelegate 里
    /// 调大的那份),所以本地已有字节时不会真的发请求。
    ///
    /// maxPixel 非 nil 时用 CGImageSource 缩略图管线在解码期就降采样 —— 只解到目标
    /// 尺寸,不把原图整张解出来再缩(那样峰值内存/CPU 还是原图的);拿不到缩略图
    /// (罕见格式)退回整图解码,行为不变。
    ///
    /// `nonisolated` 不能省:这个类型遵循 `View`,静态方法会被推断成主线程隔离,网络回来之后的解码 /
    /// 降采样就全落在主线程上(一张 3000² 降到 2048 几十毫秒,换歌、换行动画那一刻正好卡)。标成
    /// nonisolated 之后解码跑在后台,调用方(ImageMemoryCache)await 完再回主线程写缓存。
    ///
    /// 缩略档去下载的地址按图床换小(`CoverThumbnailFetch.url`,网易云要 512px 而不是 3000px),
    /// 服务端 5xx / 临时网络错隔 1 秒再试一次(`CoverThumbnailFetch.shouldRetry`):失败会被
    /// ImageMemoryCache 记 10 分钟、这期间不再请求,一次偶发 503 就是十分钟的占位图。
    ///
    /// 自定义歌词来源交的封面(`PluginCoverOrigins`)不连这个地址、也不换尺寸档,请引擎经那个来源的出口代取
    /// (`PluginCoverFetch`),见 09 章决策 501。
    private nonisolated static func load(_ url: URL, maxPixel: CGFloat?) async -> NSImage? {
        if let source = PluginCoverOrigins.shared.source(for: url) {
            guard let data = await PluginCoverFetch.data(for: url, source: source) else { return nil }
            return decode(data, maxPixel: maxPixel)
        }
        let fetchURL = maxPixel.map { CoverThumbnailFetch.url(for: url, maxPixel: Int($0)) } ?? url
        for attempt in 0..<2 {
            let outcome = await fetchOnce(fetchURL, maxPixel: maxPixel)
            switch outcome {
            case .image(let image):
                return image
            case .failed(let status, let urlErrorCode):
                guard attempt == 0,
                      CoverThumbnailFetch.shouldRetry(statusCode: status, urlErrorCode: urlErrorCode),
                      !Task.isCancelled
                else { return nil }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        return nil
    }

    /// maxPixel 非 nil 时在解码期降采样,拿不到缩略图(罕见格式)退回整图解码。
    private nonisolated static func decode(_ data: Data, maxPixel: CGFloat?) -> NSImage? {
        if let maxPixel,
           let src = CGImageSourceCreateWithData(data as CFData, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: maxPixel,
           ] as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSImage(data: data)
    }

    private enum FetchOutcome {
        case image(NSImage)
        case failed(statusCode: Int?, urlErrorCode: Int?)
    }

    private nonisolated static func fetchOnce(_ url: URL, maxPixel: CGFloat?) async -> FetchOutcome {
        // 这里记的是"这个函数被调用了几次",不是"真的上网发了几次请求"——命中
        // URLCache.shared 时字节从本地缓存出、根本不上网,而 URLSession 的这个便捷 API
        // 不暴露"这次是不是缓存命中"的信号(要拿到得换成带 URLSessionTaskDelegate 的
        // session,收 URLSessionTaskMetrics.resourceFetchType,对这一个调用点不值得
        // 换掉整套写法)。所以这条审计线是"这个来源被访问过"的上界,不是精确的网络流量;
        // 成功的按分钟汇总成一行(recordSummarized),失败的逐条记。
        let start = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            let status = (resp as? HTTPURLResponse)?.statusCode
            NetworkAuditLog.recordSummarized(service: "image", operation: "image", host: url.host ?? "unknown",
                                   statusCode: status, durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            if let image = decode(data, maxPixel: maxPixel) {
                RedirectCacheAlias.store(data: data, response: resp, requested: url, in: URLCache.shared)
                return .image(image)
            }
            return .failed(statusCode: status, urlErrorCode: nil)
        } catch {
            NetworkAuditLog.recordSummarized(service: "image", operation: "image", host: url.host ?? "unknown",
                                   statusCode: nil, durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            return .failed(statusCode: nil, urlErrorCode: (error as? URLError)?.code.rawValue)
        }
    }
}

extension NSImage {
    /// 像素宽 / 高,取自第一个 representation 的图头(`pixelsWide` / `pixelsHigh`),拿不到再退回 size 的点数。
    ///
    /// 凡是拿一张图的"大小"做判断 —— 比分辨率、算缓存 cost、判形状 —— 都用这两个,不要用 `size`:那是
    /// **点**,会跟着文件里的 DPI 元数据走。实测 Spotify 图床的 JPEG 带 797 dpi,2000×2000 的原图
    /// `size.width` 只有 181,用点数就会在高清替代那条路上把原图当成小图丢掉。网易云 / QQ / Apple 的图
    /// 没有 DPI 标签、点数恰好等于像素,所以老代码一直没出事,但那是巧合不是保证。
    /// `NSImage(cgImage:size:)` 构造出来的缩略档 representation 与 size 一致,两条路结果相同。
    var pixelWidth: Int { representations.first.map(\.pixelsWide) ?? Int(size.width.rounded()) }
    var pixelHeight: Int { representations.first.map(\.pixelsHigh) ?? Int(size.height.rounded()) }
}
