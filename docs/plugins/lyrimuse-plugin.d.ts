// Type declarations for Lyrimuse custom lyrics source scripts.
//
// Script interface version 0.1. The interface is experimental and may change between Lyrimuse
// versions; this file changes with it. The guide is README.md, next to this file.
//
// To use it, copy this file next to your script and annotate the export:
//
//     // @ts-check
//     module.exports = {
//       lyrics: {
//         /** @type {import("./lyrimuse-plugin").Search} */
//         async search(query, ctx) {
//           return [];
//         },
//         /** @type {import("./lyrimuse-plugin").GetLyrics} */
//         async getLyrics(item, ctx) {
//           return {};
//         },
//       },
//     };
//
// `// @ts-check` goes after the manifest comment, which has to stay the first thing in the file.
// These lines are comments, so they don't change what the script does. An editor that understands
// TypeScript then completes and checks `query`, `item`, `ctx` and the values you return. A helper
// function that takes `ctx` can say so with `/** @param {import("./lyrimuse-plugin").Context} ctx */`.
//
// To check a script from the command line:
//
//     tsc --noEmit --allowJs --checkJs --target es2020 my-script.js
//
// The declarations use `AbortSignal` and `URLSearchParams` from TypeScript's DOM library, which
// editors and `tsc` include by default. That library also declares browser globals the script
// runtime doesn't have (a global `fetch`, `setInterval`, the DOM). The guide lists the globals
// a script can use.

// ---------------------------------------------------------------------------------------------
// The manifest
// ---------------------------------------------------------------------------------------------

/** What a source can return. Shown as Lyrics Types when the script is added. */
export type Provides =
  | "word"
  | "line"
  | "plain"
  | "translation"
  | "romanization"
  | "instrumental"
  | "background"
  | "duet"
  | "songwriters";

/** The limits a manifest can adjust. Every field is optional. */
export interface ManifestLimits {
  /** How many items per search Lyrimuse fetches lyrics for. An integer from 1 to 5; 3 by default. */
  fetchTop?: number;
  /** Requests in one `search` or `getLyrics` call, refused ones included. An integer from 1 to 16; 8 by default. */
  maxRequestsPerCall?: number;
  /** Size of one response after decompression, in bytes. An integer from 1 to 16777216 (16 MB); 2097152 (2 MB) by default. */
  maxResponseBytes?: number;
  /** Sustained request rate, in requests per second. A number from 0.05 to 1; 1 by default. Up to 5 requests can go out in a burst. */
  ratePerSec?: number;
}

/**
 * A kind of track ID a script can ask for in the manifest's `externalIds`: `appleMusic` is the track ID in the Apple Music
 * catalog (digits), `spotify` the Spotify track ID (22 letters and digits), `youtube` the YouTube video ID (11 characters),
 * `netease` the NetEase Cloud Music song ID (digits), `qqMusic` the QQ Music `songmid`, `amazonMusic` the Amazon Music
 * ASIN (10 uppercase letters and digits), `sodaMusic` the Soda Music track ID (digits), `kugou` the Kugou Music song ID
 * (digits), `kuwo` the Kuwo Music song ID (digits), `kkbox` the KKBOX track ID. The guide's Track IDs section says when
 * each is known.
 */
export type ExternalIdKey =
  | "appleMusic" | "spotify" | "youtube" | "netease" | "qqMusic" | "amazonMusic" | "sodaMusic" | "kugou" | "kuwo" | "kkbox";

/**
 * A kind of track ID found by another lyrics source that a script can ask for in the manifest's `peerIds`: `netease` is
 * the NetEase Cloud Music song ID (digits), `qqMusic` the QQ Music `songmid`. The guide's section on IDs found by other
 * sources says when each is known.
 */
export type PeerIdKey = "netease" | "qqMusic";

/** A song the source is known to have. Lyrimuse uses it when it checks whether its sources are reachable. */
export interface ManifestProbe {
  /** The song's title. Not empty. */
  title: string;
  /** The song's artist. Not empty. */
  artist: string;
  /** The song's album. Optional. */
  album?: string;
  /** The song's length in seconds. Optional; not negative. */
  durationSecs?: number;
}

