# Lyrimuse Custom Lyrics Source Protocol

Protocol version `0.1`, experimental.

A custom lyrics source is a script that Lyrimuse runs in a separate, sandboxed process. This document specifies the protocol between Lyrimuse's engine and that process, the script runtime. It covers the wire format, the methods, the error codes, the timing rules, and the conformance cases that check an implementation against all of them.

It is written for people who want to build a compatible script runtime (another JavaScript engine, WASM, another language) or a compatible engine side. After reading it, and without reading Lyrimuse's source, you should be able to write an implementation that passes the conformance cases. If you are writing a script, you don't need this document: read [Writing a Custom Lyrics Source](README.md) and use the type declarations in [`lyrimuse-plugin.d.ts`](lyrimuse-plugin.d.ts).

- The protocol may change between Lyrimuse versions while it is experimental. Every incompatible change raises the protocol version.
- The machine-readable catalog of methods, error codes and limits is [`lyrimuse-engine/testdata/pluginprotocol/protocol.json`](../../lyrimuse-engine/testdata/pluginprotocol/protocol.json). The conformance cases sit next to it. The tables in this document between `<!-- protocol-…:begin -->` and `<!-- protocol-…:end -->` markers are checked against both by the engine's tests.
- A released Lyrimuse starts only the runtime that ships inside the app. The protocol and the cases are published so that another implementation can be built and verified against them.

The words **must** and **must not** state protocol requirements; an implementation that breaks one is not compatible. **Should** is a strong recommendation. **May** is permission.

## Contents

