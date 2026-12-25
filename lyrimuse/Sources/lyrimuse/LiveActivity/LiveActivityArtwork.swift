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

    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.live-activity-artwork", qos: .utility)
    nonisolated private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(LiveActivityState.artworkDirectory, isDirectory: true)

    private var ready: (track: String, name: String)?
    /// 正在编码或已经编好的是哪一首的哪张图。
    private var requested: (track: String, image: ObjectIdentifier)?

    func name(for track: String) -> String? {
        ready.flatMap { $0.track == track ? $0.name : nil }
    }

    /// 图换了才编码、写盘,在后台做,写好后回主线程调 `done`。
    func prepare(_ image: NSImage?, trackKey: String, done: @escaping @MainActor () -> Void) {
        guard let image, requested?.track != trackKey || requested?.image != ObjectIdentifier(image),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        requested = (trackKey, ObjectIdentifier(image))
        let stamp = String(UInt64(Date().timeIntervalSince1970 * 1000), radix: 36)
        let name = "s-\(stamp).heic"
        let keep = Set([ready?.name, name].compactMap { $0 })
        Self.queue.async {
            let written = Self.write(cgImage, name: name)
            Self.removeAll(except: keep)
            guard written else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.requested?.track == trackKey, self.requested?.image == ObjectIdentifier(image) else { return }
                    self.ready = (trackKey, name)
                    done()
                }
            }
        }
    }

    func clear() {
        guard ready != nil || requested != nil else { return }
        ready = nil
        requested = nil
        Self.queue.async { Self.removeAll(except: []) }
    }

    nonisolated private static func write(_ image: CGImage, name: String) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        // 居中裁成正方形。
        let scale = CGFloat(side) / CGFloat(max(1, min(image.width, image.height)))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2,
                                       width: size.width, height: size.height))
        let data = NSMutableData()
        guard let scaled = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return false }
        return FileIO.createDirectory(directory) && FileIO.write(data as Data, to: directory.appendingPathComponent(name))
    }

    /// 只删自己起名的文件。
    nonisolated private static func removeAll(except keep: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".heic") && name.hasPrefix("s-") && !keep.contains(name) {
            FileIO.remove(directory.appendingPathComponent(name))
        }
    }
}