/** The manifest's `folder`: the source wants one folder of lyrics files, which the user chooses in Lyrimuse. `{}` is enough. */
export interface ManifestFolder {
  /** A line of help next to the folder in Lyrimuse. Optional; at most 200 characters. */
  description?: string;
  /** `true` when the source can't work without a folder: until the user chooses one, Lyrimuse doesn't call the script and shows that the source needs to be set up. Optional; `false` by default. */
  required?: boolean;
}

/**
 * A setting the user fills in for the source, declared in the manifest's `settings`. Lyrimuse lists the settings when
 * the script is added and shows a field for each in the source's detail panel.
 */
export interface ManifestSetting {
  /** The name the script reads the setting by: a letter followed by letters, digits, `-` or `_`, at most 32 characters. Unique within the manifest. */
  name: string;
  /**
   * `"text"`: a value the script can read with `ctx.settings.get`, such as a server address.
   * `"secret"`: a credential, such as an access token. Lyrimuse stores it in the Keychain and doesn't hand it to the script;
   * write `{{secret:<name>}}` in a request header value and Lyrimuse fills in the value as the request is sent.
   */
  type: "text" | "secret";
  /** The field's title in Lyrimuse. 1 to 60 characters. */
  label: string;
  /** A line of help under the title. Optional; at most 200 characters. */
  description?: string;
  /** Placeholder text in the empty field. Optional; at most 100 characters. */
  placeholder?: string;
  /** `true` when the source can't work without it: until the user fills it in, Lyrimuse doesn't call the script and shows that the source needs to be set up. Optional; `false` by default. */
  required?: boolean;
}

/**
 * The JSON object in the `@lyrimuse-plugin` comment at the top of a script file.
 * Fields Lyrimuse doesn't know produce a warning and are ignored.
 */
export interface Manifest {
  /** A lowercase reverse-domain name of your own, such as `com.example.my-lyrics-server`: letters, digits and hyphens, at least two parts, at most 100 characters. It identifies the source on this Mac. */
  id: string;
  /** The name shown in Lyrimuse. 1 to 80 characters. */
  name: string;
  /** The script's own version, as semver (`1.2.0`). */
  version: string;
  /** The script interface the file is written for. It must be the string `"0.1"`. */
  apiVersion: "0.1";
  /** The oldest Lyrimuse version the script works with, as semver. Optional; an older Lyrimuse refuses to add the script. */
  minLyrimuse?: string;
  /** Who wrote the script. Optional; at most 500 bytes. Shown only on this Mac. */
  author?: string;
  /** What the source is. Optional; at most 500 bytes. Shown only on this Mac. */
  description?: string;
  /** An http(s) URL for the source. Optional; at most 500 bytes. Shown only on this Mac. */
  homepage?: string;
  /** The hosts the script may reach: 1 to 32 entries such as `"lyrics.example.com"`, `"*.cdn.example.com"` or `"http://127.0.0.1:8765"`. The guide's Hosts section has the rules. */
  hosts: string[];
  /** What the source can return. Not empty. */
  provides: Provides[];
  /** When the source is asked. `"all"` (default): whenever Lyrimuse looks for lyrics, background work included. `"onDemand"`: only for the playing song, the songs queued after it, and searches the user starts. Optional. */
  rounds?: "all" | "onDemand";
  /** Who searches again when nothing passes the checks. `"host"` (default): Lyrimuse calls `search` again with another spelling. `"self"`: `search` is called once and the script decides. Optional. */
  requery?: "host" | "self";
  /** `true` when the script can find a recording directly from `query.isrc`. Lyrimuse then asks the source once more, with the ISRC, when earlier lookups found nothing usable and the song's ISRC became known along the way. Optional; `false` by default. */
  isrcLookup?: boolean;
  /** A whole number from 1 to 1000000. Raise it when the script starts returning more for a song it already served, such as background vocals or songwriters. For songs whose lyrics came from this source under a lower number, Lyrimuse calls `getLyrics` once more with the item it kept. Optional. */
  lyricsRevision?: number;
  /** Limits to adjust. Optional. */
  limits?: ManifestLimits;
  /** A song this source is known to have. Optional. */
  probe?: ManifestProbe;
  /** The track IDs the script wants to receive. Optional. The list is shown as Track IDs when the script is added; a key Lyrimuse doesn't know produces a warning and is ignored. */
  externalIds?: ExternalIdKey[];
  /** The track IDs found by other lyrics sources that the script wants to receive. Optional. The list is shown when the script is added; a key Lyrimuse doesn't know produces a warning and is ignored. */
  peerIds?: PeerIdKey[];
  /** Where Lyrimuse looks for a newer version of the script: an `https://` URL on one of `hosts`, or on the host the script was added from. Optional. */
  updateURL?: string;
  /** An Ed25519 public key: the 32 raw bytes in standard base64 (44 characters). Optional. A script that declares it must end with a signature line made with the matching private key, `// @lyrimuse-signature ed25519:<signature>`, and Lyrimuse then accepts an update only when it is signed with the same key. */
  publicKey?: string;
  /** Settings the user fills in for the source: at most 8. Optional. A `secret` setting is listed when the script is added, and an update that adds one asks for confirmation again. */
  settings?: ManifestSetting[];
  /** Declares that the source reads lyrics files from a folder the user chooses in Lyrimuse. Optional. Listed when the script is added, and an update that adds it asks for confirmation again. */
  folder?: ManifestFolder;
}

