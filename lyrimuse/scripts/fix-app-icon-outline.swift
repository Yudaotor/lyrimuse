// 修 AppIcon.icns 的外轮廓，让系统不再给图标套灰色底板。换 App 图标后跑一遍，画布、图案、大小都不动。
//
// macOS 26 起，系统按图自己的轮廓决定要不要套灰底板：外轮廓跟苹果的连续圆角方块（圆角 = 边长 × 0.225）
// 对不上就把图缩小、外面套一块灰色圆角板。只看轮廓，图铺不铺满画布都一样。做三件事：
//   1. 512 / 1024 像素的图，轮廓跟标准形状平均差超过 0.5 像素的，按原包围盒套标准轮廓：
//      缺的一圈用最近的实心像素补，多的裁掉。256 及以下原样不动（像素少，差不到半个像素）。
//   2. 去掉 1x 屏专用的 16×16、32×32（ic04 / ic05 等）：像素太少，轮廓再标准系统也会套灰板；
//      没有这两张时系统拿 2x 的图缩，不套。
//   3. 其余数据块逐字节照抄。
//
// 用法（在 lyrimuse/ 下）：
//   swift scripts/fix-app-icon-outline.swift <输入.icns> <输出.icns>
//   swift scripts/fix-app-icon-outline.swift --check <icns>
// 已经合格的图重复跑不会再变。守卫在 selftest 的 app-icon 组，论证见 14 章决策 362。
import AppKit
import SwiftUI

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("❌ \(message)\n".utf8))
    exit(1)
}

