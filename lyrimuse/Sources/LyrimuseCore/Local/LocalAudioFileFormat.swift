import AudioToolbox
import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 读本机音频文件的编码、采样率、位深、码率(声音面板顶行的文件格式,见 05 章决策 199)。AudioToolbox 打不开的(DSD 等)、
/// 编码不认识的为 nil。只读文件头,会读盘,别在主线程调。
public enum LocalAudioFileFormat {
    public static func read(path: String) -> NotchSoundQuality.FileFormat? {
        var fileID: AudioFileID?
        guard AudioFileOpenURL(URL(fileURLWithPath: path) as CFURL, .readPermission, 0, &fileID) == noErr,
              let file = fileID else { return nil }
        defer { AudioFileClose(file) }
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &description) == noErr,
              let codec = NotchSoundQuality.codec(formatID: description.mFormatID,
                                                  pathExtension: URL(fileURLWithPath: path).pathExtension)
        else { return nil }
        // 压缩的无损编码(FLAC、ALAC)的 mBitsPerChannel 是 0,位深在 SourceBitDepth;有损编码的 SourceBitDepth 不是位深,不读。
        var bits = Int(description.mBitsPerChannel)
        if bits == 0, codec.lossless {
            var source: Int32 = 0
            size = UInt32(MemoryLayout<Int32>.size)
            if AudioFileGetProperty(file, kAudioFilePropertySourceBitDepth, &size, &source) == noErr { bits = Int(abs(source)) }
        }
        var bitRate: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let rateRead = AudioFileGetProperty(file, kAudioFilePropertyBitRate, &size, &bitRate) == noErr
        return NotchSoundQuality.FileFormat(codec: codec.name, lossless: codec.lossless, sampleRate: description.mSampleRate,
                                            bitDepth: bits > 0 ? bits : nil,
                                            bitRate: rateRead && bitRate > 0 ? Int(bitRate) : nil)
    }
}
