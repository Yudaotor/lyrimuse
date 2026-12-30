import Foundation
import LyrimuseCore
import LyrimuseCoreBase

/// 自带的简繁规则(`HanScriptTransform`):跟 ICU 的规则表同一份,词组、前后文、四字节字、不该动的字都照着来。
func runHanScriptTransformTests() {
    let traditional = HanScriptTransform.toTraditional, simplified = HanScriptTransform.toSimplified
    for (text, expected, note) in [
        ("头发", "頭髮", "词组优先于单字"), ("出发", "出發", "没命中词组走单字"), ("一发不可收拾", "一髮不可收拾", "一对多按词组表"),
        ("五斗胆", "五斗膽", "前后文先于词组"), ("斗胆", "斗胆", "前文不符时照词组"), ("三海里", "三海里", "前后文的键可以是两个字"),
        ("海里", "海裡", "前文不符时照词组"), ("一只", "一隻", "前文符合"), ("两只", "兩只", "前文看的是已经转好的字"),
        ("一出戏", "一齣戲", "前后都要符合"), ("出戏", "出戲", "缺前文不换"), ("心脏", "心臟", "前文"), ("脏腑", "臟腑", "后文"),
        ("𬞟", "蘋", "四字节的字换成三字节"), ("a头é发\u{301}👍🏻", "a頭é發\u{301}👍🏻", "夹着别的文字、组合符、表情"),
        ("", "", "空串"), ("plain é ü", "plain é ü", "没有汉字"), ("かな", "かな", "假名不动"), ("发", "發", "单字在结尾"),
    ] {
        expectEqual(Array(traditional(text).unicodeScalars), Array(expected.unicodeScalars), "简转繁: \(note)(\(text))")
    }
    for (text, expected, note) in [
        ("頭髮", "头发", "单字"), ("著名", "著名", "词组里不动的字"), ("看著", "看着", "同一个字单独转"), ("沈默", "沉默", "同一个字在不同词组里"),
        ("消沈", "消沉", "词组"), ("蔿", "𫇭", "三字节的字换成四字节"), ("已经是简体", "已经是简体", "没有可换的字"),
    ] {
        expectEqual(Array(simplified(text).unicodeScalars), Array(expected.unicodeScalars), "繁转简: \(note)(\(text))")
    }
    // 每个汉字单独转一遍,跟系统的比。系统各版本的规则可能有增减,差几个不算错,差一批就是表坏了或查法错了。
    var different = 0
    for value in 0x3400...0x9FFF {
        guard let scalar = Unicode.Scalar(value) else { continue }
        let text = String(scalar)
        if traditional(text) != text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) { different += 1 }
        if simplified(text) != text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) { different += 1 }
    }
    expectEqual(different < 60, true, "简繁规则: 单字跟系统 ICU 一致(差 \(different) 个)")
    // 表要排好序才二分得到:每个键都查得到自己。
    for (name, unsorted) in [("简转繁", HanScriptTransform.unsortedGroups(toTraditional: true)),
                             ("繁转简", HanScriptTransform.unsortedGroups(toTraditional: false))] {
        expectEqual(unsorted, [], "简繁规则: \(name)的表按键排好、没有重复")
    }
    // 简繁转换只走自带的表:找系统要一次转换器,它就常驻几 MB。注释里写名字不算。
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let names = ["Hans-Hant", "Hant-Hans", "Simplified-Traditional", "Traditional-Simplified"]
    var scanned = 0, direct: [String] = []
    for target in ["LyrimuseCoreBase", "LyrimuseCore", "lyrimuse"] {
        for case let url as URL in FileManager.default.enumerator(at: sources.appendingPathComponent(target), includingPropertiesForKeys: nil) ?? .init()
        where url.pathExtension == "swift" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            scanned += 1
            guard names.contains(where: { sourceBytes(text, contain: $0) }) else { continue }
            for line in text.split(separator: "\n") where names.contains(where: { sourceBytes(line, contain: "\"\($0)\"") }) {
                if !line.drop(while: { $0 == " " }).hasPrefix("//") { direct.append(url.lastPathComponent) }
            }
        }
    }
    if scanned > 0 { expectEqual(direct, [], "简繁转换: 不直接用系统的转换器") }
}