// ---------------------------------------------------------------------------------------------
// The query
// ---------------------------------------------------------------------------------------------

/** The spelling a search call is asked to use. See "Searching again" in the guide. */
export type SearchVariant = "primary" | "titleOnly" | "rawTitle" | "normalized";

/** Why Lyrimuse is asking. Treat a value you don't know as `"background"`. */
export type Round = "playing" | "queue" | "manual" | "background";

/** The words to search with on one call. */
export interface SearchWords {
  /** The title to search for. */
  title: string;
  /** The artist to search for. May be an empty string. */
  artist: string;
}

/** Which call this is within the lookup. */
export interface SearchAttempt {
  /** The number of this call within the lookup, starting at 1. The same number can arrive twice, after rate limiting. */
  index: number;
  /** How many calls the lookup can have. */
  count: number;
  /** The spelling in `Query.search`. */
  variant: SearchVariant;
}

/** One song to look up. Passed to `search`, and available as `ctx.query` in both functions. */
export interface Query {
  /** The song's title as the player reports it. */
  title: string;
  /** The song's artist as the player reports it. May be an empty string. */
  artist: string;
  /** The song's album as the player reports it. May be an empty string. */
  album: string;
  /** The song's length in seconds. `0` when unknown. */
  durationSecs: number;
  /** `title` without bracketed parts such as "(Remastered 2011)". */
  cleanTitle: string;
  /** The first credited artist. */
  primaryArtist: string;
  /** All credited artists, split. */
  artists: string[];
  /** The words to search with on this call. */
  search: SearchWords;
  /** Which call this is within the lookup. */
  attempt: SearchAttempt;
  /** Why Lyrimuse is asking. */
  round: Round;
  /** The app's interface language, as a BCP 47 tag. */
  uiLanguage: string;
  /** The language the user wants translations in. Optional. */
  translationTarget?: string;
  /** The language the song is sung in, when Lyrimuse already knows it: `"cmn"` (Mandarin), `"yue"` (Cantonese) or `"nan"` (Hokkien); more values may be added. Optional: sent only when Lyrimuse looks up again a song it already has lyrics for. A song's first lookup never has it. Don't rely on it. */
  language?: string;
  /** The recording's ISRC (12 letters and digits, no hyphens), when Lyrimuse knows it: the player reported it (only Spotify and Amazon Music do, so it can also tell the script which service the song is playing on), or another lookup of this song turned it up. Optional. An item that reports the same `isrc` is accepted as this recording even when its title or artist is written differently. */
  isrc?: string;
  /** The track IDs the player reported for this song, under the keys the manifest declares in `externalIds`. Optional: sent only when Lyrimuse looks up the playing song, or a song queued after it, under the tags the player reports, and only with the keys it knows at that moment. Never sent for background work, searches the user starts, or a lookup repeated under another artist name or title. */
  externalIds?: Partial<Record<ExternalIdKey, string>>;
  /** The track IDs other lyrics sources found for this song during this lookup, under the keys the manifest declares in `peerIds`. Optional: sent in the same lookups as `externalIds`, and only with the keys another source has reported within 3 seconds. Such an ID comes from a search by name and may belong to another recording of the same title. */
  peerIds?: Partial<Record<PeerIdKey, string>>;
}