let maxDeviation = 0.5
let smallOneX: Set<String> = ["ic04", "ic05", "icp4", "icp5", "is32", "s8mk", "il32", "l8mk"]
let pngSides = ["ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256, "ic14": 512, "ic09": 512, "ic10": 1024]

struct Chunk {
    let type: String
    var payload: Data
}

func readChunks(_ path: String) -> [Chunk] {
    guard let data = FileManager.default.contents(atPath: path), data.count > 8, data.prefix(4) == Data("icns".utf8)
    else { fail("读不出 icns：\(path)") }
    let bytes = [UInt8](data)
    var chunks: [Chunk] = [], at = 8
    while at + 8 <= bytes.count {
        let length = bytes[(at + 4)..<(at + 8)].reduce(0) { $0 << 8 | Int($1) }
        guard length >= 8, at + length <= bytes.count, let type = String(bytes: bytes[at..<(at + 4)], encoding: .ascii)
        else { fail("icns 数据块损坏，偏移 \(at)") }
        chunks.append(Chunk(type: type, payload: Data(bytes[(at + 8)..<(at + length)])))
        at += length
    }
    return chunks
}

func write(_ chunks: [Chunk], to path: String) {
    func bigEndian(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
    var body = Data()
    for chunk in chunks { body += Data(chunk.type.utf8) + bigEndian(chunk.payload.count + 8) + chunk.payload }
    do { try (Data("icns".utf8) + bigEndian(body.count + 8) + body).write(to: URL(fileURLWithPath: path)) } catch { fail("写不了 \(path)：\(error)") }
}

/// 一张图的预乘 RGBA（行从上往下）。
struct Pixels {
    let side: Int
    let space: CGColorSpace
    var rgba: [UInt8]

    init(side: Int, space: CGColorSpace, draw: (CGContext) -> Void) {
        self.side = side
        self.space = space
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = context.data else { fail("建不了 \(side) 像素的画布") }
        draw(context)
        rgba = [UInt8](UnsafeRawBufferPointer(start: base, count: side * side * 4))
    }

    init(png: Data, type: String) {
        guard let image = NSBitmapImageRep(data: png)?.cgImage, image.width == image.height else { fail("\(type) 不是方形 PNG") }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        self.init(side: image.width, space: space) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    func alpha(_ index: Int) -> Int { Int(rgba[index * 4 + 3]) }

    /// 半透明以上像素的包围盒（行从上往下）。
    var box: CGRect {
        var left = side, right = -1, top = side, bottom = -1
        for y in 0..<side {
            for x in 0..<side where alpha(y * side + x) > 127 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left else { fail("\(side) 像素的图是空的") }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    /// 同一个包围盒里标准圆角方块的覆盖率。
    var standard: Pixels {
        let box = self.box
        return Pixels(side: side, space: space) {
            $0.translateBy(x: 0, y: CGFloat(side))
            $0.scaleBy(x: 1, y: -1)
            $0.addPath(RoundedRectangle(cornerRadius: min(box.width, box.height) * 0.225, style: .continuous).path(in: box).cgPath)
            $0.setFillColor(CGColor(gray: 1, alpha: 1))
            $0.fillPath()
        }
    }

    /// 轮廓跟标准形状沿周长平均差几个像素。
    var deviation: Double {
        let box = self.box, standard = self.standard
        var total = 0
        for index in 0..<(side * side) { total += abs(alpha(index) - standard.alpha(index)) }
        return Double(total) / 255 / Double(2 * (box.width + box.height))
    }

    /// 套上标准轮廓：轮廓里面、离缺口一格以外的实心像素一个字节不改。
    func outlined() -> Pixels {
        let standard = self.standard
        var result = self
        var color = [Int: (Double, Double, Double)](), seeds = color
        func solid(_ index: Int) -> Bool { alpha(index) >= 250 }
        func neighbors(_ index: Int) -> [Int] {
            let x = index % side, y = index / side
            return [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)].compactMap { dx, dy in
                (0..<side).contains(x + dx) && (0..<side).contains(y + dy) ? (y + dy) * side + x + dx : nil
            }
        }
        /// 实心边缘最外一格也重算：那一格是原图抗锯齿的阶梯，颜色一深一浅，往外补会拖出条纹。
        let missing = (0..<(side * side)).filter { index in
            standard.alpha(index) > 0 && (!solid(index) || neighbors(index).contains { !solid($0) && standard.alpha($0) > 0 })
        }
        let pending = Set(missing)
        func known(_ index: Int) -> (Double, Double, Double)? {
            if let filled = color[index] { return filled }
            guard solid(index), !pending.contains(index) else { return nil }
            if let seed = seeds[index] { return seed }
            /// 比四周 7×7 的中位颜色暗就用中位颜色：贴着边的细暗线不往外拖成一块暗斑。
            let x = index % side, y = index / side
            let around = (max(0, y - 3)...min(side - 1, y + 3)).flatMap { row in
                (max(0, x - 3)...min(side - 1, x + 3)).map { row * side + $0 }
            }.filter { solid($0) && !pending.contains($0) }
            func channel(_ offset: Int) -> Double {
                let sorted = around.map { rgba[$0 * 4 + offset] }.sorted()
                return Double(max(rgba[index * 4 + offset], sorted[sorted.count / 2]))
            }
            let seed = (channel(0), channel(1), channel(2))
            seeds[index] = seed
            return seed
        }
        func average(_ index: Int) -> (Double, Double, Double)? {
            let near = neighbors(index).compactMap(known)
            guard !near.isEmpty else { return nil }
            let sum = near.reduce((0.0, 0.0, 0.0)) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
            let count = Double(near.count)
            return (sum.0 / count, sum.1 / count, sum.2 / count)
        }
        var rest = missing
        while !rest.isEmpty {
            let filled = rest.compactMap { index in average(index).map { (index, $0) } }
            guard !filled.isEmpty else { fail("轮廓里有一片没有实心像素可补，图不对") }
            for (index, value) in filled { color[index] = value }
            rest = rest.filter { color[$0] == nil }
        }
        /// 补出来的颜色再跟四周抹匀几遍。
        for _ in 0..<12 {
            for (index, value) in missing.compactMap({ index in average(index).map { (index, $0) } }) { color[index] = value }
        }
        for index in 0..<(side * side) {
            let coverage = standard.alpha(index)
            guard color[index] != nil || coverage != 255 else { continue }
            let source = coverage == 0 ? (0, 0, 0) : (known(index) ?? (0, 0, 0))
            let scale = Double(coverage) / 255
            result.rgba[index * 4] = UInt8((source.0 * scale).rounded())
            result.rgba[index * 4 + 1] = UInt8((source.1 * scale).rounded())
            result.rgba[index * 4 + 2] = UInt8((source.2 * scale).rounded())
            result.rgba[index * 4 + 3] = UInt8(coverage)
        }
        return result
    }

    var png: Data {
        var bytes = rgba
        guard let context = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fail("编不出 PNG") }
        return data
    }
}

func report(_ chunks: [Chunk]) -> Bool {
    var good = true
    for chunk in chunks {
        if smallOneX.contains(chunk.type) {
            print("  \(chunk.type) 1x 屏专用小图，会被套灰底板"); good = false
        } else if let side = pngSides[chunk.type] {
            let deviation = Pixels(png: chunk.payload, type: chunk.type).deviation
            if deviation > maxDeviation { good = false }
            print("  \(chunk.type) \(side)px 轮廓平均差 \(String(format: "%.2f", deviation)) 像素\(deviation > maxDeviation ? "，会被套灰底板" : "")")
        }
    }
    return good
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2 else { fail("用法：fix-app-icon-outline.swift <输入.icns> <输出.icns>，或 --check <icns>") }
if arguments[0] == "--check" {
    exit(report(readChunks(arguments[1])) ? 0 : 1)
}
var chunks = readChunks(arguments[0]).filter { !smallOneX.contains($0.type) && $0.type != "TOC " }
var repaired: [Data: Data] = [:]
for index in chunks.indices where (pngSides[chunks[index].type] ?? 0) >= 512 {
    let payload = chunks[index].payload
    if repaired[payload] == nil {
        let pixels = Pixels(png: payload, type: chunks[index].type)
        repaired[payload] = pixels.deviation > maxDeviation ? pixels.outlined().png : payload
    }
    chunks[index].payload = repaired[payload] ?? payload
}
write(chunks, to: arguments[1])
print("✅ \(arguments[1])")
exit(report(readChunks(arguments[1])) ? 0 : 1)
