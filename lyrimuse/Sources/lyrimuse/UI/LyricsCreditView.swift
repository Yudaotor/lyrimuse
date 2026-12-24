import AppKit
import LyrimuseCore
import SwiftUI

/// 要署名的歌词(`LyricsCredit`)在能点的界面里的那一行:「Lyrics from Unison · submitted by 提交者」,「Unison」和提交者各是一个链接,
/// 点了用默认浏览器打开。放不下时折行。字体、字色由外面给。显示处的全表见 14 章决策 366。
struct LyricsCreditView: View {
    let credit: LyricsCredit
    var alignment: TextAlignment = .leading

    var body: some View {
        Text(Self.attributed(credit))
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                LyricsSourceLinkOpener.open(url)
                return .handled
            })
    }

    private static func attributed(_ credit: LyricsCredit) -> AttributedString {
        credit.parts.reduce(into: AttributedString()) { out, part in
            var piece = AttributedString(part.text)
            if let url = part.url {
                piece.link = url
                piece.underlineStyle = .single
            }
            out += piece
        }
    }
}

extension LyricsCredit {
    /// 拷贝出去的歌词末尾附上的署名(空一行再写)。
    func appended(to text: String) -> String {
        exportLines.isEmpty ? text : text + "\n\n" + exportLines.joined(separator: "\n")
    }
}
