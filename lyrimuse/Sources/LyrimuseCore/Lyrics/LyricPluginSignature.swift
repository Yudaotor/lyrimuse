import CryptoKit
import Foundation
import LyrimuseCoreBase

// 自定义歌词来源的更新签名:清单的 publicKey 和脚本最后那一行签名怎么认、怎么验,以及一份脚本对着这个来源第一次安装时
// 记下的公钥过不过得去。签名是 Ed25519,签的是签名行之前的全部字节。规则见 14 章「自定义歌词来源」、14 章决策 269;
// 引擎 pluginsignature.go 是同一套拆法(plugin-validate 用),两边要同步改。

public enum LyricPluginSignature {
    /// 签名行的开头;后面跟空格的才算签名行。
    static let marker = "// @lyrimuse-signature"
    /// 签名行里签名之前的部分,后面紧跟 64 字节签名的标准 base64。
    static let prefix = marker + " ed25519:"
    static let keySize = 32
    static let signatureSize = 64

    public enum Split: Equatable, Sendable {
        /// 最后一行不是签名行。
        case absent
        /// 最后一行是签名行,但写坏了(算法不认识、base64 不对、长度不对)。
        case malformed
        /// `message` 是被签的那一段:签名行之前的全部字节,含它前面那个换行。
        case signed(message: Data, signature: Data)
    }

    /// 把脚本全文拆成被签的那一段和签名。签名行必须是文件的最后一行(后面最多一个换行),顶着行首写。
    public static func split(_ script: Data) -> Split {
        let bytes = [UInt8](script)
        var end = bytes.count
        if end > 0, bytes[end - 1] == 0x0A { end -= 1 }
        if end > 0, bytes[end - 1] == 0x0D { end -= 1 }
        let start = (bytes[..<end].lastIndex(of: 0x0A) ?? -1) + 1
        let line = Array(bytes[start..<end])
        let mark = Array(marker.utf8)
        guard line.starts(with: mark), line.count == mark.count || line[mark.count] == 0x20 else { return .absent }
        let lead = Array(prefix.utf8)
        guard line.starts(with: lead), let text = String(bytes: line[lead.count...], encoding: .utf8),
              let signature = strictBase64(text, size: signatureSize) else { return .malformed }
        return .signed(message: Data(bytes[..<start]), signature: signature)
    }

    /// 一段恰好编码 `size` 字节的标准 base64:带填充、没有多余的位、不夹别的字符。
    static func strictBase64(_ text: String, size: Int) -> Data? {
        guard let data = Data(base64Encoded: text), data.count == size, data.base64EncodedString() == text else { return nil }
        return data
    }

    /// 清单 publicKey 的 32 字节;没写、写法不对返回 nil。
    public static func keyBytes(_ text: String?) -> Data? {
        guard let text else { return nil }
        return strictBase64(text, size: keySize)
    }

    /// 公钥的指纹:32 字节公钥的 sha256(十六进制小写)。写法不对返回 nil。
    public static func fingerprint(_ publicKey: String?) -> String? {
        keyBytes(publicKey).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    /// 指纹在界面上的缩写:前 16 位十六进制,四位一组。
    public static func shortFingerprint(_ fingerprint: String) -> String {
        let head = Array(fingerprint.prefix(16))
        return stride(from: 0, to: head.count, by: 4).map { String(head[$0..<min($0 + 4, head.count)]) }.joined(separator: " ")
    }

    /// 界面上「签名」一行要的两样:公钥指纹的缩写和全文。公钥没写、写法不对返回 nil。
    public static func fingerprintPair(_ publicKey: String?) -> (short: String, full: String)? {
        fingerprint(publicKey).map { (shortFingerprint($0), $0) }
    }

    public enum Verdict: Equatable, Sendable {
        case valid
        /// 文件末尾没有签名行。
        case missing
        /// 签名行写坏了,或者跟内容、公钥对不上。
        case invalid
    }

    /// `script` 是不是用 `publicKey`(32 字节)那把钥签的。
    public static func verify(_ script: Data, publicKey: Data) -> Verdict {
        switch split(script) {
        case .absent: return .missing
        case .malformed: return .invalid
        case .signed(let message, let signature):
            guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return .invalid }
            return key.isValidSignature(signature, for: message) ? .valid : .invalid
        }
    }
}

/// 一份脚本的签名对着这个来源记下的公钥过不过得去。安装、更新、从本机文件更新、重新确认都按它判。
public enum LyricPluginSigning: Equatable, Sendable {
    /// 没有签名这回事:这个来源没记过公钥(或是新装),这份清单也没有公钥。
    case unsigned
    /// 清单带公钥,签名验过。`firstUse`:这把钥这一次才记下(新装,或者装着的那份没有公钥)。
    case verified(firstUse: Bool)
    case rejected(Reason)

    public enum Reason: String, Equatable, Sendable, CaseIterable {
        /// 清单的 publicKey 不是合规的公钥。
        case malformedKey
        /// 清单有公钥,文件末尾没有签名行。
        case missingSignature
        /// 签名行写坏了,或者跟内容、公钥对不上。
        case badSignature
        /// 清单的公钥不是记下的那一把。
        case keyChanged
        /// 记着公钥,这份清单却没有公钥。
        case keyRemoved
    }

    /// plugin-validate 报告里签名这一步的错误(引擎 pluginsigncli.go 的 pluginToolStageSignature / pluginSignatureCode*)。
    public static let validateStage = "signature"
    public static let validateMissingCode = "signature_missing"

    /// `manifestKey` 是这份脚本清单里的 publicKey;`pinnedKey` 是这个来源装着的那份记下的(meta.json 的 publicKey),
    /// 没装、没记时为 nil 或空串。记着公钥时一律按记下的那一把验。
    public static func check(script: Data, manifestKey: String?, pinnedKey: String?) -> LyricPluginSigning {
        let declared = present(manifestKey)
        if let pinned = present(pinnedKey) {
            guard let declared else { return .rejected(.keyRemoved) }
            guard let declaredBytes = LyricPluginSignature.keyBytes(declared) else { return .rejected(.malformedKey) }
            guard let pinnedBytes = LyricPluginSignature.keyBytes(pinned), pinnedBytes == declaredBytes else { return .rejected(.keyChanged) }
            return verdict(script, key: pinnedBytes, firstUse: false)
        }
        guard let declared else { return .unsigned }
        guard let key = LyricPluginSignature.keyBytes(declared) else { return .rejected(.malformedKey) }
        return verdict(script, key: key, firstUse: true)
    }

    /// plugin-validate 没过、而且是栽在签名这一步时的原因;别的错返回 nil。
    public static func rejection(of validation: LyricPluginValidation) -> Reason? {
        guard !validation.ok, let issue = validation.errors.first, issue.stage == validateStage else { return nil }
        return issue.code == validateMissingCode ? .missingSignature : .badSignature
    }

    private static func present(_ key: String?) -> String? {
        guard let key, !key.isEmpty else { return nil }
        return key
    }

    private static func verdict(_ script: Data, key: Data, firstUse: Bool) -> LyricPluginSigning {
        switch LyricPluginSignature.verify(script, publicKey: key) {
        case .valid: return .verified(firstUse: firstUse)
        case .missing: return .rejected(.missingSignature)
        case .invalid: return .rejected(.badSignature)
        }
    }
}
