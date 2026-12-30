import CryptoKit
import Foundation
import LyrimuseCoreBase

/// 网页歌词本地服务的协议层:HTTP 请求解析与响应、WebSocket 握手与分帧、访问控制、副屏尺寸。
/// 只处理字节,不碰网络;连接与收发在 App 的 `WebLyricsServer`。见 19 章。
public enum WebLyricsHTTP {
    /// 请求头最多收这么多字节,超过就当坏请求断开(这个服务只有 GET,头很短)。
    public static let maxHeaderBytes = 16 * 1024

    public struct Request: Equatable, Sendable {
        public var method: String
        /// 不含查询串,已去掉百分号编码。
        public var path: String
        public var query: [String: String]
        /// 键一律小写。
        public var headers: [String: String]

        public init(method: String, path: String, query: [String: String], headers: [String: String]) {
            self.method = method
            self.path = path
            self.query = query
            self.headers = headers
        }

        public var isWebSocketUpgrade: Bool {
            guard headers["upgrade"]?.lowercased() == "websocket",
                  headers["connection"]?.lowercased().contains("upgrade") == true,
                  let key = headers["sec-websocket-key"], !key.isEmpty else { return false }
            return true
        }
    }

    public enum ParseResult: Equatable, Sendable {
        case needMore
        case invalid
        case request(Request, consumed: Int)
    }

    /// 从缓冲区开头解析一个请求头(到第一个空行为止)。没有请求体:这个服务只认 GET。
    public static func parse(_ data: Data) -> ParseResult {
        let terminator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: terminator) else {
            return data.count > maxHeaderBytes ? .invalid : .needMore
        }
        let headerBytes = data[data.startIndex..<end.lowerBound]
        guard headerBytes.count <= maxHeaderBytes,
              let text = String(data: headerBytes, encoding: .utf8) else { return .invalid }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .invalid }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .invalid }
            headers[name] = value
        }
        let target = String(requestLine[1])
        guard target.hasPrefix("/"), let components = URLComponents(string: target) else { return .invalid }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] where query[item.name] == nil {
            query[item.name] = item.value ?? ""
        }
        let request = Request(method: String(requestLine[0]), path: components.path.isEmpty ? "/" : components.path,
                              query: query, headers: headers)
        return .request(request, consumed: data.distance(from: data.startIndex, to: end.upperBound))
    }

    /// 一个完整响应。`Connection: close`:除了升级成 WebSocket 的那条,每个请求回完就断。
    public static func response(status: Int, reason: String, contentType: String? = nil, body: Data = Data(),
                                extraHeaders: [(String, String)] = []) -> Data {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        for (name, value) in extraHeaders { head += "\(name): \(value)\r\n" }
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// RFC 6455 §4.2.2 的 `Sec-WebSocket-Accept`。
    public static func webSocketAccept(key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    public static func upgradeResponse(key: String) -> Data {
        Data(("HTTP/1.1 101 Switching Protocols\r\n"
              + "Upgrade: websocket\r\n"
              + "Connection: Upgrade\r\n"
              + "Sec-WebSocket-Accept: \(webSocketAccept(key: key))\r\n\r\n").utf8)
    }
}

/// WebSocket 分帧(RFC 6455 §5)。服务端发出的帧不加掩码;收到的客户端帧必须带掩码。
public enum WebSocketFrame {
    public enum Opcode: UInt8, Sendable {
        case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
    }

    /// 客户端帧的载荷上限:网页只会发关闭、ping 这类控制帧,大帧一律当坏连接。
    public static let maxClientPayload = 64 * 1024

    public static func encode(_ payload: Data, opcode: Opcode) -> Data {
        var frame = Data([0x80 | opcode.rawValue])
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8(count >> 8))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((UInt64(count) >> UInt64(shift)) & 0xFF)) }
        }
        frame.append(payload)
        return frame
    }

    public struct Decoded: Equatable, Sendable {
        public let opcode: UInt8
        public let payload: Data
        public let consumed: Int

        public init(opcode: UInt8, payload: Data, consumed: Int) {
            self.opcode = opcode
            self.payload = payload
            self.consumed = consumed
        }
    }

    public enum DecodeResult: Equatable, Sendable {
        case needMore
        case invalid
        case frame(Decoded)
    }

    /// `maxPayload`:载荷上限,默认 `maxClientPayload`;Firefox 扩展的连接回的是命令结果(待播队列可能上百条),放宽。
    public static func decode(_ data: Data, maxPayload: Int = maxClientPayload) -> DecodeResult {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return .needMore }
        let opcode = bytes[0] & 0x0F
        let masked = bytes[1] & 0x80 != 0
        guard masked else { return .invalid }
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return .needMore }
            length = Int(bytes[2]) << 8 | Int(bytes[3])
            offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return .needMore }
            var value: UInt64 = 0
            for i in 2..<10 { value = value << 8 | UInt64(bytes[i]) }
            guard value <= UInt64(maxPayload) else { return .invalid }
            length = Int(value)
            offset = 10
        }
        guard length <= maxPayload else { return .invalid }
        guard bytes.count >= offset + 4 + length else { return .needMore }
        let mask = Array(bytes[offset..<offset + 4])
        offset += 4
        var payload = [UInt8](repeating: 0, count: length)
        for i in 0..<length { payload[i] = bytes[offset + i] ^ mask[i % 4] }
        return .frame(Decoded(opcode: opcode, payload: Data(payload), consumed: offset + length))
    }
}

