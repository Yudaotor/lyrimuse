import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// JXA 读数脚本找播放器的开头:按 bundle id 找在跑的进程,没在跑时 `return <notRunning>`。两种接法:
///
/// - `attachReader`:每个属性、每条命令是一条直接发给那个进程号的 Apple Event,进程没了只报错,不会把它重新启动。每拍都跑的用这种。
/// - `attach`:`Application(进程号)`。正等回应时它退出只报错;在判完在跑到第一条事件之间、或者两条事件之间退出,JXA 会重连,
///   重连就是把它重新启动。只有用户点了才跑、或者换歌才跑一次的用这种。
///
/// 别写成 `Application("名字")` 先判 `running()` 再发:空隙更大。见 02 章决策 186、424。
public enum JXARunningApp {
    /// `name` 是脚本里接下来用的变量名,`notRunning` 是没在跑时 return 的 JS 表达式。
    public static func attach(_ name: String, player: PlaybackPlayer, notRunning: String) -> String {
        attach(name, bundleID: player.bundleIdentifier, notRunning: notRunning)
    }

    public static func attach(_ name: String, bundleID: String, notRunning: String) -> String {
        """
        \(find(name, bundleID: bundleID, notRunning: notRunning))
        const \(name) = Application(Number(\(name)Running.objectAtIndex(0).processIdentifier));
        """
    }

    /// 同 `attach`,`name` 换成按 `words` 建的只读对象:`X.playerState()`、`X.currentTrack.name()`、`X.currentTrack.exists()`。
    public static func attachReader(_ name: String, player: PlaybackPlayer, words: String, notRunning: String) -> String {
        """
        \(find(name, bundleID: player.bundleIdentifier, notRunning: notRunning))
        \(readerFunction)
        const \(name) = lyrimuseReader(Number(\(name)Running.objectAtIndex(0).processIdentifier), \(words));
        """
    }

    /// AppKit 在同一个 osascript 里只 import 一次:每次 import 约 90 毫秒,常驻那个每拍都要跑。
    private static func find(_ name: String, bundleID: String, notRunning: String) -> String {
        """
        if (!globalThis.lyrimuseAppKit) { ObjC.import('AppKit'); globalThis.lyrimuseAppKit = true; }
        const \(name)Running = $.NSRunningApplication.runningApplicationsWithBundleIdentifier("\(bundleID)");
        if (Number(\(name)Running.count) === 0) return \(notRunning);
        """
    }

