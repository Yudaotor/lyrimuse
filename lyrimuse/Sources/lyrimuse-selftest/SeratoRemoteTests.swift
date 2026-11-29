import Foundation
import LyrimuseCore

/// Serato DJ 遥控协议:OSC 编解码与切帧、认证摘要(对真机收下的值)、拿真机录下的报文回放整场(握手、快照、放 / 停 /
/// 放过曲尾 / 重新载入、心跳、60 次 / 秒的播放头只在转折处报变化)、Pro 与 Lite 同开的整场真机回放、断开撑 5 秒后
/// 退回历史库、重连切回、两台怎么挑、接线契约。
@MainActor
func runSeratoRemoteTests() {
    typealias R = SeratoRemote
    func hex(_ s: String) -> Data {
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            out.append(UInt8(s[i..<j], radix: 16) ?? 0)
            i = j
        }
        return out
    }
    func hexString(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    let base = Date(timeIntervalSince1970: 1_795_540_000)
    let coverPath = "/Users/me/Music/Lyrimuse测试/Serato/serato-probe-cover.mp3"
    let coverDuration = 60.055
    func duration(_ path: String) -> Double? { path == coverPath ? coverDuration : nil }
    func album(_ path: String) -> String? { path == coverPath ? "Serato Probe" : nil }

    // ---- OSC 编解码 ----
    do {
        let request = hex("2f53747265616d4d676d742f417574686f72697a652f526571756573740000002c626969000000000000001035aa82e3763c57a4e43c58de7ec440bd0000000100000001")
        expectEqual(R.decodePacket(request), [R.Message("/StreamMgmt/Authorize/Request",
                                                        [.blob(hex("35aa82e3763c57a4e43c58de7ec440bd")), .int(1), .int(1)])],
                    "Serato 遥控: 真机的认证请求解成 ,bii")
        let pair = R.Message("/StreamMgmt/Pairing/Pair", [.string("SDJ @ DJ-Mac"), .string("Serato DJ"), .int(0)])
        expectEqual(R.decodePacket(R.encode(pair)), [pair], "Serato 遥控: Pair(,ssi)编完再解原样")
        let bundle = hex("2362756e646c65000000000000000001000000282f5374617475732f4465636b2f536f6e672f46696c657061746800002c6973000000000300000000")
        expectEqual(R.decodePacket(bundle), [R.Message("/Status/Deck/Song/Filepath", [.int(3), .string("")])],
                    "Serato 遥控: 状态推送装在 OSC bundle 里,展开成里面那一条")
        expectEqual(R.decodePacket(hex("2f50696e670000002c000000")), [R.Message("/Ping")], "Serato 遥控: 心跳没有参数")
        expectEqual(R.decodePacket(Data("/Ping\0\0\0".utf8)), [R.Message("/Ping")], "Serato 遥控: 没有类型串的消息算没有参数")
        expectEqual(R.decodePacket(request.prefix(request.count - 2)), nil, "Serato 遥控: 截断的包不认")
        expectEqual(R.decodePacket(Data("nope\0\0\0\0".utf8)), nil, "Serato 遥控: 地址不以斜杠开头不认")
        let probeResponse = R.Message("/StreamMgmt/Authorize/Response",
                                      [.string("LyrimuseProbe"), .string("3F97E123-EDEF-424C-B288-EBDB208D7357"),
                                       .blob(hex("7d76c5db9644bc21f2a96426f87e327f"))])
        expectEqual(hexString(R.encode(probeResponse)),
                    "2f53747265616d4d676d742f417574686f72697a652f526573706f6e736500002c737362000000004c7972696d75736550726f626500000033463937453132332d454445462d343234432d423238382d45424442323038443733353700000000000000107d76c5db9644bc21f2a96426f87e327f",
                    "Serato 遥控: 认证回执编出来跟探针发给真机、被它收下的逐字节相同")
        let playhead = R.Message("/Status/Deck/Playhead", [.int(0), .float(25.709269), .float(0), .float(29.995029)])
        expectEqual(R.decodePacket(R.encode(playhead)), [playhead], "Serato 遥控: 整数、浮点编完再解原样")
        let odd = R.Message("/x", [.string("Lyrimuse测试 Serato"), .blob(Data([1, 2, 3, 4, 5])), .int(-7)])
        expectEqual(R.decodePacket(R.encode(odd)), [odd], "Serato 遥控: 多字节字符串、不齐 4 字节的 blob 编完再解原样")
    }

    // ---- 认证摘要(三次真机配对,Serato 都收下了)----
    do {
        let pairs = [("35aa82e3763c57a4e43c58de7ec440bd", "7d76c5db9644bc21f2a96426f87e327f"),
                     ("1f3e06e8ee0aab05ab819ebba9b10e6b", "27704243a54dcbd9d34c2c2136b4450e"),
                     ("04e2c2e955ce13eda0f34fd744b27e5f", "f5b036c2fa0d58508ff010703ba1bb48")]
        expectEqual(pairs.map { hexString(R.authDigest(nonce: hex($0.0))) }, pairs.map(\.1),
                    "Serato 遥控: 认证摘要 = MD5(随机数‖认证常量),跟真机三次配对收下的一致")
    }

    // ---- 切帧 ----
    do {
        let frames = [R.Message("/Ping"), R.Message("/Status/Deck/Song/Title", [.int(0), .string("歌")]),
                      R.Message("/Status/Video/Mixer/Crossfader", [.float(0.5)])]
        let stream = frames.reduce(Data()) { $0 + R.frame($1) }
        var splitter = R.FrameSplitter()
        var got: [Data] = []
        var i = 0
        var step = 1
        while i < stream.count {
            let j = min(stream.count, i + step)
            got += splitter.append(stream.subdata(in: i..<j)) ?? []
            i = j
            step = step % 13 + 3
        }
        expectEqual(got.compactMap(R.decodePacket).flatMap { $0 }, frames, "Serato 遥控: 哨兵被拆在两段里也能切对")
        var big = R.FrameSplitter()
        expectEqual(big.append(Data(count: R.maxBufferBytes + 1)) == nil, true, "Serato 遥控: 攒太多还没见到帧尾当流坏了")
    }

    // ---- 回放 ----
    struct Line {
        var t: Double
        var conn: Int
        var kind: String
        var message: R.Message?
    }
    func parse(_ text: String) -> [Line] {
        text.split(separator: "\n").map { raw in
            let f = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, f[2] == "rx" else { return Line(t: Double(f[0]) ?? 0, conn: Int(f[1]) ?? 0, kind: f[2]) }
            let tags = Array(f[4].dropFirst())
            var args: [R.Arg] = []
            for (k, tag) in tags.enumerated() {
                let v = f.count > 5 + k ? f[5 + k] : ""
                switch tag {
                case "i": args.append(.int(Int32(v) ?? 0))
                case "f": args.append(.float(Float(v) ?? 0))
                case "b": args.append(.blob(hex(v)))
                default: args.append(.string(v))
                }
            }
            return Line(t: Double(f[0]) ?? 0, conn: Int(f[1]) ?? 0, kind: "rx", message: R.Message(f[3], args))
        }
    }
    /// 放着时的播放头按每秒 `hz` 次补齐(默认跟真机一样 60 次):同一条连接同一台相邻两条都在放,中间按线性插值补。
    func densified(_ lines: [Line], hz: Double = 60) -> [Line] {
        var out: [Line] = []
        var last: [Int: Line] = [:]
        for line in lines {
            if let m = line.message, m.address == "/Status/Deck/Playhead", case .int(let d) = m.args[0],
               case .float(let pos) = m.args[1], case .float(let rate) = m.args[2], rate > 0,
               let prev = last[line.conn * 100 + Int(d)], let pm = prev.message, case .float(let ppos) = pm.args[1], case .float(let prate) = pm.args[2],
               prate > 0 {
                var t = prev.t + 1 / hz
                while t < line.t - 0.004 {
                    let p = ppos + (pos - ppos) * Float((t - prev.t) / (line.t - prev.t))
                    out.append(Line(t: t, conn: line.conn, kind: "rx",
                                    message: R.Message(m.address, [.int(d), .float(p), .float(rate), m.args[3]])))
                    t += 1 / hz
                }
            }
            if let m = line.message, m.address == "/Status/Deck/Playhead", case .int(let d) = m.args[0] {
                last[line.conn * 100 + Int(d)] = line
            }
            out.append(line)
        }
        return out
    }
    /// 真机那样装帧:状态推送一条一个 bundle(时间标签 1),握手和心跳是裸包。
    func wire(_ m: R.Message) -> Data {
        let packet = R.encode(m)
        guard m.address.hasPrefix("/Status/") else { return packet + R.sentinel }
        var size = UInt32(packet.count).bigEndian
        return Data("#bundle\0".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 1]) + Data(bytes: &size, count: 4) + packet + R.sentinel
    }
    struct Replay {
        var state = R.State()
        var peers: [Int: (peer: R.Peer, splitter: R.FrameSplitter)] = [:]
        var replies: [Int: [R.Message]] = [:]
        var changes: [(t: Double, change: R.Change)] = []
        var control: Int?
        /// 回放到哪一秒了(下一次接着往后放)。
        var done = -Double.infinity
    }
    func play(_ lines: [Line], into r: inout Replay, until: Double = .infinity, offset: Double = 0) {
        defer { r.done = until }
        for line in lines where line.t > r.done && line.t <= until {
            if line.kind == "accept" { r.peers[line.conn] = (R.Peer(), R.FrameSplitter()) }
            guard let m = line.message, var p = r.peers[line.conn] else { continue }
            let data = wire(m)
            let at = base.addingTimeInterval(offset + line.t)
            for half in [data.prefix(data.count / 2), data.suffix(from: data.count / 2)] {
                guard let got = R.receive(Data(half), peer: &p.peer, splitter: &p.splitter, state: &r.state,
                                          instanceID: "TEST-UUID", at: at) else { continue }
                r.replies[line.conn, default: []] += got.replies
                if got.pairedNow { r.control = line.conn }
                if let c = got.change { r.changes.append((offset + line.t, c)) }
            }
            r.peers[line.conn] = p
        }
    }
    func snap(_ r: Replay, at t: Double) -> MediaControlSnapshot? {
        R.snapshot(r.state, now: base.addingTimeInterval(t), fileDuration: duration, fileAlbum: album)?.snapshot
    }
    func near(_ a: Double?, _ b: Double, _ tol: Double = 0.02) -> Bool { a.map { abs($0 - b) <= tol } ?? false }

    let session = densified(parse(seratoRemoteSessionLines))
    expectEqual(session.filter { $0.message?.address == "/Status/Deck/Playhead" }.count > 2500, true,
                "Serato 遥控回放: 放着的那几段补成了约 60 次 / 秒")
    var r = Replay()

    // 握手与全量快照(四台都空)。
    play(session, into: &r, until: 2)
    expectEqual(r.replies[1] ?? [], [R.Message("/Ping")], "Serato 遥控回放: 只有心跳的那条连接,心跳原样回")
    let ctl = r.replies[2] ?? []
    expectEqual(ctl.first?.address, "/StreamMgmt/Authorize/Response", "Serato 遥控回放: 先回认证")
    expectEqual(ctl.first?.args.last, .blob(hex("7d76c5db9644bc21f2a96426f87e327f")),
                "Serato 遥控回放: 认证回执里的摘要就是真机收下的那个")
    expectEqual(Array(ctl.dropFirst().prefix(1)),
                [R.Message("/StreamMgmt/Pairing/Pair", [.string(R.peerName), .string("TEST-UUID"), .int(1)])],
                "Serato 遥控回放: 它发 Pair 后回 isActive = 1")
    expectEqual(ctl.dropFirst(2).map(\.address), R.subscriptions.map { "/Register/Status/" + $0 },
                "Serato 遥控回放: 配对后订阅台面、播放头、推子")
    expectEqual([r.control == 2, r.state.paired, R.isLive(r.state, now: base.addingTimeInterval(2))], [true, true, true],
                "Serato 遥控回放: 配对、收到快照后算连着")
    expectEqual(r.state.crossfader.map { abs($0 - 0.498039) < 1e-5 }, true, "Serato 遥控回放: 快照里的交叉推子")
    expectEqual(snap(r, at: 2) == nil, true, "Serato 遥控回放: 四台都空,没有台在屏上")

    // 1 号台载入,没放。
    play(session, into: &r, until: 200)
    expectEqual([r.state.decks[0]?.title, r.state.decks[0]?.artist, r.state.decks[0]?.path],
                ["Serato Cover Click", "Lyrimuse测试 Serato", coverPath], "Serato 遥控回放: 载入推来歌名、歌手、路径")
    expectEqual(near(r.state.decks[0]?.position, 4.050856, 1e-5), true, "Serato 遥控回放: 载入后停在网格起点 4.05 秒")
    expectEqual(snap(r, at: 200) == nil, true, "Serato 遥控回放: 只载入、没放过的台不算在台上")

    // 按播放。
    play(session, into: &r, until: 280)
    let playing = snap(r, at: 280)
    expectEqual([playing?.title, playing?.artist, playing?.album], ["Serato Cover Click", "Lyrimuse测试 Serato", "Serato Probe"],
                "Serato 遥控回放: 在放的快照带歌名、歌手,专辑读文件")
    expectEqual([playing?.playing == true, playing?.playbackRate == 1, playing?.positionIsPrecise == true,
                 playing?.duration == coverDuration, playing?.bundleIdentifier == SeratoPlayerInfo.bundleID],
                [true, true, true, true, true], "Serato 遥控回放: 在放、1 倍速、精确档、时长读文件")
    expectEqual(near(playing?.elapsedTime, 4.071174 + (280 - 270.927181), 0.05), true,
                "Serato 遥控回放: 位置跟着推来的播放头走(按播放 9 秒后)")

    // 暂停:停在 25.709,不再走。
    play(session, into: &r, until: 300)
    let paused = snap(r, at: 300)
    expectEqual([paused?.playing == false, paused?.playbackRate == 0, paused?.positionIsPrecise == nil], [true, true, true],
                "Serato 遥控回放: 暂停推一条倍率 0,快照报暂停")
    expectEqual(near(paused?.elapsedTime, 25.709269, 1e-4), true, "Serato 遥控回放: 暂停停在推来的位置,过了 8 秒也不走")

    // 再放,放过曲尾(文件 60.055 秒,它推到 65.07 才停)。
    play(session, into: &r, until: 340)
    let beforeEnd = snap(r, at: 340)
    expectEqual(beforeEnd?.playing == true && near(beforeEnd?.elapsedTime, 25.719427 + (340 - 311.378067), 0.05), true,
                "Serato 遥控回放: 再放之后接着走")
    play(session, into: &r, until: 349)
    let pastEnd = snap(r, at: 349)
    expectEqual([pastEnd?.elapsedTime == coverDuration, pastEnd?.playing == false], [true, true],
                "Serato 遥控回放: 放过曲尾后位置夹在曲长,按停住报")
    play(session, into: &r, until: 400)
    expectEqual([near(r.state.decks[0]?.position, 65.074348, 1e-4), snap(r, at: 400)?.elapsedTime == coverDuration],
                [true, true], "Serato 遥控回放: 曲尾后停在 65.07,快照仍夹在曲长")

    // 重新载入同一首:位置当场回到 4.05,仍是这一台(载上来以后放过)。
    play(session, into: &r, until: 445)
    let reloaded = snap(r, at: 445)
    expectEqual(reloaded?.playing == false && near(reloaded?.elapsedTime, 4.050856, 1e-4) && r.state.picked == 0, true,
                "Serato 遥控回放: 重新载入后位置回到网格起点")
    play(session, into: &r)
    let last = snap(r, at: 470)
    expectEqual(last?.playing == false && near(last?.elapsedTime, 9.516253, 1e-4), true,
                "Serato 遥控回放: 再放 5 秒后暂停,停在 9.516")

    // 60 次 / 秒的播放头只在转折处报变化。
    expectEqual(r.changes.map(\.change), [.moved, .moved, .paused, .resumed, .paused, .moved, .resumed, .paused],
                "Serato 遥控回放: 整场只在配对、开播、暂停、恢复、放到曲尾停、重新载入、再放、暂停时报变化")
    expectEqual(r.changes.map { Int($0.t) }, [1, 270, 292, 311, 350, 444, 446, 452], "Serato 遥控回放: 变化落在对应的那一刻")
    expectEqual((r.replies[1] ?? []).count, session.filter { $0.conn == 1 && $0.message?.address == "/Ping" }.count,
                "Serato 遥控回放: 每 10 秒一次的心跳都回了")

    // 状态推送只认配对了的那条连接。
    do {
        var s = R.State()
        var peer = R.Peer()
        var splitter = R.FrameSplitter()
        let result = R.receive(wire(R.Message("/Status/Deck/Playhead", [.int(0), .float(3), .float(1), .float(120)])),
                               peer: &peer, splitter: &splitter, state: &s, instanceID: "X", at: base)
        expectEqual([result?.change == nil, s.decks.isEmpty, s.statusSeen], [true, true, false],
                    "Serato 遥控: 没配对的连接推来的状态不认")
        var unauthorized = R.Peer()
        expectEqual(R.respond(to: R.Message("/StreamMgmt/Pairing/Pair", [.string("a"), .string("b"), .int(0)]),
                              peer: &unauthorized, instanceID: "X").replies, [],
                    "Serato 遥控: 没认证就发 Pair 不回")
    }

    // ---- 断开:撑 holdSecs,之后退回历史库;重连切回 ----
    do {
        var down = r
        let goneAt = base.addingTimeInterval(480)
        expectEqual(R.disconnecting(&down.state, at: goneAt), .moved, "Serato 遥控: 推状态的连接断了报一次变化")
        expectEqual(R.disconnecting(&down.state, at: goneAt.addingTimeInterval(1)), nil, "Serato 遥控: 已经断着再断不重复报")
        expectEqual([R.isLive(down.state, now: goneAt.addingTimeInterval(R.holdSecs - 0.1)),
                     R.isLive(down.state, now: goneAt.addingTimeInterval(R.holdSecs + 0.1))], [true, false],
                    "Serato 遥控: 断开后 5 秒内仍按推来的台面,过了退回历史库")
        expectEqual(R.isLive(R.State(), now: base), false, "Serato 遥控: 从没连上不算")
        let snapshot = R.snapshot(r.state, now: base.addingTimeInterval(470), fileDuration: duration, fileAlbum: album)
        var noted: [SeratoRemote.Fallback?] = []
        let viaRemote = SeratoPlayerInfo.read(databasePath: "/nonexistent/master.sqlite",
                                              remote: { .live(snapshot?.snapshot, filePath: snapshot?.path) },
                                              noteFallback: { noted.append($0) })
        expectEqual(noted, [nil], "Serato 遥控: 连着时每拍把退路记录清掉")
        expectEqual([viaRemote?.title == "Serato Cover Click", viaRemote?.playing == false,
                     SeratoPlayerInfo.currentFilePath(artist: "Lyrimuse测试 Serato", title: "Serato Cover Click") == coverPath],
                    [true, true, true], "Serato 遥控: 连着时读数用它推来的台面,不读历史库,当前文件跟着记")
        expectEqual(SeratoPlayerInfo.read(databasePath: "/nonexistent/master.sqlite", remote: { .live(nil, filePath: nil) }) == nil,
                    true, "Serato 遥控: 连着而没有台在屏上就是没有,不退回历史库")
        expectEqual(SeratoPlayerInfo.read(databasePath: "/nonexistent/master.sqlite", remote: { .unavailable }) == nil,
                    true, "Serato 遥控: 没连上时退回读历史库(库不在就没有)")

        // 重连:换两条新连接,快照带着台上那首、停在 9.516,载上来以后放过,当场切回。
        down.peers = [:]
        down.replies = [:]
        down.changes = []
        down.done = -.infinity
        play(parse(seratoRemoteReconnectLines), into: &down, offset: 490)
        expectEqual((down.replies[2] ?? []).first?.args.last, .blob(hex("27704243a54dcbd9d34c2c2136b4450e")),
                    "Serato 遥控重连: 认证摘要跟真机收下的一致")
        expectEqual([down.state.paired, R.isLive(down.state, now: base.addingTimeInterval(495))], [true, true],
                    "Serato 遥控重连: 配对后又算连着")
        expectEqual(down.changes.first?.change, .moved, "Serato 遥控重连: 配对那一下报变化,让轮询切回来")
        let back = snap(down, at: 495)
        expectEqual(back?.playing == false && near(back?.elapsedTime, 9.516253, 1e-4), true,
                    "Serato 遥控重连: 快照带着同一首、停在 9.516,屏上切回它")

        var fresh = Replay()
        play(parse(seratoRemoteReconnectLines), into: &fresh)
        expectEqual([R.isLive(fresh.state, now: base.addingTimeInterval(5)), snap(fresh, at: 5) == nil], [true, true],
                    "Serato 遥控: 连上时台上那首暂停着、没见它放过,不算在台上")
    }

    // ---- Lite、Pro 同时开:两条连接各推各的 ----
    do {
        // 两个 Serato 发来的认证请求、Pair 逐字节相同(真机录的),只能按连接分开记。
        let auth = R.Message("/StreamMgmt/Authorize/Request", [.blob(hex("1fa129ca70f227c7e2cd603f3a85ca63")), .int(1), .int(1)])
        let pair = R.Message("/StreamMgmt/Pairing/Pair", [.string("SDJ @ DJ-Mac"), .string("Serato DJ"), .int(0)])
        func load(_ d: Int32, _ title: String) -> [R.Message] {
            [R.Message("/Status/Deck/Song/Title", [.int(d), .string(title)]),
             R.Message("/Status/Deck/Song/Artist", [.int(d), .string("Lyrimuse测试 Serato")]),
             R.Message("/Status/Deck/Song/Filepath", [.int(d), .string("/m/\(title).mp3")]),
             R.Message("/Status/Deck/Song/Valid", [.int(d), .float(1)])]
        }
        func head(_ d: Int32, _ pos: Float, _ rate: Float) -> R.Message {
            R.Message("/Status/Deck/Playhead", [.int(d), .float(pos), .float(rate), .float(120)])
        }
        struct Multi {
            var states: [Int: R.State] = [:]
            var peers: [Int: (peer: R.Peer, splitter: R.FrameSplitter)] = [:]
            var changes: [R.Change] = []
            var paired: [Int] = []
        }
        func feed(_ m: inout Multi, _ conn: Int, _ t: Double, _ messages: [R.Message], fallback: R.Fallback? = nil) {
            var p = m.peers[conn] ?? (R.Peer(), R.FrameSplitter())
            for message in messages {
                guard let got = R.receive(wire(message), connection: conn, peer: &p.peer, splitter: &p.splitter,
                                          states: &m.states, instanceID: "TEST-UUID", fallback: fallback,
                                          at: base.addingTimeInterval(t)) else { continue }
                if got.pairedNow { m.paired.append(conn) }
                if let c = got.change { m.changes.append(c) }
            }
            m.peers[conn] = p
        }
        func shown(_ m: Multi, at t: Double) -> MediaControlSnapshot? {
            R.active(m.states, now: base.addingTimeInterval(t)).flatMap { m.states[$0] }
                .flatMap { R.snapshot($0, now: base.addingTimeInterval(t), fileDuration: { _ in 180 }, fileAlbum: { _ in nil })?.snapshot }
        }
        let lite = 1, pro = 2
        var m = Multi()
        feed(&m, lite, 0, [auth, pair])
        feed(&m, pro, 0.1, [auth, pair])
        expectEqual([m.paired == [lite, pro], m.states.keys.sorted() == [lite, pro], m.changes == [.moved, .moved]],
                    [true, true, true], "Serato 两个同开: 两条连接各配对一次、各记一份")

        feed(&m, lite, 1, load(0, "Lite歌") + [head(0, 4, 0), head(0, 4.1, 1)])
        feed(&m, pro, 2, load(0, "Pro歌") + [head(0, 10, 0)])
        expectEqual([m.states[lite]?.decks[0]?.title, m.states[pro]?.decks[0]?.title], ["Lite歌", "Pro歌"],
                    "Serato 两个同开: 都是 0 号台也不串")
        expectEqual([R.active(m.states, now: base.addingTimeInterval(3)) == lite, shown(m, at: 3)?.title == "Lite歌"],
                    [true, true], "Serato 两个同开: 只有一边在放,屏上是它")

        m.changes = []
        feed(&m, lite, 3, [head(0, 6.1, 1)])
        feed(&m, lite, 4, [head(0, 7.1, 1)])
        feed(&m, pro, 3.5, [head(0, 10, 0)])
        expectEqual(m.changes, [], "Serato 两个同开: 在放的那边照倍率走、另一边推停着的播放头都不报变化")

        feed(&m, pro, 5, [head(0, 10, 0), head(0, 10.05, 1.08)])
        let proShown = shown(m, at: 6)
        expectEqual([R.active(m.states, now: base.addingTimeInterval(6)) == pro, proShown?.title == "Pro歌",
                     proShown?.playbackRate.map { abs($0 - 1.08) < 1e-4 } == true,
                     near(proShown?.elapsedTime, 10.05 + 1.08, 0.01)], [true, true, true, true],
                    "Serato 两个同开: 另一边后开播就换成它,倍率 1.08 照推来的算位置")
        expectEqual(m.changes, [.moved], "Serato 两个同开: 换成另一个 Serato 的台报 moved")

        m.changes = []
        feed(&m, lite, 7, [head(0, 9, 0)])
        expectEqual(m.changes, [], "Serato 两个同开: 不在屏上的那边暂停不报")
        feed(&m, pro, 8, [head(0, 13.5, 0)])
        expectEqual([m.changes == [.paused], R.active(m.states, now: base.addingTimeInterval(9)) == pro], [true, true],
                    "Serato 两个同开: 屏上那边暂停报 paused,两边都停着认最近在放的那边")

        var down = m
        expectEqual(R.disconnecting(&down.states, connection: lite, at: base.addingTimeInterval(10)), nil,
                    "Serato 两个同开: 不在屏上的那条断了不报")
        expectEqual(R.disconnecting(&down.states, connection: pro, at: base.addingTimeInterval(10)), .moved,
                    "Serato 两个同开: 屏上那条断了报 moved")
        expectEqual(R.pruned(down.states, now: base.addingTimeInterval(10 + R.holdSecs + 0.1)).isEmpty, true,
                    "Serato 两个同开: 断开过了撑的时间,两份都清掉")
        var oneLeft = m
        _ = R.disconnecting(&oneLeft.states, connection: pro, at: base.addingTimeInterval(10))
        let later = base.addingTimeInterval(10 + R.holdSecs + 0.1)
        expectEqual([R.pruned(oneLeft.states, now: later).keys.sorted() == [lite], R.active(oneLeft.states, now: later) == lite],
                    [true, true], "Serato 两个同开: 一边断了撑过 5 秒,屏上退回还连着的那边")

        // 断了的那个重连:新连接接着用断开那一份的台面,旧的那份清掉。
        feed(&oneLeft, 3, 11, [auth, pair])
        expectEqual([oneLeft.states.keys.sorted() == [lite, 3], oneLeft.states[3]?.decks[0]?.title == "Pro歌",
                     oneLeft.states[3]?.decks[0]?.playedSinceLoad == true], [true, true, true],
                    "Serato 两个同开: 重连接着用断开那一份,同一首照旧算放过")

        // 退路期间在 Serato 里暂停、断开那份已清掉后连回来:退路正报在放的那首推来停着,当场报暂停、停在推来的位置。
        let gone = R.pruned(down.states, now: base.addingTimeInterval(20))
        let fell = R.Fallback(paths: ["/m/Pro歌.mp3", "m/Pro歌.mp3"], seenAt: base.addingTimeInterval(29))
        var back = Multi(states: gone)
        feed(&back, 4, 30, [auth, pair] + load(0, "Pro歌") + [head(0, 71.78, 0)], fallback: fell)
        let paused = shown(back, at: 33)
        expectEqual([back.states[4]?.picked == 0, paused?.title == "Pro歌", paused?.playing == false,
                     near(paused?.elapsedTime, 71.78, 0.01), back.changes.first == .moved], [true, true, true, true, true],
                    "Serato 遥控重连作保: 退路报在放的那首连回来停着,报暂停、停在推来的位置,配对那一下报变化")
        expectEqual(back.states[4]?.decks[0]?.lastPlayingAt, fell.seenAt, "Serato 遥控重连作保: 最近在放记成退路最后报在放的时刻")
        var early = Multi(states: gone)
        feed(&early, 4, 30, [auth, pair, head(0, 71.78, 0)] + load(0, "Pro歌"), fallback: fell)
        expectEqual(early.states[4]?.picked, 0, "Serato 遥控重连作保: 播放头先到、路径后到也认")
        var headless = Multi(states: gone)
        feed(&headless, 4, 30, [auth, pair] + load(0, "Pro歌"), fallback: fell)
        expectEqual(headless.states[4]?.picked, nil, "Serato 遥控重连作保: 还没推播放头(不知道停在哪)先不认")
        var nfd = Multi(states: gone)
        let decomposed = R.Fallback(paths: ["/m/Pro歌.mp3".decomposedStringWithCanonicalMapping], seenAt: fell.seenAt)
        feed(&nfd, 4, 30, [auth, pair] + load(0, "Pro歌") + [head(0, 71.78, 0)], fallback: decomposed)
        expectEqual(nfd.states[4]?.picked, 0, "Serato 遥控重连作保: 路径按 Unicode 规范等价比(组合形式不同也认)")
        let unvouched: [(String, R.Fallback?)] = [
            ("没有退路记录", nil), ("退路报的是别的曲目", R.Fallback(paths: ["/m/别的.mp3"], seenAt: fell.seenAt)),
            ("退路最后报在放太久以前", R.Fallback(paths: fell.paths, seenAt: base.addingTimeInterval(30 - R.vouchFreshSecs - 1))),
        ]
        for (name, fallback) in unvouched {
            var none = Multi(states: gone)
            feed(&none, 4, 30, [auth, pair] + load(0, "Pro歌") + [head(0, 71.78, 0)], fallback: fallback)
            expectEqual([none.states[4]?.picked == nil, shown(none, at: 33) == nil], [true, true],
                        "Serato 遥控重连作保: \(name)时照旧不算(没见放过)")
        }
        var reload = back
        feed(&reload, 4, 30 + R.vouchSecs + 1, [R.Message("/Status/Deck/Song/Title", [.int(0), .string("别的")]),
                                                R.Message("/Status/Deck/Song/Title", [.int(0), .string("Pro歌")]),
                                                head(0, 0, 0)])
        expectEqual([reload.states[4]?.vouch == nil, reload.states[4]?.picked == nil], [true, true],
                    "Serato 遥控重连作保: 只认配对后那几秒,之后重新载入同一首照旧要按一次播放")
        var resumed = back
        resumed.changes = []
        feed(&resumed, 4, 34, [head(0, 71.8, 1)])
        expectEqual([resumed.changes == [.resumed], shown(resumed, at: 35)?.playing == true,
                     near(shown(resumed, at: 35)?.elapsedTime, 72.8, 0.01)], [true, true, true],
                    "Serato 遥控重连作保: 连回来后按播放,当场报恢复、位置照推来的走")
        feed(&resumed, 4, 34.5, [head(0, 72.3, 0)])
        expectEqual(resumed.states[4]?.decks[0]?.lastPlayingAt, base.addingTimeInterval(34),
                    "Serato 遥控重连作保: 连回来后真见它放过,最近在放照推来的记,不再改成退路的时刻")
        var inherit = Multi(states: down.states)
        feed(&inherit, 5, 10.5, [auth, pair], fallback: fell)
        expectEqual(inherit.states[5]?.vouch, nil, "Serato 遥控重连作保: 接着用断开那一份时不作保")
        // Lite、Pro 同开时一起连回来:各起一份、各带作保;只有台上真是那首、停着的那边算,另一边只载入的照旧不算。
        var both = Multi(states: gone)
        feed(&both, 6, 30, [auth, pair] + load(0, "Lite歌") + [head(0, 4, 0)], fallback: fell)
        feed(&both, 7, 30.2, [auth, pair] + load(0, "Pro歌") + [head(0, 71.78, 0)], fallback: fell)
        expectEqual([both.states[6]?.picked == nil, both.states[7]?.picked == 0,
                     R.active(both.states, now: base.addingTimeInterval(31)) == 7, shown(both, at: 31)?.title == "Pro歌"],
                    [true, true, true, true], "Serato 遥控重连作保: 两个 Serato 一起连回来,屏上是台上真有那首的那边")

        // 卸歌:真机 Pro 卸在放的 1 号台时推来的那一串,原样照抄(歌名、歌手、路径清空,播放头 0、倍率 0、BPM 0 连推三条,
        // 最后 `Valid` 0;中间两条循环点没订阅、略去)。之前没有倍率 0 的那条暂停。
        func eject(_ d: Int32) -> [R.Message] {
            [R.Message("/Status/Deck/Song/Title", [.int(d), .string("")]),
             R.Message("/Status/Deck/Song/Artist", [.int(d), .string("")]),
             R.Message("/Status/Deck/Song/Filepath", [.int(d), .string("")])]
                + Array(repeating: R.Message("/Status/Deck/Playhead", [.int(d), .float(0), .float(0), .float(0)]), count: 3)
                + [R.Message("/Status/Deck/Song/Valid", [.int(d), .float(0)])]
        }
        var ej = Multi()
        feed(&ej, pro, 0, [auth, pair] + load(0, "Pro歌") + [head(0, 10, 0), head(0, 10.02, 1)])
        ej.changes = []
        feed(&ej, pro, 8, eject(0))
        expectEqual([ej.states[pro]?.picked == nil, R.isLive(ej.states[pro] ?? R.State(), now: base.addingTimeInterval(9)),
                     shown(ej, at: 9) == nil, ej.changes.first == .moved], [true, true, true, true],
                    "Serato 遥控卸歌: 在放的那台卸掉,遥控仍连着、屏上没有台,报变化")
        // Lite、Pro 同开,只卸 Pro 的:Lite 那边放过、暂停着的台接着在屏上;Lite 只载入没放过时屏上没有台。
        var oneEjected = Multi()
        feed(&oneEjected, lite, 0, [auth, pair] + load(0, "Lite歌") + [head(0, 4, 0), head(0, 4.1, 1)])
        feed(&oneEjected, lite, 3, [head(0, 7.1, 0)])
        feed(&oneEjected, pro, 4, [auth, pair] + load(0, "Pro歌") + [head(0, 10, 0), head(0, 10.02, 1)])
        expectEqual(shown(oneEjected, at: 6)?.title, "Pro歌", "Serato 遥控卸歌(两个同开): 卸之前屏上是在放的 Pro")
        feed(&oneEjected, pro, 7, eject(0))
        let liteShown = shown(oneEjected, at: 8)
        expectEqual([R.active(oneEjected.states, now: base.addingTimeInterval(8)) == lite, liteShown?.title == "Lite歌",
                     liteShown?.playing == false, near(liteShown?.elapsedTime, 7.1, 0.01)], [true, true, true, true],
                    "Serato 遥控卸歌(两个同开): 只卸 Pro 的,屏上退到 Lite 暂停着的那首,不算台上没歌")
        var loadedOnly = Multi()
        feed(&loadedOnly, lite, 0, [auth, pair] + load(0, "Lite歌") + [head(0, 4, 0)])
        feed(&loadedOnly, pro, 1, [auth, pair] + load(0, "Pro歌") + [head(0, 10, 0), head(0, 10.02, 1)])
        feed(&loadedOnly, pro, 5, eject(0))
        expectEqual(shown(loadedOnly, at: 6) == nil, true, "Serato 遥控卸歌(两个同开): Lite 那边只载入没放过,卸掉 Pro 的后屏上没有台")
        // 同类:交叉推子推到另一侧、那一侧的台没歌,在放的这台仍在屏上(只是听不见),不是台上没歌。
        var muted = Multi()
        feed(&muted, pro, 0, [auth, pair] + load(0, "Pro歌") + [head(0, 10, 0), head(0, 10.02, 1)]
             + [R.Message("/Status/Video/Mixer/Crossfader", [.float(1)])])
        expectEqual([muted.states[pro]?.picked == 0, shown(muted, at: 1)?.playing == true], [true, true],
                    "Serato 遥控卸歌(同类): 交叉推子推到没歌的另一侧,在放那台仍在屏上")
    }

    // ---- 遥控报台上没歌时屏上那份放手(SeratoRemote.letsGo)----
    do {
        let cases: [(name: String, remoteEmpty: Bool, othersEmpty: Bool, showing: Bool, letGo: Bool, want: Bool)] = [
            ("屏上是 Serato、遥控报没台、别处也没读数", true, true, true, false, true),
            ("上一拍已放手、遥控仍报没台", true, true, false, true, true),
            ("屏上不是 Serato(别家在焦点宽限里撑着)", true, true, false, false, false),
            ("别的来源这一拍有读数", true, false, true, true, false),
            ("遥控交出了台面或没连上", false, true, true, true, false),
        ]
        for c in cases {
            expectEqual(R.letsGo(remoteEmpty: c.remoteEmpty, othersEmpty: c.othersEmpty, showing: c.showing, letGo: c.letGo),
                        c.want, "Serato 遥控卸歌放手: \(c.name)")
        }
    }

    // ---- Serato DJ Pro 真机回放(Lite 同时开着,两边各推各的)----
    do {
        let epoch = Date(timeIntervalSince1970: 1_795_748_902.489303)
        let pathA = "/Users/me/Music/Lyrimuse测试/Serato/serato-probe-A.mp3"
        let pathB = "/Users/me/Music/Lyrimuse测试/Serato/serato-probe-B.mp3"
        let fileSecs = 240.039184
        func fileDuration(_ path: String) -> Double? { path == pathA || path == pathB ? fileSecs : nil }
        // 按 10 次 / 秒补齐:60 次 / 秒只在转折处报变化由上面 Lite 那一场守着,这里两台同时放的那两分多钟补满 60 次要几秒。
        let lines = densified(parse(seratoRemoteProSessionLines), hz: 10)
        let (oldPro, lite, pro) = (2, 4, 6)
        struct ProReplay {
            var states: [Int: R.State] = [:]
            var peers: [Int: (peer: R.Peer, splitter: R.FrameSplitter)] = [:]
            var replies: [Int: [R.Message]] = [:]
            var paired: [Int] = []
            var changes: [(t: Double, change: R.Change)] = []
            /// 断开后 `holdSecs` + 0.2 秒清掉过期的那几份(线上 `markDisconnected` 的做法)。
            var prunes: [Double] = []
            /// 下一条要放的行。
            var next = 0
        }
        func prune(_ r: inout ProReplay, through t: Double) {
            while let p = r.prunes.first, p <= t {
                r.prunes.removeFirst()
                r.states = R.pruned(r.states, now: epoch.addingTimeInterval(p))
            }
        }
        func play(_ r: inout ProReplay, until: Double) {
            while r.next < lines.count, lines[r.next].t <= until {
                let line = lines[r.next]
                r.next += 1
                prune(&r, through: line.t)
                let at = epoch.addingTimeInterval(line.t)
                switch line.kind {
                case "accept":
                    r.peers[line.conn] = (R.Peer(), R.FrameSplitter())
                case "closed":
                    r.peers[line.conn] = nil
                    if let c = R.disconnecting(&r.states, connection: line.conn, at: at) { r.changes.append((line.t, c)) }
                    r.prunes.append(line.t + R.holdSecs + 0.2)
                default:
                    guard let m = line.message, var p = r.peers[line.conn],
                          let got = R.receive(wire(m), connection: line.conn, peer: &p.peer, splitter: &p.splitter,
                                              states: &r.states, instanceID: "TEST-UUID", at: at) else { continue }
                    r.peers[line.conn] = p
                    r.replies[line.conn, default: []] += got.replies
                    if got.pairedNow { r.paired.append(line.conn) }
                    if let c = got.change { r.changes.append((line.t, c)) }
                }
            }
            prune(&r, through: min(until, lines.last?.t ?? 0))
        }
        func shown(_ r: ProReplay, at t: Double) -> MediaControlSnapshot? {
            let now = epoch.addingTimeInterval(t)
            return R.active(r.states, now: now).flatMap { r.states[$0] }
                .flatMap { R.snapshot($0, now: now, fileDuration: fileDuration, fileAlbum: { _ in nil })?.snapshot }
        }
        var r = ProReplay()
        /// 真机截图那一刻 Lyrimuse 的 `debug/state`(屏上是 Pro 的哪一台、Pro 各台的位置和倍率):回放到同一刻逐项对。
        func shot(_ name: String, at t: Double, picked: Int, _ decks: [(deck: Int, position: Double, rate: Double)]) {
            play(&r, until: t)
            let now = epoch.addingTimeInterval(t)
            let s = r.states[pro]
            let fits = decks.allSatisfy { want in
                s?.decks[want.deck].map { abs($0.position(at: now) - want.position) <= 0.05 && $0.rate == want.rate } == true
            }
            expectEqual([R.active(r.states, now: now) == pro, s?.picked == picked, fits], [true, true, true],
                        "Serato Pro 回放: \(name)跟同一刻的 debug/state 一致(屏上 Pro 的 \(picked) 号台、位置差不过 0.05 秒)")
        }

        // 四条连接同时连上:Pro、Lite 的认证请求和 Pair 逐字节相同,各配对一次、各记一份,台都空着。
        play(&r, until: 3)
        expectEqual([r.replies[oldPro]?.first?.args.last, r.replies[lite]?.first?.args.last],
                    [.blob(hex("69885a411c60c14655310178e58db50b")), .blob(hex("69885a411c60c14655310178e58db50b"))],
                    "Serato Pro 回放: 两边认证回执里的摘要就是真机收下的那个")
        expectEqual([r.paired == [oldPro, lite], r.states.keys.sorted() == [oldPro, lite], shown(r, at: 3) == nil],
                    [true, true, true], "Serato Pro 回放: Pro、Lite 各配对、各记一份,台都空着没有台在屏上")

        // Pro 退出:推状态那条断开,撑过 holdSecs 清掉,只剩 Lite 那一份。
        play(&r, until: 4906)
        expectEqual([r.states[oldPro]?.paired == false, R.isLive(r.states[oldPro] ?? R.State(), now: epoch.addingTimeInterval(4906))],
                    [true, true], "Serato Pro 回放: Pro 断开后 5 秒内那一份还算数")
        play(&r, until: 4920)
        expectEqual(r.states.keys.sorted(), [lite], "Serato Pro 回放: 断开撑过 5 秒清掉,只剩 Lite 那一份")

        // 重开的 Pro 连上:新连接新配对,另一条只发心跳的不记。
        play(&r, until: 4940)
        expectEqual(r.replies[pro]?.first?.args.last, .blob(hex("3e5b0619cba02b7a1e971e5dfd75678e")),
                    "Serato Pro 回放: 重开后的认证摘要跟真机收下的一致")
        expectEqual([r.paired == [oldPro, lite, pro], r.states.keys.sorted() == [lite, pro],
                     r.states[pro]?.decks.keys.sorted() == [0, 1, 2, 3]], [true, true, true],
                    "Serato Pro 回放: 重开的 Pro 另记一份,台号 0~3,只发心跳的那条不记")

        // 1 号台(台号 0)载入 A,没放:不在屏上。
        play(&r, until: 7166)
        let loadedA = r.states[pro]?.decks[0]
        expectEqual([loadedA?.title, loadedA?.artist, loadedA?.path], ["Serato探针 A", "Lyrimuse测试 Serato", pathA],
                    "Serato Pro 回放: 1 号台载入推来的是台号 0")
        expectEqual(shown(r, at: 7166) == nil, true, "Serato Pro 回放: 只载入、没放过不在屏上")

        shot("v-02 开播", at: 7206.988187, picked: 0, [(0, 38.455188, 1)])
        let playing = shown(r, at: 7206.988187)
        expectEqual([playing?.title == "Serato探针 A", playing?.playing == true, playing?.playbackRate == 1,
                     playing?.duration == fileSecs, playing?.positionIsPrecise == true], [true, true, true, true, true],
                    "Serato Pro 回放: 开播后屏上是 Pro 的 A,在放、1 倍速、精确档")
        shot("v-03 暂停", at: 7228.304228, picked: 0, [(0, 53.668571, 0)])
        shot("v-04 暂停 3 秒后", at: 7232.065050, picked: 0, [(0, 53.668571, 0)])
        shot("v-05 拖播放头之前", at: 7297.144324, picked: 0, [(0, 53.668571, 0)])
        shot("v-06 暂停着拖到 232 秒", at: 7314.211395, picked: 0, [(0, 232.486420, 0)])
        shot("v-07 快到曲尾", at: 7329.689057, picked: 0, [(0, 240.268923, 1)])
        let nearEnd = shown(r, at: 7329.689057)
        expectEqual([nearEnd?.elapsedTime == fileSecs, nearEnd?.playing == false], [true, true],
                    "Serato Pro 回放: 推来的位置过了曲长,快照夹在曲长、按停住报")
        shot("v-08 放过曲尾", at: 7340.050923, picked: 0, [(0, 245.073090, 0)])
        expectEqual([shown(r, at: 7340.050923)?.elapsedTime == fileSecs, r.states[pro]?.decks[0]?.rate == 0], [true, true],
                    "Serato Pro 回放: 放过曲尾它推一条倍率 0,快照仍夹在曲长")
        shot("v-09 重新载入", at: 7460.161, picked: 0, [(0, 0, 0)])
        expectEqual(shown(r, at: 7460.161)?.elapsedTime, 0, "Serato Pro 回放: 重新载入同一首位置回到 0,仍在屏上")
        shot("v-10 2 号台开播", at: 7484.669, picked: 1, [(0, 0, 0), (1, 5.771548, 1)])
        expectEqual(shown(r, at: 7484.669)?.title, "Serato探针 B", "Serato Pro 回放: 2 号台(台号 1)放起来,屏上换成 B")
        play(&r, until: 7492)
        expectEqual(r.states[pro]?.picked, 0, "Serato Pro 回放: 1 号台后开播、交叉推子在中间,认后开播的 1 号台")
        shot("v-11 交叉推子推到左边", at: 7499.915, picked: 0, [(0, 9.472471, 1), (1, 21.022313, 1)])
        shot("v-12 交叉推子推到右边", at: 7509.787, picked: 1, [(0, 19.347995, 1), (1, 30.897836, 1)])
        expectEqual(r.states[pro]?.crossfader.map { abs($0 - 0.760784) < 1e-5 }, true, "Serato Pro 回放: 推子停在右边 0.76")
        shot("v-13 两台都放", at: 7521.192, picked: 1, [(0, 30.750361, 1), (1, 42.300200, 1)])
        shot("v-14 两台都放", at: 7541.172, picked: 1, [(0, 50.725598, 1), (1, 62.275441, 1)])
        shot("v-15 1 号台暂停", at: 7618.545, picked: 1, [(0, 121.295235, 0), (1, 139.647079, 1)])
        shot("v-16 2 号台也暂停", at: 7628.210, picked: 1, [(0, 121.295235, 0), (1, 143.410156, 0)])
        play(&r, until: .infinity)
        expectEqual([r.states.keys.sorted() == [lite, pro], r.states[lite]?.picked == nil,
                     R.active(r.states, now: epoch.addingTimeInterval(7700)) == pro], [true, true, true],
                    "Serato Pro 回放: Lite 的台一直空着,屏上始终是 Pro 那一份")
        expectEqual(r.changes.map(\.change), [.moved, .moved, .moved, .moved, .moved, .paused, .moved, .resumed, .paused, .moved,
                                               .moved, .moved, .moved, .paused],
                    "Serato Pro 回放: 整场只在两边配对、Pro 断开、重开配对、开播、暂停、拖播放头、再放、放过曲尾、重新载入、2 号台开播、"
                        + "1 号台后开播、推子推到右边、2 号台暂停时报变化")
        expectEqual(r.changes.map { Int($0.t) }, [1, 1, 4905, 4933, 7168, 7222, 7308, 7321, 7334, 7454, 7478, 7490, 7504, 7622],
                    "Serato Pro 回放: 变化落在对应的那一刻(不在屏上的 1 号台暂停、推子推到左边、两边重推空台都不报)")
        expectEqual([1, 3, 5].map { conn in (r.replies[conn] ?? []).count },
                    [1, 3, 5].map { conn in lines.filter { $0.conn == conn && $0.message?.address == "/Ping" }.count },
                    "Serato Pro 回放: 只发心跳的几条连接,心跳都回了")
    }

    // ---- 两台怎么挑 ----
    do {
        func deck(_ title: String, rate: Double, started: Double?, upfader: Double? = nil, path: String = "/m/a.mp3") -> R.Deck {
            var d = R.Deck()
            d.title = title
            d.path = path
            d.rate = rate
            d.positionAt = base
            d.playedSinceLoad = true
            d.startedAt = started.map { base.addingTimeInterval($0) }
            d.lastPlayingAt = started.map { base.addingTimeInterval($0 + 1) }
            d.upfader = upfader
            return d
        }
        var s = R.State()
        s.decks = [0: deck("A", rate: 1, started: 0), 1: deck("B", rate: 1, started: 10)]
        expectEqual(R.pick(s), 1, "Serato 挑台: 两台都在放、推子一样,认后开播的")
        s.decks[1]?.upfader = 0.3
        expectEqual(R.pick(s), 0, "Serato 挑台: 后开播的那台推子拉低了,认响的那台")
        s.decks[1]?.upfader = 0.95
        s.decks[0]?.upfader = 1
        expectEqual(R.pick(s), 1, "Serato 挑台: 响度差不到 0.1 仍认后开播的")
        s.decks[1]?.upfader = 1
        s.crossfader = 0
        expectEqual(R.pick(s), 0, "Serato 挑台: 交叉推子推到最左,右边的 2 号台没声")
        s.crossfader = 1
        expectEqual(R.pick(s), 1, "Serato 挑台: 推到最右认 2 号台")
        expectEqual([R.crossfaderGain(deck: 0, crossfader: 0.498039) == 1, R.crossfaderGain(deck: 1, crossfader: 0.75) == 1,
                     R.crossfaderGain(deck: 0, crossfader: 0.75) == 0.5, R.crossfaderGain(deck: 3, crossfader: 0.25) == 0.5,
                     R.crossfaderGain(deck: 2, crossfader: nil) == 1],
                    [true, true, true, true, true], "Serato 挑台: 交叉推子按左右两半线性衰减,3、4 号台跟 1、2 号台同侧")
        s.crossfader = nil
        s.decks[0]?.rate = 0
        s.decks[1]?.rate = 0
        expectEqual(R.pick(s), 1, "Serato 挑台: 都停着时认最近在放过的那台(暂停)")
        s.decks[2] = deck("C", rate: 1, started: 20)
        s.decks[2]?.playedSinceLoad = false
        expectEqual(R.pick(s), 1, "Serato 挑台: 没算放过的台不抢")
        s.decks[3] = deck("Oww", rate: 1, started: 30, path: "/Users/me/Music/_Serato_/Imported/ScratchBankSamples/Oww.wav")
        expectEqual(R.pick(s), 1, "Serato 挑台: 自带采样在放也不算")
        let reloaded = R.applying(R.Message("/Status/Deck/Song/Title", [.int(1), .string("D")]), to: s, at: base)
        expectEqual([reloaded.decks[1]?.playedSinceLoad == false, reloaded.picked == 0], [true, true],
                    "Serato 挑台: 那台换了一首(还没放)就让回另一台")
        let emptied = R.applying(R.Message("/Status/Deck/Song/Valid", [.int(1), .float(0)]), to: s, at: base)
        expectEqual(emptied.picked, 0, "Serato 挑台: 台空了(Valid 0)不算")
    }

    // ---- 变化 ----
    do {
        let a = R.Picked(deck: 0, track: "t", rate: 1, position: 10, at: base)
        func moved(_ pos: Double, after secs: Double, rate: Double = 1) -> R.Change? {
            R.change(from: a, to: R.Picked(deck: 0, track: "t", rate: rate, position: pos, at: base.addingTimeInterval(secs)))
        }
        expectEqual([moved(10.0167, after: 1.0 / 60), moved(11.2, after: 1), moved(30, after: 1), moved(10.5, after: 0.5, rate: 0)],
                    [nil, nil, .moved, .paused], "Serato 变化: 照倍率走着不报,跳过 0.25 秒报 moved,倍率归 0 报 paused")
        expectEqual([R.merged(nil, .moved), R.merged(.paused, .moved), R.merged(.paused, .resumed), R.merged(.moved, .paused)],
                    [.moved, .paused, .resumed, .paused], "Serato 变化: 待发的暂停 / 恢复不被 moved 盖掉,后到的暂停 / 恢复盖掉先到的")
    }

    // ---- 流媒体曲目:真机 Serato DJ Pro 载入 Apple Music 曲目推来的报文原样 ----
    do {
        let stream = "streaming://apple_music/1178538974"
        var s = R.State()
        for message in [R.Message("/Status/Deck/Song/Title", [.int(0), .string("遇见")]),
                        R.Message("/Status/Deck/Song/Artist", [.int(0), .string("蛋堡")]),
                        R.Message("/Status/Deck/Song/Filepath", [.int(0), .string(stream)]),
                        R.Message("/Status/Deck/Song/Valid", [.int(0), .float(1)]),
                        R.Message("/Status/Deck/Playhead", [.int(0), .float(0.010159), .float(1), .float(0)])] {
            s = R.applying(message, to: s, at: base)
        }
        let asset = SeratoStreaming.Asset(title: "遇见", artist: "蛋堡", album: "收敛水", length: 233,
                                          coverURL: URL(string: "https://is1-ssl.mzstatic.com/a/600x600bb.jpg"))
        var fileReads: [String] = []
        let made = R.snapshot(s, now: base.addingTimeInterval(4), fileDuration: { fileReads.append($0); return nil },
                              fileAlbum: { fileReads.append($0); return nil },
                              streamAsset: { $0 == stream ? asset : nil })
        expectEqual([made?.snapshot.duration, made?.snapshot.elapsedTime.map { ($0 * 1000).rounded() / 1000 }], [233, 4.01],
                    "Serato 遥控流媒体: 时长取库里那一条,位置照推来的播放头外推")
        expectEqual([made?.snapshot.album, made?.snapshot.title, made?.snapshot.artist], ["收敛水", "遇见", "蛋堡"],
                    "Serato 遥控流媒体: 专辑取库里那一条")
        expectEqual([made?.path == nil, made?.stream == stream, fileReads.isEmpty], [true, true, true],
                    "Serato 遥控流媒体: 推来的 streaming:// 不当文件路径交出去、不去读文件")
        let late = R.applying(R.Message("/Status/Deck/Playhead", [.int(0), .float(232), .float(1), .float(0)]), to: s,
                              at: base.addingTimeInterval(232))
        let ended = R.snapshot(late, now: base.addingTimeInterval(235), fileDuration: { _ in nil }, fileAlbum: { _ in nil },
                               streamAsset: { _ in asset })
        expectEqual([ended?.snapshot.elapsedTime, ended?.snapshot.playing == true ? 1 : 0], [233, 0],
                    "Serato 遥控流媒体: 有了时长,放过曲尾夹住并报停")
        let missing = R.snapshot(s, now: base.addingTimeInterval(20), fileDuration: { _ in nil }, fileAlbum: { _ in nil },
                                 streamAsset: { _ in nil })
        expectEqual([missing?.snapshot.duration == nil, missing?.snapshot.album == nil, missing?.path == nil], [true, true, true],
                    "Serato 遥控流媒体: 库里查不到时没有时长、专辑,仍不交路径")
        var untitled = s
        untitled.decks[0]?.title = ""
        untitled.decks[0]?.artist = ""
        let named = R.snapshot(untitled, now: base, fileDuration: { _ in nil }, fileAlbum: { _ in nil }, streamAsset: { _ in asset })
        expectEqual([named?.snapshot.title, named?.snapshot.artist], ["遇见", "蛋堡"], "Serato 遥控流媒体: 推来的歌名空时用库里的")
        _ = SeratoPlayerInfo.read(databasePath: "/nonexistent/master.sqlite",
                                  remote: { .live(made?.snapshot, filePath: made?.path, stream: made?.stream) })
        expectEqual([SeratoPlayerInfo.currentFilePath(artist: "蛋堡", title: "遇见") == nil,
                     SeratoPlayerInfo.currentAppleMusicCatalogID(artist: "蛋堡", title: "遇见") == 1_178_538_974],
                    [true, true], "Serato 遥控流媒体: 不记文件路径,记下 Apple 目录曲目 id")
    }

    // ---- 接线契约 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func code(_ path: String) -> String {
            (try? String(contentsOfFile: root.appendingPathComponent(path).path, encoding: .utf8)) ?? ""
        }
        let remote = code("LyrimuseCore/Local/SeratoRemote.swift")
        expectEqual(sourceHas(remote, "params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)")
                        && sourceHas(remote, "DNSServiceRegister(&ref, 0, UInt32.max, Self.peerName, Self.serviceType"),
                    true, "Serato 遥控契约: 只听回环、只在本机发布")
        expectEqual(remote.split(separator: "\n").contains { $0.contains("logger") && $0.contains("authKey") }, false,
                    "Serato 遥控契约: 认证常量不进日志")
        expectEqual(sourceHas(remote, "/Control/"), false, "Serato 遥控契约: 不发控制")
        let buildScript = code("../build.sh")
        expectEqual([sourceHas(buildScript, "<key>NSLocalNetworkUsageDescription</key>"),
                     sourceHas(buildScript, "<key>NSBonjourServices</key> <array> <string>\(SeratoRemote.serviceType)</string> </array>"),
                     sourceHas(code("../Localization/generate-strings.py"), "\"NSLocalNetworkUsageDescription\":")],
                    [true, true, true],
                    "Serato 遥控契约: Info.plist 有本地网络授权框的用途说明(各语言走 InfoPlist.strings),NSBonjourServices 列着发布的服务类型")
        let client = code("LyrimuseCore/Local/MediaControlClient.swift")
        expectEqual(sourceHas(sourceBody("private static func rawSnapshot(", in: client),
                              "SeratoRemote.shared.noteAppRunning(seratoWanted && SeratoPlayerInfo.isRunning())"),
                    true, "Serato 遥控契约: 每拍报一次 Serato 在不在跑、设置认不认它")
        let preferring = sourceBody("private static func preferringSerato(", in: client)
        expectEqual(sourceHas(preferring, "kasetWins(over: found, kaset: reading, alreadyPreferred: alreadyPreferred)"),
                    true, "Serato 遥控契约: 它暂停着时仍顶着别家更早暂停的会话")
        expectEqual([sourceHas(preferring, "remoteEmpty = reading == nil && SeratoPlayerInfo.remoteReportedEmpty()"),
                     sourceHas(preferring, "showing: seratoPreferredOver != nil, letGo: seratoLetGo)"),
                     sourceHas(preferring, "if letGo {"),
                     sourceHas(preferring, "setSnapshotFailure(.targetNotPlayingMusic)")], [true, true, true, true],
                    "Serato 遥控契约: 遥控报台上没歌、屏上是它时交「播放器没在放音乐」,按短宽限清,不按焦点被占撑 300 秒")
        let judged = preferring.range(of: "SeratoRemote.letsGo(")?.lowerBound
        let updated = preferring.range(of: "seratoPreferredOver = other")?.lowerBound
        expectEqual(judged.flatMap { j in updated.map { j < $0 } }, true,
                    "Serato 遥控契约: 放手按上一拍屏上是不是它判,先判再记这一拍顶替的是谁")
        let source = code("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(source, "SeratoRemote.shared.setChangeHandler { change in")
                        && sourceHas(sourceBody("public func seratoRemoteChanged(", in: source),
                                     "handlePlayerInfoChanged(freezeExtrapolation: onScreen && change == .paused"),
                    true, "Serato 遥控契约: 推来的变化补查一次,它在屏上时暂停先冻住外推")
        expectEqual(SourceKnockout.Leg(rawValue: "serato-remote") == .seratoRemote, true, "Serato 遥控契约: 拔腿开关 serato-remote")
        expectEqual(sourceHas(sourceBody("public func reading(", in: remote),
                              "streamAsset: { SeratoStreaming.cachedAsset(portableID: $0) }"),
                    true, "Serato 流媒体契约: 遥控那份按推来的 streaming:// 查库里那一条")
        expectEqual(sourceHas(sourceBody("private func publishPlaybackState(", in: source),
                              "SeratoPlayerInfo.currentAppleMusicCatalogID(artist: snapshot.artist ?? \"\", title: snapshot.title ?? \"\")"),
                    true, "Serato 流媒体契约: Apple Music 流媒体曲目的目录 id 写进 catalog_track_id")
        let artwork = sourceBody("public static func seratoArtwork(", in: client)
        expectEqual(sourceHas(artwork, "SeratoStreaming.cachedAsset(portableID: stream)?.coverURL")
                        && sourceHas(artwork, "downloadCoverArtwork(url, operation: \"serato.artwork\")"),
                    true, "Serato 流媒体契约: 流媒体曲目的封面下载库里记的官方封面")
    }
}