// ---------------------------------------------------------------------------------------------
// Items and lyrics
// ---------------------------------------------------------------------------------------------

/** One word, or one stretch of backing vocals, in a timeline line. Times are whole milliseconds. */
export interface TimelineSegment {
  /** When it starts, in milliseconds. A whole number, not negative. */
  start: number;
  /** When it ends, in milliseconds. A whole number, not less than `start`. */
  end: number;
  /** The text, including any trailing space. */
  text: string;
}

/** One line of word-synced lyrics in the `timeline` format. It needs `words` or `text`. */
export interface TimelineLine {
  /** When the line starts, in milliseconds. A whole number, not negative. Lines are in ascending `start` order. */
  start: number;
  /** When the line ends, in milliseconds. A whole number, not less than `start`. */
  end: number;
  /** The whole line as text. Required when there is no `words`. */
  text?: string;
  /** Word timing. Optional. A word that sticks out of its line by more than 50 ms makes Lyrimuse drop the line's word timing. */
  words?: TimelineSegment[];
  /** Backing vocals, shaped like `words`. Optional. */
  background?: TimelineSegment[];
  /** A label for the singer in a duet. Optional; use the same label for the same singer. */
  agent?: string;
  /** This line's translation. Optional; its language goes in `TimelineWords.translationLang`. */
  translation?: string;
  /** This line's romanization. Optional. */
  romanization?: string;
}

/** Word-synced lyrics in Lyrimuse's own JSON format. The format to prefer. */
export interface TimelineWords {
  format: "timeline";
  /** The lines, in ascending `start` order. At most 5000. */
  lines: TimelineLine[];
  /** The language of the lines' `translation`, as a BCP 47 tag. Optional. */
  translationLang?: string;
}

/** Word-synced lyrics as a TTML document. */
export interface TtmlWords {
  format: "ttml";
  /** The TTML document. At most 2 MB. */
  text: string;
}

/** Word-synced lyrics as enhanced LRC, with `<mm:ss.xx>` marks in front of words. It only carries word start times. */
export interface EnhancedLrcWords {
  format: "lrc-a2";
  /** The enhanced LRC text. At most 2 MB. */
  text: string;
}

/** Word-synced lyrics, in one of three formats. */
export type WordSyncedLyrics = TimelineWords | TtmlWords | EnhancedLrcWords;

/** A translation of the lyrics. */
export interface Translation {
  /** The translation's language, as a BCP 47 tag. */
  lang: string;
  /** The translation as LRC text, with the same timestamps as the original lines. At most 2 MB. */
  lrc: string;
}

/** A romanization of the lyrics. */
export interface Romanization {
  /** The romanization as LRC text. At most 2 MB. */
  lrc: string;
}

/**
 * The lyrics for one item. Every field is optional, and a field of the wrong type is ignored on
 * its own. A result with nothing usable in it counts as "no lyrics for this item".
 */
export interface LyricsResult {
  /** Line-synced lyrics as LRC text: `[mm:ss.xx]` in front of each line. At least three timed lines; at most 2 MB. */
  lines?: string;
  /** Unsynced lyrics, one line per line. At most 2 MB. */
  plain?: string;
  /** Word-synced lyrics. */
  words?: WordSyncedLyrics;
  /** A translation. */
  translation?: Translation;
  /** A romanization. */
  romanization?: Romanization;
  /** `true` when the track has no vocals. */
  instrumental?: boolean;
  /** `true` when the server knows the track but has no lyrics for it. */
  noLyrics?: boolean;
  /** Writer credits. */
  songwriters?: string[];
  /**
   * The page for this track (or these lyrics) on your server, shown as a link next to the source's name
   * when these lyrics are in use. An `https` address of at most 2048 bytes whose host is in the manifest's `hosts`.
   */
  pageURL?: string;
  /**
   * The track's cover art. Used when Lyrimuse has no cover of its own for the track, or when the cover the
   * player provides is small and this one is a sharper copy of the same picture. An `https` address
   * of at most 2048 bytes whose host is in the manifest's `hosts`. Lyrimuse fetches the image only through this
   * source, including when the app shows it: the request goes through its allowlist and counts against its limits.
   * The address itself isn't sent to ListenBrainz or Discord; the web relay shows a copy the engine uploaded there.
   */
  coverURL?: string;
  /**
   * How your server writes this artist's name, for a track by a single artist. Plain text of at most 100
   * characters. Used only when Lyrimuse has found no standard name for the artist by other means.
   */
  canonicalArtist?: string;
}