/// 谁能打开:本机回环一律放行;别的设备要「局域网设备也能打开」开着、链接里带对的密钥。
/// 另外只认按 IP、`localhost` 或本机 `.local` 名访问的请求,挡住借 DNS 重绑定从恶意网页读歌词;带了 `Origin` 的
/// 要跟 `Host` 同源,挡住别的网页直接连本机回环。
public enum WebLyricsAccess {
    public static func permits(remoteIsLoopback: Bool, lanEnabled: Bool, token: String, query: [String: String]) -> Bool {
        if remoteIsLoopback { return true }
        guard lanEnabled, !token.isEmpty, let given = query["k"] else { return false }
        return constantTimeEqual(given, token)
    }

    /// `Host` 头去掉端口后:IPv4 / IPv6 字面量、`localhost`、`localNames` 里的名字(比较不分大小写)。
    public static func hostAllowed(_ host: String?, localNames: Set<String>) -> Bool {
        guard var value = host?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { return false }
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return false }
            value = String(value[value.index(after: value.startIndex)..<close])
            return value.contains(":") && value.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        if let colon = value.lastIndex(of: ":") {
            let port = value[value.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return false }
            value = String(value[..<colon])
        }
        if value == "localhost" { return true }
        if isIPv4(value) { return true }
        return localNames.contains { $0.lowercased() == value }
    }

    /// `Origin` 头要跟 `Host` 同源:浏览器里发起的 WebSocket 升级一律带 `Origin`,跨源的 `fetch` 也带。本机回环不要密钥,
    /// 不核这一条的话,用户正开着的任意网页都能 `new WebSocket("ws://localhost:3939/ws")` 读在听什么、发指针事件。
    /// 没带 `Origin` 的放行:地址栏打开、OBS 浏览器源打开页面、命令行工具,都不带它。`null`(沙盒 iframe、本地文件)不认。
    /// 比较主机名(不分大小写)和端口(没写时按 scheme 的默认端口),scheme 只认 http / https。
    public static func originAllowed(_ origin: String?, host: String?) -> Bool {
        guard let origin = origin?.trimmingCharacters(in: .whitespaces), !origin.isEmpty else { return true }
        guard let host, let target = authority(host, defaultPort: 80) else { return false }
        let lowered = origin.lowercased()
        let defaultPort: Int
        let rest: Substring
        if lowered.hasPrefix("http://") {
            defaultPort = 80
            rest = lowered.dropFirst("http://".count)
        } else if lowered.hasPrefix("https://") {
            defaultPort = 443
            rest = lowered.dropFirst("https://".count)
        } else {
            return false
        }
        guard !rest.contains("/"), let source = authority(String(rest), defaultPort: defaultPort) else { return false }
        return source == target
    }

    /// `主机名[:端口]` / `[IPv6][:端口]` → 小写主机名(IPv6 去掉方括号)和端口。端口写了但不是 1…65535 的整数时为 nil。
    static func authority(_ value: String, defaultPort: Int) -> Authority? {
        let text = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return nil }
        var name = text
        var portText: Substring?
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            name = String(text[text.index(after: text.startIndex)..<close])
            let tail = text[text.index(after: close)...]
            if !tail.isEmpty {
                guard tail.hasPrefix(":") else { return nil }
                portText = tail.dropFirst()
            }
        } else if let colon = text.lastIndex(of: ":") {
            name = String(text[..<colon])
            portText = text[text.index(after: colon)...]
        }
        guard !name.isEmpty else { return nil }
        guard let portText else { return Authority(host: name, port: defaultPort) }
        guard !portText.isEmpty, portText.count <= 5, portText.allSatisfy({ ("0"..."9").contains($0) }),
              let port = Int(portText), (1...65535).contains(port) else { return nil }
        return Authority(host: name, port: port)
    }

    struct Authority: Equatable {
        let host: String
        let port: Int
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber), let n = Int(part) else { return false }
            return n <= 255
        }
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    /// 新的随机密钥:128 位,十六进制。
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }
}