1. [Overview](#1-overview)
2. [Three version numbers](#2-three-version-numbers)
3. [Transport and framing](#3-transport-and-framing)
4. [Messages](#4-messages)
5. [Lifecycle](#5-lifecycle)
6. [Handshake: versions, capabilities, limits](#6-handshake-versions-capabilities-limits)
7. [Methods](#7-methods)
8. [Data shapes](#8-data-shapes)
9. [Error codes](#9-error-codes)
10. [Cancellation, deadlines and timeouts](#10-cancellation-deadlines-and-timeouts)
11. [Concurrency and backpressure](#11-concurrency-and-backpressure)
12. [Size and time limits](#12-size-and-time-limits)
13. [Task outcomes, engine correction, rate limiting and cooldown](#13-task-outcomes-engine-correction-rate-limiting-and-cooldown)
14. [Logging](#14-logging)
15. [Forward compatibility](#15-forward-compatibility)
16. [Security invariants](#16-security-invariants)
17. [What the runtime provides to scripts](#17-what-the-runtime-provides-to-scripts)
18. [How Lyrimuse's engine runs its plugin-host](#18-how-lyrimuses-engine-runs-its-plugin-host)
19. [Conformance cases: format](#19-conformance-cases-format)
20. [Running the conformance cases](#20-running-the-conformance-cases)
21. [Methods and cases](#21-methods-and-cases)
- [Appendix: case list](#appendix-case-list)

## 1. Overview

Lyrimuse's engine doesn't run script code in its own process. Each source gets one child process, called **plugin-host** in this document after its executable, `lyrimuse-plugin-host`. The engine talks to it over the child's stdin and stdout:

```
        engine (parent, trusted)                    plugin-host (child, runs untrusted script code)
  ┌───────────────────────────────┐  stdin: one     ┌──────────────────────────────────┐
  │ scheduling, checks, ranking,  │  message a line │ script runtime                   │
  │ cache                         │ ──────────────▶ │ the script: lyrics.search / …    │
  │ network exit, allowlist,      │ ◀────────────── │ no network, no files             │
  │ rate limits, storage          │  stdout: one    └──────────────────────────────────┘
  └───────────────────────────────┘  message a line
                                     stderr: diagnostics only
```

- The **engine** is the trusted end. It decides which source is asked, when, and for how long. It sends network requests and reads and writes storage on the script's behalf, and it validates everything the script hands back.
- The **plugin-host** is the untrusted end. Apart from computing, it has to ask the engine for everything. Whatever it says, the engine treats as written by the script's author.
- Both ends can send requests. The engine calls the script with `lyrics/*`. When the script needs the network, a verdict from the engine's checks, or storage, the plugin-host sends `host/*` to the engine.
- One connection serves one source. When the connection ends, that source's runtime state is gone.

Terms:

| Term | Meaning |
|---|---|
| Call | One `lyrics/search` or `lyrics/getLyrics` request from the engine. It has its own `call.id` |
| Task | One lookup of one song with one source: one or more `lyrics/search` calls (including searches with another spelling and a resend after rate limiting) and the `lyrics/getLyrics` calls they lead to. Calls of the same task carry the same `call.task`. The script guide calls this a lookup |
| Task outcome | What the engine finally records for the task (found, not found, rate limited, …). See [section 13](#13-task-outcomes-engine-correction-rate-limiting-and-cooldown) |
| Manifest | The JSON object in the comment at the top of the script file |
| Checks | The engine's comparison of a returned item with the song being looked up: title, artist, version, language, duration |

## 2. Three version numbers

| Number | Where it appears | What it governs | Who checks it | When it changes |
|---|---|---|---|---|
| **Protocol version**, `protocolVersion` | Parameters and result of `initialize` | Everything on the wire between the engine and the plugin-host: framing, methods, fields, error codes, timing | Both ends, during the handshake ([section 6](#6-handshake-versions-capabilities-limits)) | With every incompatible change to the wire format. While experimental, the minor number goes up each time |
| **Manifest `apiVersion`** | The manifest; `manifest.apiVersion` in `plugin/load`; `apiVersions` in the `initialize` result | What a script author sees: the shape of the exports, the members of `ctx`, the globals, and how `query`, items and lyrics results look inside the script | The engine when the script is added, and the plugin-host again when it is loaded. The plugin-host's answer is the one that counts | When the script interface changes |
| **Lyrimuse version** | `engineInfo.version` in `initialize`; `minLyrimuse` in the manifest | The release version. It is only displayed (`ctx.host.version` in the script) and compared with `minLyrimuse` | The engine, when the script is added | With every release |

Fixed rules:

1. **Protocol behaviour must not branch on the Lyrimuse version.** The two ends look only at `protocolVersion` and the capabilities reported in the handshake. `engineInfo.version` and `hostInfo.version` are for people to read.
2. **The protocol version and `apiVersion` don't determine each other.** A change to framing touches only the protocol version; a new global for scripts touches only `apiVersion`. `query`, items and lyrics results touch both: their shape on the wire belongs to the protocol version, their shape inside the script to `apiVersion`. While experimental the two shapes correspond one to one, and a change to any of the three raises both numbers.
3. **A plugin-host may implement several `apiVersion`s.** It lists them in `apiVersions` in the handshake result and picks one per manifest. A connection speaks exactly one protocol version.
4. **While experimental, only identical versions are accepted.** As long as the major protocol version is 0, the two `protocolVersion` strings must be identical, and the manifest's `apiVersion` must appear verbatim in `apiVersions`.
5. **After 1.0** (not tested today): within one major version, things are only added. The engine sends its version, the plugin-host answers with the lower of the two minor versions, and both speak that from then on. Different major versions are refused.
6. The engine and the plugin-host that ship with Lyrimuse are two executables from the same build and speak the same protocol version. The handshake check exists for other runtimes, and to catch a half-finished update.

## 3. Transport and framing

- The engine writes to the plugin-host's **stdin** and reads its **stdout**. **Only protocol messages may appear on stdout.** The plugin-host writes its own diagnostics to **stderr**; the engine doesn't parse them and at most copies a short excerpt into the local log.
- The encoding is UTF-8 without a byte order mark.
- **One message per line**: one JSON value followed by a line feed (`0x0A`). The JSON text must not contain a raw line feed, so it can't be pretty-printed over several lines.
- The receiving end must strip one trailing carriage return (`0x0D`), ignore empty lines and lines of only whitespace, and treat a line that isn't valid UTF-8 as a parse failure ([section 4.4](#44-malformed-messages)).
- **Line length limit**, in bytes before the line feed (a trailing carriage return counts): before the handshake completes, 65536 in both directions. Afterwards, neither end may send a line longer than the `limits.maxLineBytes` the other end declared in `initialize`. A declared value must be at least 65536 and at most 67108864. Both of Lyrimuse's ends declare 33554432.
  - A response that doesn't fit the other end's limit is replaced by `-32802` with `data.limit: "lineBytes"`. A request that doesn't fit isn't sent and fails locally.
  - A line over the limit is discarded unparsed and answered with a `-32600` whose `id` is `null` and whose `data.reason` is `"lineTooLong"`. When the over-long line came from the plugin-host, the engine may kill it after answering.
- **Writing**: one message is written in one piece. When one end writes concurrently, the bytes of two lines must not interleave.
- **Reading**: the read loop must not stop because the end is busy handling a request or busy writing. Each pipe has a buffer, and two ends that both block on writing while neither reads are deadlocked. A cancellation also has to reach the read loop promptly.

## 4. Messages

Messages have the shape of JSON-RPC 2.0. The protocol uses a subset and adds a few constraints.

### 4.1 Three kinds of message

```jsonc
// Request: expects a response
{"jsonrpc": "2.0", "id": 3, "method": "lyrics/search", "params": {…}}
// Notification: no id, never answered
{"jsonrpc": "2.0", "method": "$/cancelRequest", "params": {"id": 3}}
// Response: exactly one of result and error
{"jsonrpc": "2.0", "id": 3, "result": {…}}
{"jsonrpc": "2.0", "id": 3, "error": {"code": -32800, "message": "cancelled"}}
```

- `jsonrpc` must be the string `"2.0"`.
- `params` may be left out. When present it must be an object. **Positional parameters (an array) are not used.**
- A successful response must carry `result`. When there is nothing to return it is `null` or `{}`, as each method defines.
- `error` is `{code, message, data?}`. `code` is an integer ([section 9](#9-error-codes)). `message` is one sentence for people; neither end may parse it. `data` is an object.
- **Batches are not supported.** A line whose top level is an array is answered with one `-32600` whose `id` is `null` and whose `data.reason` is `"batchUnsupported"`. Nothing inside the array is processed.

### 4.2 Ids

- A request `id` is an **integer or a string**. It must not be `null`, a fractional number or an object.
- The `id` of a response must equal the request's exactly, type included: `7` and `"7"` are two different ids.
- **Each direction has its own id space.** The engine's request 3 and the plugin-host's request 3 are unrelated.
- An id must not be reused before its request has been answered. Afterwards it may be, although increasing integers without reuse are recommended.
- A new request whose id equals that of a request still in flight is answered with `-32600` and `data.reason: "duplicateId"`. The earlier request is not affected.

### 4.3 What is never answered

- Notifications, whether or not the method is known and the parameters are valid.
- Responses, including ones that match no request in flight and error responses whose `id` is `null`. **A response is never answered.** Otherwise the two ends could bounce errors back and forth forever.

### 4.4 Malformed messages

The rules are the same for both ends. "With its id" applies only when the line is recognizably a request (`method` is a string and `id` is valid). In every other case the response's `id` is `null`, so that the other end can't mistake it for the answer to one of its own requests.

| Line received | What to do |
|---|---|
| Not valid UTF-8, or not valid JSON | Answer `-32700` with `id: null` |
| Top level is an array (a batch) | Answer `-32600` with `id: null`, `reason: "batchUnsupported"` |
| Top level is another non-object value | Answer `-32600` with `id: null`, `reason: "notAnObject"` |
| An object with neither `method` nor `result` / `error` | Answer `-32600` with `id: null`, `reason: "notAMessage"` |
| Has `method`, but it isn't a string | Answer `-32600` with `id: null`, `reason: "badMethod"` |
| Has `method` and `id`, but `id` is `null`, fractional or an object | Answer `-32600` with `id: null`, `reason: "badId"` |
| `jsonrpc` isn't `"2.0"` | Answer `-32600`, `reason: "badVersion"`; with its id for a request, otherwise `id: null` |
| A request whose `id` collides with one in flight | Answer `-32600` with that id, `reason: "duplicateId"` |
| A request whose `params` isn't an object | Answer `-32602` with its id, `reason: "paramsNotObject"` |
| A request for an unknown method (including a capability the other end didn't report in the handshake) | Answer `-32601` with its id |
| A request with a required parameter missing or of the wrong type | Answer `-32602` with its id |
| A notification for an unknown method, or with invalid parameters | Drop it, no answer |
| A response that matches no request in flight | Drop it, no answer |
| A response with both `result` and `error` | No answer. The request it belongs to fails locally as an internal error (`-32603`) |
| A line over the length limit | Discard the whole line, answer `-32600` with `id: null`, `reason: "lineTooLong"` |

Order of evaluation: framing and JSON, then message shape, then whether the method is known (`-32601`), then whether the state allows it (`-32806`, [section 5](#5-lifecycle)), then parameters (`-32602`), then execution.

Besides answering as in the table, the engine counts a malformed message from the plugin-host as an error of that source, and may kill the plugin-host when they keep coming. A plugin-host that receives an error response with `id: null` only logs it.

## 5. Lifecycle

### 5.1 States of the plugin-host

```
                 initialize succeeds        plugin/load succeeds
 uninitialized ─────────────────────▶ ready ────────────────────▶ loaded
       │                                │                           │
       │                                └──────────┬────────────────┘
       │                                           │ after the shutdown response
       │                                           ▼
       │                                     shuttingDown
       │                                           │
       └──────── exit notification / end of stdin ─┴──▶ process exits
```

| State | Requests accepted | Any other request |
|---|---|---|
| `uninitialized` | `initialize` | `-32806`, `data.state: "uninitialized"` |
| `ready` | `plugin/load`, `shutdown` | `initialize`, `lyrics/*`: `-32806`, `data.state: "ready"` |
| `loaded` | `lyrics/search`, `lyrics/getLyrics`, `shutdown` | `initialize`, `plugin/load`: `-32806`, `data.state: "loaded"` |
| `shuttingDown` | none | Always `-32806`, `data.state: "shuttingDown"` |

- `data.state` in a `-32806` is the state the plugin-host was in when it refused the request.
- A failed handshake (version not accepted, invalid parameters) leaves the state at `uninitialized`. A failed load leaves it at `ready`; the engine may send `plugin/load` again or shut down.
- **One process loads one script.** Another version or another script means another process.
- In `uninitialized`, every notification is dropped except `exit`.
- There is no `initialized` notification after the handshake. The plugin-host never sends a request outside a call, so nothing needs to be released.

### 5.2 A normal session

```jsonc
// → is sent by the engine to the plugin-host, ← the other way
→ {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"0.1", …}}
← {"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"0.1", …}}
→ {"jsonrpc":"2.0","id":2,"method":"plugin/load","params":{"manifest":{…},"source":{…}}}
← {"jsonrpc":"2.0","id":2,"result":{"apiVersion":"0.1","exports":{"lyrics":["search","getLyrics"]}}}
   … any number of lyrics/search and lyrics/getLyrics calls, with host/* requests from the plugin-host in between …
→ {"jsonrpc":"2.0","id":9000,"method":"shutdown"}
← {"jsonrpc":"2.0","id":9000,"result":null}
→ {"jsonrpc":"2.0","method":"exit"}
   the plugin-host exits with code 0
```

### 5.3 Shutting down

- **`shutdown` (request)**: the engine asks the plugin-host to wind down. From then on the plugin-host accepts no new calls. It treats every call in flight as cancelled ([section 10](#10-cancellation-deadlines-and-timeouts)), answers each of them, and answers `shutdown` with `result: null` only **after all of them have been answered**. Meanwhile the engine answers every `host/*` request of this plugin-host that is still in flight with `-32800`. `shutdown` can't be cancelled.
- **`exit` (notification)**: the plugin-host exits at once. The exit code is 0 when it has answered a `shutdown` before, otherwise 1. `exit` is accepted in every state.
- **The engine is gone** (the plugin-host reads end of file on stdin): the plugin-host must exit on its own. Calls in flight need no answer. The exit code follows the rule above.
- **The plugin-host is gone** (the engine reads end of file on its stdout, or the process exits): the engine ends every call in flight of this source as a script failure (task outcome `PLUGIN_ERROR`), cancels the network requests made on their behalf, and stops writing to the connection. The next time the source is needed, the engine starts a new process.
- The engine's time limits for shutting down (recommended values, see [section 12](#12-size-and-time-limits)): it waits 1000 milliseconds for the `shutdown` response and then sends `exit` regardless; it waits another 1000 milliseconds for the process to exit, then closes its stdin and kills it.
- When to shut down an idle plugin-host is the engine's decision, and it does so with `shutdown` followed by `exit`. A plugin-host must not exit merely because it is idle.

## 6. Handshake: versions, capabilities, limits

`initialize` is the first message on a connection. The engine sends it.

**Parameters**

| Field | Type | Required | Description |
|---|---|---|---|
| `protocolVersion` | string | yes | The protocol version the engine speaks, currently `"0.1"` |
| `engineInfo` | `{name, version}` | yes | The engine's name and the Lyrimuse version, for people to read |
| `capabilities` | object | yes | The engine's capabilities, see below |
| `limits` | object | yes | The engine's limits, see below |
| `heartbeatIntervalMs` | integer | no | How often the plugin-host should send `$/heartbeat`. Absent or 0 means not at all |

**Result**

| Field | Type | Required | Description |
|---|---|---|---|
| `protocolVersion` | string | yes | The protocol version the plugin-host has chosen. While experimental it must equal the requested one exactly |
| `hostInfo` | `{name, version, runtime, sandbox}` | yes | Name and version of the implementation. `runtime` names the script runtime (`"goja"` in Lyrimuse's plugin-host). `sandbox` names the process sandbox (`"seatbelt"`), or is `"none"` when there is none |
| `apiVersions` | string array | yes | The manifest `apiVersion`s this plugin-host implements |
| `capabilities` | object | yes | The plugin-host's capabilities |
| `limits` | object | yes | The plugin-host's limits |

**No common version.** A plugin-host that doesn't accept the requested `protocolVersion` answers `-32602` with `data` set to `{reason: "unsupportedProtocolVersion", requested: "<the requested one>", supported: ["<one it accepts>", …]}` and stays in `uninitialized`. An engine that sees this error, or a `protocolVersion` in the result that it doesn't accept, doesn't load the script and sends `exit`.

**Capabilities.** An end may only call methods the other end reported a capability for; calling another one is answered with `-32601`. Unknown capability keys are ignored. Later methods are added behind new capability keys, without a new major protocol version. `host/settings.get` and the two `host/folder.*` methods were added this way, and the protocol version is still `0.1`: a plugin-host that doesn't know a key completes the handshake as before and never sends its methods, and an engine that didn't report a key answers them with `-32601`.

| Reported by | Key | Meaning |
|---|---|---|
| Engine | `host.fetch`, `host.match`, `host.storage`, `host.log` | It answers `host/fetch`, `host/match`, `host/storage.*` and `host/log` |
| Engine | `host.settings` | It answers `host/settings.get`. Reported only when the manifest declares settings ([section 7.11](#711-hostsettingsget)) |
| Engine | `host.folder` | It answers `host/folder.list` and `host/folder.read`. Reported only when the manifest declares a folder ([section 7.12](#712-hostfolderlist-and-hostfolderread)) |
| Engine | `lyrics.wordFormats` | The word-synced formats it accepts, currently `["timeline", "ttml", "lrc-a2"]` |
| plugin-host | `lyrics.search`, `lyrics.getLyrics` | It answers these two methods. Whether the script exports `getLyrics` is a separate matter, reported in the `plugin/load` result |
| plugin-host | `heartbeat` | It sends `$/heartbeat` at `heartbeatIntervalMs` |

**Limits.** A declared limit says "this is how much I can take", and the other end must respect it.

| Reported by | Key | Meaning | Lyrimuse's value |
|---|---|---|---|
| Both | `maxLineBytes` | The longest line this end accepts | 33554432 |
| Engine | `maxResultBytes` | The largest serialized `result` of a `lyrics/*` call, in bytes | 8388608 |
| Engine | `maxInFlightHostRequests` | How many `host/*` requests of this plugin-host may be in flight at once | 64 |
| plugin-host | `maxInFlightCalls` | How many `lyrics/*` calls may be in flight at once | 16 |

Example:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{
  "protocolVersion":"0.1",
  "engineInfo":{"name":"lyrimuse-engine","version":"1.15.0"},
  "capabilities":{"host":{"fetch":{},"match":{},"storage":{},"log":{}},"lyrics":{"wordFormats":["timeline","ttml","lrc-a2"]}},
  "limits":{"maxLineBytes":33554432,"maxResultBytes":8388608,"maxInFlightHostRequests":64},
  "heartbeatIntervalMs":1000}}
{"jsonrpc":"2.0","id":1,"result":{
  "protocolVersion":"0.1",
  "hostInfo":{"name":"lyrimuse-plugin-host","version":"1.15.0","runtime":"goja","sandbox":"seatbelt"},
  "apiVersions":["0.1"],
  "capabilities":{"lyrics":{"search":{},"getLyrics":{}},"heartbeat":{}},
  "limits":{"maxLineBytes":33554432,"maxInFlightCalls":16}}}
{"jsonrpc":"2.0","id":1,"error":{"code":-32602,"message":"unsupported protocol version",
  "data":{"reason":"unsupportedProtocolVersion","requested":"9.9","supported":["0.1"]}}}
```

Examples in this document are wrapped for reading. On the wire every message is one line.

## 7. Methods

<!-- protocol-methods:begin -->
| Method | Direction | Kind | Purpose |
|---|---|---|---|
| `initialize` | engine → plugin-host | request | Handshake: versions, capabilities, limits ([section 6](#6-handshake-versions-capabilities-limits)) |
| `plugin/load` | engine → plugin-host | request | Hands over the manifest and the script; the result says which functions it exports |
| `lyrics/search` | engine → plugin-host | request | Calls the script's `lyrics.search` |
| `lyrics/getLyrics` | engine → plugin-host | request | Calls the script's `lyrics.getLyrics` |
| `shutdown` | engine → plugin-host | request | Winds the plugin-host down ([section 5.3](#53-shutting-down)) |
| `exit` | engine → plugin-host | notification | Makes it exit ([section 5.3](#53-shutting-down)) |
| `$/cancelRequest` | both | notification | Cancels a request the sender has in flight ([section 10](#10-cancellation-deadlines-and-timeouts)) |
| `host/fetch` | plugin-host → engine | request | Sends one HTTP request for the script (`ctx.fetch`) |
| `host/match` | plugin-host → engine | request | Asks which items would pass the engine's checks (`ctx.match`) |
| `host/storage.get` | plugin-host → engine | request | Reads the source's persistent storage (`ctx.storage.get`) |
| `host/storage.set` | plugin-host → engine | request | Writes it (`ctx.storage.set`) |
| `host/storage.delete` | plugin-host → engine | request | Deletes a key (`ctx.storage.delete`) |
| `host/storage.keys` | plugin-host → engine | request | Lists all keys (`ctx.storage.keys`) |
| `host/settings.get` | plugin-host → engine | request | Reads one setting the user filled in (`ctx.settings.get`, `ctx.settings.has`) |
| `host/folder.list` | plugin-host → engine | request | Lists the lyrics files in the folder the user chose (`ctx.folder.list`) |
| `host/folder.read` | plugin-host → engine | request | Reads one lyrics file in that folder as text (`ctx.folder.read`) |
| `host/log` | plugin-host → engine | notification | The script writes a log line (`ctx.log`, `console.log`) |
| `$/heartbeat` | plugin-host → engine | notification | Reports the heap size and the script time each call has used |
<!-- protocol-methods:end -->

Names that start with `$/` belong to the protocol itself and have no counterpart in the script interface. Errors that any method can return (`-32602`, `-32603`, `-32806` and so on) aren't repeated in each subsection; only the specific ones are listed.

### 7.1 `plugin/load`

**Parameters**

| Field | Type | Required | Description |
|---|---|---|---|
| `manifest` | object | yes | The manifest as the engine parsed and validated it. The plugin-host reads `apiVersion`, reads other fields as it needs them, and ignores the ones it doesn't know |
| `source` | `{mediaType, text}` | yes | The script. `mediaType` is currently always `"text/javascript"`, and `text` is the whole script file including the manifest comment and, in a signed script, the signature line at its end (a comment; the plugin-host doesn't check signatures). Other runtimes may define their own `mediaType` later |

**Result**

| Field | Type | Description |
|---|---|---|
| `apiVersion` | string | The script interface the plugin-host uses for this script. It equals `manifest.apiVersion` |
| `exports` | object | Namespace → names of the exported functions. Currently only `lyrics`, with the value `["search"]` or `["search", "getLyrics"]` in any order. Namespaces the plugin-host doesn't know aren't listed |

**Errors**

| Situation | Response |
|---|---|
| The script has a syntax error | `-32000`, `data.code: "SYNTAX_ERROR"` |
| The top-level code throws | `-32000`, `data.code: "LOAD_FAILED"` |
| The exports don't fit: no `lyrics`, or `lyrics.search` isn't a function | `-32000`, `data.code: "BAD_EXPORTS"` |
| `manifest.apiVersion` isn't in `apiVersions` | `-32000`, `data.code: "UNSUPPORTED_API_VERSION"` |
| `source.mediaType` isn't one this plugin-host runs | `-32602` |
| The top-level code runs too long or uses too much memory | `-32802`, `data.limit` is `"jsTime"` or `"memory"` |

While loading, the script has no `ctx`, so the plugin-host must not send any `host/*` request during a load. `plugin/load` can be cancelled; the state then stays at `ready`.

```json
{"jsonrpc":"2.0","id":2,"method":"plugin/load","params":{
  "manifest":{"id":"com.example.my-lyrics-server","name":"My Lyrics Server","version":"1.2.0","apiVersion":"0.1","hosts":["lyrics.example.com"],"provides":["line","plain"]},
  "source":{"mediaType":"text/javascript","text":"/* @lyrimuse-plugin\n{ … }\n*/\nmodule.exports = { lyrics: { async search(q, ctx) { … } } };\n"}}}
{"jsonrpc":"2.0","id":2,"result":{"apiVersion":"0.1","exports":{"lyrics":["search"]}}}
{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"SyntaxError: Unexpected token ']'","data":{"code":"SYNTAX_ERROR"}}}
```

### 7.2 `lyrics/search`

**Parameters**

| Field | Type | Required | Description |
|---|---|---|---|
| `call` | `{id, task, timeoutMs}` | yes | `id`: the number of this call, a string that is unique within the connection; the plugin-host hands it back in its `host/*` requests. `task`: the task the call belongs to. `timeoutMs`: how many milliseconds remain until the task's deadline, counted from the moment this request is sent (a positive integer) |
| `query` | object | yes | The query for this call, [section 8.1](#81-query) |

**Result**: `{items: Item[]}`. The shape of an item is in [section 8.2](#82-item). When there are none, the array is empty.

**Errors**: an error the script throws is `-32000` with `data.code` ([section 9.2](#92-script-error-codes-datacode-of--32000)). A cancelled call is `-32800`. A deadline that has passed is `-32801`. An exceeded resource is `-32802` (`jsTime`, `memory`, `resultBytes`, `inFlightCalls`).

At this layer the plugin-host is responsible for two things only. When the script returns something that isn't an array, it answers `-32000` with `data.code: "BAD_RESULT"`. When the serialized result is larger than the engine's `maxResultBytes`, it answers `-32802` with `data.limit: "resultBytes"`. Whether each field of an item is valid is checked by the engine ([section 8](#8-data-shapes)); the plugin-host doesn't have to.

```json
{"jsonrpc":"2.0","id":3,"method":"lyrics/search","params":{
  "call":{"id":"c1","task":"t1","timeoutMs":20000},
  "query":{"title":"Paper Lanterns","artist":"Lyrimuse Test Band","album":"Fixtures","durationSecs":214,
    "cleanTitle":"Paper Lanterns","primaryArtist":"Lyrimuse Test Band","artists":["Lyrimuse Test Band"],
    "search":{"title":"Paper Lanterns","artist":"Lyrimuse Test Band"},
    "attempt":{"index":1,"count":2,"variant":"primary"},"uiLanguage":"en","round":"playing"}}}
{"jsonrpc":"2.0","id":3,"result":{"items":[
  {"id":"101","title":"Paper Lanterns","artist":"Lyrimuse Test Band","album":"Fixtures","durationSecs":214,"hasSynced":true,
   "lyrics":{"lines":"[00:12.00]Paper lanterns in the rain\n[00:17.50]Drifting slowly down the lane\n[00:23.25]Every light a small refrain\n"}}]}}
{"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"RATE_LIMITED","data":{"code":"RATE_LIMITED","retryAfter":30}}}
```

### 7.3 `lyrics/getLyrics`

**Parameters**

| Field | Type | Required | Description |
|---|---|---|---|
| `call` | `{id, task, timeoutMs}` | yes | As in `lyrics/search` |
| `query` | object | yes | The `query` of the `lyrics/search` call that returned this item, unchanged. In a task that fetches a kept item again, the engine rebuilds it (see below) |
| `item` | object | yes | One item of that search result. The engine hands it back **as it was**, including fields the protocol doesn't know, with only `lyrics` removed. In a task that fetches a kept item again, it is an item of an earlier search result (see below) |

**Result**: `{lyrics: LyricsResult}` ([section 8.3](#83-lyricsresult)). An empty object `{}` means there are no lyrics for this item.

**Errors**: as in `lyrics/search`. In addition, when the script doesn't export `getLyrics` (it isn't in `exports.lyrics` of the `plugin/load` result), the answer is `-32601` with `data.reason: "notExported"`; the engine shouldn't call it in the first place. When the script returns something that isn't an object, the answer is `-32000` with `data.code: "BAD_RESULT"`.

The engine sends the `getLyrics` calls of one task at the same time, up to the manifest's `limits.fetchTop` (3 by default, 5 at most). They may be answered in any order.

**Fetching a kept item again.** The engine may start a task that consists of one `lyrics/getLyrics` with no `lyrics/search` before it. `item` is an item this source returned earlier, for which the engine called `getLyrics` and which it kept (without `lyrics`, with the fields the protocol doesn't know); it may come from an earlier process or an earlier version of the script. `query` is rebuilt from the song: `round` is `"background"`, `attempt` is `{index: 1, count: 1, variant: "primary"}`, `search` equals `cleanTitle` and `primaryArtist`, and `externalIds` and `peerIds` are absent. A plugin-host doesn't need to tell the two apart; it calls the script's `getLyrics` as usual. Lyrimuse's engine does this only for a source whose manifest has `lyricsRevision`, and doesn't keep an item larger than 4096 bytes. For the outcome see [section 13.1](#131-task-outcomes).

```json
{"jsonrpc":"2.0","id":4,"method":"lyrics/getLyrics","params":{
  "call":{"id":"c2","task":"t1","timeoutMs":18200},
  "query":{ … as above … },
  "item":{"id":"101","title":"Paper Lanterns","artist":"Lyrimuse Test Band","album":"Fixtures","durationSecs":214,"accessKey":"k-7"}}}
{"jsonrpc":"2.0","id":4,"result":{"lyrics":{
  "words":{"format":"lrc-a2","text":"[00:12.00]<00:12.00>Paper <00:12.90>lanterns <00:14.10>in <00:14.50>the <00:14.90>rain\n…"},
  "translation":{"lang":"zh-Hans","lrc":"[00:12.00]雨中的纸灯笼\n…"},
  "songwriters":["A. Writer"]}}}
{"jsonrpc":"2.0","id":4,"error":{"code":-32000,"message":"NOT_FOUND","data":{"code":"NOT_FOUND"}}}
```

### 7.4 `shutdown`, `exit`

No parameters. The semantics are in [section 5.3](#53-shutting-down). The successful result of `shutdown` is `null`.

### 7.5 `$/cancelRequest`

Parameters `{id, reason?}`. `id` is the id of a request that **the sender of this notification** sent. `reason` is for the log; the values in use are `"deadline"` (the task's deadline has come), `"superseded"`, `"shutdown"` and `"aborted"` (the script aborted the request itself). An unknown value is handled like any other. The semantics are in [section 10](#10-cancellation-deadlines-and-timeouts).

```json
{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":3,"reason":"deadline"}}
```

### 7.6 `host/fetch`

Sends one HTTP request for the script. The allowlist, redirects, the local-network rules, rate limiting, decompression and text decoding are all done in the engine. This section only defines the shape on the wire.

**Parameters**

| Field | Type | Required | Description |
|---|---|---|---|
| `call` | string | yes | The call this request is made for (that call's `call.id`). It must be a call that hasn't been answered yet |
| `request.url` | string | yes | An absolute `http` or `https` URL. Query parameters are already part of it (the plugin-host appends the script's `init.query`) |
| `request.method` | string | no | `"GET"` by default |
| `request.headers` | object | no | Request headers, name → value. Names are case-insensitive |
| `request.body` | `{encoding, data}` | no | `encoding` is `"utf8"` (`data` is text) or `"base64"` (`data` is the bytes in base64) |
| `request.responseType` | string | no | `"text"` (default) or `"bytes"` |
| `request.timeoutMs` | integer | no | The time limit for this one request. 6000 by default; a value above 10000 counts as 10000 |
| `request.redirect` | string | no | `"follow"` (default) or `"manual"` |

**Result**

| Field | Type | Description |
|---|---|---|
| `status` | integer | The HTTP status code. 4xx and 5xx are successful responses too; the script decides what they mean |
| `headers` | array of `[name, value]` | Response headers. Names are lower case. Several values of the same name are separate entries (`set-cookie`) |
| `url` | string | The final URL, after redirects |
| `redirected` | boolean | Whether a redirect was followed |
| `body` | `{encoding, data}` | For `responseType` `text`: the text, decoded by the engine according to its character set, with `encoding: "utf8"`. For `bytes`: `encoding: "base64"` |

`responseType: "json"` in the script is `text` on the wire; the plugin-host parses the text it gets. The engine handles compression transparently, so `body` is always the decompressed content.

**Secret placeholders.** The value of a manifest setting whose `type` is `secret` stays in the engine; the plugin-host never receives it. To send one, the script writes `{{secret:<name>}}` in a value of `request.headers`, and the engine puts the value in at the moment that hop is sent:

- A placeholder is only allowed in request header values; one value can hold several. A request whose `url` (the query included, percent-encoded or not) or `body` contains `{{secret:` isn't sent.
- Values are only filled in for requests to a host in the manifest's `hosts` that use https or go to a host on this machine or the local network. A request to a public host over plain http isn't sent.
- The name must be a `secret` setting the manifest declares, and the user must have filled it in. A malformed placeholder counts as an unknown name.
- When a redirect is followed and the next hop is not the same origin as this one (scheme, host or port differs), request headers that carry a placeholder are dropped and don't come back on later hops. Hops that stay in the same origin keep them, and each hop is checked against the three rules above before it is sent.
- A secret value that appears verbatim in the response (a response header value, `body` or `url`) is turned back into its placeholder before the response is handed to the plugin-host; values shorter than 4 bytes are left alone. This is an extra layer, not a guarantee: the engine can't recognize a value the other side echoes in an encoded form.
- A secret value never appears in any message sent to the plugin-host, or in the engine's log.

**Errors**

| Situation | Response |
|---|---|
| Scheme, host and port aren't in the manifest's `hosts` | `-32803`, `data.reason: "hostNotAllowed"`. The request wasn't sent |
| The connection ended up at an address range that isn't allowed (a host declared as public resolves to this machine or the local network, or the other way round) | `-32803`, `data.reason: "addressNotAllowed"` |
| A forbidden request header was set (`Host`, `Content-Length`, `Transfer-Encoding`, `Connection`, `Accept-Encoding`, `Proxy-*`) | `-32803`, `data.reason: "forbiddenHeader"`; `data.header` is the header name in lower case |
| A hop of a followed redirect left the allowlist | `-32803`, `data.reason: "redirectNotAllowed"` |
| The `url` or `body` contains a secret placeholder | `-32803`, `data.reason: "secretPlacement"`. The request wasn't sent |
| The name in a placeholder isn't a `secret` setting the manifest declares, or the placeholder is malformed | `-32803`, `data.reason: "secretUnknown"`. The request wasn't sent |
| A request with a secret placeholder would go to a public host over plain http | `-32803`, `data.reason: "secretInsecure"`. The request wasn't sent |
| The user hasn't filled in the secret a placeholder names, or the engine can't read it | `-32803`, `data.reason: "secretNotSet"`. The request wasn't sent |
| More than 5 redirects | `-32804`, `data.reason: "tooManyRedirects"` |
| This request timed out | `-32804`, `data.reason: "timeout"` |
| No connection, a broken connection, a TLS failure | `-32804`, `data.reason: "network"` |
| The response body (after decompression) is larger than the manifest's `limits.maxResponseBytes` | `-32802`, `data.limit: "responseBytes"` |
| The response doesn't fit the `maxLineBytes` the plugin-host declared | `-32802`, `data.limit: "lineBytes"` |
| The call has made more requests than the manifest's `limits.maxRequestsPerCall` | `-32802`, `data.limit: "requestsPerCall"`. The request wasn't sent |
| The source is cooling down, is out of budget, or can't get a rate-limit token in time ([section 13.3](#133-who-rate-limiting-and-cooldown-count-against)) | `-32805`; `data.reason` is `"cooldown"`, `"budget"` or `"rate"`, and `data.retryAfterMs` says how long to wait |
| `url` isn't an absolute http(s) URL | `-32602` |
| `call` isn't a call in flight | `-32602`, `data.reason: "unknownCall"` |
| That call has been cancelled (and not answered yet) | `-32800` |
| The deadline of that call's task has passed | `-32801` |

```json
{"jsonrpc":"2.0","id":1,"method":"host/fetch","params":{"call":"c1","request":{
  "url":"https://lyrics.example.com/api/search?track_name=Paper%20Lanterns","headers":{"Accept":"application/json"}}}}
{"jsonrpc":"2.0","id":1,"result":{"status":200,"headers":[["content-type","application/json"],["set-cookie","a=1"],["set-cookie","b=2"]],
  "url":"https://lyrics.example.com/api/search?track_name=Paper%20Lanterns","redirected":false,
  "body":{"encoding":"utf8","data":"[{\"id\":101,\"trackName\":\"Paper Lanterns\"}]"}}}
{"jsonrpc":"2.0","id":1,"error":{"code":-32803,"message":"host not in manifest.hosts","data":{"reason":"hostNotAllowed"}}}
{"jsonrpc":"2.0","id":2,"error":{"code":-32805,"message":"source is cooling down","data":{"reason":"cooldown","retryAfterMs":30000}}}
```

### 7.7 `host/match`

Asks the engine which items would pass its checks (title, artist, version, language, duration; an item whose `isrc` equals `query.isrc` skips the first three). The items are compared with the `query` of the call named in `call`. The result is advice: the engine checks whatever `lyrics/search` finally returns again.

- Parameters: `{call, items}`. `items` is an array of items (shaped as in [section 8.2](#82-item); at least `title` and `artist` are needed). At most 50 items are judged per request; the rest are left out.
- Result: `{verdicts}`, by position, for the first 50 entries of `items`. Each verdict is `{accepted, reason?}`. For an item that didn't pass, `reason` names the check that stopped it: `"title"`, `"artist"`, `"version"`, `"language"` or `"duration"`. An item that is itself invalid (not an object, `title` or `artist` not a string, an empty `title`) gets `"invalid"`. More values may be added later.
- It isn't a network request and doesn't count toward `maxRequestsPerCall`.

```json
{"jsonrpc":"2.0","id":2,"method":"host/match","params":{"call":"c1","items":[
  {"id":"201","title":"Another Song","artist":"Someone Else","durationSecs":180},
  {"id":"202","title":"Paper Lanterns","artist":"Lyrimuse Test Band","durationSecs":214}]}}
{"jsonrpc":"2.0","id":2,"result":{"verdicts":[{"accepted":false,"reason":"title"},{"accepted":true}]}}
```

### 7.8 `host/storage.get`, `.set`, `.delete`, `.keys`

The source's persistent key-value store. Storage is bound to the connection: the parameters carry no source id, and a plugin-host can't read or write the storage of another source.

| Method | Parameters | Result |
|---|---|---|
| `host/storage.get` | `{call, key}` | `{found: true, value}`, or `{found: false}` when the key is missing or expired |
| `host/storage.set` | `{call, key, value, ttlSecs?}` | `{}` |
| `host/storage.delete` | `{call, key}` | `{deleted}`: whether the key existed |
| `host/storage.keys` | `{call}` | `{keys}`: every key that hasn't expired, sorted by byte order |

- `key` is a string of 1 to 256 bytes in UTF-8. `value` is any JSON value. `ttlSecs` is a positive integer.
- When a `set` would bring the total (all keys plus the serialized values) above 262144 bytes, the answer is `-32802` with `data.limit: "storageQuota"`, and the stored content is unchanged.

```json
{"jsonrpc":"2.0","id":5,"method":"host/storage.set","params":{"call":"c1","key":"token","value":{"v":1},"ttlSecs":60}}
{"jsonrpc":"2.0","id":5,"result":{}}
{"jsonrpc":"2.0","id":6,"method":"host/storage.get","params":{"call":"c1","key":"token"}}
{"jsonrpc":"2.0","id":6,"result":{"found":true,"value":{"v":1}}}
```

### 7.9 `host/log`

Parameters `{call?, level, message}`. `level` is `"debug"`, `"info"`, `"warn"` or `"error"`; an unknown value counts as `"info"`. `message` is a string; the engine cuts it off after 4096 bytes. The conventions are in [section 14](#14-logging).

```json
{"jsonrpc":"2.0","method":"host/log","params":{"call":"c1","level":"info","message":"cache miss, asking upstream"}}
```

### 7.10 `$/heartbeat`

Parameters `{heapBytes, calls}`. `heapBytes` is the heap size of the runtime. `calls` is an array of the calls in flight, each `{id, jsTimeMs}`: `id` is the `call.id`, and `jsTimeMs` is the script execution time this call has used so far, not counting time spent waiting for the network.

- When the engine gave a positive `heartbeatIntervalMs` in `initialize`, the plugin-host sends a heartbeat at least that often while calls are in flight. It may stay silent when there are none.
- The heartbeat feeds the engine's watchdog and health checks. What the engine does with it is not part of the protocol. What Lyrimuse's engine does is described in [section 18](#18-how-lyrimuses-engine-runs-its-plugin-host).

```json
{"jsonrpc":"2.0","method":"$/heartbeat","params":{"heapBytes":18350080,"calls":[{"id":"c1","jsTimeMs":12}]}}
```

### 7.11 `host/settings.get`

Reads one setting the user filled in. Settings are declared in the manifest's `settings`, and the user fills them in inside Lyrimuse. They are bound to the connection: the parameters carry no source id, and a plugin-host can't read another source's settings. **The engine reports `host.settings` in the handshake only when the manifest declares settings.** When it didn't, the plugin-host must not send this request; if it does, the answer is `-32601`.

- Parameters: `{call, name}`. `name` is the setting's name: a letter followed by letters, digits, `-` or `_`, at most 32 characters. Anything else is answered with `-32602`.
- Result:
  - A `text` setting the user filled in: `{found: true, value}`. `value` is a string with surrounding whitespace removed, at most 1024 bytes.
  - A `secret` setting the user filled in: `{found: true, secret: true}`, **without a `value`**. The value can only be used through a placeholder in a `host/fetch` request header ([section 7.6](#76-hostfetch)).
  - Not filled in, or the manifest declares no setting of that name: `{found: false}`.
- It isn't a network request and doesn't count toward `maxRequestsPerCall`.
- In a script this is `ctx.settings.get(name)`, which returns the value of `text` settings only, and `ctx.settings.has(name)`, which answers for both types. When the engine didn't report `host.settings`, Lyrimuse's plugin-host sends nothing and the script sees the setting as not filled in.

```json
{"jsonrpc":"2.0","id":7,"method":"host/settings.get","params":{"call":"c1","name":"server"}}
{"jsonrpc":"2.0","id":7,"result":{"found":true,"value":"http://127.0.0.1:8080"}}
{"jsonrpc":"2.0","id":8,"method":"host/settings.get","params":{"call":"c1","name":"token"}}
{"jsonrpc":"2.0","id":8,"result":{"found":true,"secret":true}}
```

### 7.12 `host/folder.list` and `host/folder.read`

List and read the lyrics files in one folder on the user's Mac. The manifest declares that the source wants a folder (`folder`), and the user chooses it inside Lyrimuse. The files are read by the engine: the plugin-host process still has no file access, and no message carries the folder's location. The folder is bound to the connection, so a plugin-host can't reach another source's folder. **The engine reports `host.folder` in the handshake only when the manifest declares a folder.** When it didn't, the plugin-host must not send these requests; if it does, the answer is `-32601`.

What the engine hands out, whatever the plugin-host asks for:

- Only regular files whose extension is `.lrc`, `.ttml` or `.txt`, in any letter case.
- A file is named by its path relative to the chosen folder, with `/` between segments and at most 3 segments: the folder itself and two levels of subfolders. A name is at most 512 bytes.
- Files and folders whose name starts with `.` are left out.
- Symbolic links inside the folder aren't followed: a file that is a link isn't listed or read, and a subfolder that is a link isn't entered. Nothing outside the folder can be reached, by `..`, by an absolute path or through a link.
- The engine refuses a chosen folder that is the root of the file system, the user's home folder or a folder above it, or Lyrimuse's own data folder (or one above or inside it).

`host/folder.list`

- Parameters: `{call}`.
- Result: `{entries, truncated}`. Each entry is `{name, size, modifiedMs}`: the relative name, the size in bytes and the modification time in Unix milliseconds. Within one folder the files come first, sorted by name, then its subfolders, sorted by name. At most 2000 entries are returned, and the engine looks at no more than 20000 directory entries in total; when either limit cut the listing short, `truncated` is `true`.

`host/folder.read`

- Parameters: `{call, name}`. `name` must be a string, otherwise `-32602`.
- Result: `{found: true, text}`, or `{found: false}` when there is no such file, it isn't a regular file, or a symbolic link is on its path.
- `text` is the file as Unicode text: UTF-8 is used as is, UTF-16 with a byte order mark is decoded, and lines in the older Chinese, Japanese and Korean encodings are converted. A leading byte order mark and control characters other than tab and line breaks are removed.
- A file larger than 2097152 bytes is answered with `-32802`, `data.limit: "fileBytes"`.

Both requests:

| Situation | Answer |
|---|---|
| The user hasn't chosen a folder | `-32803`, `data.reason: "folderNotSet"` |
| The chosen folder can't be opened: it is gone, was moved, macOS didn't grant access to it, or it is one of the refused locations above | `-32803`, `data.reason: "folderUnavailable"` |
| `name` isn't a name the rules above allow | `-32803`, `data.reason: "nameNotAllowed"`. Nothing is read |
| More than 32 `host/folder.*` requests in one call, refused ones included | `-32802`, `data.limit: "folderRequestsPerCall"` |

Error messages never contain the folder's path. These aren't network requests and don't count toward `maxRequestsPerCall`. In a script they are `ctx.folder.list()` and `ctx.folder.read(name)`; when the engine didn't report `host.folder`, Lyrimuse's plugin-host sends nothing and both reject with `-32803` and `reason: "folderNotDeclared"`. The plugin-host makes that error itself; the engine never sends this reason, and `folderNotSet` only ever means that the manifest declares a folder and the user hasn't chosen one.

```json
{"jsonrpc":"2.0","id":9,"method":"host/folder.list","params":{"call":"c1"}}
{"jsonrpc":"2.0","id":9,"result":{"entries":[{"name":"Paper Lanterns.lrc","size":1482,"modifiedMs":1764489600000},{"name":"live/Paper Lanterns.ttml","size":9310,"modifiedMs":1764489600000}],"truncated":false}}
{"jsonrpc":"2.0","id":10,"method":"host/folder.read","params":{"call":"c1","name":"Paper Lanterns.lrc"}}
{"jsonrpc":"2.0","id":10,"result":{"found":true,"text":"[00:12.30]First line\n[00:15.80]Second line"}}
```

## 8. Data shapes

General rules: `null` equals a missing field. Unknown fields are ignored ([section 15](#15-forward-compatibility)). Numbers are JSON numbers; milliseconds and byte counts are integers.

### 8.1 `query`

| Field | Type | Always present | Description |
|---|---|---|---|
| `title`, `artist`, `album` | string | yes | The song's tags as the player reports them. May be empty strings |
| `durationSecs` | number | yes | 0 when unknown |
| `cleanTitle` | string | yes | The title as cleaned by the engine |
| `primaryArtist` | string | yes | The first credited artist |
| `artists` | string array | yes | All credited artists, split |
| `search` | `{title, artist}` | yes | The words suggested for this call. `artist` may be an empty string |
| `attempt` | `{index, count, variant}` | yes | Which search of the task this is (from 1), how many there can be, and which spelling: `"primary"`, `"titleOnly"`, `"rawTitle"` or `"normalized"` |
| `uiLanguage` | string | yes | The interface language (BCP 47) |
| `round` | string | yes | `"playing"`, `"queue"`, `"manual"` or `"background"`. An unknown value is to be treated as `"background"` |
| `language` | string | no | The language the song is sung in, when the engine already knows it (BCP 47): `cmn` Mandarin, `yue` Cantonese, `nan` Hokkien. More values may be added; an unknown value is to be treated as not given. When it is present is described below the table |
| `translationTarget` | string | no | The language the user wants translations in |
| `isrc` | string | no | The recording's ISRC, when the engine knows it: 12 uppercase letters and digits, without hyphens. When it is present is described below the table |
| `externalIds` | object | no | Track identifiers reported by the player, under the keys the manifest declared in `externalIds`: any of `appleMusic`, `spotify`, `youtube`, `netease`, `qqMusic`, `amazonMusic`, `sodaMusic`, `kugou`, `kuwo`, `kkbox`, each a string. When it is present is described below the table |
| `peerIds` | object | no | Track identifiers other lyrics sources found for the song during this lookup, under the keys the manifest declared in `peerIds`: any of `netease`, `qqMusic`, each a string. When it is present is described below the table |

When `language` is present:

- Its only origin is the language the engine has recorded for a song it already has lyrics for. The engine doesn't detect a language for the query and sends no extra request to find one. So `language` is sent only when such a song is looked up again.
- When it is sent, every `lyrics/search` of the task (including searches with another spelling) and every `lyrics/getLyrics` carries the same value in `query`.
- It is absent for a song's first lookup, for a song the engine has no lyrics for, and for a song whose language the engine hasn't recorded.
- `cmn` and `yue` can be put into `Item.language` as they are ([section 8.2](#82-item)); `nan` put there counts as not given. The engine doesn't use `query.language` in its checks.

When `isrc` is present:

- The engine has two origins for it: the ISRC the player in use reports for the song, and, in a task the engine starts for a source whose manifest says `"isrcLookup": true`, the ISRC it learned from another source's result earlier in the same lookup. It needs no declaration. A value that isn't shaped like an ISRC, or that looks like a placeholder, isn't sent.
- The extra task for `isrcLookup` is started only when the source returned nothing usable in the earlier tasks of the lookup. It comes without `externalIds`.
- When it is sent, every `lyrics/search` of the task and every `lyrics/getLyrics` carries the same value in `query`.
- An item whose `isrc` equals it (compared without hyphens and case) passes the engine's checks as the same recording: title, artist and version aren't compared, language and duration still are. `host/match` judges the same way.
- The `plugin-test` command sends the ISRC given on its command line.

When `externalIds` is present:

- Only keys the manifest declares appear, and of those only the ones the engine knows for this song when the task starts. When it knows none, the field is absent; it is never an empty object. A manifest that declares more keys than the user confirmed isn't loaded at all.
- The engine's only origin for an identifier is what the player in use reports for the song: `appleMusic` is the track's id in the Apple Music catalog (digits), known once the engine has checked it against the catalog; `spotify` is the Spotify track id (22 letters and digits); `youtube` is the video id a YouTube Music client reports (11 characters); `netease` (digits) and `qqMusic` (letters and digits) are the song's id in that app's own play queue on the machine; `amazonMusic` is the ASIN of the track Amazon Music is playing (10 uppercase letters and digits); `sodaMusic` (digits), `kugou` (digits), `kuwo` (digits) and `kkbox` (letters, digits, `-` and `_`) are the song's id in that app's own data on the machine. An identifier that doesn't have this shape isn't sent. Identifiers found by other sources never appear in this field; they have their own, `peerIds`.
- It is sent only in a task that looks up the playing song, or a song queued after it, under the tags the player reports (`round` is `"playing"` or `"queue"`). It is absent when `round` is `"manual"` or `"background"`, and in a task the engine starts for the same song under a rewritten title or artist, whatever its `round`.
- When it is sent, every `lyrics/search` of the task (including searches with another spelling) and every `lyrics/getLyrics` carries the same value in `query`.
- The `plugin-test` command has no player; it sends the identifiers given on its command line, for the keys the manifest declares.

When `peerIds` is present:

- Only keys the manifest declares appear, and of those only the ones another source has reported for this song in the same lookup. When there are none, the field is absent; it is never an empty object. A manifest that declares more keys than the user confirmed isn't loaded at all.
- The origin is a built-in source of the engine that found the song in its own catalog during this lookup: `netease` is the NetEase Cloud Music song id (digits), `qqMusic` the QQ Music `songmid` (letters and digits). The id comes from a search by title and artist, so it may belong to another recording of the same title; the engine passes it on only when that source's duration agrees with the song. An identifier that doesn't have this shape isn't sent. Sources that run scripts never supply identifiers: nothing a script returns reaches another source.
- The engine waits for those sources before it sends the task's first `lyrics/search`: at most 3 seconds for all declared keys together, counted toward the task's deadline. A key not reported by then is absent. When the source isn't asked in this lookup or finishes without an identifier, the engine doesn't wait for it. A task for a manifest that declares no `peerIds` never waits.
- It is sent in exactly the tasks in which `externalIds` may be sent: the playing song or a song queued after it, looked up under the tags the player reports. It is absent when `round` is `"manual"` or `"background"`, and in a task the engine starts for the same song under a rewritten title or artist.
- When it is sent, every `lyrics/search` of the task and every `lyrics/getLyrics` carries the same value in `query`.
- The `plugin-test` command sends the identifiers given on its command line, for the keys the manifest declares.

How searching again with another spelling looks on the wire:

- With `requery` set to `"host"` in the manifest (the default): when none of the items of a `lyrics/search` passes the checks, the engine sends another `lyrics/search` with the next spelling. `query.search` and `query.attempt` change, every other field stays the same, `call.id` is new and `call.task` is unchanged. A task has at most 4 searches. A spelling whose words equal those of an earlier search is skipped, and `attempt.count` is the number after removing such duplicates. A failed call (any error response) is not followed by another spelling. Neither is a call during which a `host/fetch` was answered with status 429 by the server or was held back by the engine with `-32805`: the task is then recorded as `RATE_LIMITED` ([section 13.1](#131-task-outcomes)).
- With `requery` set to `"self"`: one search per task, and `attempt` is always `{index: 1, count: 1, variant: "primary"}`.
- **The same `attempt` can arrive twice.** When a foreground task is rate limited (`RATE_LIMITED`) and the `retryAfter` can be waited out, the engine sends the same call again when the time has come, with a new `call.id`. A foreground task is any task that isn't background work: a lookup for the playing song, a search the user starts, the Test button. Looking up the songs queued after the playing one ahead of time is background work. A script shouldn't assume that an `index` appears only once.
- Never part of `query` or of any other message: which player is in use, file paths, accounts, an installation id. What is sent can still point to the player: the kind of identifier in `externalIds`, and `isrc`, because the engine gets an ISRC from the player only with Spotify and Amazon Music.

### 8.2 `Item`

| Field | Type | Required | Description |
|---|---|---|---|
| `id` | non-empty string | yes | Chosen by the script |
| `title` | non-empty string | yes | |
| `artist` | string | yes | May be an empty string |
| `album` | string | no | |
| `durationSecs` | number | no | Greater than 0 |
| `isrc` | string | no | The track's ISRC. When it equals `query.isrc`, the item is accepted as the same recording ([section 8.1](#81-query)) |
| `language` | string | no | BCP 47. The engine uses it only to tell the Mandarin and Cantonese versions of a song apart: `cmn`, `zh-cmn` and `zh-Hans` count as Mandarin, `yue` and `zh-yue` as Cantonese, and every other value as not given |
| `hasSynced` | boolean | no | Set when the search response already says whether the track has synced lyrics |
| `lyrics` | `LyricsResult` | no | Set when the search result already carries the lyrics. The engine then doesn't call `getLyrics` for this item |

How the engine validates items:

- An item whose `id`, `title` or `artist` is missing or of the wrong type is **dropped**; the other items are still used.
- An optional field of the wrong type counts as not given.
- At most 50 items are read per search. The rest are discarded.
- An item whose serialized form (not counting `lyrics`) is larger than 65536 bytes is dropped, because it has to be handed back to `getLyrics`.
- Fields the protocol doesn't know are kept and handed back with the item in `lyrics/getLyrics`. What is handed back is the item without `lyrics`, serialized again by the engine: the values are the same, but the order of the fields isn't guaranteed to be.

### 8.3 `LyricsResult`

| Field | Type | Description |
|---|---|---|
| `words` | object | Word-synced lyrics in one of three formats: `{format: "timeline", lines, translationLang?}`, `{format: "ttml", text}` or `{format: "lrc-a2", text}` |
| `lines` | string | Line-synced lyrics as LRC text |
| `plain` | string | Unsynced lyrics |
| `translation` | `{lang, lrc}` | A translation as LRC text. `lang` is a BCP 47 tag |
| `romanization` | `{lrc}` | A romanization as LRC text |
| `instrumental` | boolean | The track has no vocals |
| `noLyrics` | boolean | The server knows the track but has no lyrics for it |
| `songwriters` | string array | Writer credits |
| `pageURL` | string | The page for this track, or for these lyrics, on the source's site. Shown as a link next to the source's name while these lyrics are in use |
| `coverURL` | string | The track's cover art. Used when the engine has found no cover for the track by its own means, or when the cover the player provides is small and this one is a sharper copy of the same picture |
| `canonicalArtist` | string | How the source's catalog writes this artist's name, for a track by a single artist. Used only when the engine has found no standard name for the artist by its own means |

`lines` of the `timeline` format is an array. Each line:

| Field | Type | Description |
|---|---|---|
| `start`, `end` | integer (milliseconds) | `end` is not less than `start` |
| `text` | string | Required when there is no `words` |
| `words` | array of `{start, end, text}` | Word timing |
| `background` | array of `{start, end, text}` | Backing vocals |
| `agent` | string | The singer's part in a duet |
| `translation`, `romanization` | string | This line's translation and romanization. The translation's language is in `translationLang` one level up |

How the engine validates a lyrics result:

- A field of the wrong type is **discarded on its own**; the other fields are still used. An unknown `words.format` discards `words`.
- `timeline`: lines are in ascending `start` order. A line whose `end` is less than `start`, that has neither `text` nor `words`, or that is out of order is discarded. When the `words` of a line are invalid (including a word that sticks out of its line by more than 50 ms), that line's word timing is dropped and the line survives only if it has `text`. Invalid `background` only drops the backing vocals. When **no line is usable** and the result has no other lyrics, the task is recorded as `BAD_RESPONSE`.
- Each text field (`words.text`, `lines`, `plain`, `translation.lrc`, `romanization.lrc`) is at most 2097152 bytes and a `timeline` has at most 5000 lines. A field over its limit is discarded.
- A result with no lyrics at all and neither `instrumental` nor `noLyrics` counts as not found for this item.
- `pageURL` and `coverURL` must each be an `https` address of at most 2048 bytes with no user name or password, and its scheme, host and port must match an entry in the manifest's `hosts`. `canonicalArtist` is taken as plain text: surrounding whitespace is trimmed, and it must then be non-empty, at most 100 characters, and free of control characters and line breaks. A field that fails its check is discarded; the rest of the result is used.
- These three fields ride on the lyrics they come with. `pageURL` is kept with the lyrics when they are chosen. `canonicalArtist` is a fallback: the engine uses its own result whenever it has one. So is `coverURL`, with one more case: when the cover the player provides is small, the engine downloads this one to check whether it is a sharper copy of the same picture, and uses it if it is. Every fetch of the cover image is made by the engine, including when the app shows the cover: the request goes out under this source's name and through its allowlist and limits (section 7.6), and it isn't sent while the source isn't loaded. The address itself stays on the Mac: it isn't included in listens submitted to ListenBrainz or offered to Discord, and the web relay gets a copy of the image that the engine fetched and uploaded to the relay. The engine doesn't take `canonicalArtist` from an item whose artist it couldn't match to the track's artist by name, or for a track credited to several artists.
- There are no fields for an identity of the machine, track identifiers or a player's no-vocals signal, and nowhere to put them if a script sends them.

## 9. Error codes

### 9.1 Protocol error codes

<!-- protocol-errors:begin -->
| Code | Name | When | `data` |
|---|---|---|---|
| -32700 | ParseError | A line isn't valid UTF-8 or JSON | none |
| -32600 | InvalidRequest | The message has the wrong shape ([section 4.4](#44-malformed-messages)) | `reason`: `batchUnsupported`, `notAnObject`, `badVersion`, `notAMessage`, `badMethod`, `badId`, `duplicateId`, `lineTooLong` |
| -32601 | MethodNotFound | The method is unknown or the other end didn't report the capability; or the script doesn't export the function | The latter carries `reason: "notExported"` |
| -32602 | InvalidParams | A parameter is missing, of the wrong type, or has a value that isn't accepted | May carry `reason`: `paramsNotObject`, `unsupportedProtocolVersion`, `unknownCall` |
| -32603 | InternalError | The answering end failed on its own | none |
| -32000 | PluginError | The script's own failure: it didn't load, or it threw during a call | `code` (always, [section 9.2](#92-script-error-codes-datacode-of--32000)), `retryAfter?` (seconds) |
| -32800 | Cancelled | The request was cancelled ([section 10](#10-cancellation-deadlines-and-timeouts)) | none |
| -32801 | DeadlineExceeded | The answering end found that the task's deadline had passed | none |
| -32802 | ResourceExhausted | A limit was exceeded | `limit` (always): `lineBytes`, `resultBytes`, `responseBytes`, `requestsPerCall`, `inFlightCalls`, `inFlightHostRequests`, `storageQuota`, `jsTime`, `memory`, `fileBytes`, `folderRequestsPerCall` |
| -32803 | Denied | The engine's rules don't allow it | `reason` (always): `hostNotAllowed`, `addressNotAllowed`, `forbiddenHeader`, `redirectNotAllowed`, `secretPlacement`, `secretInsecure`, `secretUnknown`, `secretNotSet`, `folderNotDeclared` (made by the plugin-host, never sent by the engine: [section 7.12](#712-hostfolderlist-and-hostfolderread)), `folderNotSet`, `folderUnavailable`, `nameNotAllowed` |
| -32804 | TransportFailed | A network request got no response | `reason` (always): `timeout`, `network`, `tooManyRedirects` |
| -32805 | Throttled | The engine held the request back for this source: it is cooling down, out of budget, or can't get a rate-limit token in time | `reason` (always): `cooldown`, `budget`, `rate`; `retryAfterMs` |
| -32806 | InvalidState | The request isn't allowed in the current state ([section 5](#5-lifecycle)) | `state` (always): `uninitialized`, `ready`, `loaded`, `shuttingDown` |
<!-- protocol-errors:end -->

- `-32000` only answers `plugin/load` and `lyrics/*`.
- `-32803`, `-32804` and `-32805` are only used by the engine, to answer `host/fetch`.
- An unknown error code is to be treated as `-32603`. A known code with an unknown `data` value is to be treated as the general case of that code.
- The values in `data` are stable codes that an implementation may branch on. `message` is not.

### 9.2 Script error codes (`data.code` of `-32000`)

<!-- protocol-plugin-errors:begin -->
| `data.code` | Stage | Meaning |
|---|---|---|
| `SYNTAX_ERROR` | load | The script has a syntax error |
| `LOAD_FAILED` | load | The top-level code threw |
| `BAD_EXPORTS` | load | The exports don't fit: there is no `lyrics.search` |
| `UNSUPPORTED_API_VERSION` | load | This plugin-host doesn't implement the manifest's `apiVersion` |
| `NOT_FOUND` | call | The server said clearly that it has nothing. An empty array from `lyrics/search` means the same |
| `SKIPPED` | call | The script chose not to ask this time |
| `RATE_LIMITED` | call | The server is throttling. May carry `retryAfter` (seconds) |
| `UNAVAILABLE` | call | The server can't be reached, or answered 5xx |
| `AUTH_FAILED` | call | The server rejected the token, the credentials or the signature |
| `NEEDS_SETUP` | call | The user still has to configure something for the script |
| `BAD_RESPONSE` | call | The server answered with something that can't be parsed |
| `SCRIPT_ERROR` | call | The script threw some other exception (not one made by `ctx.error`), or gave `ctx.error` a code that isn't in this table |
| `BAD_RESULT` | call | The top-level shape of what the script returned is wrong (`search` didn't return an array, `getLyrics` didn't return an object) |
<!-- protocol-plugin-errors:end -->

- The first seven call codes are the ones a script can throw with `ctx.error`. `SCRIPT_ERROR` and `BAD_RESULT` are produced by the plugin-host.
- When a script gives `ctx.error` a code outside this table, the plugin-host answers `SCRIPT_ERROR` instead of passing the code through.
- An engine that receives a `data.code` it doesn't know (one added by a later version, for example) records it like `SCRIPT_ERROR`.
- When the script's function ends with an exception: a call that has already been cancelled is answered with `-32800`; one whose deadline the plugin-host itself found to have passed with `-32801`; everything else follows the rules above.

## 10. Cancellation, deadlines and timeouts

### 10.1 Cancellation

- **Only the end that sent a request can cancel it.** The `id` in `$/cancelRequest` lies in the id space of the end that sends the notification.
- **A cancelled request must still be answered**: with `-32800`, or with the normal result when it was already done by the time the cancellation arrived. The cancelling end must accept both and must not fail because a normal result follows a cancellation.
- A cancellation for an id that doesn't exist or has already been answered is ignored by the receiving end: no answer, no error.
- `initialize` and `shutdown` can't be cancelled.

**The engine cancels a call** (the task was cancelled, its deadline came, or the engine is shutting down):

1. The engine sends `$/cancelRequest`. At the same time it answers every `host/*` request in flight for that call with `-32800` (or `-32801` when the cause is the deadline). The plugin-host doesn't need to cancel them.
2. The plugin-host lets the script know (`ctx.signal` fires) and sends no further `host/*` request for the call. If it does, the engine answers each with `-32800`.
3. The plugin-host must answer the call within 200 milliseconds (`cancelGraceMs`). When the script hasn't finished by then, the plugin-host interrupts it and answers `-32800`. It may answer earlier.
4. From the moment it sent the cancellation, the engine waits 1500 milliseconds (`cancelKillMs`). When the call hasn't been answered by then, the engine concludes that the plugin-host is stuck and kills the process ("The plugin-host is gone" in [section 5.3](#53-shutting-down)).
5. As soon as it has sent the cancellation, the engine may release whoever is waiting for the task. The task outcome is `CANCELLED` or `TIMEOUT`, whatever response arrives afterwards.

**The plugin-host cancels a `host/*` request** (the script aborted a `fetch` of its own): the engine aborts the network request and answers `-32800`. A request that has already been answered is ignored.

### 10.2 Deadlines

- A deadline belongs to the task, not to the call. Later calls of the same task carry a smaller `call.timeoutMs`. Searching again, `getLyrics` and a resend after rate limiting don't reset it.
- `call.timeoutMs` is relative: the time left until the deadline when the engine sends the request. On receipt, the plugin-host records "now plus this value" as its local deadline (`ctx.deadline` in the script). The two ends don't need synchronized clocks.
- **The engine's clock decides.** When the deadline comes, the engine sends a `$/cancelRequest` with `reason: "deadline"`, and from there everything is as for a cancellation. A plugin-host may notice the passed deadline first and answer `-32801`. For a call it has cancelled, the engine accepts both `-32800` and `-32801`.
- Queueing counts as time: when the deadline has passed by the time the engine gets to a task, it sends no call.

### 10.3 The time limit of a `host/fetch`

`request.timeoutMs` covers this one request. The engine keeps the time and answers `-32804` (`reason: "timeout"`) when it runs out. When the task's deadline comes first, the answer is `-32801`. The plugin-host doesn't have to time `host/*` requests itself.

## 11. Concurrency and backpressure

- **Responses may come in any order.** An end can have several requests in flight, and the other end may answer them in any order. Messages in one direction arrive in the order they were written, and that is all that is guaranteed.
- **Engine → plugin-host**: the number of `lyrics/*` calls in flight must not exceed the `maxInFlightCalls` the plugin-host declared. Calls beyond it are answered with `-32802` (`data.limit: "inFlightCalls"`). Lyrimuse's engine has a tighter limit of its own: at most 2 tasks at once per source (one reserved for foreground tasks, [section 8.1](#81-query)), and within a task at most one `search` or `fetchTop` `getLyrics` calls at once, which makes 10 at most.
- **plugin-host → engine**:
  - The number of `host/*` requests the whole plugin-host has in flight must not exceed the `maxInFlightHostRequests` the engine declared. Requests beyond it are answered with `-32802` (`data.limit: "inFlightHostRequests"`).
  - The **total** number of `host/fetch` requests of one call must not exceed the manifest's `limits.maxRequestsPerCall`. The engine counts them and answers `-32802` (`data.limit: "requestsPerCall"`) beyond it. `host/match` and `host/storage.*` aren't counted.
- Who enforces: every limit is declared and enforced by the end that **receives** the requests. The sending end should respect it on its own, to avoid needless errors.
- A full pipe is backpressure: the writing end blocks. That is why [section 3](#3-transport-and-framing) requires a read loop that is independent of handling and writing. Neither end may drop messages because the other is slow.
- How the script runtime schedules its work internally (a single-threaded event loop, several `getLyrics` calls taking turns) is not part of the protocol.

## 12. Size and time limits

<!-- protocol-limits:begin -->
| Name | Value | What it limits |
|---|---|---|
| `preHandshakeMaxLineBytes` | 65536 | Line length in both directions before the handshake completes (bytes) |
| `minMaxLineBytes` | 65536 | The smallest `limits.maxLineBytes` that may be declared |
| `maxMaxLineBytes` | 67108864 | The largest `limits.maxLineBytes` that may be declared |
| `defaultMaxLineBytes` | 33554432 | The `maxLineBytes` both of Lyrimuse's ends declare |
| `maxResultBytes` | 8388608 | The limit Lyrimuse's engine declares for a `lyrics/*` result (bytes) |
| `maxItems` | 50 | Items read per `lyrics/search` |
| `maxItemBytes` | 65536 | Serialized size of one item, not counting `lyrics` |
| `maxTextBytes` | 2097152 | Each text field of a lyrics result |
| `maxTimelineLines` | 5000 | Lines in a `timeline` |
| `maxMatchItems` | 50 | Items judged per `host/match` |
| `maxLogMessageBytes` | 4096 | How much of a `host/log` `message` is kept |
| `maxStorageKeyBytes` | 256 | Length of a storage key |
| `storageQuotaBytes` | 262144 | Total storage per source |
| `folderMaxEntries` | 2000 | Entries in one `host/folder.list` result |
| `folderMaxDepth` | 3 | Segments in a folder file name |
| `folderMaxFileBytes` | 2097152 | Size of a file `host/folder.read` returns |
| `folderMaxRequestsPerCall` | 32 | `host/folder.*` requests in one call |
| `fetchDefaultTimeoutMs` | 6000 | Default time limit of a `host/fetch` |
| `fetchMaxTimeoutMs` | 10000 | Longest time limit of a `host/fetch` |
| `fetchMaxRedirects` | 5 | Redirect hops followed |
| `cancelGraceMs` | 200 | How long after a cancellation the plugin-host may take to answer |
| `cancelKillMs` | 1500 | How long after a cancellation the engine waits before killing the process |
| `shutdownWaitMs` | 1000 | How long the engine waits for the `shutdown` response |
| `exitWaitMs` | 1000 | How long the engine waits for the process to exit after `exit` |
<!-- protocol-limits:end -->

- The first four rows and `cancelGraceMs` are protocol requirements. `maxResultBytes` is the value declared in the handshake. The rest are the values of Lyrimuse's engine; another engine may choose differently but must have a limit.
- The limits a manifest can adjust (`maxResponseBytes`, `maxRequestsPerCall`, `fetchTop`, `ratePerSec`) aren't in this table; the script guide lists them. The engine applies **the manifest the user confirmed when adding the script**, not whatever arrives in a `plugin/load` ([section 16](#16-security-invariants)).
- Limits inside the runtime, such as script execution time (1 second per call in Lyrimuse's plugin-host) and the heap size, are set by the plugin-host. Exceeding one is answered with `-32802` (`jsTime` or `memory`).

## 13. Task outcomes, engine correction, rate limiting and cooldown

This section specifies the engine. A plugin-host doesn't implement any of it, but an engine implementation must follow it: what a script says is not taken at face value.

### 13.1 Task outcomes

When a task ends, the engine records one of the following. What it then does with the outcome (caching, pausing the source, what the user sees) is described in the script guide.

| Outcome | When |
|---|---|
| `CANCELLED` | The engine cancelled the task itself, for a reason other than the deadline |
| `TIMEOUT` | The task's deadline came; or a call answered `-32801` (for a `getLyrics` call, only when no lyrics were obtained at all) |
| `PLUGIN_ERROR` | One of these happened in a call (for a `getLyrics` call, only when no lyrics were obtained at all): the plugin-host is gone; a response was invalid; the top-level shape of a result was wrong; a `-32000` carried `SCRIPT_ERROR` (unless a `host/fetch` of that call was held back with `-32805`, see the next row), `BAD_RESULT` or an unknown code; another protocol error (`-32802`, `-32603` and so on) |
| `SKIPPED`, `RATE_LIMITED`, `UNAVAILABLE`, `AUTH_FAILED`, `NEEDS_SETUP`, `BAD_RESPONSE` | The script threw the code of the same name (for a `getLyrics` call, only when no lyrics were obtained at all); or the correction below arrived at it. `NEEDS_SETUP` has two more origins. When a setting the manifest marks as `required` isn't filled in, or the manifest's `folder` is `required` and the user hasn't chosen one, the engine doesn't call the script and records the task as `NEEDS_SETUP`. And when a call was answered `-32000 SCRIPT_ERROR` after a `host/fetch` of that call had been refused with `secretNotSet`, or a `host/folder.*` request of that call with `folderNotSet` or `folderUnavailable`, the script didn't catch the engine's error; that isn't counted as a script failure, and it takes precedence over the throttled case that follows. `RATE_LIMITED` has two more origins. A call answered `-32000 SCRIPT_ERROR` and a `host/fetch` of that call had been held back with `-32805`: the script didn't catch the engine's error, which doesn't count as a script failure; `retryAfter` is the `retryAfterMs` of the first request that was held back, rounded up to seconds. Or a `lyrics/search` produced no item that passes the checks, spellings remained to be tried, and one of its `host/fetch` requests got a 429 or was held back with `-32805`: the engine doesn't go on to the next spelling (see the order below) |
| `FOUND` | At least one usable set of lyrics. Other `getLyrics` calls of the same round failing doesn't change it |
| `INSTRUMENTAL` | No lyrics, and the top-ranked item is marked instrumental |
| `NO_LYRICS` | No lyrics, the top-ranked item is marked as known without lyrics, and the correction agrees |
| `NOT_FOUND` | No lyrics, and the correction agrees |

Order of evaluation. First `CANCELLED` and the task's deadline. Then the task's **last** `lyrics/search` and the `getLyrics` calls it led to (results of earlier searches aren't kept), in the order below; the first rule that applies decides. Finally the correction. Rank is the order of the items of that search after the checks.

0. The search wasn't the last spelling (`attempt.index` is less than `attempt.count`), it produced no item that passes the checks (an empty array, `NOT_FOUND`, or no item passed), and one of its `host/fetch` requests got a 429 from the server or was held back with `-32805`: `RATE_LIMITED`, and the engine tries no further spelling. `retryAfter` is the `Retry-After` of that 429; without a 429 it is the `retryAfterMs` of the request that was held back, rounded up to seconds. This counts as an engine correction. The rules for rate limiting then apply (the last points of [section 13.3](#133-who-rate-limiting-and-cooldown-count-against)): in a foreground task, the same call is sent again when the wait is short enough.
1. The search call failed: the outcome is its failure. `-32801` is `TIMEOUT`, the cases listed for `PLUGIN_ERROR` are `PLUGIN_ERROR`, and a code the script threw is recorded under the same name. `SCRIPT_ERROR` with a `host/fetch` of that call held back with `-32805` is `RATE_LIMITED`.
2. There are usable lyrics: `FOUND`. The engine takes the first item by rank that has synced lyrics, or the first with plain lyrics when none has synced ones. **What was obtained is used**: an error or a timeout in another `getLyrics` of the same round doesn't change the outcome; the engine only writes it to the local log.
3. No lyrics, and the top-ranked item is marked instrumental: `INSTRUMENTAL`. The mark on a lower-ranked item isn't honoured.
4. A `getLyrics` call answered `-32801`: `TIMEOUT`. A `getLyrics` call is one of the cases listed for `PLUGIN_ERROR`: `PLUGIN_ERROR`.
5. An item delivered a word timeline of which no line is usable: `BAD_RESPONSE`. Otherwise, when a `getLyrics` call threw another code (`NOT_FOUND` doesn't count), the code of the top-ranked such item is recorded.
6. What remains is "nothing" or "known without lyrics". It is "known without lyrics" only when the top-ranked item is marked so; the mark on a lower-ranked item isn't honoured.

**A task with a single `getLyrics`** (fetching a kept item again, [section 7.3](#73-lyricsgetlyrics)). First `CANCELLED` and the task's deadline. When the call failed, the outcome is its failure, recorded as in rule 1; `NOT_FOUND` isn't a failure. When the result has usable lyrics the outcome is `FOUND`; everything else is `NOT_FOUND`. There is no correction.

### 13.2 Engine correction

When the script's answer amounts to "nothing" (an empty array, `NOT_FOUND`, an empty `getLyrics` result, `noLyrics`), the engine checks it against the results of **all** `host/fetch` requests it recorded for the task:

| The task's `host/fetch` requests | Recorded as |
|---|---|
| At least one got a real answer from the server: status 2xx, 3xx, 404 or 410 | What the script said: `NOT_FOUND` or `NO_LYRICS` |
| No request was sent at all | `SKIPPED`: the script decided not to ask, which isn't an answer of "nothing" |
| No real answer, and a 429 was seen or a request was held back with `-32805` | `RATE_LIMITED`. `retryAfter` is the `Retry-After` of that 429; without a 429 it is the `retryAfterMs` of the request that was held back, rounded up to seconds |
| Everything else (only 5xx, transport failures, requests the engine refused with another error code) | `UNAVAILABLE` |

When the script delivered lyrics or an instrumental mark, the result is accepted whatever happened to the requests.

What the protocol provides for this: every `host/fetch` carries `call` and every call carries `call.task`, so the engine can attribute requests to tasks; and the response of a `host/fetch` is handed to the script as it is (a 429 is a 429). The correction isn't reported back to the plugin-host.

### 13.3 Who rate limiting and cooldown count against

- **They count against the source that made the request.** When a script's request is rate limited by the server (a 429, a 503 with `Retry-After`, quota headers that say nothing is left) or requests keep failing, the cooldown and the budget are recorded for that source. Lyrimuse's built-in sources and other scripts that use the same server aren't affected, and a built-in source cooling down on a server doesn't hold the script back either.
- The source is the script bound to the connection. No message carries a field that says whose request it is, and a plugin-host has no way to name another source.
- A `host/fetch` during the source's cooldown isn't sent; the engine answers `-32805` with `reason: "cooldown"`, and `retryAfterMs` is the time left. An exhausted hourly budget gives `reason: "budget"`, and so does a daily quota that is nearly used up (below). An empty rate-limit bucket of this source gives `reason: "rate"` when waiting for a token would run past the call's deadline; otherwise the request simply waits in line.
- Whether cooldown is kept per source or per source and server is the engine's choice, but it never crosses sources. Lyrimuse's engine keeps it per source.
- The one thing shared across sources is a rate-limit bucket per server, which protects the server. It can only delay a request, never pass someone else's cooldown on to this source.
- A `RATE_LIMITED` thrown by the script (with `retryAfter`) is handled like a 429 the engine saw: the cooldown is recorded for the source, and in a foreground task the same call is sent again if the wait is 2 seconds or less and fits before the deadline ([section 8.1](#81-query)). Otherwise the round is recorded as `RATE_LIMITED`.
- When the outcome became `RATE_LIMITED` only because a request was held back with `-32805`, the engine doesn't record another cooldown for it. The cooldown is already in place, and recording one more when the cause was the background budget or the token bucket would turn it into a cooldown for foreground tasks as well. In a foreground task the same call is still sent again when the wait is short enough.

The quota headers Lyrimuse's engine recognizes are `RateLimit-Remaining` / `RateLimit-Reset`, the combined `RateLimit` header (`r=` or `remaining=`, `t=` or `reset=`), `X-RateLimit-Remaining` / `X-RateLimit-Reset`, and the per-day `X-RateLimit-Remaining-Day` / `X-RateLimit-Reset-Day`. A cooldown lasts as long as the server says, 30 seconds when it says nothing.

The per-day pair is also read while something is left. Once it reports 100 requests or fewer for the day, Lyrimuse's engine keeps them for foreground tasks (the playing song, a search the user starts, the Test button): a `host/fetch` of a background task isn't sent and is answered `-32805` with `reason: "budget"`, and `retryAfterMs` is the time until the reset. Foreground requests go out as usual. When the reset time isn't given or can't be read, the engine uses the next midnight UTC. A remaining count of 0 starts a cooldown as described above.

## 14. Logging

- There is one path for logs in the protocol: the `host/log` notification. It carries the log lines of the **script** (`ctx.log`, `console.log`).
- The plugin-host writes its **own** diagnostics to stderr. They don't go through `host/log` and never to stdout.
- What the engine does with `host/log`: it writes the line to the local log only, tagged with the source. It doesn't upload it, doesn't include it in telemetry and doesn't show it as interface text. `message` is treated as untrusted text: cut off at 4096 bytes, control characters escaped. The engine should rate-limit it; Lyrimuse's engine keeps at most 20 lines per second per source and counts the ones it drops.
- `host/log` is a notification. The engine doesn't answer it, a lost line is lost, and neither end may depend on its delivery.
- A plugin-host must not put anything into a log that the engine didn't give it. Beyond `query` it has nothing else to begin with.

## 15. Forward compatibility

While experimental, only identical versions are accepted, so the rules below hardly come into play yet. They are stated now so that "within one major version, things are only added" holds once the protocol reaches 1.0. Both ends should follow them from the start.

1. **Unknown fields are ignored**, in every message and at every level. An extra field must never cause an error.
2. **Unknown methods**: a request is answered with `-32601`; a notification is dropped.
3. **Unknown capability keys and limit keys** are ignored.
4. **Unknown enumeration values**:
   - Informational ones (`query.round`, `query.attempt.variant`, the `level` of `host/log`, the `reason` of `$/cancelRequest`, the `reason` of a `host/match` verdict) are treated as the documented default. They are not an error.
   - Ones that decide how data is read (`words.format`, `body.encoding`, `source.mediaType`) make that piece unusable; what happens then is stated in the respective section (the field is discarded, or the answer is `-32602`).
5. **Unknown error codes and `data` values**: see the end of [section 9.1](#91-protocol-error-codes).
6. A sending end must not send fields this version doesn't define, except ones whose name starts with `x-`. That prefix is reserved for an implementation's own extensions and the protocol will never use it. The other end ignores what it doesn't know.
7. Within one major version, later versions **may** add methods (with a capability key), optional fields, values of informational enumerations, `data` values of error codes, and `data.code` values of `-32000`. They **may not** change the meaning or type of an existing field, make an optional field required, remove anything, or change a timing requirement.

## 16. Security invariants

The engine side must guarantee the following, whatever a plugin-host sends. The conformance cases cover the ones that are visible on the wire.

1. **Every byte from the plugin-host is untrusted.** No byte sequence may make the engine crash, hang or use unbounded memory: line length is limited, the number of requests in flight is limited, logs are rate limited, and results are validated field by field.
2. **A plugin-host can't make the engine connect anywhere outside the manifest.** The allowlist, the local-network rules and the check of every redirect hop are in the engine. No parameter of `host/fetch` can relax them.
3. **A plugin-host can't widen its own permissions or limits.** The manifest travels in one direction only: from the engine to the plugin-host, in `plugin/load`. For the allowlist, the limits and when the source is asked, the engine uses the manifest the user confirmed when adding the script, which is stored on the engine's side. Limits a plugin-host declares in the handshake can only make the engine send less, never grant more.
4. **A plugin-host can't pose as another source.** Whose outgoing request it is and whose storage is read or written follow from the connection. No message has a source field.
5. **A plugin-host can't get anything the protocol doesn't define.** There are no methods to read files, read environment variables, start processes, read the Keychain or read another source's data. Such a request is answered with `-32601`.
6. **Some things the engine never puts on the wire**: which player is in use, file paths, accounts, an installation id, and track identifiers the manifest didn't declare, whether the player reported them or another source found them. The player is never named, but the kind of identifier in `externalIds` and the presence of `isrc` can point to it ([section 8.1](#81-query)). A secret the user filled in only ever appears as a placeholder in request headers the plugin-host sends; the engine fills in the value as the request goes out, and the value is in no message sent to the plugin-host (invariant 11).
7. **What a script returns carries no privilege.** Items and lyrics results have no fields for an identity of the machine, track identifiers or a no-vocals signal. A lyrics result can carry `pageURL`, `coverURL` and `canonicalArtist`, each under the limits of [section 8.3](#83-lyricsresult), and none of them takes part in scoring. Extra fields are ignored like any unknown field.
8. **`host/match` can't bypass the checks.** It is advice; the engine applies the checks to the final result regardless.
9. **The engine executes nothing a plugin-host hands it.** Logs are text only. `pageURL` and `coverURL` are kept only as `https` addresses whose host is in the manifest's `hosts`; the engine fetches a `coverURL` only through that source's own allowlist, address checks and limits, and never while the source isn't loaded. The app never downloads it from the address: when it shows the cover (including next to the source's results in the Lyrics Manager), the engine fetches it the same way and hands the app the image. The address isn't passed on outside the Mac (ListenBrainz, Discord, the web relay). `canonicalArtist` is stored as plain text. The `message` of an error isn't parsed and isn't shown as interface text.
10. **A plugin-host without a sandbox loads no script.** When `hostInfo.sandbox` in the handshake result is `"none"` or missing, a release engine must refuse to send `plugin/load` and send `exit` instead; only development and test builds may proceed. The handshake happens before any script code runs, so the field can be trusted at that point.
11. **A plugin-host can't obtain a secret's value, or make the engine send it elsewhere.** `host/settings.get` only says whether a `secret` setting is filled in. A placeholder is replaced only in request header values, and only for requests to a host in the manifest's `hosts` that use https or go to a host on this machine or the local network. A placeholder in the URL or the body isn't replaced and the request is refused. Headers that carry a placeholder don't follow a redirect out of the origin they were sent to. A value that comes back verbatim in a response is turned back into its placeholder. The value isn't written to the log, to the status file the app reads, or to the output of `plugin-test`. Every host in the list the user confirmed can receive it: the user confirms that list when adding the script, and a manifest that declares one more `secret` setting than was confirmed isn't loaded.
12. **A plugin-host can't read files outside the folder the user chose, or learn where that folder is.** The plugin-host process has no file access; the engine reads for it. Only regular `.lrc`, `.ttml` and `.txt` files inside the chosen folder, at most two subfolder levels down, are listed or read. `..`, absolute paths and symbolic links don't lead out of the folder, names starting with `.` are skipped, and file sizes, listing sizes and the number of requests per call are limited. Names on the wire are relative, error messages carry no path, and the path isn't written to the log or to the status file the app reads. What a script reads from the folder it can send to the hosts in its manifest: the user confirms that when adding the script, and a manifest that asks for a folder when the confirmed one didn't isn't loaded.

The engine is the trusted end, and a plugin-host doesn't have to defend against it. It still has to handle malformed messages as in [section 4.4](#44-malformed-messages), so that a bug in the engine doesn't become a crash of the plugin-host.

## 17. What the runtime provides to scripts

The script interface, version `0.1`, is described in [Writing a Custom Lyrics Source](README.md) and declared in [`lyrimuse-plugin.d.ts`](lyrimuse-plugin.d.ts): the exports, `query`, items, lyrics results, the members of `ctx`, and the globals. A replacement runtime that reports `apiVersions: ["0.1"]` has to provide all of it. The `runtime-*` conformance cases check the parts that never show on the wire.

How Lyrimuse's plugin-host maps the script interface onto the protocol. Another runtime may differ in the details, and should then document them for script authors:

- **Globals**: `console`, `setTimeout` / `clearTimeout`, `AbortController` / `AbortSignal`, `URL` / `URLSearchParams`, `TextEncoder` / `TextDecoder`, `atob` / `btoa`, and `crypto` with `CryptoKey`. `ctx` has `fetch`, `match`, `storage`, `settings`, `folder`, `zlib`, `xml`, `log`, `error`, `query`, `signal`, `deadline` and `host`.
- **`ctx.fetch`** appends `init.query` to the URL, encodes a `URLSearchParams` body as text with a form content type, sends `responseType: "json"` as `text` and parses the body itself. A body that isn't JSON makes `ctx.fetch` throw an error that, uncaught, is answered as `BAD_RESPONSE`.
- **`ctx.settings`** has `get(name)` and `has(name)`, both over `host/settings.get`. `get` resolves to the value of a `text` setting and to `undefined` for anything else; `has` resolves to whether a setting of either type is filled in. `"settings"` is in `ctx.host.features` when the engine offers the method; when it doesn't, both resolve without sending a request.
- **`ctx.folder`** has `list()` and `read(name)`, over `host/folder.list` and `host/folder.read`. `list` resolves to `{entries, truncated}`; `read` resolves to the file's text, or to `null` when there is no such file. `"folder"` is in `ctx.host.features` when the engine offers the methods; when it doesn't, both reject with a `HostError` whose `reason` is `folderNotDeclared`, without sending a request; uncaught, that is a script failure like any other `SCRIPT_ERROR`.
- **Errors from the engine** reach the script as `Error` objects. `code` is the protocol error code, and `reason`, `limit` and `retryAfterMs` are taken from `data`. The name is `AbortError` for `-32800`, `TimeoutError` for `-32801` and `HostError` otherwise. An error the script doesn't catch is answered as `SCRIPT_ERROR`.
- **Aborting a `fetch` of its own**: the promise is rejected at once with the signal's `reason`, and a `$/cancelRequest` is sent without waiting for the engine's `-32800`. A request whose signal is already aborted isn't sent.
- **`ctx.error`** errors are recognized by the plugin-host's own bookkeeping, not by a `code` property on the error object. An object a script builds to look the same doesn't count.
- **A result that can't be converted to JSON** (a circular reference, a `BigInt`, a `toJSON` that returns `undefined`) is answered as `BAD_RESULT`.
- **Timers exist only inside a call.** When a call is answered, its pending timers are cancelled. A timer set at the top level of the module never fires. A call can have at most 256 timers pending.
- **After a call is answered**, responses to its requests still in flight are delivered to the script, so that `catch` and `finally` blocks run, but its `ctx` can't send new requests: they end at once with an `AbortError`, or a `TimeoutError` when the plugin-host itself found the call's deadline to have passed. The same holds from the moment a call is cancelled, before it is answered. Nothing reaches the script after a call was interrupted.
- **Logs**: at most 100 lines per call, each cut off at 4096 bytes. Lines written while loading carry no `call`. When the engine didn't report `host.log`, none are sent.
- **`ctx.match`** sends the first 50 items only and returns as many verdicts as it sent.
- **`ctx.zlib.inflate(bytes, {format, maxBytes?})`** takes `"zlib"`, `"deflate-raw"` or `"gzip"` and resolves to a `Uint8Array` of at most 8 MB. `maxBytes` can only lower the limit. Exceeding it throws a `RangeError`, invalid data a `DataError`.
- **`ctx.xml.parse(text)`** returns a read-only tree and reads no DTD and no external entities. Its limits are 8 MB of text, 200 levels of nesting and 100,000 nodes; exceeding one throws a `RangeError`, malformed XML a `SyntaxError`.
- **Script execution time** is measured on the wall clock: 1 second in total per call, with a load counting as one call. Time spent waiting for requests and timers isn't counted.

## 18. How Lyrimuse's engine runs its plugin-host

None of this is part of the protocol. It describes what Lyrimuse's own engine does, which is what an implementation has to live with when it is tested the same way.

- **Starting**: the engine starts the executable without arguments, with an empty environment and with stdin, stdout and stderr as its only file descriptors. It copies at most the first 40 lines of stderr, 512 bytes each, into the local log.
- **Waiting for the start**: the engine waits up to 10 seconds each for the handshake and for the load. Without a response in that time it kills the process.
- **Sandbox**: after the handshake and before `plugin/load`, the engine checks that `hostInfo.sandbox` is `"seatbelt"`, that the other end is the process it started, and that the operating system reports that process as sandboxed. If any of the three fails, it sends `exit` instead of `plugin/load`.
- **Heartbeat**: the engine asks for a `heartbeatIntervalMs` of 1000. While a `lyrics/*` call is in flight, 5 intervals without a `$/heartbeat` make the engine conclude that the process is stuck and kill it. It doesn't act on `jsTimeMs`; interrupting a script that runs too long is left to the plugin-host.
- **A blocked pipe**: when a line the engine writes hasn't been read after 3 seconds, the engine kills the process.
- **Memory**: while a call is in flight, the engine kills a plugin-host whose memory footprint goes above 300 MB. Lyrimuse's plugin-host has two lines of its own below that: above 200 MB of heap it interrupts the script, discards the runtime and answers the calls in flight with `-32802` (`memory`); above 280 MB it exits.
- **Idle and restart**: after 10 minutes without a task, the engine sends `shutdown` and `exit`, and starts a new process the next time the source is needed. After a plugin-host ended abnormally, the next task may start a new one; when that happens repeatedly, the engine waits 5 seconds before the next start, doubling up to 5 minutes, and records tasks in the meantime as `PLUGIN_ERROR`. A process that failed the sandbox check waits 5 minutes from the first time.
- **Turning a source off**: on top of that waiting, the engine counts the tasks that failed through the script's own fault: an uncaught exception or a result of the wrong shape (`-32000` with `SCRIPT_ERROR`, `BAD_RESULT` or an unknown code), a `BAD_RESPONSE` it threw, `-32802` for `jsTime` or `memory`, a task that reached its deadline with a call still in flight, and a process that went away while a call was in flight. More than 5 of them within 10 minutes (tasks that belong to the lookup of one song count once), or two memory overruns in a row (a `-32802` for `memory`, exit code 86, or the engine's 300 MB kill) without a task completing normally in between, and the engine stops loading the script: its process is asked to exit, no further task reaches it, and the source stays off across restarts until the user switches it on again or the installed files change. A failure of the first kind isn't counted when a `host/fetch` of the same task got no response, a 5xx or a 429, or was held back with `-32805`. Tasks that end as `NOT_FOUND`, `SKIPPED`, `RATE_LIMITED`, `UNAVAILABLE`, `AUTH_FAILED`, `NEEDS_SETUP` or `CANCELLED` never count, nor do tasks that never reached the script (waiting to start, a process that didn't come up), nor anything run through `plugin-test`, `plugin-validate` or the Test button in Settings.
- **Exit codes** of Lyrimuse's plugin-host beyond the protocol's 0 and 1: 70 when the sandbox couldn't be applied and 71 when its self-check failed (in both cases it writes nothing to stdout), 86 when memory crossed its own limit, 87 when the script didn't stop after being interrupted, and 2 for a fatal error of the runtime itself.
- **Limits by environment**: Lyrimuse's plugin-host reads the environment variable `LYRIMUSE_PLUGIN_HOST_CONFIG`, a JSON object in which it honours only `maxLineBytes` and `maxInFlightCalls`, and only to lower them (a line limit not below 65536, at least 1 call in flight). The conformance runner uses it ([section 20.2](#202-testing-an-external-plugin-host)).

## 19. Conformance cases: format

The cases are data and don't depend on a runtime. They are in `lyrimuse-engine/testdata/pluginprotocol/`:

| Path | What it is |
|---|---|
| `protocol.json` | The machine-readable catalog of methods, error codes and limits |
| `cases/<category>-<name>.json` | One case per file |
| `fragments/*.json` | Step sequences shared by several cases (handshake, load, shutdown) |
| `manifests/*.json` | Fixture manifests |
| `plugins/*.js` | The bodies of the fixture scripts, without the manifest comment |

### 19.1 A case

```jsonc
{
  "id": "cancel-in-flight-with-pending-fetch",   // equals the file name
  "category": "cancel",                          // the category, also the prefix of the id
  "title": "…",                                  // one sentence: what the case requires (written in Chinese)
  "subject": "both",                             // which end it can test: engine / host / both
  "covers": ["$/cancelRequest", "lyrics/search", "host/fetch"],   // the methods involved
  "fixture": { … },                              // what the end under test needs, 19.4
  "drive": [ … ],                                // how to drive an engine under test, 19.5; absent in host-only cases
  "ambient": ["host/log", "$/heartbeat"],        // optional, 19.3
  "steps": [ … ]                                 // the script of the conversation, 19.2
}
```

`subject` says which end a case can be used to test. `host`: the engine side follows the script and may send things a real engine never would (malformed messages, requests in the wrong state), so the case can only test a plugin-host. `engine` is the reverse. `both`: both ends keep to the protocol, and either can be replaced by a real implementation.

### 19.2 Steps

`steps`, read from top to bottom, is the conversation. Each step is one of these:

| Step | Written as | Meaning |
|---|---|---|
| Message | `{"from": "engine", "message": <pattern>}` | The `from` end sends one message |
| Raw line | `{"from": …, "raw": "…"}`, `{"from": …, "rawBase64": "…"}`, `{"from": …, "rawFill": {"prefix", "fill", "suffix", "totalBytes"}}` | `from` sends this line of bytes, without the line feed. `rawFill` is `prefix`, then `fill` repeated, then `suffix`, exactly `totalBytes` long in total |
| Unordered group | `{"from": …, "unordered": [<pattern>, …]}` | `from` sends these messages; the other end may receive them in any order |
| Close | `{"from": …, "close": true, "exitCode"?: 0, "kill"?: true}` | `from` closes its output (the process exits, is killed, or disconnects). `exitCode` is the exit code of the plugin-host process. `kill` says that the engine kills the process |
| Clock | `{"clock": {"advanceMs": 200}}` | This much time passes. It is a synchronization point: the clock moves only after all earlier steps have happened |
| Outcome | `{"observe": {"task": "t1", "outcome": {"status": "RATE_LIMITED", "retryAfter"?: 30, "corrected"?: true}}}` | The outcome the engine under test has for this task at this point ([section 13](#13-task-outcomes-engine-correction-rate-limiting-and-cooldown)) |
| Fragment | `{"include": "fragments/handshake.json"}` | Inserts the `steps` of that file here. A fragment can't include another |

A step with `from` may also carry `"label"` (for `drive` to refer to) and `"invalid": "<explanation>"` (the step **deliberately breaks the protocol**, and the case is about how the other end reacts).

**How a case is judged.** The scripted end goes through the steps from top to bottom:

- A step it sends: it turns the pattern into one concrete line and sends it ("sending" in 19.3).
- A step the other end sends: it waits for the other end's next line and checks it against the pattern ("receiving" in 19.3). A mismatch is a failure.
- **The order is strict.** Every line from the other end must match "the other end's next step". One line too many, one too few, or lines in the wrong order (except within an `unordered` group) are failures. This is why "must not answer" needs no step of its own: the next step expects something else, and an extra response doesn't match it.
- At a close step, the other end's output must end, with no further line before that.
- After the last step, the scripted end closes its output, and the other end must not send anything more.
- The notifications listed in `ambient` are the exception. They can appear at any time (a plugin-host's logs and heartbeats) and are skipped when they don't match the current step. The default is `["host/log", "$/heartbeat"]`; cases that test these notifications set it to `[]`.

The two directions are two independent streams, and a case makes their order definite through who is waiting for whom: to test that a call really is in flight when it is cancelled, the case has the end under test wait on a request the other end holds back. No step depends on real time to decide an order.

### 19.3 Patterns

A `message` says both what to send and what counts as correct when received.

| Written as | Receiving (checking the other end's value) | Sending (what the scripted end sends) |
|---|---|---|
| A plain JSON value | Must be equal. **An object may have additional fields** at every level. Arrays must have the same length and are compared element by element. Numbers compare by value; `7` doesn't equal `"7"` | As written |
| `{"$any": "<type>", "sample": v}` | The field must exist and have the type: `string`, `number`, `integer`, `boolean`, `object`, `array` or `any` | `sample`. For `string`, `"sampleRepeat": {"text": t, "count": n}` may replace `sample`: it sends t repeated n times, to build very long strings |
| `{"$var": "<name>", "sample": v}` | First occurrence: remember the received value. Later occurrences: must equal the remembered value | The remembered value if there is one, otherwise `sample`, which is then remembered |
| `{"$optional": <pattern>}` | May be absent. When present it must match the inner pattern | The field is left out |
| `{"$absent": true}` | The field must be absent | Left out |
| `{"$exact": {…}}` | Like an object, but without additional fields | The inner object |
| `{"$unordered": […]}` | An array that matches the listed patterns one to one, in any order | In the order written |
| `{"$contains": […]}` | An array in which each listed pattern matches a different element. Additional elements are allowed | Only the listed ones |
| `{"$oneOf": […]}` | Matches when one of them does | The first |
| `{"$fixture": "manifest"}` | Equals the manifest object of the case (additional fields allowed) | The manifest object |
| `{"$fixture": "source"}` | Any string (the layout of the script text isn't compared) | The whole script text, see 19.4 |

- An object with a key that starts with `$` is an operator and can't have other keys, except `sample` next to `$any` and `$var`, and `sampleRepeat` next to `$any`. The protocol has no field name that starts with `$`.
- Each end keeps its own variables, and they live for one case. Request ids, `call.id` and `call.task` are written as variables: a real implementation can use any value, as long as later uses agree.
- When the other end's line isn't valid JSON, only a raw line step can match it.

### 19.4 `fixture`

| Field | Meaning |
|---|---|
| `manifest` | The manifest file (`manifests/…`) |
| `manifestPatch` | A few keys laid over the manifest (a shallow merge) |
| `plugin` | The script body (`plugins/…`) |
| `http` | The fake upstream for an engine under test, see below |
| `settings` | The settings the user filled in, for an engine under test: `values` (`text` settings, name → value) and `secrets` (`secret` settings, name → value). The manifest's `settings` are declared with `manifestPatch` |
| `folder` | The folder the user chose, for an engine under test: `files` (relative name → content), `large` (relative name → size in bytes, for files made of filler), and `missing: true` for a chosen folder that no longer exists. Without this key the user hasn't chosen one. The manifest's `folder` is declared with `manifestPatch` |
| `config` | Non-default values to report in the handshake: `config.engine` for an engine under test, `config.host` for a plugin-host under test. The keys are those of the handshake's `limits`, plus `hourlyBudgetLeft` and `rateTokensLeft` for the engine only (how much of the hourly budget and how many rate-limit tokens the source has left) |

The whole script text is `/* @lyrimuse-plugin`, a line break, the manifest as JSON, a line break, `*/`, an empty line, and the script body: a script file as described in the script guide. How the manifest JSON is laid out doesn't matter.

Each entry of `http` has a `request`, `{method, url}`, optionally with `headers` (request headers and values the request must carry when it is really sent, placeholders already replaced) and `absentHeaders` (headers it must not carry), a mismatch being answered with 418, and either a `response`, `{status, headers, body}` (`body` is text; `bodyBase64` gives bytes; `bodyRepeat: {text, count}` gives a very large body), or `fail`: `"network"` (no connection) or `"hang"` (no answer until cancelled or timed out). When several entries have the same method and URL, they are used once each in order, and the last one repeatedly. A response with a non-empty `gate` is held until the matching `releaseHttp` in `drive` releases it. `resolvesTo` is the address the server actually resolves to when connecting. An adapter that tests an engine builds a fake HTTP exit from this. Testing a plugin-host doesn't need it, because the engine side is scripted then.

The fixture scripts use only the most basic part of the script interface (`ctx.fetch(url, {method, headers, body, responseType, timeoutMs, redirect, signal})`, `ctx.error`, `ctx.match`, `ctx.storage`, `ctx.log`, `AbortController`). They build URLs and call `JSON.parse` themselves, so that the cases don't depend on how a plugin-host implements the conveniences. The exception is `basics.js`, which tests exactly those ([section 17](#17-what-the-runtime-provides-to-scripts)). A runtime for another language has to port the fixture scripts to its own kind of script; the JavaScript versions define the behaviour.

### 19.5 `drive`

When an engine is under test, the wire script alone isn't enough: something has to make the engine look up a song or cancel. `drive` is a list of hints for the adapter, each `{"before": "<label>", "do": …}`: before the step where the engine should send that message, make the engine under test do this.

| `do` | What it does |
|---|---|
| `start` | Starts (connects to) the plugin-host, performs the handshake and loads the script of the `fixture`. Always the first entry |
| `resolve` | Starts a task: `task` (the task's name, matching the variable in the steps), `track` (`title`, `artist`, `album`, `durationSecs`), `round`, and optionally `isrc` (the ISRC the engine knows at this point), `externalIds` (the identifiers the engine knows at this point), `peerIds` (the identifiers other sources have reported at this point), `rewritten` (`true` when the task looks the song up under a rewritten title or artist), `songLanguage` (the language the engine knows at this point, as the engine's internal value) and `deadlineMs` (the task's time limit) |
| `refetch` | Starts a task that fetches a kept item again: `task`, `track` and `item` (the kept item). In the steps this task has a single `lyrics/getLyrics` |
| `cancel` | Cancels `task` |
| `releaseHttp` | Releases the fake upstream response held under `gate` |
| `stop` | Stops using the source: `shutdown` and `exit` |

The vocabulary of `drive` follows Lyrimuse's engine and isn't part of the protocol.

### 19.6 How the cases themselves are kept correct

When both ends are scripted, a conversation that plays out only shows that the script is consistent with itself. A separate **reference model** therefore checks every case without running any implementation. It instantiates the steps and checks them against the rules of this document: message shapes, the direction and required fields of each method, the pairing of ids, the state machine of [section 5](#5-lifecycle), whether the `call` of a `host/*` request is in flight, error codes and their `data`, the result shapes of [section 8](#8-data-shapes), the task outcomes of [section 13](#13-task-outcomes-engine-correction-rate-limiting-and-cooldown), and whether the fixture itself is consistent (the fake upstream, `drive`, `covers`). A step marked `invalid` isn't checked itself; only the other end's reaction is.

## 20. Running the conformance cases

The runner is part of the engine's Go tests. It builds with the Go toolchain named in `lyrimuse-engine/go.mod`.

### 20.1 The cases against Lyrimuse's own two ends

```sh
cd lyrimuse-engine
go test -tags devtools -run 'TestPluginProtocol|TestPluginHostBinaryPassesProtocolConformance' -count=1 .
```

- `TestPluginProtocolCasesPlayOutFakeAgainstFake`: in every case both ends follow the script and check each other. It uses in-memory pipes: no process, no network, no real waiting.
- `TestPluginProtocolCasesPlayOutAgainstRealEngine`: the cases whose `subject` includes the engine, with Lyrimuse's real engine side on one end and a scripted plugin-host on the other.
- `TestPluginHostBinaryPassesProtocolConformance`: the cases whose `subject` includes the plugin-host, against the built `lyrimuse-plugin-host` executable, one process per case, started the way the engine starts it.
- `TestPluginProtocolCasesFollowTheProtocol`: the reference model checks every case.
- `TestPluginProtocolDeviationsAreCaught`, `TestPluginProtocolMissingAndTrailingLinesAreCaught`, `TestPluginProtocolModelCatchesBrokenScripts`: an end that deviates from the script, and a script that breaks the protocol, do fail.
- `TestPluginProtocolCatalogIsCoveredByCases`: for every method in the catalog there is a case that tests the end receiving it, and every error code and every `data` value is used by a case.
- `TestPluginProtocolDocMatchesCatalogAndCases`: the tables of this document agree with `protocol.json` and with the case directory.

### 20.2 Testing an external plugin-host

Any executable that speaks this protocol on stdin and stdout can be tested directly, without writing Go:

```sh
cd lyrimuse-engine
LYRIMUSE_PLUGIN_HOST_CMD="/path/to/my-plugin-host --flag" go test -tags devtools -run 'TestPluginProtocolExternalHost' -count=1 -v .
```

- It runs the cases whose `subject` is `host` or `both`. Each case starts one process, and the engine side follows the script.
- The command is split into arguments at whitespace.
- Non-default limits a case wants reported in the handshake (`fixture.config.host`) are passed in the environment variable `LYRIMUSE_PLUGIN_HOST_CONFIG`: a JSON object, or `null` when there are none.
- Clock steps wait in real time (the longest step in these cases is 500 milliseconds). The two cases with a script in an endless loop wait for the implementation's own execution time limit.
- The exit code of the process is checked against the case's `exitCode`.
- `LYRIMUSE_PLUGIN_HOST_CASES="lifecycle-,cancel-"` runs only the cases whose id starts with one of these prefixes.

### 20.3 Running the cases from another language

The case format doesn't depend on Go. To run the cases elsewhere: read a case, expand the fragments, implement the patterns of 19.3 (one function for sending, one for receiving), and walk the steps as in 19.2. The Go implementation is about a thousand lines in `pluginprotocolpattern_test.go`, `pluginprotocolcase_test.go` and `pluginprotocolwire_test.go` under `lyrimuse-engine/`, and can serve as a reference. The reference model is `pluginprotocolmodel_test.go`.

## 21. Methods and cases

How many cases list each method in `covers`, by category. This table and the case list in the appendix are generated by the tests; don't edit them by hand.

<!-- protocol-coverage:begin -->
| Method | Cases | By category |
|---|---|---|
| `initialize` | 18 | lifecycle 8, errors 1, concurrency 1, malformed 4, compat 4 |
| `plugin/load` | 16 | lifecycle 2, load 11, concurrency 1, compat 2 |
| `lyrics/search` | 141 | lifecycle 6, lyrics 23, errors 17, badresult 7, hostapi 4, cancel 7, concurrency 7, malformed 20, requery 30, correction 8, compat 4, runtime 8 |
| `lyrics/getLyrics` | 24 | lifecycle 1, load 1, lyrics 16, badresult 3, concurrency 1, malformed 1, requery 1 |
| `shutdown` | 21 | lifecycle 4, load 1, malformed 16 |
| `exit` | 8 | lifecycle 7, load 1 |
| `$/cancelRequest` | 12 | lifecycle 1, cancel 10, compat 1 |
| `host/fetch` | 103 | lifecycle 3, lyrics 26, errors 9, badresult 1, fetch 30, hostapi 2, cancel 5, concurrency 7, malformed 2, requery 10, correction 7, compat 1 |
| `host/match` | 4 | hostapi 3, malformed 1 |
| `host/storage.get` | 1 | hostapi 1 |
| `host/storage.set` | 3 | hostapi 2, malformed 1 |
| `host/storage.delete` | 1 | hostapi 1 |
| `host/storage.keys` | 2 | hostapi 1, concurrency 1 |
| `host/folder.list` | 4 | errors 1, hostapi 3 |
| `host/folder.read` | 4 | hostapi 4 |
| `host/settings.get` | 1 | hostapi 1 |
| `host/log` | 2 | hostapi 1, compat 1 |
| `$/heartbeat` | 1 | hostapi 1 |
<!-- protocol-coverage:end -->

Categories: `lifecycle` the lifecycle; `load` loading a script; `lyrics` the result shapes of the two calls; `errors` the error codes a script throws, and resource limits; `badresult` invalid results; `fetch` `host/fetch`; `hostapi` `host/match`, storage, logs and heartbeats; `cancel` cancellation and deadlines; `concurrency` concurrency and ids; `malformed` malformed messages; `requery` searching again with another spelling, and `externalIds`; `correction` the engine correction; `compat` forward compatibility; `runtime` what the runtime provides to scripts.

## Appendix: case list

"Tests" says which end a case can test with a real implementation. Each case file states its requirement in one sentence in `title`.

<!-- protocol-cases:begin -->
| Case | Tests | Methods |
|---|---|---|
| `badresult-getlyrics-not-object` | plugin-host | `lyrics/getLyrics` |
| `badresult-item-missing-id-engine` | engine | `lyrics/search` |
| `badresult-items-missing-engine` | engine | `lyrics/search` |
| `badresult-items-not-array-engine` | engine | `lyrics/search` |
| `badresult-lyrics-missing-engine` | engine | `lyrics/getLyrics` |
| `badresult-lyrics-wrong-types-engine` | engine | `lyrics/getLyrics` |
| `badresult-peripheral-fields-dropped-engine` | engine | `lyrics/search`, `host/fetch` |
| `badresult-search-not-array` | plugin-host | `lyrics/search` |
| `badresult-timeline-end-before-start-engine` | engine | `lyrics/search` |
| `badresult-words-unknown-format-engine` | engine | `lyrics/search` |
| `cancel-already-completed` | plugin-host | `$/cancelRequest`, `lyrics/search` |
| `cancel-deadline` | both | `$/cancelRequest`, `lyrics/search`, `host/fetch` |
| `cancel-fetch-after-cancel` | engine | `$/cancelRequest`, `host/fetch` |
| `cancel-grace-then-interrupt` | plugin-host | `$/cancelRequest`, `lyrics/search` |
| `cancel-host-cancels-finished-fetch` | engine | `$/cancelRequest`, `host/fetch` |
| `cancel-host-cancels-own-fetch` | both | `$/cancelRequest`, `host/fetch` |
| `cancel-host-reports-deadline` | engine | `lyrics/search` |
| `cancel-in-flight-with-pending-fetch` | both | `$/cancelRequest`, `lyrics/search`, `host/fetch` |
| `cancel-late-result` | engine | `$/cancelRequest`, `lyrics/search` |
| `cancel-unknown-id` | plugin-host | `$/cancelRequest` |
| `cancel-unresponsive-killed` | engine | `$/cancelRequest`, `lyrics/search` |
| `compat-folder-capability-unknown-to-host` | engine | `initialize`, `lyrics/search` |
| `compat-settings-capability-unknown-to-host` | engine | `initialize`, `lyrics/search` |
| `compat-unknown-fields-engine` | engine | `initialize`, `plugin/load`, `lyrics/search`, `host/fetch`, `host/log` |
| `compat-unknown-fields-host` | plugin-host | `initialize`, `plugin/load`, `lyrics/search`, `$/cancelRequest` |
| `concurrency-duplicate-in-flight-id` | plugin-host | `lyrics/search`, `host/fetch` |
| `concurrency-getlyrics-top3-out-of-order` | both | `lyrics/getLyrics`, `host/fetch`, `lyrics/search` |
| `concurrency-id-reuse-after-response` | plugin-host | `lyrics/search` |
| `concurrency-in-flight-calls-limit` | plugin-host | `lyrics/search`, `host/fetch` |
| `concurrency-in-flight-host-requests-limit` | engine | `host/fetch`, `host/storage.keys` |
| `concurrency-parallel-fetches-in-one-call` | both | `host/fetch` |
| `concurrency-string-ids-engine` | engine | `host/fetch`, `lyrics/search` |
| `concurrency-string-ids` | plugin-host | `lyrics/search`, `initialize`, `plugin/load` |
| `concurrency-two-tasks-interleaved` | both | `lyrics/search`, `host/fetch` |
| `correction-empty-after-404` | both | `lyrics/search`, `host/fetch` |
| `correction-empty-after-429` | both | `lyrics/search`, `host/fetch` |
| `correction-empty-after-5xx` | both | `lyrics/search`, `host/fetch` |
| `correction-empty-after-transport-failure` | both | `lyrics/search`, `host/fetch` |
| `correction-empty-without-requests` | both | `lyrics/search` |
| `correction-lyrics-despite-failures` | engine | `lyrics/search`, `host/fetch` |
| `correction-no-lyrics-without-answer` | engine | `lyrics/search`, `host/fetch` |
| `correction-not-found-without-answer` | engine | `lyrics/search`, `host/fetch` |
| `errors-auth-failed` | both | `lyrics/search`, `host/fetch` |
| `errors-bad-response` | both | `lyrics/search`, `host/fetch` |
| `errors-folder-not-declared-script-error` | both | `lyrics/search` |
| `errors-folder-not-set-needs-setup` | both | `lyrics/search`, `host/folder.list` |
| `errors-js-time-limit` | plugin-host | `lyrics/search` |
| `errors-memory-limit` | plugin-host | `lyrics/search` |
| `errors-needs-setup` | both | `lyrics/search`, `host/fetch` |
| `errors-not-found` | both | `lyrics/search`, `host/fetch` |
| `errors-rate-limited` | both | `lyrics/search`, `host/fetch` |
| `errors-result-too-large` | plugin-host | `lyrics/search`, `initialize` |
| `errors-script-exception` | both | `lyrics/search` |
| `errors-secret-not-set-needs-setup` | both | `lyrics/search`, `host/fetch` |
| `errors-skipped` | both | `lyrics/search`, `host/fetch` |
| `errors-unavailable` | both | `lyrics/search`, `host/fetch` |
| `errors-uncaught-after-throttled-engine` | engine | `lyrics/search`, `host/fetch` |
| `errors-unknown-code-engine` | engine | `lyrics/search` |
| `errors-unknown-code` | plugin-host | `lyrics/search` |
| `fetch-address-not-allowed` | engine | `host/fetch` |
| `fetch-after-call-finished` | engine | `host/fetch` |
| `fetch-budget-exhausted` | engine | `host/fetch` |
| `fetch-bytes-base64` | both | `host/fetch` |
| `fetch-cooldown-after-429` | both | `host/fetch` |
| `fetch-cooldown-after-quota-exhausted` | engine | `host/fetch` |
| `fetch-denied-host` | both | `host/fetch` |
| `fetch-forbidden-header` | both | `host/fetch` |
| `fetch-get-text` | both | `host/fetch` |
| `fetch-invalid-url` | engine | `host/fetch` |
| `fetch-network-failure` | both | `host/fetch` |
| `fetch-post-body-headers` | both | `host/fetch` |
| `fetch-rate-wait-exceeds-deadline` | engine | `host/fetch` |
| `fetch-redirect-follow` | both | `host/fetch` |
| `fetch-redirect-leaves-allowlist` | both | `host/fetch` |
| `fetch-redirect-manual` | both | `host/fetch` |
| `fetch-redirect-too-many` | both | `host/fetch` |
| `fetch-requests-per-call` | both | `host/fetch` |
| `fetch-response-exceeds-line` | engine | `host/fetch` |
| `fetch-response-headers` | both | `host/fetch` |
| `fetch-response-too-large` | both | `host/fetch` |
| `fetch-secret-dropped-on-cross-origin-redirect` | both | `host/fetch` |
| `fetch-secret-header` | both | `host/fetch` |
| `fetch-secret-in-body-denied` | both | `host/fetch` |
| `fetch-secret-in-url-denied` | both | `host/fetch` |
| `fetch-secret-not-set-denied` | both | `host/fetch` |
| `fetch-secret-plain-http-denied` | both | `host/fetch` |
| `fetch-secret-unknown-denied` | both | `host/fetch` |
| `fetch-timeout` | both | `host/fetch` |
| `fetch-unknown-call` | engine | `host/fetch` |
| `hostapi-folder-file-too-large` | both | `host/folder.read` |
| `hostapi-folder-list-read` | both | `host/folder.list`, `host/folder.read` |
| `hostapi-folder-name-not-allowed-denied` | both | `host/folder.read` |
| `hostapi-folder-not-offered` | both | `lyrics/search` |
| `hostapi-folder-not-set-denied` | both | `host/folder.list` |
| `hostapi-folder-requests-per-call-exhausted` | both | `host/folder.read` |
| `hostapi-folder-unavailable-denied` | both | `host/folder.list` |
| `hostapi-heartbeat` | engine | `$/heartbeat` |
| `hostapi-log-notification` | both | `host/log`, `host/fetch` |
| `hostapi-match-self-requery` | both | `host/match`, `host/fetch`, `lyrics/search` |
| `hostapi-match-too-many` | engine | `host/match` |
| `hostapi-match-verdicts` | engine | `host/match` |
| `hostapi-settings-get` | both | `host/settings.get` |
| `hostapi-settings-not-offered` | both | `lyrics/search` |
| `hostapi-storage-quota` | both | `host/storage.set` |
| `hostapi-storage-roundtrip` | both | `host/storage.set`, `host/storage.get`, `host/storage.keys`, `host/storage.delete` |
| `hostapi-unknown-host-method` | engine | `lyrics/search` |
| `lifecycle-call-before-load` | plugin-host | `lyrics/search`, `lyrics/getLyrics` |
| `lifecycle-duplicate-initialize` | plugin-host | `initialize` |
| `lifecycle-engine-eof-idle` | plugin-host | `initialize` |
| `lifecycle-engine-eof-in-flight` | plugin-host | `lyrics/search`, `host/fetch` |
| `lifecycle-exit-without-shutdown` | plugin-host | `exit` |
| `lifecycle-handshake-ok` | both | `initialize`, `plugin/load`, `shutdown`, `exit` |
| `lifecycle-host-crash-in-flight` | engine | `lyrics/search`, `host/fetch` |
| `lifecycle-notification-before-initialize` | plugin-host | `initialize`, `$/cancelRequest` |
| `lifecycle-request-after-shutdown` | plugin-host | `shutdown`, `exit`, `lyrics/search` |
| `lifecycle-request-before-initialize` | plugin-host | `initialize`, `plugin/load`, `lyrics/search`, `shutdown` |
| `lifecycle-shutdown-with-in-flight` | both | `shutdown`, `lyrics/search`, `host/fetch`, `exit` |
| `lifecycle-version-echo-wrong-engine` | engine | `initialize`, `exit` |
| `lifecycle-version-mismatch-engine` | engine | `initialize`, `exit` |
| `lifecycle-version-mismatch-host` | plugin-host | `initialize`, `exit` |
| `load-bad-exports` | plugin-host | `plugin/load` |
| `load-failure-engine` | engine | `plugin/load`, `shutdown`, `exit` |
| `load-getlyrics-not-exported` | plugin-host | `plugin/load`, `lyrics/getLyrics` |
| `load-ok-search-and-getlyrics` | both | `plugin/load` |
| `load-ok-search-only` | both | `plugin/load` |
| `load-retry-after-failure` | plugin-host | `plugin/load` |
| `load-syntax-error` | plugin-host | `plugin/load` |
| `load-top-level-throws` | plugin-host | `plugin/load` |
| `load-twice` | plugin-host | `plugin/load` |
| `load-unsupported-api-version` | plugin-host | `plugin/load` |
| `load-unsupported-media-type` | plugin-host | `plugin/load` |
| `lyrics-empty` | both | `lyrics/search`, `host/fetch` |
| `lyrics-get-empty` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-instrumental-not-top` | engine | `lyrics/getLyrics`, `lyrics/search`, `host/fetch` |
| `lyrics-get-instrumental` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-item-roundtrip` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-lines` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-no-lyrics-not-top` | engine | `lyrics/getLyrics`, `lyrics/search`, `host/fetch` |
| `lyrics-get-no-lyrics-top` | engine | `lyrics/getLyrics`, `lyrics/search`, `host/fetch` |
| `lyrics-get-not-found` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-one-fails-none-found` | engine | `lyrics/getLyrics`, `lyrics/search`, `host/fetch` |
| `lyrics-get-one-fails-others-kept` | engine | `lyrics/getLyrics`, `lyrics/search`, `host/fetch` |
| `lyrics-get-plain` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-words-lrc-a2` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-get-words-ttml` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `lyrics-inline-instrumental` | both | `lyrics/search`, `host/fetch` |
| `lyrics-inline-lines-with-extras` | both | `lyrics/search`, `host/fetch` |
| `lyrics-inline-lines-with-peripheral` | both | `lyrics/search`, `host/fetch` |
| `lyrics-inline-lines` | both | `lyrics/search`, `host/fetch` |
| `lyrics-inline-no-lyrics` | both | `lyrics/search`, `host/fetch` |
| `lyrics-inline-plain` | both | `lyrics/search`, `host/fetch` |
| `lyrics-inline-words-timeline` | both | `lyrics/search`, `host/fetch` |
| `lyrics-refetch-not-found` | both | `lyrics/getLyrics`, `host/fetch` |
| `lyrics-refetch-rate-limited` | both | `lyrics/getLyrics`, `host/fetch` |
| `lyrics-refetch-recorded-item` | both | `lyrics/getLyrics`, `host/fetch` |
| `lyrics-search-404-empty` | both | `lyrics/search`, `host/fetch` |
| `lyrics-search-only-inline` | both | `lyrics/search`, `host/fetch` |
| `malformed-batch-engine` | engine | `lyrics/search` |
| `malformed-batch-host` | plugin-host | `shutdown` |
| `malformed-framing-tolerance-engine` | engine | `lyrics/search` |
| `malformed-framing-tolerance-host` | plugin-host | `shutdown` |
| `malformed-id-fraction-engine` | engine | `lyrics/search` |
| `malformed-id-fraction-host` | plugin-host | `shutdown` |
| `malformed-id-null-engine` | engine | `lyrics/search` |
| `malformed-id-null-host` | plugin-host | `shutdown` |
| `malformed-invalid-utf8-engine` | engine | `lyrics/search` |
| `malformed-invalid-utf8-host` | plugin-host | `shutdown` |
| `malformed-line-too-long-before-handshake` | plugin-host | `initialize` |
| `malformed-line-too-long-engine` | engine | `initialize`, `lyrics/search` |
| `malformed-line-too-long-host` | plugin-host | `initialize` |
| `malformed-method-not-string-engine` | engine | `lyrics/search` |
| `malformed-method-not-string-host` | plugin-host | `shutdown` |
| `malformed-missing-jsonrpc-engine` | engine | `lyrics/search` |
| `malformed-missing-jsonrpc-host` | plugin-host | `shutdown` |
| `malformed-missing-params-engine` | engine | `host/fetch`, `host/match`, `host/storage.set` |
| `malformed-missing-params-host` | plugin-host | `lyrics/search`, `lyrics/getLyrics`, `initialize` |
| `malformed-not-a-message-engine` | engine | `lyrics/search` |
| `malformed-not-a-message-host` | plugin-host | `shutdown` |
| `malformed-not-json-engine` | engine | `lyrics/search` |
| `malformed-not-json-host` | plugin-host | `shutdown` |
| `malformed-not-object-engine` | engine | `lyrics/search` |
| `malformed-not-object-host` | plugin-host | `shutdown` |
| `malformed-notification-bad-params-engine` | engine | `lyrics/search` |
| `malformed-notification-bad-params-host` | plugin-host | `shutdown` |
| `malformed-null-id-error-engine` | engine | `lyrics/search` |
| `malformed-null-id-error-host` | plugin-host | `shutdown` |
| `malformed-params-array-engine` | engine | `lyrics/search` |
| `malformed-params-array-host` | plugin-host | `shutdown` |
| `malformed-response-result-and-error-engine` | engine | `lyrics/search` |
| `malformed-response-result-and-error-host` | plugin-host | `host/fetch`, `lyrics/search` |
| `malformed-response-unknown-id-engine` | engine | `lyrics/search` |
| `malformed-response-unknown-id-host` | plugin-host | `shutdown` |
| `malformed-unknown-method-engine` | engine | `lyrics/search` |
| `malformed-unknown-method-host` | plugin-host | `shutdown` |
| `malformed-unknown-notification-engine` | engine | `lyrics/search` |
| `malformed-unknown-notification-host` | plugin-host | `shutdown` |
| `requery-external-ids-declared` | both | `lyrics/search` |
| `requery-external-ids-malformed-dropped` | engine | `lyrics/search` |
| `requery-external-ids-more-keys` | both | `lyrics/search` |
| `requery-external-ids-not-declared` | both | `lyrics/search` |
| `requery-external-ids-not-for-background` | engine | `lyrics/search` |
| `requery-external-ids-not-for-manual` | engine | `lyrics/search` |
| `requery-external-ids-not-for-rewritten` | engine | `lyrics/search` |
| `requery-external-ids-queue` | engine | `lyrics/search` |
| `requery-host-driven-all-attempts` | both | `lyrics/search`, `host/fetch` |
| `requery-host-driven-second-attempt` | both | `lyrics/search`, `host/fetch` |
| `requery-isrc-known` | both | `lyrics/search` |
| `requery-isrc-malformed-dropped` | engine | `lyrics/search` |
| `requery-isrc-other-recording-gated` | both | `lyrics/search`, `host/fetch` |
| `requery-isrc-same-recording-accepted` | both | `lyrics/search`, `host/fetch` |
| `requery-isrc-unknown` | both | `lyrics/search` |
| `requery-no-requery-after-failure` | engine | `lyrics/search`, `host/fetch` |
| `requery-peer-ids-declared` | both | `lyrics/search` |
| `requery-peer-ids-malformed-dropped` | engine | `lyrics/search` |
| `requery-peer-ids-not-declared` | both | `lyrics/search` |
| `requery-peer-ids-not-for-background` | engine | `lyrics/search` |
| `requery-peer-ids-not-for-manual` | engine | `lyrics/search` |
| `requery-peer-ids-not-for-rewritten` | engine | `lyrics/search` |
| `requery-peer-ids-queue` | engine | `lyrics/search` |
| `requery-rate-limited-retry-same-attempt` | engine | `lyrics/search`, `host/fetch` |
| `requery-self-single-attempt` | engine | `lyrics/search`, `host/fetch` |
| `requery-song-language-every-call` | both | `lyrics/search`, `lyrics/getLyrics`, `host/fetch` |
| `requery-song-language-known` | both | `lyrics/search` |
| `requery-song-language-unknown` | both | `lyrics/search` |
| `requery-stops-when-rate-limited` | engine | `lyrics/search`, `host/fetch` |
| `requery-stops-when-throttled` | engine | `lyrics/search`, `host/fetch` |
| `runtime-crypto-aes` | plugin-host | `lyrics/search` |
| `runtime-crypto-digest` | plugin-host | `lyrics/search` |
| `runtime-crypto-hmac` | plugin-host | `lyrics/search` |
| `runtime-crypto-random` | plugin-host | `lyrics/search` |
| `runtime-text-decoder` | plugin-host | `lyrics/search` |
| `runtime-xml-parse` | plugin-host | `lyrics/search` |
| `runtime-xml-refused` | plugin-host | `lyrics/search` |
| `runtime-zlib-inflate` | plugin-host | `lyrics/search` |
<!-- protocol-cases:end -->