/**
 * One track on your server, as `search` returns it. You can add fields of your own: they come
 * back unchanged in `getLyrics`. An item may be at most 64 KB, not counting `lyrics`.
 */
export interface Item {
  /** A non-empty string of your choosing. A number is not accepted: write `String(record.id)`. */
  id: string;
  /** The track's title. Not empty. */
  title: string;
  /** The track's artist. May be an empty string. */
  artist: string;
  /** The track's album. Optional. */
  album?: string;
  /** The track's length in seconds. Optional; greater than 0. */
  durationSecs?: number;
  /** The track's ISRC. Optional. */
  isrc?: string;
  /** The language the song is sung in. Optional. Only used to tell Mandarin (`cmn`, `zh-cmn`, `zh-Hans`) and Cantonese (`yue`, `zh-yue`) versions apart; other values count as not given. */
  language?: string;
  /** Whether the track has synced lyrics. Optional; set it only when the search response already says. Items with `false` are used only when no other item passes the checks. */
  hasSynced?: boolean;
  /** The lyrics, when the search response already carries them. Optional; Lyrimuse then doesn't call `getLyrics` for this item. */
  lyrics?: LyricsResult;
  /** Fields of your own. */
  [field: string]: unknown;
}

// ---------------------------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------------------------

/** The codes a script can report a failure with. See "Errors" in the guide for what Lyrimuse does with each. */
export type ErrorCode =
  | "NOT_FOUND"
  | "SKIPPED"
  | "RATE_LIMITED"
  | "UNAVAILABLE"
  | "AUTH_FAILED"
  | "NEEDS_SETUP"
  | "BAD_RESPONSE";

/** Extra information for `ctx.error`. */
export interface ErrorData {
  /** With `RATE_LIMITED`: how many seconds to wait before asking again. Optional. */
  retryAfter?: number;
}

/** The error `ctx.error` creates. Throw it from `search` or `getLyrics`. */
export interface PluginError extends Error {
  name: "PluginError";
  /** The code it was created with. */
  code: ErrorCode;
}

/** Why a request was not allowed (`code` -32803). */
export type DeniedReason =
  | "hostNotAllowed"
  | "addressNotAllowed"
  | "forbiddenHeader"
  | "redirectNotAllowed"
  /** A `{{secret:…}}` placeholder in the URL or the body. */
  | "secretPlacement"
  /** A request with a secret placeholder to a public host over plain http. */
  | "secretInsecure"
  /** The placeholder names no `secret` setting of the manifest, or is malformed. */
  | "secretUnknown"
  /** The user hasn't filled in the secret the placeholder names. */
  | "secretNotSet"
  /** `ctx.folder`: the manifest doesn't declare `folder`. */
  | "folderNotDeclared"
  /** `ctx.folder`: the manifest declares `folder` and the user hasn't chosen one. */
  | "folderNotSet"
  /** `ctx.folder`: the chosen folder can't be opened (moved, deleted, or macOS doesn't allow access). */
  | "folderUnavailable"
  /** `ctx.folder.read`: the name isn't a `.lrc`, `.ttml` or `.txt` file inside the folder. */
  | "nameNotAllowed";

/** Why a request got no response (`code` -32804). */
export type TransportReason = "timeout" | "network" | "tooManyRedirects";

/** Why a request was held back by this source's own cooldown, hourly budget or daily quota (`budget`), or rate limit (`code` -32805). */
export type ThrottledReason = "cooldown" | "budget" | "rate";

/** Which limit a request went over (`code` -32802). */
export type ExceededLimit = "requestsPerCall" | "responseBytes" | "storageQuota" | "inFlightHostRequests" | "lineBytes" | "fileBytes" | "folderRequestsPerCall";

/**
 * The error a `ctx.fetch`, `ctx.match` or `ctx.storage` promise is rejected with when Lyrimuse
 * refuses or fails the request. Catch it: an error that escapes `search` or `getLyrics` counts as
 * a script error.
 */
