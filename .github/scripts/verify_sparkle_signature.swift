// 用更新包里 App 自己内置的公钥(Info.plist 的 SUPublicEDKey)验 appcast 要用的 EdDSA 签名。
// 更新包是 appcast enclosure 指向的那个归档(.tar.xz,见 docs/features 15 章决策 34);.zip 同样认。
//
// 用法:
//   swift .github/scripts/verify_sparkle_signature.swift [--previous <前一个已发布版本的归档> [--allow-key-change-to <新公钥>]] <归档> <签名(base64)> [<归档> <签名> ...]
//   swift .github/scripts/verify_sparkle_signature.swift --key-from <归档> <文件> <签名> [<文件> <签名> ...]
//
// release.yml 在写 appcast 之前、发布之前跑第一种。签名是 CI 密钥 SPARKLE_PRIVATE_KEY 算的,公钥写死在
// build.sh 里,两者配不上时 appcast 照样生成、形状校验照样通过,用户那边 Sparkle 验签失败、更新下载不下来,
// 没有任何报错指向这里。Sparkle 的签名是对整个归档字节做的标准 Ed25519,CryptoKit 能直接验。
// --previous:已装用户的 Sparkle 拿装着的那一版的公钥验新包,所以新包内置的公钥必须跟前一个已发布版本的一样;私钥和
// build.sh 里的公钥一起被换掉时,只拿新包自己的公钥验照样通过。确要换钥就显式给 --allow-key-change-to <新公钥>,
// 这时签名改用前一个已发布版本的公钥验(换钥那一版要用旧私钥签,15 章决策 174)。
// --key-from:拿那个归档内置的公钥验别的文件(backfill.sh 验增量包)。
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("verify_sparkle_signature: \(message)\n".utf8))
    exit(1)
}

func embeddedPublicKey(of zip: String) -> String {
    let unzip = Process()
    let plistPath = "Lyrimuse.app/Contents/Info.plist"
    if zip.hasSuffix(".zip") {
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", zip, plistPath]
    } else {
        // bsdtar 读包时自己认压缩格式;-O 把这一个成员写到标准输出。
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        unzip.arguments = ["-xOf", zip, plistPath]
    }
    let pipe = Pipe()
    unzip.standardOutput = pipe
    do { try unzip.run() } catch { fail("cannot read \(plistPath) from \(zip): \(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    unzip.waitUntilExit()
    guard unzip.terminationStatus == 0,
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let key = plist["SUPublicEDKey"] as? String, !key.isEmpty
    else { fail("\(zip) has no Lyrimuse.app/Contents/Info.plist with SUPublicEDKey") }
    return key
}

func publicKey(_ keyText: String, of label: String) -> Curve25519.Signing.PublicKey {
    guard let keyData = Data(base64Encoded: keyText),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    else { fail("\(label): SUPublicEDKey is not a base64 Ed25519 public key") }
    return key
}

func verifies(_ path: String, _ signatureText: String, _ key: Curve25519.Signing.PublicKey) -> Bool {
    guard let signature = Data(base64Encoded: signatureText) else { fail("\(path): signature is not base64") }
    guard let bytes = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
    return key.isValidSignature(signature, for: bytes)
}

var args = Array(CommandLine.arguments.dropFirst())
var previous: String?
var allowedNewKey: String?
var keyFrom: String?
while let flag = args.first, flag.hasPrefix("--") {
    guard args.count >= 2 else { fail("\(flag) needs a value") }
    switch flag {
    case "--previous": previous = args[1]
    case "--allow-key-change-to": allowedNewKey = args[1]
    case "--key-from": keyFrom = args[1]
    default: fail("unknown option \(flag)")
    }
    args.removeFirst(2)
}
guard !args.isEmpty, args.count % 2 == 0 else {
    fail("usage: verify_sparkle_signature.swift [--previous <archive> [--allow-key-change-to <key>]] <archive> <base64-signature> [...]\n"
         + "       verify_sparkle_signature.swift --key-from <archive> <file> <base64-signature> [...]")
}
if keyFrom != nil && (previous != nil || allowedNewKey != nil) { fail("--key-from cannot be combined with --previous") }
if allowedNewKey != nil && previous == nil { fail("--allow-key-change-to needs --previous") }

if let source = keyFrom {
    let key = publicKey(embeddedPublicKey(of: source), of: source)
    for i in stride(from: 0, to: args.count, by: 2) {
        guard verifies(args[i], args[i + 1], key) else {
            fail("\(args[i]): signature does not verify against the SUPublicEDKey in \(source)")
        }
        print("ok  \(args[i])")
    }
    exit(0)
}

let previousKey = previous.map(embeddedPublicKey(of:))
var keys: Set<String> = []
for i in stride(from: 0, to: args.count, by: 2) {
    let zip = args[i]
    let keyText = embeddedPublicKey(of: zip)
    keys.insert(keyText)
    let ownKey = publicKey(keyText, of: zip)
    if let old = previousKey, keyText != old {
        guard let allowed = allowedNewKey, allowed == keyText else {
            fail("\(zip) embeds SUPublicEDKey \(keyText), but the previous release \(previous!) embeds \(old). "
                 + "Installed copies check every update with the key they already have, so every user's update would fail "
                 + "signature check. If the key change is deliberate, sign this release with the old private key and pass "
                 + "--allow-key-change-to \(keyText) (docs/releasing.md).")
        }
        guard verifies(zip, args[i + 1], publicKey(old, of: previous!)) else {
            fail("\(zip): declared key change, but the signature does not verify against the previous release's key \(old); "
                 + "installed copies would reject it (sign the key-change release with the old private key)")
        }
        print("ok  \(zip) (key change \(old) -> \(keyText), signed with the previous key)")
        continue
    }
    if let allowed = allowedNewKey {
        fail("--allow-key-change-to \(allowed) was given, but \(zip) embeds \(keyText), the same key as the previous release: drop the flag")
    }
    guard verifies(zip, args[i + 1], ownKey) else {
        fail("\(zip): signature does not verify against the app's own SUPublicEDKey -- SPARKLE_PRIVATE_KEY and the key in build.sh are not a pair; every user's update would fail signature check")
    }
    print("ok  \(zip)" + (previousKey != nil ? " (same SUPublicEDKey as \(previous!))" : ""))
}
if keys.count != 1 { fail("the archives embed different SUPublicEDKey values: \(keys.sorted())") }