    /// `lyrimuseReader(进程号, 属性表)`。属性表一项是 `名字: ['四字符码', {枚举码: 换成的字符串}]`(枚举那份可省)、
    /// `名字: { code: '四字符码', of: {下一层} }`,或不带参数的命令 `名字: { command: '八字符码' }`。`missing value` 读成 null,枚举和类没列在表里的读成四字符码本身。
    /// 0x83 = 等回应(3)+ 不重连(`kAEDontReconnect`)。出错抛 `Error`,`errorNumber` 是对方回的
    /// 错误码,没有回应(进程没了、超时)一律 -600。别用 `Ref()` 接 `sendEvent` 的 `NSError`:取出来时对象已经释放,osascript 直接崩。
    public static let readerFunction = """
    if (!globalThis.lyrimuseReader) globalThis.lyrimuseReader = (pid, words) => {
        const D = $.NSAppleEventDescriptor;
        const code = s => ((s.charCodeAt(0) << 24) | (s.charCodeAt(1) << 16) | (s.charCodeAt(2) << 8) | s.charCodeAt(3)) >>> 0;
        const text = n => String.fromCharCode(n >>> 24, (n >>> 16) & 255, (n >>> 8) & 255, n & 255);
        const target = D.descriptorWithProcessIdentifier(pid);
        const failure = n => { const e = new Error('Apple Event error ' + n); e.errorNumber = n; return e; };
        const send = (id, object) => {
            const event = D.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(code(id.slice(0, 4)), code(id.slice(4)), target, -1, 0);
            if (object) event.setParamDescriptorForKeyword(object, code('----'));
            const reply = event.sendEventWithOptionsTimeoutError(0x83, 10, null);
            if (reply.isNil()) throw failure(-600);
            const n = reply.paramDescriptorForKeyword(code('errn'));
            if (!n.isNil() && Number(n.int32Value) !== 0) throw failure(Number(n.int32Value));
            return reply.paramDescriptorForKeyword(code('----'));
        };
        const property = (name, container) => {
            const r = D.recordDescriptor;
            r.setDescriptorForKeyword(D.descriptorWithTypeCode(code('prop')), code('want'));
            r.setDescriptorForKeyword(D.descriptorWithEnumCode(code('prop')), code('form'));
            r.setDescriptorForKeyword(D.descriptorWithTypeCode(code(name)), code('seld'));
            r.setDescriptorForKeyword(container, code('from'));
            return r.coerceToDescriptorType(code('obj '));
        };
        const value = d => {
            if (d.isNil()) return null;
            const type = text(Number(d.descriptorType) >>> 0);
            if (type === 'msng' || type === 'null') return null;
            if (type === 'type') { const t = text(Number(d.typeCodeValue) >>> 0); return t === 'msng' ? null : t; }
            if (type === 'enum') return text(Number(d.enumCodeValue) >>> 0);
            if (type === 'true' || type === 'fals' || type === 'bool') return Boolean(d.booleanValue);
            if (type === 'long' || type === 'shor') return Number(d.int32Value);
            if (type === 'doub' || type === 'sing') return Number(d.doubleValue);
            const s = d.stringValue;
            if (s.isNil()) return null;
            return type === 'comp' || type === 'magn' ? Number(s.js) : s.js;
        };
        const build = (words, object) => {
            const out = { exists: () => value(send('coredoex', object)) === true };
            for (const key of Object.keys(words)) {
                const word = words[key];
                if (word.command) { out[key] = () => value(send(word.command, null)); continue; }
                if (word.of) { out[key] = build(word.of, property(word.code, object)); continue; }
                const name = property(word[0], object), names = word[1] || {};
                out[key] = () => { const v = value(send('coregetd', name)); return typeof v === 'string' && names[v] !== undefined ? names[v] : v; };
            }
            return out;
        };
        return build(words, D.nullDescriptor);
    };
    """

    /// 播放状态的枚举,Apple Music、Spotify、Swinsian 三家的码一样。
    static let playerStates = "{ kPSS: 'stopped', kPSP: 'playing', kPSp: 'paused', kPSF: 'fast forwarding', kPSR: 'rewinding' }"

    /// 各家脚本字典(`sdef <App>`)里快照用到的属性。
    static let appleMusicWords = """
    { playerState: ['pPlS', \(playerStates)], playerPosition: ['pPos'],
      currentTrack: { code: 'pTrk', of: { name: ['pnam'], artist: ['pArt'], album: ['pAlb'], duration: ['pDur'],
                                          mediaKind: ['pMdK', { kVdV: 'music video' }] } } }
    """
    static let spotifyWords = """
    { playerState: ['pPlS', \(playerStates)], playerPosition: ['pPos'],
      currentTrack: { code: 'pTrk', of: { name: ['pnam'], artist: ['pArt'], album: ['pAlb'], duration: ['pDur'], spotifyUrl: ['spur'] } } }
    """
    static let swinsianWords = """
    { playerState: ['pPIS', \(playerStates)], playerPosition: ['pPos'],
      currentTrack: { code: 'pTrk', of: { name: ['pnam'], path: ['SWTp'], class: ['pcls', { SLTK: 'libraryTrack', STrk: 'track' }] } } }
    """
    static let kasetWords = "{ getPlayerInfo: { command: 'Kastinfo' }, getPlayQueue: { command: 'Kastgque' } }"
    static let voxWords = """
    { playerState: ['pSta'], track: ['trNm'], artist: ['trAr'], album: ['trAl'], totalTime: ['pTtl'], trackurl: ['trUr'],
      uniqueID: ['trUd'], currentTime: ['pCrt'] }
    """
}