export interface HostError extends Error {
  /** `"AbortError"` when the call was cancelled, `"TimeoutError"` when the lookup ran out of time, `"HostError"` otherwise. */
  name: "HostError" | "AbortError" | "TimeoutError";
  /**
   * A numeric code: -32803 not allowed, -32804 no response, -32805 held back, -32802 over a limit,
   * -32602 invalid arguments (such as a URL that isn't an absolute http(s) URL), -32800 cancelled,
   * -32801 out of time, -32601 not offered by this Lyrimuse.
   */
  code: number;
  /** The reason, with codes -32803, -32804 and -32805. */
  reason?: DeniedReason | TransportReason | ThrottledReason;
  /** The limit that was exceeded, with code -32802. */
  limit?: ExceededLimit;
  /** With code -32805: how many milliseconds until the request can be made. */
  retryAfterMs?: number;
  /** Everything Lyrimuse attached to the error. `reason`, `limit` and `retryAfterMs` are copies of its fields. */
  data?: { [key: string]: unknown };
}

// ---------------------------------------------------------------------------------------------
// ctx
// ---------------------------------------------------------------------------------------------

/** Any value JSON can hold. */
export type JsonValue = string | number | boolean | null | JsonValue[] | { [key: string]: JsonValue };

/** The options of `ctx.fetch`. Every field is optional. */
export interface FetchInit {
  /** The HTTP method. `"GET"` by default. */
  method?: string;
  /** Request headers: names and values. `Host`, `Content-Length`, `Transfer-Encoding`, `Connection`, `Accept-Encoding` and `Proxy-*` can't be set. */
  headers?: { [name: string]: string };
  /** Appended to the URL as query parameters. `undefined` and `null` values are left out. */
  query?: { [name: string]: string | number | boolean | null | undefined };
  /** The request body: a string, bytes, or a `URLSearchParams`, which is sent as a form. */
  body?: string | ArrayBuffer | ArrayBufferView | URLSearchParams;
  /** How to hand over the response body. `"text"` by default. */
  responseType?: "text" | "json" | "bytes";
  /** The time limit for this request, in milliseconds. 6000 by default, 10000 at most. */
  timeoutMs?: number;
  /** `"follow"` (default) follows redirects inside `hosts`. `"manual"` hands you the 3xx response. */
  redirect?: "follow" | "manual";
  /** An `AbortSignal` of your own. `ctx.signal` by default. */
  signal?: AbortSignal;
}

/** The headers of a response. Names are case-insensitive. */
export interface ResponseHeaders {
  /** The value of a header, or `null`. Several values of the same name are joined with `", "`. */
  get(name: string): string | null;
  /** Whether the response has the header. */
  has(name: string): boolean;
  /** Every `Set-Cookie` value, one entry each. */
  getSetCookie(): string[];
  /** Every header as a `[name, value]` pair, names in lower case. */
  entries(): IterableIterator<[string, string]>;
  [Symbol.iterator](): IterableIterator<[string, string]>;
}

/** What `ctx.fetch` resolves to. It resolves for any HTTP status, including 404 and 500. */
export interface FetchResponse<Body> {
  /** The HTTP status code. */
  status: number;
  /** The response headers. */
  headers: ResponseHeaders;
  /** The final URL, after redirects. */
  url: string;
  /** Whether a redirect was followed. */
  redirected: boolean;
  /** The body: a string, the parsed JSON, or a `Uint8Array`, depending on `responseType`. Text is decoded and compressed responses are decompressed for you. */
  body: Body;
}

/** The check an item failed in `ctx.match`. `"invalid"` means the item itself is malformed. */
export type MatchReason = "title" | "artist" | "version" | "language" | "duration" | "invalid";

/** One answer of `ctx.match`. */
export interface MatchVerdict {
  /** The item the verdict is for. */
  item: Item;
  /** Whether the item would pass Lyrimuse's checks. */
  accepted: boolean;
  /** The check that failed. Absent when the item was accepted. */
  reason?: MatchReason;
}

/** The options of `ctx.storage.set`. */
export interface StorageSetOptions {
  /** How long the value is kept, in seconds. A positive whole number. Optional: without it the value doesn't expire. */
  ttlSecs?: number;
}

