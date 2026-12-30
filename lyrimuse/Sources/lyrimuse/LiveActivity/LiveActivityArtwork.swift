import AppKit
import ImageIO
import LyrimuseCore
import UniformTypeIdentifiers

/// 实时活动用的封面。内容有 4 KB 上限放不下图,所以写成一个小文件,只把文件名交出去;
/// 扩展在沙盒里,只读得到 `LiveActivityState.artworkDirectory` 这一个目录。
@MainActor
final class LiveActivityArtwork {
    /// 卡片上 44 点的两倍。每次更新系统都把图重新编成 PNG 存一遍,再大扩展的 CPU 就跟着涨。
    nonisolated private static let side = 88

    /// 换歌那次更新在等它编好(`LiveActivityPlanner.artworkWait`),优先级别降到 `.utility`:机器忙时会排到等满之后。
    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.live-activity-artwork", qos: .userInitiated)
    nonisolated private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(LiveActivityState.artworkDirectory, isDirectory: true)

    /// 目录里可能有封面文件。启动时有它才去清上次运行留下的,不必每次启动都读一遍目录。
    private static let filesKey = "liveActivity.artwork"

    private var ledger = LiveActivityArtworkLedger()
    /// 封面取的颜色:卡片的两个底色、音浪的亮色。
    struct Colors: Sendable {
        var card: [Int]?
        var wave: Int?
    }

    /// 正显示的和刚编好的封面取的颜色,按文件名记。
    private var colors: [String: Colors] = [:]

    func colors(for track: String) -> Colors { name(for: track).flatMap { colors[$0] } ?? Colors() }

    func name(for track: String) -> String? { ledger.name(for: track) }

    func isPending(for track: String) -> Bool { ledger.isPending(for: track) }

    /// 上次运行写过封面、还没清掉。
    static var hasLeftovers: Bool { UserDefaults.standard.bool(forKey: filesKey) }

    /// 图换了才编码、写盘,在后台做,写好后回主线程调 `done`。没有图时这首就没有封面。
    func prepare(_ image: NSImage?, trackKey: String, done: @escaping @MainActor () -> Void) {
        let previous = ledger.shownName
        guard ledger.update(image: image, track: trackKey), let image else { return }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            _ = ledger.finish(image, name: nil)
            return
        }
        if !Self.hasLeftovers { UserDefaults.standard.set(true, forKey: Self.filesKey) }
        let stamp = String(UInt64(Date().timeIntervalSince1970 * 1000), radix: 36)
        let name = "s-\(stamp).jpg"
        let keep = Set([previous, name].compactMap { $0 })
        Self.queue.async {
            let (written, colors) = Self.write(cgImage, name: name)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.colors = self.colors.filter { keep.contains($0.key) }
                    self.colors[name] = colors
                    if self.ledger.finish(image, name: written ? name : nil) { done() }
                }
            }
            Self.removeAll(except: keep)
        }
    }

    /// 清掉全部封面文件,上次运行留下的也算。删完才去掉标记:没删完就退出的,下次启动接着清。
    func clear() {
        ledger.reset()
        colors = [:]
        Self.queue.async {
            Self.removeAll(except: [])
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !self.ledger.mayHaveFiles else { return }
                    UserDefaults.standard.removeObject(forKey: Self.filesKey)
                }
            }
        }
    }

    nonisolated static func colors(of image: CGImage) -> Colors { square(image).map(colors) ?? Colors() }

    nonisolated private static func colors(_ context: CGContext) -> Colors {
        guard let data = context.data else { return Colors() }
        let pixels = UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * side)
        return Colors(card: LiveActivityTint.colors(pixels: pixels, width: side, height: side, bytesPerRow: context.bytesPerRow),
                      wave: LiveActivityTint.accent(pixels: pixels, width: side, height: side, bytesPerRow: context.bytesPerRow))
    }

    /// 居中裁成正方形。
    nonisolated private static func square(_ image: CGImage) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let scale = CGFloat(side) / CGFloat(max(1, min(image.width, image.height)))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                                       width: size.width, height: size.height))
        return context
    }

    nonisolated private static func write(_ image: CGImage, name: String) -> (written: Bool, colors: Colors) {
        guard let context = square(image) else { return (false, Colors()) }
        // 这么小的图 JPEG 不到 1 毫秒,HEIC 要 20 毫秒以上,省下的一两 KB 不值。
        let data = NSMutableData()
        guard let scaled = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return (false, Colors()) }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return (false, Colors()) }
        return (FileIO.createDirectory(directory) && FileIO.write(data as Data, to: directory.appendingPathComponent(name)), colors(context))
    }

    /// 只删自己起名的文件;`.heic` 是以前的版本写的。
    nonisolated private static func removeAll(except keep: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix("s-") && [".jpg", ".heic"].contains(where: name.hasSuffix) && !keep.contains(name) {
            FileIO.remove(directory.appendingPathComponent(name))
        }
    }
}