/// 本地服务的端口:网页默认 3939、OBS 默认 3940,各自可在设置里改成 1024…65535 之间的别的值,两个不能相同。
/// 被占用时只报错、不自动换(OBS 里填好的地址、手机上存的链接要一直有效)。
public enum WebLyricsPort {
    public static let standard = 3939
    public static let obsStandard = 3940
    public static let range = 1024...65535

    /// 输入框里的文字 → 端口;不是这个范围里的整数时为 nil。
    public static func parse(_ text: String) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(value) else { return nil }
        return value
    }

    /// 输入框里的端口为什么不能用。
    public enum EntryProblem: Error, Equatable, Sendable {
        /// 不是范围里的整数。
        case invalid
        /// 跟另一个服务的端口相同。
        case duplicate
    }

    public static func check(_ text: String, otherPort: Int) -> Result<Int, EntryProblem> {
        guard let port = parse(text) else { return .failure(.invalid) }
        return port == otherPort ? .failure(.duplicate) : .success(port)
    }

    /// 存着的值夹回范围,读坏了按默认。
    public static func clamped(_ value: Int, fallback: Int = standard) -> Int { range.contains(value) ? value : fallback }
}

/// 局域网链接那几行显示的地址:`<名字>:<端口>`,不带密钥(设置页常驻在屏幕上,直播、录屏会拍进去;拷贝按钮拷的才是
/// 带密钥的完整链接,19 章决策 17、21)。
public enum WebLyricsLANAddress {
    public static func text(of link: URL) -> String? {
        guard let name = link.host else { return nil }
        return link.port.map { "\(name):\($0)" } ?? name
    }
}

/// 网页歌词、OBS 两个服务的链接。`host` 是 `localhost`、局域网 IP 或 `<本地主机名>.local`;本机回环不带密钥,别的设备带。
/// 两个服务各占一个端口,根路径就是各自的页面,不靠查询串区分。
public enum WebLyricsLinks {
    public static func url(host: String, port: Int, token: String? = nil, preview: Bool = false) -> URL? {
        var items: [URLQueryItem] = []
        if preview { items.append(URLQueryItem(name: "preview", value: "1")) }
        if let token { items.append(URLQueryItem(name: "k", value: token)) }
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host
        parts.port = port
        parts.path = "/"
        parts.queryItems = items.isEmpty ? nil : items
        return parts.url
    }
}

/// 副屏画面的尺寸:网页报上来的视口(点)和像素倍数,夹进能画、能推的范围。
public struct WebLyricsViewport: Hashable, Sendable {
    public let width: Int
    public let height: Int
    /// 像素倍数,可以是小数(系统缩放 125% / 150% 的设备、按像素上限压下来的大窗口)。
    public let scale: Double
    /// 实际画的像素尺寸:点数乘倍数后取偶数(JPEG 按 2×2 块存色度)。
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// 网页报的安全区:画面铺到状态栏、灵动岛、底部横条底下时,字和键要让开的那几条边。背景照样铺满整幅。见 19 章决策 37
    public let safeArea: SafeArea

    /// 点数,每边夹在 0…`maxSafeInset`,也不超过那一边宽 / 高的四分之一。
    public struct SafeArea: Hashable, Sendable {
        public var top: Int, left: Int, bottom: Int, right: Int
        public static let zero = SafeArea(top: 0, left: 0, bottom: 0, right: 0)
        public init(top: Int, left: Int, bottom: Int, right: Int) {
            self.top = top
            self.left = left
            self.bottom = bottom
            self.right = right
        }
    }

