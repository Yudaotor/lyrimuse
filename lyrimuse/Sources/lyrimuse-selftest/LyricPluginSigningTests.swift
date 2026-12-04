import CryptoKit
import Foundation
import LyrimuseCore

// 自定义歌词来源的更新签名(14 章「自定义歌词来源」):签名行怎么拆、公钥怎么认、验签;一份脚本对着第一次安装时记下的
// 公钥过不过得去(换钥、去钥、原来没钥后来加钥);安装那一道闸;跟引擎那一侧同一份样本对拍;App 里几处接线的源码契约。

private typealias Finding = LyricPluginUpdateFinding
private typealias Outcome = LyricPluginUpdate.Outcome
private typealias Signing = LyricPluginSigning
private typealias Split = LyricPluginSignature.Split

@MainActor
func runLyricPluginSigningTests() {
    lyricPluginSignatureSplit()
    lyricPluginSignatureKeysAndVerify()
    lyricPluginSigningPolicy()
    lyricPluginSigningOutcome()
    lyricPluginSigningInstallGate()
    lyricPluginSigningMatchesEngine()
    lyricPluginSigningWiring()
}

private let signingRepoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

private func signingRepoText(_ path: String) -> String {
    (try? String(contentsOfFile: signingRepoRoot.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
}

/// 由名字推出来的测试私钥(名字不同就是另一把)。
private func signingKey(_ name: String) -> Curve25519.Signing.PrivateKey {
    let seed = Data(SHA256.hash(data: Data(("lyrimuse selftest signing key " + name).utf8)))
    return try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)
}

private func publicKeyText(_ key: Curve25519.Signing.PrivateKey) -> String { key.publicKey.rawRepresentation.base64EncodedString() }

private let signaturePrefix = "// @lyrimuse-signature ed25519:"

/// 给 `body` 接上 `key` 的签名行。
private func signed(_ body: String, by key: Curve25519.Signing.PrivateKey) -> Data {
    let message = Data(body.utf8)
    let signature = try! key.signature(for: message)
    return message + Data((signaturePrefix + signature.base64EncodedString() + "\n").utf8)
}

/// 一份清单带着 `publicKey`(nil 不写)的脚本正文,以换行结尾。
private func signingScript(version: String = "1.0.0", publicKey: String?, id: String = "com.example.signed") -> String {
    let key = publicKey.map { #","publicKey":"\#($0)""# } ?? ""
    return """
    /* @lyrimuse-plugin
    {"id":"\(id)","name":"Signed Sample","version":"\(version)","apiVersion":"0.1","hosts":["https://lyrics.example.com"],"provides":["line"]\(key)}
    */
    module.exports = { lyrics: { async search() { return []; } } };

    """
}

private func signingManifest(version: String = "1.0.0", publicKey: String?, id: String = "com.example.signed") -> LyricPluginManifest {
    var m = LyricPluginManifest(id: id, name: "Signed Sample", version: version, hosts: ["https://lyrics.example.com"], provides: ["line"])
    m.publicKey = publicKey
    return m
}

private func signingValidation(_ manifest: LyricPluginManifest, script: Data) -> LyricPluginValidation {
    LyricPluginValidation(ok: true, sha256: LyricPluginUpdate.sha256(script), bytes: script.count, manifest: manifest)
}

// MARK: - 签名行

private func lyricPluginSignatureSplit() {
    let key = signingKey("a")
    let body = "/* @lyrimuse-plugin {} */\nmodule.exports = {};\n"
    let signature = try! key.signature(for: Data(body.utf8))
    let line = signaturePrefix + signature.base64EncodedString()
    func split(_ text: String) -> Split { LyricPluginSignature.split(Data(text.utf8)) }
    let good = Split.signed(message: Data(body.utf8), signature: signature)

    expectEqual(split(body), .absent, "签名行: 没有签名行")
    expectEqual(split(body + line + "\n"), good, "签名行: 最后一行是签名,被签的是它前面的全部字节")
    expectEqual(split(body + line), good, "签名行: 后面不带换行也认")
    expectEqual(split(body + line + "\r\n"), good, "签名行: CRLF 结尾也认")
    expectEqual(split(body + line + "\n// end\n"), .absent, "签名行: 后面还有一行就不是签名行")
    expectEqual(split(body + line + "\n\n"), .absent, "签名行: 后面多一个空行不认")
    expectEqual(split(body + " " + line + "\n"), .absent, "签名行: 没顶着行首不认")
    expectEqual(split("module.exports = {}; " + line + "\n"), .absent, "签名行: 接在代码后面不认")
    expectEqual(split(body + "// @lyrimuse-signatures are nice\n"), .absent, "签名行: 开头相像的别的注释不算")
    expectEqual(split(body + "// @lyrimuse-signature\n"), .malformed, "签名行: 只有标记算写坏了")
    expectEqual(split(body + "// @lyrimuse-signature rsa:" + signature.base64EncodedString() + "\n"), .malformed, "签名行: 不认识的算法算写坏了")
    expectEqual(split(body + signaturePrefix + String(repeating: "!", count: 88) + "\n"), .malformed, "签名行: 不是 base64 算写坏了")
    expectEqual(split(body + signaturePrefix + signature.prefix(63).base64EncodedString() + "\n"), .malformed, "签名行: 签名长度不对算写坏了")
    expectEqual(split(body + line + " \n"), .malformed, "签名行: 签名后面带空格算写坏了")
    expectEqual(split(line + "\n"), .signed(message: Data(), signature: signature), "签名行: 整个文件只有签名行时被签的是空")
    expectEqual(split(""), .absent, "签名行: 空文件")
    expectEqual(split("x\n" + line), .signed(message: Data("x\n".utf8), signature: signature), "签名行: 被签的一段含签名行前面那个换行")
}

private func lyricPluginSignatureKeysAndVerify() {
    let key = signingKey("a"), other = signingKey("b")
    let text = publicKeyText(key)
    expectEqual(text.count, 44, "公钥: 32 字节的 base64 是 44 个字符")
    expectEqual(LyricPluginSignature.keyBytes(text), key.publicKey.rawRepresentation, "公钥: 合规的写法认")
    let urlSafe = Data(repeating: 0xfb, count: 32).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    // 最后一个编码字符里多出来的两位不是 0:解出来是同样的 32 字节,写法不规范。
    let loose = Data(repeating: 0, count: 32).base64EncodedString().replacingOccurrences(of: "A=", with: "B=")
    for (name, bad) in [("没写", nil as String?), ("空串", ""), ("短了", Data(count: 31).base64EncodedString()), ("长了", Data(count: 33).base64EncodedString()),
                        ("没有填充", String(text.dropLast())), ("带换行", text + "\n"), ("带空格", " " + text), ("url 写法", urlSafe),
                        ("十六进制", String(repeating: "ab", count: 32)), ("多余的位", loose)] {
        expectEqual(LyricPluginSignature.keyBytes(bad), nil, "公钥: \(name)不认")
        expectEqual(LyricPluginSignature.fingerprint(bad), nil, "公钥指纹: \(name)没有指纹")
    }
    let fingerprint = LyricPluginSignature.fingerprint(text) ?? ""
    expectEqual(fingerprint, SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined(),
                "公钥指纹: 32 字节公钥的 sha256,十六进制小写")
    expectEqual(fingerprint.count, 64, "公钥指纹: 64 位")
    expectNotEqual(LyricPluginSignature.fingerprint(publicKeyText(other)), fingerprint, "公钥指纹: 不同的钥指纹不同")

    let body = signingScript(publicKey: text)
    let good = signed(body, by: key)
    func verify(_ script: Data, _ with: Curve25519.Signing.PrivateKey = key) -> LyricPluginSignature.Verdict {
        LyricPluginSignature.verify(script, publicKey: with.publicKey.rawRepresentation)
    }
    expectEqual(verify(good), .valid, "验签: 自己的钥签的对得上")
    expectEqual(verify(good, other), .invalid, "验签: 拿别的公钥验对不上")
    expectEqual(verify(signed(body, by: other)), .invalid, "验签: 别的钥签的对不上")
    expectEqual(verify(Data(body.utf8)), .missing, "验签: 没有签名行")
    var tampered = good
    tampered[tampered.startIndex + 40] ^= 0x01
    expectEqual(verify(tampered), .invalid, "验签: 正文改了一个字节对不上")
    let appended = Data((body + "more();\n").utf8) + good.suffix(from: good.startIndex + body.utf8.count)
    expectEqual(verify(appended), .invalid, "验签: 正文后面加了东西对不上")
    expectEqual(verify(Data((body + signaturePrefix + "AAAA\n").utf8)), .invalid, "验签: 签名行写坏了对不上")
    expectEqual(LyricPluginSignature.verify(good, publicKey: Data(count: 5)), .invalid, "验签: 公钥长度不对对不上")
}

// MARK: - 对着记下的公钥过不过得去

private func lyricPluginSigningPolicy() {
    let key = signingKey("a"), other = signingKey("b")
    let pub = publicKeyText(key), otherPub = publicKeyText(other)
    let plain = Data(signingScript(publicKey: nil).utf8)
    let good = signed(signingScript(version: "1.1.0", publicKey: pub), by: key)
    func check(_ script: Data, manifest: String?, pinned: String?) -> Signing {
        Signing.check(script: script, manifestKey: manifest, pinnedKey: pinned)
    }

    // 没有签名这回事。
    expectEqual(check(plain, manifest: nil, pinned: nil), .unsigned, "签名: 新装的脚本没带公钥,照没有签名办")
    expectEqual(check(plain, manifest: nil, pinned: ""), .unsigned, "签名: 装着的那份没记公钥、新的也没有,照没有签名办")
    expectEqual(check(plain, manifest: "", pinned: nil), .unsigned, "签名: 清单的公钥是空串当没写")
    expectEqual(check(signed(signingScript(publicKey: nil), by: key), manifest: nil, pinned: nil), .unsigned,
                "签名: 没声明公钥却带着签名行,签名不看")

    // 第一次记下:新装,或者装着的那份没有公钥。
    expectEqual(check(good, manifest: pub, pinned: nil), .verified(firstUse: true), "签名: 新装的带公钥,签名对得上就记下这把钥")
    expectEqual(check(good, manifest: pub, pinned: ""), .verified(firstUse: true), "签名: 原来没公钥的来源,新版带了公钥且签名对得上,可以装")
    expectEqual(check(Data(signingScript(publicKey: pub).utf8), manifest: pub, pinned: nil), .rejected(.missingSignature),
                "签名: 声明了公钥却没签名,不装")
    expectEqual(check(signed(signingScript(publicKey: pub), by: other), manifest: pub, pinned: nil), .rejected(.badSignature),
                "签名: 声明的公钥跟签名对不上,不装")
    expectEqual(check(good, manifest: "not-a-key", pinned: nil), .rejected(.malformedKey), "签名: 公钥写法不对,不装")
    expectEqual(check(signed(signingScript(publicKey: pub), by: other), manifest: pub, pinned: ""), .rejected(.badSignature),
                "签名: 原来没公钥的来源,新版带了公钥但签名对不上,不装")

    // 记着公钥:只认同一把钥签的。
    expectEqual(check(good, manifest: pub, pinned: pub), .verified(firstUse: false), "签名: 同一把钥签的更新可以装")
    var tampered = good
    tampered[tampered.startIndex + 60] ^= 0x01
    expectEqual(check(tampered, manifest: pub, pinned: pub), .rejected(.badSignature), "签名: 内容跟签名对不上的更新不装")
    expectEqual(check(Data(signingScript(version: "1.1.0", publicKey: pub).utf8), manifest: pub, pinned: pub), .rejected(.missingSignature),
                "签名: 没带签名行的更新不装")
    let rekeyed = signed(signingScript(version: "1.1.0", publicKey: otherPub), by: other)
    expectEqual(check(rekeyed, manifest: otherPub, pinned: pub), .rejected(.keyChanged), "签名: 换了公钥的更新不装,哪怕它自己的签名对得上")
    expectEqual(check(plain, manifest: nil, pinned: pub), .rejected(.keyRemoved), "签名: 去掉了公钥的更新不装")
    expectEqual(check(plain, manifest: "", pinned: pub), .rejected(.keyRemoved), "签名: 公钥改成空串的更新不装")
    expectEqual(check(good, manifest: nil, pinned: pub), .rejected(.keyRemoved), "签名: 清单没有公钥时带着旧钥的签名行也不装")
    // 清单写的公钥跟记下的不是同一把,签名却是记下的那把钥签的:按记下的验之前先比公钥。
    expectEqual(check(signed(signingScript(version: "1.1.0", publicKey: otherPub), by: key), manifest: otherPub, pinned: pub), .rejected(.keyChanged),
                "签名: 清单换了公钥就不装,不看签名是谁签的")
    expectEqual(check(good, manifest: "not-a-key", pinned: pub), .rejected(.malformedKey), "签名: 记着公钥时新清单的公钥写法不对,不装")
    expectEqual(check(good, manifest: pub, pinned: "not-a-key"), .rejected(.keyChanged), "签名: 记下的公钥读不出来时不装")
    expectEqual(Set(Signing.Reason.allCases.map(\.rawValue)).count, 5, "签名: 五种过不去的原因各有名字")

    // plugin-validate 栽在签名这一步时的原因。
    func failed(stage: String, code: String) -> LyricPluginValidation {
        LyricPluginValidation(ok: false, sha256: "00", bytes: 1, manifest: signingManifest(publicKey: pub),
                              errors: [LyricPluginIssue(stage: stage, code: code)])
    }
    expectEqual(Signing.rejection(of: failed(stage: "signature", code: "signature_invalid")), .badSignature, "签名: 核对报签名对不上")
    expectEqual(Signing.rejection(of: failed(stage: "signature", code: "signature_missing")), .missingSignature, "签名: 核对报没有签名行")
    expectEqual(Signing.rejection(of: failed(stage: "manifest", code: "hosts")), nil, "签名: 别的核对错误不算签名的事")
    var passed = failed(stage: "signature", code: "signature_invalid")
    passed.ok = true
    expectEqual(Signing.rejection(of: passed), nil, "签名: 核对通过的不算")
    let engine = signingRepoText("lyrimuse-engine/pluginsigncli.go")
    expectEqual(sourceHas(engine, #"pluginToolStageSignature = "\#(Signing.validateStage)""#), true, "签名: 这一步的名字跟引擎一样")
    expectEqual(sourceHas(engine, #"pluginSignatureCodeMissing = "\#(Signing.validateMissingCode)""#), true, "签名: 没有签名行的代码跟引擎一样")
}

private func lyricPluginSigningOutcome() {
    let key = signingKey("a"), other = signingKey("b")
    let pub = publicKeyText(key), otherPub = publicKeyText(other)
    let id = "com.example.signed"
    let old = signed(signingScript(publicKey: pub), by: key)
    let installed = LyricPluginMeta(validation: signingValidation(signingManifest(publicKey: pub), script: old), installedAt: Date(timeIntervalSince1970: 0))
    expectEqual(installed.publicKey, pub, "安装: 清单的公钥记进 meta.json")
    let unsignedOld = Data(signingScript(publicKey: nil).utf8)
    let unpinned = LyricPluginMeta(validation: signingValidation(signingManifest(publicKey: nil), script: unsignedOld), installedAt: Date(timeIntervalSince1970: 0))
    expectEqual(unpinned.publicKey, "", "安装: 清单没有公钥时记空串")
    func outcome(_ script: Data, _ manifest: LyricPluginManifest, meta: LyricPluginMeta? = installed) -> Outcome {
        LyricPluginUpdate.outcome(installedID: id, meta: meta, validation: signingValidation(manifest, script: script), script: script)
    }

    let next = signed(signingScript(version: "1.1.0", publicKey: pub), by: key)
    expectEqual(outcome(next, signingManifest(version: "1.1.0", publicKey: pub)), .ready(LyricPluginUpdateDiff()), "检查更新: 同一把钥签的新版可以更新")
    expectEqual(outcome(old, signingManifest(publicKey: pub)), .upToDate, "检查更新: 内容没变还是最新")
    expectEqual(outcome(signed(signingScript(version: "1.1.0", publicKey: pub), by: other), signingManifest(version: "1.1.0", publicKey: pub)),
                .rejected(.badSignature), "检查更新: 签名对不上的新版不能更新")
    expectEqual(outcome(signed(signingScript(version: "1.1.0", publicKey: otherPub), by: other), signingManifest(version: "1.1.0", publicKey: otherPub)),
                .rejected(.keyChanged), "检查更新: 换了公钥的新版不能更新")
    let stripped = Data(signingScript(version: "1.1.0", publicKey: nil).utf8)
    expectEqual(outcome(stripped, signingManifest(version: "1.1.0", publicKey: nil)), .rejected(.keyRemoved), "检查更新: 去掉公钥的新版不能更新")
    expectEqual(outcome(stripped, signingManifest(version: "1.1.0", publicKey: nil), meta: unpinned), .ready(LyricPluginUpdateDiff()),
                "检查更新: 没带公钥的来源照旧走内容变了的流程")
    expectEqual(outcome(next, signingManifest(version: "1.1.0", publicKey: pub), meta: unpinned), .ready(LyricPluginUpdateDiff()),
                "检查更新: 原来没公钥、新版带了公钥且签名对得上,可以更新")
    expectEqual(outcome(next, signingManifest(version: "1.1.0", publicKey: pub, id: "com.example.other")), .differentSource,
                "检查更新: 别的来源的脚本先按不是这个来源说")

    // 核对栽在签名这一步:按签名过不去说,不是泛泛的没过核对。
    var failed = signingValidation(signingManifest(version: "1.1.0", publicKey: pub), script: next)
    failed.ok = false
    failed.errors = [LyricPluginIssue(stage: "signature", code: "signature_invalid")]
    expectEqual(LyricPluginUpdate.outcome(installedID: id, meta: installed, validation: failed, script: next), .rejected(.badSignature),
                "检查更新: 核对报签名对不上")
    failed.errors = [LyricPluginIssue(stage: "signature", code: "signature_missing")]
    expectEqual(LyricPluginUpdate.outcome(installedID: id, meta: unpinned, validation: failed, script: next), .rejected(.missingSignature),
                "检查更新: 原来没公钥的来源,新版声明了公钥却没签名")
    failed.errors = [LyricPluginIssue(stage: "manifest", code: "hosts")]
    expectEqual(LyricPluginUpdate.outcome(installedID: id, meta: installed, validation: failed, script: next), .invalid, "检查更新: 别的核对错误照旧")
    failed.errors = [LyricPluginIssue(stage: "signature", code: "signature_invalid")]
    failed.manifest = signingManifest(version: "1.1.0", publicKey: pub, id: "com.example.other")
    expectEqual(LyricPluginUpdate.outcome(installedID: id, meta: installed, validation: failed, script: next), .invalid,
                "检查更新: 别的来源、签名又不对的脚本按没过核对说")

    // 结论记成什么。
    let ready = signingValidation(signingManifest(version: "1.1.0", publicKey: pub), script: next)
    expectEqual(Finding.of(.ready(LyricPluginUpdateDiff()), validation: ready), .available(version: "1.1.0", sha256: LyricPluginUpdate.sha256(next)),
                "检查结论: 可以更新的记新版本号和新校验值")
    var wider = LyricPluginUpdateDiff()
    wider.addedHosts = ["https://more.example.com"]
    expectEqual(Finding.of(.ready(wider), validation: ready), .available(version: "1.1.0", sha256: LyricPluginUpdate.sha256(next)),
                "检查结论: 多要了权限的新版同样只报有新版,确认留给更新面板")
    expectEqual(Finding.of(.rejected(.keyChanged), validation: ready), .rejected(.keyChanged), "检查结论: 签名过不去的不算有新版")
    expectEqual(Finding.of(.invalid, validation: ready), .invalid, "检查结论: 没过核对的不算有新版")
    expectEqual(Finding.of(.differentSource, validation: ready), .differentSource, "检查结论: 别的来源的不算有新版")
    expectEqual(Finding.of(.upToDate, validation: ready), .upToDate, "检查结论: 已是最新")
}

// MARK: - 安装那一道闸

private func lyricPluginSigningInstallGate() {
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("lyrimuse-selftest-signing-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: work) }
    let plugins = LyricPluginDirectory(root: work.appendingPathComponent("plugins"))
    let key = signingKey("a"), other = signingKey("b")
    let pub = publicKeyText(key), otherPub = publicKeyText(other)
    let id = "com.example.signed"
    func install(_ script: Data, _ manifest: LyricPluginManifest) -> LyricPluginInstallError? {
        do {
            try plugins.install(script: script, validation: signingValidation(manifest, script: script))
            return nil
        } catch {
            return error as? LyricPluginInstallError ?? .notValidated
        }
    }
    func onDisk() -> Data? { try? Data(contentsOf: plugins.directory(id).appendingPathComponent(LyricPluginDirectory.scriptName)) }
    func metaOnDisk() -> Data? { try? Data(contentsOf: plugins.directory(id).appendingPathComponent(LyricPluginDirectory.metaName)) }

    // 新装:声明了公钥就要验得过。
    expectEqual(install(Data(signingScript(publicKey: pub).utf8), signingManifest(publicKey: pub)), .signatureRejected(.missingSignature),
                "安装: 声明了公钥却没签名的不装")
    expectEqual(install(signed(signingScript(publicKey: pub), by: other), signingManifest(publicKey: pub)), .signatureRejected(.badSignature),
                "安装: 签名对不上的不装")
    expectEqual(fm.fileExists(atPath: plugins.directory(id).path), false, "安装: 没装成时不留目录")
    let v1 = signed(signingScript(publicKey: pub), by: key)
    expectEqual(install(v1, signingManifest(publicKey: pub)), nil, "安装: 签名对得上的装上")
    expectEqual(plugins.plugin(id)?.meta?.publicKey, pub, "安装: 公钥记进 meta.json")
    let metaV1 = metaOnDisk()

    // 更新:同一把钥才换;过不去的那几种,装着的那份逐字节不动。
    let rekeyed = signed(signingScript(version: "2.0.0", publicKey: otherPub), by: other)
    expectEqual(install(rekeyed, signingManifest(version: "2.0.0", publicKey: otherPub)), .signatureRejected(.keyChanged), "更新: 换了公钥的不换")
    expectEqual(install(Data(signingScript(version: "2.0.0", publicKey: nil).utf8), signingManifest(version: "2.0.0", publicKey: nil)),
                .signatureRejected(.keyRemoved), "更新: 去掉公钥的不换")
    expectEqual(install(signed(signingScript(version: "2.0.0", publicKey: pub), by: other), signingManifest(version: "2.0.0", publicKey: pub)),
                .signatureRejected(.badSignature), "更新: 签名对不上的不换")
    expectEqual(install(Data(signingScript(version: "2.0.0", publicKey: pub).utf8), signingManifest(version: "2.0.0", publicKey: pub)),
                .signatureRejected(.missingSignature), "更新: 没签名的不换")
    expectEqual(onDisk(), v1, "更新: 被拒之后脚本还是原来那份")
    expectEqual(metaOnDisk(), metaV1, "更新: 被拒之后 meta.json 逐字节不变")
    let v2 = signed(signingScript(version: "2.0.0", publicKey: pub), by: key)
    expectEqual(install(v2, signingManifest(version: "2.0.0", publicKey: pub)), nil, "更新: 同一把钥签的换上")
    expectEqual(onDisk(), v2, "更新: 脚本换成新内容")
    expectEqual(plugins.plugin(id)?.meta?.publicKey, pub, "更新: 记着的还是那把钥")
    expectEqual(plugins.plugin(id)?.meta?.version, "2.0.0", "更新: 版本换成新的")

    // 移除后重新添加:记下的钥跟着目录一起没了,换钥的版本能当新来源装上。
    try? plugins.remove(id)
    expectEqual(install(rekeyed, signingManifest(version: "2.0.0", publicKey: otherPub)), nil, "移除后重新添加: 换了钥的版本装得上")
    expectEqual(plugins.plugin(id)?.meta?.publicKey, otherPub, "移除后重新添加: 记下新的那把钥")
    try? plugins.remove(id)

    // 原来没钥:照旧能更新;加钥的版本验过就记下,之后回不去。
    let plain1 = Data(signingScript(publicKey: nil).utf8), plain2 = Data(signingScript(version: "1.0.1", publicKey: nil).utf8)
    expectEqual(install(plain1, signingManifest(publicKey: nil)), nil, "没带公钥的来源: 装得上")
    expectEqual(plugins.plugin(id)?.meta?.publicKey, "", "没带公钥的来源: meta.json 记空串")
    expectEqual(install(plain2, signingManifest(version: "1.0.1", publicKey: nil)), nil, "没带公钥的来源: 照旧能更新")
    expectEqual(install(signed(signingScript(version: "1.1.0", publicKey: pub), by: other), signingManifest(version: "1.1.0", publicKey: pub)),
                .signatureRejected(.badSignature), "后来加钥: 签名对不上的不换")
    expectEqual(onDisk(), plain2, "后来加钥: 被拒之后还是原来那份")
    let keyed = signed(signingScript(version: "1.1.0", publicKey: pub), by: key)
    expectEqual(install(keyed, signingManifest(version: "1.1.0", publicKey: pub)), nil, "后来加钥: 签名对得上的换上")
    expectEqual(plugins.plugin(id)?.meta?.publicKey, pub, "后来加钥: 从这一版起记下公钥")
    expectEqual(install(plain2, signingManifest(version: "1.0.1", publicKey: nil)), .signatureRejected(.keyRemoved), "后来加钥: 之后不带公钥的不换")
    expectEqual(onDisk(), keyed, "后来加钥: 被拒之后还是带钥的那份")

    // meta.json 的键:引擎只读七个,公钥是 App 自己看的,名字不能跟那七个只差大小写。
    let store = signingRepoText("lyrimuse-engine/pluginstore.go")
    expectEqual(sourceBody("func parsePluginMeta(raw []byte) (*pluginMeta, error) {", in: store).lowercased().contains("publickey"), false,
                "meta.json: 引擎加载时不读公钥")
}

// MARK: - 跟引擎那一侧对拍

private func lyricPluginSigningMatchesEngine() {
    // 引擎测试(TestPluginSignatureFixtureIsCurrent)守着这份样本是它自己签出来、自己验得过的;这里用 CryptoKit 验同一份。
    let url = signingRepoRoot.appendingPathComponent("lyrimuse-engine/testdata/pluginsignature/signed.js")
    guard let fixture = try? Data(contentsOf: url), let text = String(data: fixture, encoding: .utf8) else {
        expectEqual(true, false, "对拍: 读得到引擎那一侧的签名样本")
        return
    }
    let declared = text.components(separatedBy: #""publicKey":""#).dropFirst().first?.components(separatedBy: "\"").first ?? ""
    expectEqual(LyricPluginSignature.keyBytes(declared) != nil, true, "对拍: 样本清单里的公钥两边都认")
    expectEqual(LyricPluginSigning.check(script: fixture, manifestKey: declared, pinnedKey: nil), .verified(firstUse: true), "对拍: 引擎签的样本 App 验得过")
    expectEqual(LyricPluginSigning.check(script: fixture, manifestKey: declared, pinnedKey: declared), .verified(firstUse: false),
                "对拍: 记着同一把钥时也验得过")
    var tampered = fixture
    tampered[tampered.startIndex + 30] ^= 0x01
    expectEqual(LyricPluginSigning.check(script: tampered, manifestKey: declared, pinnedKey: declared), .rejected(.badSignature),
                "对拍: 样本改一个字节就验不过")
    if case .signed(let message, _) = LyricPluginSignature.split(fixture) {
        expectEqual(String(decoding: message, as: UTF8.self).hasSuffix("};\n"), true, "对拍: 被签的一段到签名行前面的换行为止")
    } else {
        expectEqual(true, false, "对拍: 样本拆得出签名行")
    }
    let engine = signingRepoText("lyrimuse-engine/pluginsignature.go")
    expectEqual(sourceHas(engine, #"pluginSignatureMarker = "// @lyrimuse-signature""#), true, "对拍: 签名行的开头两边一样")
    expectEqual(sourceHas(engine, #"pluginSignaturePrefix = pluginSignatureMarker + " ed25519:""#), true, "对拍: 算法的写法两边一样")
    let core = signingRepoText("lyrimuse/Sources/LyrimuseCore/Lyrics/LyricPluginSignature.swift")
    expectEqual(sourceHas(core, #"static let marker = "// @lyrimuse-signature""#) && sourceHas(core, #"static let prefix = marker + " ed25519:""#), true,
                "对拍: Core 这一侧的写法")
    expectEqual(sourceHas(signingRepoText("lyrimuse-engine/pluginvalidatecli.go"), "PublicKey: m.PublicKey,"), true, "对拍: 核对报告里带清单的公钥")
}

// MARK: - App 接线

private func lyricPluginSigningWiring() {
    let page = signingRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginsPage.swift")
    let store = signingRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginStore.swift")
    let core = signingRepoText("lyrimuse/Sources/LyrimuseCore/Lyrics/LyricPlugins.swift")
    let remote = signingRepoText("lyrimuse/Sources/LyrimuseCore/Lyrics/LyricPluginRemote.swift")
    let sheet = sourceBody("struct LyricPluginAddSheet: View {", in: page)

    // 装进目录的那一个入口自己验:哪条来路(面板、调试深链喂的文件、重新确认)都绕不过去。
    let install = sourceBody("public func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil,", in: core)
    expectEqual(sourceHas(install, "if case .rejected(let reason) = LyricPluginSigning.check(script: script, manifestKey: manifest.publicKey, pinnedKey: previous?.publicKey) { throw LyricPluginInstallError.signatureRejected(reason) }"), true,
                "安装: 写进目录之前按记下的公钥验签名")
    expectEqual(install.components(separatedBy: "LyricPluginSigning.check(").first?.contains("createDirectory") ?? true, false,
                "安装: 验签名在动任何文件之前")
    expectEqual(sourceCount(core, "func install("), 1, "安装: 目录只有这一个写入入口")
    expectEqual(sourceHas(core, #"publicKey = m?.publicKey ?? """#), true, "安装: 验过的公钥记进 meta.json")

    // 检查更新(手动、自动)共用的结论:带着脚本全文去验。
    let outcome = sourceBody("public static func outcome(installedID: String, meta: LyricPluginMeta?, validation: LyricPluginValidation, script: Data) -> Outcome {", in: remote)
    expectEqual(sourceHas(outcome, "LyricPluginSigning.check(script: script, manifestKey: manifest.publicKey, pinnedKey: meta?.publicKey)"), true,
                "检查更新: 按装着的那份记下的公钥验")
    expectEqual(sourceCount(page + store + signingRepoText("lyrimuse/Sources/lyrimuse/Settings/LyricPluginUpdateChecker.swift"), "LyricPluginUpdate.outcome("), 3,
                "检查更新: 面板显示、手动记账、自动检查三处都走同一个结论")
    expectEqual(sourceCount(page + store, "validation: validation, script: scriptData)") + sourceCount(page + store, "validation: validation, script: data)"), 3,
                "检查更新: 三处都把脚本全文交去验签名")

    // 面板:三条来路的脚本全文都拿得到;签名过不去不出主按钮。
    expectEqual(sourceHas(sheet, "private var scriptData: Data { payload?.data ?? fileData ?? Data() }"), true, "面板: 验签名用的是这份脚本的全文")
    expectEqual(sourceHas(sheet, "fileData = FileIO.read(url)"), true, "面板: 本机文件这条来路读出全文")
    expectEqual(sourceHas(sheet, "if case .rejected(let reason) = LyricPluginSigning.check(script: scriptData, manifestKey: manifest.publicKey, pinnedKey: existing?.meta?.publicKey) { rejectedBody(reason) } else { readyBody(validation, manifest: manifest, diff: nil) }"), true,
                "面板: 本机文件、粘贴地址、重新确认同样按记下的公钥验")
    expectEqual(sourceHas(sheet, "case .rejected(let reason): rejectedBody(reason)"), true, "面板: 检查更新查到签名过不去的,显示原因")
    let rejected = sourceBody("private func rejectedBody(_ reason: LyricPluginSigning.Reason) -> some View {", in: sheet)
    expectEqual(sourceHas(rejected, "buttons(primary: nil, reselect: !request.isUpdateCheck)"), true, "面板: 签名过不去时没有主按钮")
    expectEqual(rejected.contains("install("), false, "面板: 签名过不去时不写入")
    expectEqual(sourceHas(rejected, #"let reinstall = reason == .keyChanged || reason == .keyRemoved"#), true, "面板: 换钥、去钥时补一句怎么用上新版")
    expectEqual(sourceHas(rejected, "LyricPluginText.reinstallHint"), true, "面板: 那一句是删除后重新添加")
    expectEqual(sourceHas(store, #"static var reinstallHint: String { L10n.t("如需使用新版本，请删除此来源后重新添加") }"#), true, "面板: 那一句的原文")

    // 文案:每种原因一句;核对报的签名错误有自己的说法。
    let rejection = sourceBody("static func signingRejection(_ reason: LyricPluginSigning.Reason) -> String {", in: store)
    expectEqual(sourceHas(rejection, #"case .malformedKey, .missingSignature, .badSignature: return L10n.t("新版本的签名验证未通过")"#), true, "文案: 签名对不上")
    expectEqual(sourceHas(rejection, #"case .keyChanged: return L10n.t("新版本使用了不同的签名密钥，无法确认其来自同一作者")"#), true, "文案: 换了公钥")
    expectEqual(sourceHas(rejection, #"case .keyRemoved: return L10n.t("新版本未带签名，无法确认其来自同一作者")"#), true, "文案: 去掉了公钥")
    expectEqual(sourceHas(page, #"case (LyricPluginSigning.validateStage, let c): out.title = L10n.t("脚本签名验证未通过")"#), true, "文案: 核对报签名错误时的标题")

    // 详情面板:有没有签名、公钥指纹的缩写。
    expectEqual(sourceHas(page, #"if let signature = LyricPluginText.signatureValue(publicKey: plugin.meta?.publicKey) {"#), true, "详情: 记着公钥的显示签名一行")
    expectEqual(sourceHas(page, #"rows.append(.init(label: L10n.t("签名"), value: L10n.t("未签名")))"#), true, "详情: 没有公钥的写未签名")
    expectEqual(sourceHas(page, #"if let signature = LyricPluginText.signatureValue(publicKey: manifest.publicKey) { rows.append(.init(label: L10n.t("签名"), value: signature.value, detail: signature.detail)) }"#), true,
                "添加面板: 带公钥的脚本列出签名一行")
    expectEqual(LyricPluginSignature.shortFingerprint("0123456789abcdef0123456789abcdef"), "0123 4567 89ab cdef", "详情: 指纹缩写是前 16 位、四位一组")
    expectEqual(LyricPluginSignature.shortFingerprint("0123456"), "0123 456", "详情: 不足 16 位的指纹照样分组")
    expectEqual(LyricPluginSignature.shortFingerprint(""), "", "详情: 没有指纹时是空的")
    let value = sourceBody("static func signatureValue(publicKey: String?) -> (value: String, detail: String, full: String)? {", in: store)
    expectEqual(sourceHas(value, "guard let key = LyricPluginSignature.fingerprintPair(publicKey) else { return nil }"), true, "详情: 没有公钥、公钥读不出来时没有这一格")
    expectEqual(sourceHas(value, #"return (L10n.t("已签名"), "Ed25519 · " + key.short, key.full)"#), true,
                "详情: 写明已签名、算法和指纹缩写,悬停给完整指纹")
    let pair = LyricPluginSignature.fingerprintPair(publicKeyText(signingKey("a")))
    expectEqual(pair?.full, LyricPluginSignature.fingerprint(publicKeyText(signingKey("a"))), "详情: 完整指纹就是公钥的 sha256")
    expectEqual(pair?.short, pair.map { LyricPluginSignature.shortFingerprint($0.full) }, "详情: 缩写取自同一个指纹")
    expectEqual(LyricPluginSignature.fingerprintPair("") == nil && LyricPluginSignature.fingerprintPair(nil) == nil && LyricPluginSignature.fingerprintPair("x") == nil, true,
                "详情: 没有公钥或公钥读不出来时没有指纹")
    expectEqual(sourceHas(page, ".help(full)"), true, "详情: 指纹缩写悬停看全文")
}