/** `ctx.storage`: a key-value store that survives restarts. 256 KB per source, counting keys and values. */
export interface KeyValueStorage {
  /** Resolves to the stored value, or to `undefined` when the key is missing or expired. */
  get(key: string): Promise<JsonValue | undefined>;
  /** Stores a value under a key of 1 to 256 bytes. Rejects with a `HostError` (`limit: "storageQuota"`) when the store would go over 256 KB. */
  set(key: string, value: JsonValue, options?: StorageSetOptions): Promise<void>;
  /** Removes a key. Resolves to whether it existed. */
  delete(key: string): Promise<boolean>;
  /** Resolves to all keys that haven't expired. */
  keys(): Promise<string[]>;
}

/** One file in the folder the user chose, as listed by `ctx.folder.list`. */
export interface FolderEntry {
  /** The path relative to the chosen folder, with `/` between segments, at most 3 segments. Pass it to `ctx.folder.read`. */
  name: string;
  /** Size in bytes. */
  size: number;
  /** Modification time, in Unix milliseconds. */
  modifiedMs: number;
}

/** What `ctx.folder.list` resolves to. */
export interface FolderListing {
  /** The `.lrc`, `.ttml` and `.txt` files in the folder and two levels of subfolders: at most 2000. */
  entries: FolderEntry[];
  /** `true` when the folder holds more than was listed. */
  truncated: boolean;
}

/**
 * `ctx.folder`: the lyrics files in the folder the user chose for this source. Lyrimuse reads them for the script; the
 * script never learns where the folder is. Both methods reject with a `HostError` (`reason: "folderNotSet"` or
 * `"folderUnavailable"`) when there is no usable folder, and with `reason: "folderNotDeclared"` when the manifest
 * doesn't declare `folder`. One call can make 32 folder requests.
 */
export interface Folder {
  /** Lists the files the script may read. */
  list(): Promise<FolderListing>;
  /** Resolves to the file's text, decoded to a string, or to `null` when there is no such file. Files over 2 MB are refused (`limit: "fileBytes"`). */
  read(name: string): Promise<string | null>;
}

/** `ctx.settings`: the settings the manifest declares, as the user filled them in. */
export interface Settings {
  /** Resolves to the value of a `text` setting, or to `undefined` when it isn't filled in. Always `undefined` for a `secret` setting: its value can only be used through a `{{secret:<name>}}` placeholder in a request header. */
  get(name: string): Promise<string | undefined>;
  /** Resolves to whether the setting is filled in. Works for `text` and `secret` settings. */
  has(name: string): Promise<boolean>;
}

/** `ctx.host`: what the script is running in. */
export interface HostInfo {
  /** The script interface version, `"0.1"`. */
  apiVersion: string;
  /** `true` while the interface is experimental. */
  experimental: boolean;
  /** The Lyrimuse version. */
  version: string;
  /** What this Lyrimuse offers: `"timeline"`, `"match"` and `"storage"` when `ctx.match` and `ctx.storage` are available, `"settings"` when the manifest declares settings, and `"folder"` when it declares a folder. */
  features: string[];
}

/** The options of `ctx.zlib.inflate`. */
export interface InflateOptions {
  /** How the bytes are compressed. Required. */
  format: "gzip" | "zlib" | "deflate-raw";
  /** The largest output to accept, in bytes. Optional; it can only lower the limit of 8 MB. */
  maxBytes?: number;
}

/** `ctx.zlib`. */
export interface Zlib {
  /** Decompresses bytes. Resolves to a `Uint8Array` of at most 8 MB. Rejects with a `RangeError` when the output is larger, and with an error named `DataError` when the data isn't valid. */
  inflate(bytes: ArrayBuffer | ArrayBufferView, options: InflateOptions): Promise<Uint8Array>;
}

/** One attribute of an XML element. */
export interface XmlAttribute {
  /** The attribute's name, prefix included. */
  name: string;
  /** The attribute's value. */
  value: string;
}

/** One element of a parsed XML document. Read-only. */
export interface XmlElement {
  /** The element's name, prefix included (`ttm:name`). */
  readonly tagName: string;
  /** The element's name without the prefix. */
  readonly localName: string;
  /** The element's attributes, in document order. */
  readonly attributes: ReadonlyArray<XmlAttribute>;
  /** The value of an attribute, or `null`. */
  getAttribute(name: string): string | null;
  /** The child elements, in document order. */
  readonly children: ReadonlyArray<XmlElement>;
  /** The text of the element and everything below it. */
  readonly textContent: string;
  /** Every element below this one with the given `tagName`, in document order. `"*"` matches all. */
  getElementsByTagName(name: string): XmlElement[];
}