    public static let maxSafeInset = 120
    public static let pointRange = 240...2560
    public static let scaleRange = 1.0...3.0
    /// 一帧最多这么多像素(14 寸 MacBook 全屏浏览器 2x 约 530 万),再大就按比例压倍数、不整档降:
    /// 编码、传输和显存跟像素数成正比,整档降到 1x 时浏览器放大两倍显示,字是糊的。见 19 章决策 3。
    public static let maxPixels = 7_000_000

    public init(width: Int, height: Int, scale: Double, safeArea: SafeArea = .zero) {
        let w = min(max(width, Self.pointRange.lowerBound), Self.pointRange.upperBound)
        let h = min(max(height, Self.pointRange.lowerBound), Self.pointRange.upperBound)
        let requested = scale.isFinite ? min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound) : 2
        let cap = (Double(Self.maxPixels) / Double(w * h)).squareRoot()
        let s = max(Self.scaleRange.lowerBound, min(requested, cap))
        self.width = w
        self.height = h
        self.scale = s
        pixelWidth = Int(Double(w) * s / 2) * 2
        pixelHeight = Int(Double(h) * s / 2) * 2
        func clamp(_ v: Int, _ side: Int) -> Int { min(max(v, 0), Self.maxSafeInset, side / 4) }
        self.safeArea = SafeArea(top: clamp(safeArea.top, h), left: clamp(safeArea.left, w),
                                 bottom: clamp(safeArea.bottom, h), right: clamp(safeArea.right, w))
    }

    /// 网页连上来时带的 `w` / `h` / `dpr`,安全区 `st` / `sl` / `sb` / `sr`;缺了或认不出就按 1180×820@2x、安全区 0。宽高先在 Double 上夹进点数范围再转 Int:
    /// 查询串是外部输入,`w=1e300` 这种直接转 Int 会让进程崩掉。
    public init(query: [String: String]) {
        func number(_ key: String) -> Double? { query[key].flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil } }
        func points(_ key: String) -> Int? {
            number(key).map { Int(min(max($0.rounded(), Double(Self.pointRange.lowerBound)), Double(Self.pointRange.upperBound))) }
        }
        let w = points("w") ?? 1180
        let h = points("h") ?? 820
        let dpr = number("dpr") ?? 2
        func inset(_ key: String) -> Int {
            number(key).map { Int(min(max($0.rounded(), 0), Double(Self.maxSafeInset))) } ?? 0
        }
        self.init(width: w, height: h, scale: dpr,
                  safeArea: SafeArea(top: inset("st"), left: inset("sl"), bottom: inset("sb"), right: inset("sr")))
    }
    /// 宽度够才摆完整的播放器(左栏或竖放时顶上那一块),同歌词窗口完整布局的 640pt 断点。
    public var showsPlayerPane: Bool { width >= 640 }

    /// 画面怎么排。`columns`:照歌词窗口左右两栏;`stacked`:够宽但竖着(平板竖放),播放器在上、整宽歌词在下;
    /// `phoneStacked`:窄于 640 且竖着够高(手机竖放),顶上一列居中的封面、歌名、进度、播放键(同歌词窗口左栏),整宽歌词在下;
    /// `compact`:窄于 640 又不够高(手机横放、方形小窗),顶上一行小封面 + 歌名,整宽歌词,进度和播放键在底部、跟着控件闲置收起。
    /// 见 19 章决策 18、43。
    public enum Arrangement: Equatable, Sendable { case columns, stacked, phoneStacked, compact }

    /// 窄画面高至少是宽的这么多倍才用 `phoneStacked`:常见手机竖放 2.1 上下、iPhone SE 1.78、带浏览器工具栏 1.7 左右;
    /// 再矮的话顶上那一列占掉一半以上,歌词只剩几行。
    public static let phoneStackedMinAspect = 1.5

    public var arrangement: Arrangement {
        guard showsPlayerPane else {
            return Double(height) >= Double(width) * Self.phoneStackedMinAspect ? .phoneStacked : .compact
        }
        return height > width ? .stacked : .columns
    }
}
