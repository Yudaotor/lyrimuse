import Accelerate
import AppKit
import SwiftUI

/// App 图标的轮廓:外轮廓跟苹果的连续圆角方块对不上,macOS 26 起系统会把图缩小、外面套一块灰色圆角板。见 14 章决策 362。
/// 红了就跑 `swift scripts/fix-app-icon-outline.swift AppIcon.icns <输出.icns>`,判据跟那个脚本同步改。
func runAppIconShapeTests() {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard let data = try? Data(contentsOf: package.appendingPathComponent("AppIcon.icns")), data.prefix(4) == Data("icns".utf8) else {
        expectEqual(false, true, "App 图标: 读得到 lyrimuse/AppIcon.icns")
        return
    }
    let bytes = [UInt8](data)
    var chunks: [(type: String, payload: Data)] = [], at = 8
    while at + 8 <= bytes.count {
        let length = bytes[(at + 4)..<(at + 8)].reduce(0) { $0 << 8 | Int($1) }
        guard length >= 8, at + length <= bytes.count else { break }
        chunks.append((String(decoding: bytes[at..<(at + 4)], as: UTF8.self), Data(bytes[(at + 8)..<(at + length)])))
        at += length
    }
    expectEqual(at, bytes.count, "App 图标: icns 数据块读到底,没有残块")

    let types = Set(chunks.map(\.type))
    expectEqual(types.intersection(["ic04", "ic05", "icp4", "icp5", "is32", "s8mk", "il32", "l8mk"]).sorted(), [],
                "App 图标: 不带 1x 屏专用的 16×16 / 32×32(带着时 1x 屏的小图标会被套灰底板)")
    let sides = ["ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256, "ic14": 512, "ic09": 512, "ic10": 1024]
    expectEqual(Set(sides.keys).subtracting(types).sorted(), [], "App 图标: 32～1024 像素各档都在")

    var measured: [Data: AppIconOutline?] = [:]
    for (type, payload) in chunks {
        guard let side = sides[type] else { continue }
        let outline = measured[payload] ?? AppIconOutline(png: payload)
        measured[payload] = .some(outline)
        guard let outline else {
            expectEqual(false, true, "App 图标: \(type) 是方形 PNG")
            continue
        }
        expectEqual(outline.side, side, "App 图标: \(type) 是 \(side) 像素")
        expectEqual(outline.deviation <= 0.5, true,
                    "App 图标: \(type)(\(side)px)外轮廓跟连续圆角方块平均差不超过半个像素,实际 \(String(format: "%.2f", outline.deviation))")
        // App 里关于页、灵动岛、引导页直接画这份图,节日配件的比例也按它量:四周留边变了那些地方都要跟着改。
        expectEqual(outline.margin <= max(1, Double(side) * 0.01), true,
                    "App 图标: \(type)(\(side)px)图案铺满画布,四周留边不超过 1%,实际 \(outline.margin) 像素")
    }
}

/// 一档图标的外轮廓:四周最大留边、跟同一包围盒里标准圆角方块沿周长平均差几个像素。
private struct AppIconOutline {
    let side: Int
    let margin: Double
    let deviation: Double

    init?(png: Data) {
        guard let image = NSBitmapImageRep(data: png)?.cgImage, image.width == image.height, image.width > 0 else { return nil }
        let n = image.width
        func alpha(_ draw: (CGContext) -> Void) -> [Float]? {
            guard let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
                  let base = context.data else { return nil }
            draw(context)
            var values = [Float](repeating: 0, count: n * n)
            vDSP_vfltu8(base.assumingMemoryBound(to: UInt8.self), 1, &values, 1, vDSP_Length(n * n))
            return values
        }
        guard let own = alpha({ $0.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n)) }) else { return nil }
        /// 第 index 行(列)里最实的那个像素。
        func peak(_ index: Int, row: Bool) -> Float {
            own.withUnsafeBufferPointer { values in
                var peak: Float = 0
                vDSP_maxv(values.baseAddress! + (row ? index * n : index), row ? 1 : n, &peak, vDSP_Length(n))
                return peak
            }
        }
        let rows = (0..<n).filter { peak($0, row: true) > 127 }, columns = (0..<n).filter { peak($0, row: false) > 127 }
        guard let left = columns.first, let right = columns.last, let top = rows.first, let bottom = rows.last else { return nil }
        // CoreGraphics 的 y 轴朝上,位图行从上往下。
        let box = CGRect(x: left, y: n - 1 - bottom, width: right - left + 1, height: bottom - top + 1)
        let path = RoundedRectangle(cornerRadius: min(box.width, box.height) * 0.225, style: .continuous).path(in: box).cgPath
        guard let standard = alpha({
            $0.addPath(path)
            $0.fillPath()
        }) else { return nil }
        var difference = [Float](repeating: 0, count: n * n), total: Float = 0
        vDSP_vsub(standard, 1, own, 1, &difference, 1, vDSP_Length(n * n))
        vDSP_svemg(difference, 1, &total, vDSP_Length(n * n))
        side = n
        margin = Double(max(left, top, n - 1 - right, n - 1 - bottom))
        deviation = Double(total) / 255 / Double(2 * (box.width + box.height))
    }
}
