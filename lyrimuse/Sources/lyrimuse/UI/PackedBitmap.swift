import Compression
import CoreGraphics
import Foundation

/// 画好的位图压着存(LZ4),谁要像素谁当场解一份、用完即放。给长期挂在图层上的图用:Core Animation 提交时自己留一份像素,
/// `CGImage` 底下那份之后没人读,原样留着就是同一张图占两份(见 07 章决策 270)。解出来的像素跟画的时候逐字节相同。
///
/// 单通道的图建成图像遮罩(`decode` 反过来,255 = 不透明):`CGImageCreate` 不收「只有透明度」的位图,
/// 图像遮罩当图层的 `contents` 或遮罩,效果跟 `CGContext.makeImage()` 出来的单通道图一样。
enum PackedBitmap {
    /// 压不小的(太小、像照片一样没有大片同色)返回 nil,调用方照用原图。
    static func image(from context: CGContext) -> CGImage? {
        context.flush()
        let length = context.bytesPerRow * context.height
        guard length >= minimumBytes, let pixels = context.data, let packed = Storage(pixels, length: length) else { return nil }
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0,
            getBytePointer: { info in
                info.flatMap { UnsafeRawPointer(Unmanaged<Storage>.fromOpaque($0).takeUnretainedValue().unpack()) }
            },
            releaseBytePointer: { _, bytes in free(UnsafeMutableRawPointer(mutating: bytes)) },
            getBytesAtPosition: nil,
            releaseInfo: { info in info.map { Unmanaged<Storage>.fromOpaque($0).release() } })
        let info = Unmanaged.passRetained(packed)
        guard let provider = CGDataProvider(directInfo: info.toOpaque(), size: off_t(length), callbacks: &callbacks) else {
            info.release()
            return nil
        }
        if context.alphaInfo == .alphaOnly {
            return CGImage(maskWidth: context.width, height: context.height, bitsPerComponent: context.bitsPerComponent,
                           bitsPerPixel: context.bitsPerPixel, bytesPerRow: context.bytesPerRow, provider: provider,
                           decode: [1, 0], shouldInterpolate: true)
        }
        guard let space = context.colorSpace else { return nil }
        return CGImage(width: context.width, height: context.height, bitsPerComponent: context.bitsPerComponent,
                       bitsPerPixel: context.bitsPerPixel, bytesPerRow: context.bytesPerRow, space: space,
                       bitmapInfo: context.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// 比这小的不压:省下的还不够一份包装。
    private static let minimumBytes = 2048

    private final class Storage: Sendable {
        private let packed: Data
        private let length: Int

        init?(_ pixels: UnsafeRawPointer, length: Int) {
            self.length = length
            let capacity = length * 3 / 4
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { buffer.deallocate() }
            let size = compression_encode_buffer(buffer, capacity, pixels.assumingMemoryBound(to: UInt8.self), length, nil,
                                                 COMPRESSION_LZ4)
            guard size > 0 else { return nil }
            packed = Data(bytes: buffer, count: size)
        }

        /// 解出整张图的像素,由调用方 `free`。
        func unpack() -> UnsafeMutableRawPointer? {
            guard let pixels = malloc(length) else { return nil }
            let size = packed.withUnsafeBytes { source -> Int in
                guard let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(pixels.assumingMemoryBound(to: UInt8.self), length, from, source.count, nil,
                                                 COMPRESSION_LZ4)
            }
            guard size == length else {
                free(pixels)
                return nil
            }
            return pixels
        }
    }
}