/** A parsed XML document. Read-only. */
export interface XmlDocument {
  /** The root element. */
  readonly documentElement: XmlElement;
  /** Every element of the document with the given `tagName`, the root included. `"*"` matches all. */
  getElementsByTagName(name: string): XmlElement[];
}

/** `ctx.xml`. */
export interface Xml {
  /** Parses XML into a read-only tree. Throws a `SyntaxError` for malformed XML, and a `RangeError` for a document over 8 MB, 200 levels of nesting or 100,000 nodes. */
  parse(text: string): XmlDocument;
}

/** The second argument of `search` and `getLyrics`. It is valid for one call. */
export interface Context {
  /**
   * Sends an HTTP request: the only way to reach the network. `url` must be an absolute http(s)
   * URL on a host listed in the manifest's `hosts`. Resolves for any HTTP status. Rejects with a
   * `HostError` when no response arrived or the request wasn't sent. With `responseType: "json"`
   * the body is the parsed JSON, and a body that isn't JSON fails the call with `BAD_RESPONSE`.
   */
  fetch(url: string, init: FetchInit & { responseType: "json" }): Promise<FetchResponse<any>>;
  /** Sends an HTTP request and resolves with the body as a `Uint8Array`. */
  fetch(url: string, init: FetchInit & { responseType: "bytes" }): Promise<FetchResponse<Uint8Array>>;
  /** Sends an HTTP request and resolves with the body as a string. */
  fetch(url: string, init?: FetchInit & { responseType?: "text" }): Promise<FetchResponse<string>>;
  /** Sends an HTTP request. The type of the body follows `init.responseType`. */
  fetch(url: string, init: FetchInit): Promise<FetchResponse<any>>;
  /** Creates an error to `throw`. `data.retryAfter` is used with `"RATE_LIMITED"`. */
  error(code: ErrorCode, data?: ErrorData): PluginError;
  /** Tells which items would pass Lyrimuse's checks, in the order given. At most 50 items are judged. Advice only: the items you return are checked again. */
  match(items: Item[]): Promise<MatchVerdict[]>;
  /** A small persistent key-value store. */
  storage: KeyValueStorage;
  /** The settings the user filled in for this source. */
  settings: Settings;
  /** The lyrics files in the folder the user chose for this source. */
  folder: Folder;
  /** Writes a log line. `console.log`, `.info`, `.debug`, `.warn` and `.error` work too. At most 100 lines per call, 4096 bytes each. */
  log(...args: unknown[]): void;
  /** The query of this lookup. In `getLyrics`, the query of the `search` call the item came from. */
  query: Query;
  /** Fires when the call is cancelled. */
  signal: AbortSignal;
  /** When the whole lookup must be done, as a millisecond timestamp like `Date.now()`. */
  deadline: number;
  /** What the script is running in. */
  host: HostInfo;
  /** Decompression. */
  zlib: Zlib;
  /** An XML parser. */
  xml: Xml;
}

// ---------------------------------------------------------------------------------------------
// What a script exports
// ---------------------------------------------------------------------------------------------

/**
 * `lyrics.search`: finds candidates for one song. Returns (a promise for) an array of items, best
 * guess first; at most 50 are read. An empty array means "this server has no such song".
 */
export type Search = (query: Query, ctx: Context) => Item[] | Promise<Item[]>;

/**
 * `lyrics.getLyrics`: returns (a promise for) the lyrics of an item that passed the checks and
 * came without `lyrics`. `item` is the object `search` returned, with your own fields intact.
 */
export type GetLyrics = (item: Item, ctx: Context) => LyricsResult | Promise<LyricsResult>;

/** The `lyrics` namespace of a script. */
export interface LyricsNamespace {
  /** Required. */
  search: Search;
  /** Optional: leave it out when search results already carry the lyrics. */
  getLyrics?: GetLyrics;
}

/** What a script assigns to `module.exports`. */
export interface ScriptExports {
  lyrics: LyricsNamespace;
}
