# Writing a Custom Lyrics Source

***English** · [简体中文](README.zh-CN.md)*

A custom lyrics source is one JavaScript file that tells Lyrimuse how to ask a server for lyrics. You add the file yourself in **Settings › Labs › Custom Lyrics Sources**, and from then on Lyrimuse asks it alongside the built-in sources.

This guide is for people who want to write such a script for a server they run themselves.

> **Experimental.** The script interface is version `0.1` and may change between Lyrimuse versions. See [Experimental status](#experimental-status).

## Example scripts and scope of support

- The repository includes two scripts, both in [`examples/lyric-plugins`](../../examples/lyric-plugins):
  - [`self-hosted.js`](../../examples/lyric-plugins/self-hosted.js): a template for a server you run yourself. Start from this one.
  - [`lrclib.js`](../../examples/lyric-plugins/lrclib.js): a source for [LRCLIB](https://lrclib.net)'s public API, as a complete worked example.
- Any other script is chosen and added by the person who uses it. Lyrimuse doesn't review these scripts and doesn't provide a script catalog.
- Before you write or add a script, make sure you're allowed to use the service it talks to.
- Reports of problems with the script runtime itself are welcome. Please reproduce them with the two scripts above or a minimal script that talks only to a server you control. Scripts for a particular service are outside the scope of this project's support.

## What to declare

Everything a script asks for is declared in the [manifest](#the-manifest) at the top of the file. Find your case:

- **Every script**: the six fields `id`, `name`, `version`, `apiVersion`, `hosts` and `provides`. See [The manifest](#the-manifest).
- **The server address or an access token differs from user to user**: declare `settings`, and the user fills them in inside Lyrimuse. See [Settings](#settings).
- **The lyrics are files in a folder on the user's Mac**: declare `folder`. See [Reading a folder](#reading-a-folder).
- **The server can find a song directly from a track ID or an ISRC**: declare `externalIds`, `peerIds` or `isrcLookup`. See [Track IDs](#track-ids), [IDs found by other sources](#ids-found-by-other-sources) and [ISRC](#isrc).
- **You publish the script for other people**: set `updateURL` and `publicKey`. See [Publishing and updates](#publishing-and-updates) and [Signing updates](#signing-updates).

## Five-minute start

You need Lyrimuse installed and Python 3 (it ships with the Xcode command line tools). The steps use the template and the small server that sits next to it.

**1. Start the example server.** It serves two made-up songs from a folder of `.lrc` and `.txt` files.

```sh
cd examples/lyric-plugins
python3 self-hosted-server/server.py
```

**2. Check the script.** In a second terminal, in the same folder:

```sh
ENGINE=/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine
"$ENGINE" plugin-validate self-hosted.js
```

It prints a JSON report. `"ok": true` with empty `errors` and `warnings` means the manifest is valid and the script loads.

**3. Ask it for a song.**

```sh
"$ENGINE" plugin-test self-hosted.js --title "Paper Lanterns" --artist "Lyrimuse Test Band" --duration 214
```

The part of the report to look at first:

```json
{
  "ok": true,
  "outcome": { "status": "FOUND", "corrected": false },
  "picked": { "id": "1", "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 214 },
  "lyrics": { "synced": true, "plain": false, "lines": 8 }
}
```

Stop the server and run it again: the outcome becomes `UNAVAILABLE`.

**4. Make it yours.** Open `self-hosted.js` and change three things in the manifest: the entry in `"hosts"`, `"id"` and `"name"`. The server address and the access token aren't in the file. The template declares them as [settings](#settings), and you fill them in after adding the source.

**5. Add it to Lyrimuse.**

- Open Settings › Labs and click **Custom Lyrics Sources**. On the page that opens, click **Choose File…** (once you have sources, it's under **Add…**) and pick the `.js` file.
- Lyrimuse shows what this script declares: "This script will access the following hosts", its name and version, its Lyrics Types, the Settings it declares, and a Checksum. A script that declares more is shown with more; [The manifest](#the-manifest) has the full list. Tick the acknowledgment and click **Add**.
- Then click the source in the list, fill in its settings, and **Test** it with a song title: that runs the same lookup as step 3.
- Once added, it appears next to the built-in sources under Settings › Lyrics › Source; checking it there turns it on.

Adding a script from a URL, updating it and signing it are covered in [Publishing and updates](#publishing-and-updates).

## The shape of a script

A script is one UTF-8 `.js` file of at most 512 KB. It starts with a manifest comment and exports an object with a `lyrics` namespace. This is the smallest script that works against the example server:

```js
/* @lyrimuse-plugin
{
  "id": "com.example.minimal",
  "name": "Minimal Example",
  "version": "1.0.0",
  "apiVersion": "0.1",
  "hosts": ["http://127.0.0.1:8765"],
  "provides": ["line"]
}
*/

module.exports = {
  lyrics: {
    async search(q, ctx) {
      const res = await ctx.fetch("http://127.0.0.1:8765/api/search", {
        query: { track_name: q.search.title, artist_name: q.search.artist },
        responseType: "json",
      });
      return res.body.map((record) => ({
        id: String(record.id),
        title: record.trackName,
        artist: record.artistName,
        durationSecs: record.duration,
        lyrics: { lines: record.syncedLyrics },
      }));
    },
  },
};
```

- Use CommonJS (`module.exports`). ES module syntax (`export default`) is a syntax error.
- `lyrics.search` is required. `lyrics.getLyrics` is optional: leave it out when search results already carry the lyrics, as here.
- This script has no error handling. When the server is down, the lookup ends as a script error. [Errors](#errors) shows how to report failures properly; the template already does.

## The manifest

The file must begin with a comment that opens with `/* @lyrimuse-plugin` and holds one JSON object. Only whitespace may come before it. The comment ends at the first `*/`, so the JSON can't contain that sequence.

Only the six fields marked "yes" in the table are required. A manifest with just those looks like this; it is the one the script in [The shape of a script](#the-shape-of-a-script) uses:

```js
/* @lyrimuse-plugin
{
  "id": "com.example.minimal",
  "name": "Minimal Example",
  "version": "1.0.0",
  "apiVersion": "0.1",
  "hosts": ["http://127.0.0.1:8765"],
  "provides": ["line"]
}
*/
```

| Field | Required | What it is |
|---|---|---|
| `id` | yes | A lowercase reverse-domain name of your own, such as `com.example.my-lyrics-server`: letters, digits and hyphens, at least two parts, at most 100 characters. It identifies the source on this Mac: adding a file with the same `id` updates it |
| `name` | yes | The name shown in Lyrimuse, 1 to 80 characters |
| `version` | yes | The script's own version, as semver (`1.2.0`). After an update that changes the major version, Lyrimuse asks the source once more for the songs it had no lyrics for |
| `apiVersion` | yes | The script interface the file is written for. It must be the string `"0.1"` |
| `hosts` | yes | The hosts the script may reach, 1 to 32 entries. See [Hosts](#hosts) |
| `provides` | yes | What the source can return, shown as Lyrics Types when you add it. A non-empty list of `word`, `line`, `plain`, `translation`, `romanization`, `instrumental`, `background`, `duet`, `songwriters` |
| `minLyrimuse` | no | The oldest Lyrimuse version the script works with, as semver. An older Lyrimuse refuses to add it |
| `author`, `description`, `homepage` | no | Shown only on this Mac. At most 500 bytes each; `homepage` is an http(s) URL |
| `rounds` | no | `"all"` (default): the source is asked whenever Lyrimuse looks for lyrics, including background work such as re-checking songs without lyrics. `"onDemand"`: only for the song that's playing, the songs queued after it, and searches you start yourself; choose it when the service shouldn't be queried in bulk |
| `requery` | no | Who searches again when nothing you returned passes the checks: with `"host"` (default) Lyrimuse calls `search` again with another spelling, with `"self"` the script decides. See [Searching again](#searching-again) |
| `isrcLookup` | no | `true`: the script can find a recording directly from `query.isrc`, and Lyrimuse may ask it once more with an ISRC it learned during the lookup. `false` by default. See [ISRC](#isrc) |
| `lyricsRevision` | no | A whole number from 1 to 1000000. Raise it when the script starts returning more for a song it already served, such as background vocals or songwriters; Lyrimuse then calls `getLyrics` once more for those songs. See [Fetching an item again](#fetching-an-item-again) |
| `limits` | no | See [Limits](#limits-timeouts-and-cooldown) |
| `probe` | no | A song this source is known to have: `title` and `artist`, optionally `album` and `durationSecs`. Lyrimuse uses it when it checks whether its sources are reachable. Give one when your server only covers part of the world's music |
| `updateURL` | no | Where Lyrimuse looks for a newer version of the script: an `https://` URL on one of `hosts`, or on the host the script was added from. See [Updating](#updating) |
| `publicKey` | no | An Ed25519 public key, as the 32 raw bytes in standard base64 (44 characters). A script that declares one must end with a signature line, and Lyrimuse then accepts an update of this source only when it is signed with the same key. See [Signing updates](#signing-updates) |
| `externalIds` | no | The track IDs from the player that the script wants to receive, as a list of keys. [Track IDs](#track-ids) has the keys. A key Lyrimuse doesn't know produces a warning and is ignored |
| `peerIds` | no | The track IDs found by other lyrics sources that the script wants to receive, as a list of keys. [IDs found by other sources](#ids-found-by-other-sources) has the keys. A key Lyrimuse doesn't know produces a warning and is ignored |
| `settings` | no | Settings the user fills in for the source, at most 8: text values the script can read, and credentials it can only send. See [Settings](#settings) |
| `folder` | no | Declares that the source reads lyrics files from a folder the user chooses. See [Reading a folder](#reading-a-folder) |

Fields Lyrimuse doesn't know produce a warning and are ignored.

`plugin-validate` also compares `provides` with the code. If the manifest declares `plain` but the word `plain` never appears in the script, you get a `provides_unbacked` warning.

**What Lyrimuse lists when the script is added.** In this order:

| What is listed | When |
|---|---|
| "This script will access the following hosts" | Always. Plain http entries are marked Unencrypted Connection, hosts on this Mac or the local network are marked This Mac or local network |
| The name and version | Always |
| Author | When `author` is set |
| Lyrics Types | Always |
| When Used | When `rounds` is `"onDemand"` |
| Track IDs | When `externalIds` is declared |
| IDs from Other Sources | When `peerIds` is declared |
| Settings | When `settings` is declared |
| Folder | When `folder` is declared |
| Limits | When one is declared above its default |
| Signature | When `publicKey` is declared |
| Checksum | Always. The first and last four digits of the file's SHA-256, which match `sha256` in the `plugin-validate` report |

**Every field in one file.** Saved as a `.js` file, the file below passes `plugin-validate`. A real script needs far fewer fields. Because it declares a `publicKey`, it ends with a signature line, and any change to the file means signing it again. See [Signing updates](#signing-updates).

```js
/* @lyrimuse-plugin
{
  "id": "com.example.my-lyrics-server",
  "name": "My Lyrics Server",
  "version": "1.2.0",
  "apiVersion": "0.1",
  "minLyrimuse": "1.15.0",
  "author": "Your Name",
  "description": "Lyrics from a server I run myself",
  "homepage": "https://lyrics.example.com",
  "hosts": ["lyrics.example.com", "*.cdn.example.com", "http://127.0.0.1:8765"],
  "provides": ["line", "plain", "instrumental"],
  "rounds": "onDemand",
  "requery": "host",
  "isrcLookup": true,
  "lyricsRevision": 2,
  "limits": { "fetchTop": 2, "maxRequestsPerCall": 4, "maxResponseBytes": 1048576, "ratePerSec": 0.5 },
  "probe": { "title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "album": "Fixtures", "durationSecs": 214 },
  "updateURL": "https://lyrics.example.com/my-lyrics-server.js",
  "publicKey": "pcnkUCdbMzOUpb8ezGx1AOqykHh3nX+5djG2eXVi/h4=",
  "externalIds": ["appleMusic", "spotify"],
  "peerIds": ["netease"],
  "settings": [
    { "name": "server", "type": "text", "label": "Server address", "placeholder": "https://lyrics.example.com", "required": true },
    { "name": "token", "type": "secret", "label": "Access token", "description": "From your server's admin page" }
  ],
  "folder": { "description": "The folder with your .lrc files" }
}
*/

module.exports = { lyrics: { async search() { return []; } } };
// @lyrimuse-signature ed25519:2WbK+2qRxBeqQv0ud9ZsIZ0Bv4dxfnBRP0RYdRp03k43Go4XbxxIgGK+7aUB81Or3eCmuAKl4T4yXMOBYWifCA==
```

### Hosts

A script can only reach the scheme, host and port combinations listed in `hosts`. Everything else is refused before a request is sent.

| Entry | Allows |
|---|---|
| `"lyrics.example.com"` | `https://lyrics.example.com` on port 443 |
| `"lyrics.example.com:8443"` | https on port 8443 |
| `"http://lyrics.example.com"` | Plain http on port 80. Shown as an unencrypted connection when the script is added |
| `"*.example.com"` | https on any host one level below `example.com`: `a.example.com`, but not `example.com` and not `a.b.example.com` |
| `"http://127.0.0.1:8765"` | A server on this Mac |
| `"http://192.168.1.20:8080"`, `"https://nas.local:8443"` | A server on your local network |

- Without a scheme, the entry means https. Plain http has to be written out.
- **A host on this Mac or your local network must name its port.** That covers `localhost`, names ending in `.local` or `.localhost`, and loopback, private and link-local IP addresses. Write IPv6 addresses in brackets: `"http://[::1]:8765"`.
- A wildcard is `*.` followed by a domain of at least two parts. `*` and `*.com` are refused.
- `localhost` and `127.0.0.1` are different hosts. Use the same spelling in `hosts` and in the URL you fetch.
- A host declared as public must not resolve to a local or private address, and a host declared as local must not resolve to a public one. This is checked when the connection is made.
- Redirects are followed only while every hop stays inside `hosts`.

## `lyrics.search(query, ctx)`

Called to find candidates for one song. It returns (a promise for) an array of [items](#items). An empty array means "this server has no such song".

### `query`

| Field | Type | What it is |
|---|---|---|
| `title`, `artist`, `album` | string | The song's tags as the player reports them. `artist` and `album` may be empty |
| `durationSecs` | number | Length in seconds. `0` when unknown |
| `cleanTitle` | string | `title` without bracketed parts such as "(Remastered 2011)" |
| `primaryArtist` | string | The first credited artist |
| `artists` | string[] | All credited artists, split |
| `search` | `{ title, artist }` | **The words to search with on this call.** `artist` may be an empty string |
| `attempt` | `{ index, count, variant }` | Which call this is within the lookup: `index` starts at 1, `count` is how many there can be, `variant` names the spelling in `search`. See [Searching again](#searching-again) |
| `round` | string | Why Lyrimuse is asking: `"playing"`, `"queue"`, `"manual"` or `"background"`. Treat an unknown value as `"background"` |
| `uiLanguage` | string | The app's interface language (BCP 47) |
| `translationTarget` | string, optional | The language the user wants translations in |
| `isrc` | string, optional | The recording's ISRC, when Lyrimuse knows it. See [ISRC](#isrc) |
| `externalIds` | object, optional | The track IDs the player reported for this song, under the keys the manifest declares in `externalIds`. Sent only for the playing song and the songs queued after it. See [Track IDs](#track-ids) |
| `peerIds` | object, optional | The track IDs other lyrics sources found for this song during this lookup, under the keys the manifest declares in `peerIds`. Sent in the same lookups as `externalIds`. See [IDs found by other sources](#ids-found-by-other-sources) |
| `language` | string, optional | The language the song is sung in, when Lyrimuse already knows it: `cmn` (Mandarin), `yue` (Cantonese) or `nan` (Hokkien). It is sent only when Lyrimuse looks up again a song it already has lyrics for and has identified as one of these three. A song's first lookup never has it, and neither does `plugin-test`. Don't rely on it |

Apart from the two kinds of track IDs a script declares, a script is never told which player is in use and never receives file paths, accounts or any identifier of the Mac. What it does receive can still point to the player: the kind of track ID the player reported, and an ISRC, because Lyrimuse gets one from the player only with Spotify and Amazon Music.

### Track IDs

When the player reports an ID for the song, a script can receive it and fetch the song directly instead of searching by name. List the keys you want in the manifest's `externalIds`. When the script is added, a Track IDs row shows those keys; a script that doesn't declare the field never receives an ID.

| Key | What it is | Present when |
|---|---|---|
| `appleMusic` | The song's track ID in the Apple Music catalog (digits) | The song plays in Apple Music from its catalog and Lyrimuse has checked the ID against the catalog. A file imported into the library has none. The check takes a few seconds after a song starts, so a song's first lookup often comes without it |
| `spotify` | The Spotify track ID (22 letters and digits) | The song plays in Spotify |
| `youtube` | The YouTube video ID (11 characters) | The song plays in a YouTube Music client that reports the ID |
| `netease` | The NetEase Cloud Music song ID (digits) | The song plays in the NetEase Cloud Music app and is found in the app's play queue on this Mac |
| `qqMusic` | The QQ Music `songmid` | The song plays in the QQ Music app and is found in the app's play queue on this Mac |
| `amazonMusic` | The Amazon Music ASIN (10 uppercase letters and digits) | The song plays in Amazon Music and the playing track has been identified. Songs queued after it have none |
| `sodaMusic` | The Soda Music track ID (digits) | The song plays in the Soda Music app and is found in the app's data on this Mac |
| `kugou` | The Kugou Music song ID (digits) | The song plays in the Kugou Music app and the playing track is found in the app's play queue on this Mac |
| `kuwo` | The Kuwo Music song ID (digits) | The song plays in the Kuwo Music app and the app has stored lyrics for it on this Mac, or it plays in Bodian Music |
| `kkbox` | The KKBOX track ID | The song plays in the KKBOX app and the app's cache on this Mac has the song's details |

- `query.externalIds` holds only keys you declared, and of those only the ones Lyrimuse knows for this song at that moment. When it knows none, the field is absent. Keep searching by name as the fallback.
- IDs are sent only when Lyrimuse looks up the playing song, or a song queued after it, under the tags the player reports (`round` is `"playing"` or `"queue"`). They are never sent for background work, for searches the user starts, for the **Test** button, or when Lyrimuse repeats a lookup under another artist name or title: after such a change the ID may belong to a different recording.
- The IDs in this field come from the player only. IDs found by other lyrics sources travel in another field, see [IDs found by other sources](#ids-found-by-other-sources). Track IDs in what a script returns are ignored.
- An ID that doesn't have the shape in the table isn't sent.
- A track ID tells your server what the user listens to and on which service. Declare a key only if the server uses it.
- `plugin-test` has no player. Give `--external-id <key>=<id>` (repeatable) to try a key; only keys the manifest declares reach the script. An ID that doesn't have the shape in the table is reported as a usage error.

### IDs found by other sources

Lyrimuse asks several lyrics sources at once when it looks up a song. Some of them, after finding the song in their own catalog, tell Lyrimuse the song's track ID in that catalog. A script that lists the keys it wants in the manifest's `peerIds` receives these IDs in `query.peerIds` and can fetch the song directly by ID. When the script is added, an IDs from Other Sources row shows those keys; a script that doesn't declare the field receives none, and the timing of its lookups stays exactly as before.

| Key | What it is |
|---|---|
| `netease` | The NetEase Cloud Music song ID (digits) |
| `qqMusic` | The QQ Music `songmid` |

- **This is not `externalIds`.** `externalIds` come from the player and belong to the recording that is playing. `peerIds` were found by another source searching by title and artist, and now and then belong to another recording of the same title. Lyrimuse only passes on IDs whose duration agrees with the song. When you fetch lyrics with one, fill the item with the title, artist and duration the catalog has on record, so Lyrimuse can check it as usual.
- **There is a short wait.** For a script that declares `peerIds`, Lyrimuse waits for those sources to report an ID before it calls `search`, for at most 3 seconds, and the wait counts toward the lookup's time limit. A key that hasn't been reported by then is absent this time. If the source is switched off by the user, cooling down, or didn't find the song, there is nothing to wait for and the key is absent.
- `query.peerIds` holds only keys you declared, and of those only the ones reported in this lookup. When there are none, the field is absent. Keep searching by name as the fallback.
- It is sent in the same lookups as `externalIds`: only when Lyrimuse looks up the playing song, or a song queued after it, under the tags the player reports. It is never sent for background work, for searches the user starts, for the **Test** button, or when Lyrimuse repeats a lookup under another artist name or title.
- An ID that doesn't have the shape in the table isn't sent. Track IDs a script returns aren't passed on to other sources.
- These IDs tell your server what the user listens to. Declare a key only if the server uses it.
- In `plugin-test`, give `--peer-id <key>=<id>` (repeatable); only keys the manifest declares reach the script. An ID that doesn't have the shape in the table is reported as a usage error.

### ISRC

An ISRC is the international standard code of a recording: the same recording has the same code in every catalog. When Lyrimuse knows the song's ISRC it puts it in `query.isrc`: 12 uppercase letters and digits without hyphens, such as `QZES12600001`. This field needs no declaration.

- **When it is present**: when the player reports the song's ISRC, which only Spotify and Amazon Music do, so an ISRC can also tell your server which service the song is playing on; or when the manifest says `"isrcLookup": true` and Lyrimuse asks once more with an ISRC it learned during the lookup. Most queries come without it, so keep searching by name as the fallback.
- **How to use it**: if the server can look up by ISRC, try that first and return the track as an ordinary item, with the item's `isrc` set to the code the server has on record.
- **Checks**: when an item's `isrc` equals `query.isrc`, Lyrimuse accepts it as this recording. Title, artist and version are no longer compared; the duration still is. This is how an item passes when the server lists the recording under a title in another script.
- **`isrcLookup`**: declare it only if the server really looks up by ISRC. With it, when earlier lookups returned nothing usable and Lyrimuse learned the song's ISRC along the way, it asks this source once more with that ISRC. For a script that doesn't read `query.isrc`, the extra call just repeats the same search. That extra call comes without `query.externalIds`.
- In `plugin-test`, give `--isrc <code>`.

### Items

An item describes one track on your server:

```js
({
  id: "101",
  title: "Paper Lanterns",
  artist: "Lyrimuse Test Band",
  album: "Fixtures",
  durationSecs: 214,
  hasSynced: true,
  lyrics: { lines: "[00:12.00]Paper lanterns in the rain\n[00:17.50]Drifting slowly down the lane\n[00:23.25]Every light a small refrain\n" },
})
```

| Field | Required | What it is |
|---|---|---|
| `id` | yes | A non-empty string of your choosing. A number is not accepted: write `String(record.id)` |
| `title` | yes | A non-empty string |
| `artist` | yes | A string. May be empty |
| `album` | no | A string |
| `durationSecs` | no | A number greater than 0 |
| `isrc` | no | A string. An item whose `isrc` equals `query.isrc` passes the checks as the same recording, see [ISRC](#isrc) |
| `language` | no | The language the song is sung in. See the note below |
| `hasSynced` | no | A boolean. Set it only when the search response already says whether the track has synced lyrics. Items with `false` are used only when no other item passes the checks |
| `lyrics` | no | A [lyrics result](#the-lyrics-result). Set it when the search response already carries the lyrics; Lyrimuse then doesn't call `getLyrics` for this item |

- An item without a valid `id`, `title` or `artist` is dropped. An optional field of the wrong type is ignored.
- At most 50 items are read, in the order you return them. Order matters: put the best guess first.
- You can add fields of your own. They come back unchanged in `getLyrics`. An item may be at most 64 KB, not counting `lyrics`.
- **`language`**: Lyrimuse uses it for one thing only, telling the Mandarin and Cantonese versions of a song apart. `cmn`, `zh-cmn` and `zh-Hans` count as Mandarin; `yue` and `zh-yue` count as Cantonese. Every other value, including plain `zh` and `zh-Hant`, is treated as not given.

### What Lyrimuse does with the items

Lyrimuse decides which item is the right song. A script can't bypass these checks; it only supplies candidates.

1. **Checks.** Each item is compared with the song being looked up. The first check that fails is reported as the item's `reason` in `plugin-test`:
   - `title`: the titles must be the same, give or take case, punctuation and a bracketed suffix. A title that merely contains the other doesn't pass.
   - `artist`: the artist must match one of the song's credited artists. If the name is written differently (another script, a translated name), the item still passes when the title and album agree and the durations are nearly identical.
   - `version`: markers such as live, remix, acoustic or instrumental in the title or album must not contradict the song.
   - `language`: compared only when both sides are known. In this version Lyrimuse doesn't bring the song's language to this check, so no item fails it; an item's `language` is used later, when Lyrimuse tells the Mandarin and Cantonese versions apart among the lyrics its sources returned.
   - `duration`: when both durations are known, they may differ by at most 8 seconds and at most 25%.

   When `query.isrc` is present and an item's `isrc` equals it, `title`, `artist` and `version` aren't compared. See [ISRC](#isrc).
2. **Fetch.** Of the items that pass, Lyrimuse takes the first `fetchTop` (3 by default). Items with `hasSynced: false` are set aside and used only when no other item passes. For those without `lyrics` it calls `getLyrics`, all at once.
3. **Pick.** The first item with synced lyrics wins. If none has any, the first one with plain lyrics. If there are no lyrics at all and the *first* item is marked `instrumental` or `noLyrics`, that becomes the answer.

Fill in `album` and `durationSecs` whenever your server knows them. They let more of the right items through and keep other versions of the song out.

### Searching again

With `"requery": "host"` (the default), when nothing from a call passes the checks, Lyrimuse calls `search` again with other words in `query.search`, up to four calls per lookup:

| `attempt.variant` | `search.title` | `search.artist` |
|---|---|---|
| `primary` | `cleanTitle` | `primaryArtist` |
| `titleOnly` | `cleanTitle` | empty |
| `rawTitle` | `title` | empty |
| `normalized` | The title after Lyrimuse's own normalization, for example Traditional Chinese converted to Simplified | The first artist, normalized the same way |

Variants that would repeat an earlier call are skipped, so most lookups take one or two calls. A call that fails with an error isn't retried with another spelling. If you simply build the request from `query.search`, you don't have to think about any of this.

Separately, when no source has anything usable, Lyrimuse may start the lookup over with another name for the artist or the title, such as an alias or the title in its original language. The script then gets a new `query`, with `attempt.index` back at 1. `plugin-test` doesn't do this: it runs one lookup with the tags you give it.

With `"requery": "self"`, `search` is called once per lookup and the script decides. `ctx.match(items)` tells you which items would pass the checks:

```js
async search(q, ctx) {
  let items = await searchServer(ctx, q.cleanTitle, q.primaryArtist);
  const verdicts = await ctx.match(items);
  if (!verdicts.some((verdict) => verdict.accepted)) {
    items = await searchServer(ctx, q.cleanTitle, "");
  }
  return items;
}
```

Each verdict is `{ item, accepted, reason }`, with `reason` set to the check that failed. `ctx.match` is advice: the items you return are checked again.

## `lyrics.getLyrics(item, ctx)`

Called for an item that passed the checks and came without `lyrics`. `item` is the object `search` returned, with your own fields intact. It returns (a promise for) a [lyrics result](#the-lyrics-result).

```js
async search(q, ctx) {
  const res = await ctx.fetch(SERVER + "/api/search", {
    query: { track_name: q.search.title, artist_name: q.search.artist },
    responseType: "json",
  });
  return res.body.map((record) => ({
    id: String(record.id),
    title: record.trackName,
    artist: record.artistName,
    album: record.albumName,
    durationSecs: record.duration,
  }));
},

async getLyrics(item, ctx) {
  const res = await ctx.fetch(SERVER + "/api/get/" + encodeURIComponent(item.id), { responseType: "json" });
  if (res.status === 404) throw ctx.error("NOT_FOUND");
  return { lines: res.body.syncedLyrics || undefined, plain: res.body.plainLyrics || undefined };
}
```

- `ctx.query` is the query of the `search` call the item came from. [Fetching an item again](#fetching-an-item-again) is the one exception.
- Several `getLyrics` calls for one lookup run at the same time. If one fails and another returns lyrics, the lyrics are used.
- When the script has no `getLyrics`, items without `lyrics` are dropped.

### Fetching an item again

When the manifest has `lyricsRevision` and the lyrics Lyrimuse chose for a song came from a `getLyrics` call of this script, Lyrimuse keeps that item with the song. The next time the song is played while the manifest's `lyricsRevision` is higher than the number kept, Lyrimuse calls `getLyrics` with that item once more. `search` isn't called. The same happens once after Lyrimuse changes the way it reads background vocals.

- **What is used from the answer**: background vocals and `songwriters`. The lyrics on screen stay as they are, and background vocals are added only when they line up with those lines. Nothing else in the answer is used, but the answer still has to contain lyrics, or it counts as nothing fetched.
- **`item`** is the object the script returned at the time, your own fields included. Keep in it what `getLyrics` needs later; a short-lived token stored in the item will have expired.
- **`ctx.query`** is rebuilt from the song: `round` is `"background"`, `attempt` is 1 of 1, and there are no `externalIds` or `peerIds`.
- It happens one song at a time, when that song is played, never as a batch. The call counts toward the source's request limits like any other, and isn't made while the source is cooling down, switched off or removed. After a call that fails, Lyrimuse tries again when the song is played after its next launch.
- No item is kept, so there is nothing to fetch again, when the item came with `lyrics` in the search result, when the item without `lyrics` is larger than 4 KB, or when the manifest had no `lyricsRevision` at the time. Nothing is fetched again either once the user has edited the song's lyrics by hand or marked it as instrumental.

### The lyrics result

A plain object. Every field is optional, and a field of the wrong type is ignored on its own.

| Field | Type | What it is |
|---|---|---|
| `lines` | string | Line-synced lyrics as LRC text: `[mm:ss.xx]` in front of each line. **At least three timed lines** (with three different times, and at least half of the lines timed), otherwise it doesn't count as synced |
| `plain` | string | Unsynced lyrics, one line per line |
| `words` | object | Word-synced lyrics. See below |
| `translation` | `{ lang, lrc }` | A translation as LRC text, with the same timestamps as the original lines. `lang` is a BCP 47 tag |
| `romanization` | `{ lrc }` | A romanization as LRC text |
| `instrumental` | boolean | The track has no vocals |
| `noLyrics` | boolean | The server knows the track but has no lyrics for it |
| `songwriters` | string[] | Writer credits |
| `pageURL` | string | The page for this track, or for these lyrics, on your server. Lyrimuse shows it as a link next to your source's name while these lyrics are in use |
| `coverURL` | string | The track's cover art. Lyrimuse uses it when it has no cover of its own for the track, or when the cover the player provides is small and yours is a sharper copy of the same picture |
| `canonicalArtist` | string | How your server writes this artist's name, for a track by a single artist. Lyrimuse uses it only when it has found no standard name for the artist by other means |

Synced lyrics with a translation:

```js
({
  lines: "[00:12.00]Paper lanterns in the rain\n[00:17.50]Drifting slowly down the lane\n[00:23.25]Every light a small refrain\n",
  translation: { lang: "zh-Hans", lrc: "[00:12.00]雨中的纸灯笼\n[00:17.50]沿着小巷慢慢漂\n[00:23.25]每盏灯是一句小小的副歌\n" },
  songwriters: ["A. Writer"],
})
```

A result with nothing usable in it, such as `{}` or `lines` with fewer than three timed lines and no `plain`, counts as "no lyrics for this item".

**The page, the cover and the artist name** are optional extras that come along with the lyrics:

- `pageURL` and `coverURL` must be `https` addresses of at most 2048 bytes, without a user name or password, on a host listed in `hosts`. List the host that serves your pages or images there even if the script never requests it. An address that doesn't qualify is dropped; the lyrics are still used.
- `coverURL` and `canonicalArtist` are fallbacks. Lyrimuse looks for a cover and a standard artist name by its own means first, and uses yours when it found none. There is one more case for the cover: when the cover the player provides is small, Lyrimuse downloads yours to check whether it is a sharper copy of the same picture, and uses it if it is. The engine downloads the cover every time, including when the app shows it (for example next to your source's results in the Lyrics Manager): the request goes through your source's allowlist, counts against its limits, and isn't made while the source is switched off. The address itself never leaves the Mac: it isn't sent to ListenBrainz or Discord, and the web relay shows a copy that the engine uploaded to the user's relay.
- `canonicalArtist` is plain text of at most 100 characters, without line breaks. Fill it only for a track by a single artist, and make sure the item's `artist` is the name the track is credited to: Lyrimuse takes the name only from an item whose artist it matched to the track's.

**Word-synced lyrics** go in `words`, in one of three formats:

- `{ format: "timeline", lines: [...] }`: Lyrimuse's own JSON format, and the one to prefer. Times are whole milliseconds.
- `{ format: "ttml", text }`: a TTML document.
- `{ format: "lrc-a2", text }`: enhanced LRC with `<mm:ss.xx>` marks in front of words. It only carries word start times, so prefer one of the other two when you have word end times.

```js
({
  words: {
    format: "timeline",
    lines: [
      {
        start: 12000,
        end: 16800,
        words: [
          { start: 12000, end: 12900, text: "Paper " },
          { start: 12900, end: 14100, text: "lanterns " },
          { start: 14100, end: 14500, text: "in " },
          { start: 14500, end: 14900, text: "the " },
          { start: 14900, end: 16800, text: "rain" },
        ],
      },
      { start: 17500, end: 22000, text: "Drifting slowly down the lane", translation: "沿着小巷慢慢漂" },
      { start: 23250, end: 28000, text: "Every light a small refrain" },
    ],
  },
})
```

A timeline line has `start` and `end`, and either `words` or `text`. It can also carry:

- `background`: an array like `words`, for backing vocals.
- `agent`: a label for the singer in a duet; use the same label for the same singer.
- `translation` and `romanization`: strings; the translation's language goes in `translationLang` next to `format`.

Lines must be in ascending `start` order, with at most 5000 lines. A word that sticks out of its line by more than 50 ms makes Lyrimuse drop that line's word timing; the line survives only if it also has `text`.

When `words` yields usable lines, a separate `lines` field isn't needed.

## `ctx`

| Member | What it is |
|---|---|
| `ctx.fetch(url, init)` | The only way to reach the network. See below |
| `ctx.error(code, data)` | Creates an error to `throw`. See [Errors](#errors) |
| `ctx.match(items)` | Which items would pass the checks. See [Searching again](#searching-again). At most 50 items |
| `ctx.storage` | A small persistent key-value store. See below |
| `ctx.settings` | The settings the user filled in: `get(name)` and `has(name)`. See [Settings](#settings) |
| `ctx.folder` | The lyrics files in the folder the user chose: `list()` and `read(name)`. See [Reading a folder](#reading-a-folder) |
| `ctx.log(...args)` | Writes a log line. `console.log`, `.info`, `.debug`, `.warn` and `.error` work too |
| `ctx.query` | The query of this lookup. Also available in `getLyrics` |
| `ctx.signal` | An `AbortSignal` that fires when the call is cancelled |
| `ctx.deadline` | When the whole lookup must be done, as a millisecond timestamp like `Date.now()` |
| `ctx.host` | `{ apiVersion, experimental, version, features }`. `version` is the Lyrimuse version |
| `ctx.zlib.inflate(bytes, { format })` | Decompresses a `Uint8Array`. `format` is `"gzip"`, `"zlib"` or `"deflate-raw"`. Resolves to a `Uint8Array` of at most 8 MB |
| `ctx.xml.parse(text)` | Parses XML into a read-only tree: `documentElement`, and on each element `tagName`, `localName`, `attributes`, `getAttribute(name)`, `children`, `textContent`, `getElementsByTagName(name)` |

### `ctx.fetch(url, init)`

`url` must be an absolute http(s) URL on a host listed in `hosts`.

| `init` field | Default | What it is |
|---|---|---|
| `method` | `"GET"` | |
| `headers` | none | An object of header names and values |
| `query` | none | An object appended to the URL as query parameters. `undefined` and `null` values are left out |
| `body` | none | A string, a `Uint8Array`, or a `URLSearchParams` (sent as a form) |
| `responseType` | `"text"` | `"text"`, `"json"` or `"bytes"` |
| `timeoutMs` | 6000 | At most 10000 |
| `redirect` | `"follow"` | `"manual"` hands you the 3xx response instead of following it |
| `signal` | `ctx.signal` | An `AbortSignal` of your own |

The promise resolves for **any** HTTP status, including 404 and 500. The response has:

- `status`: the HTTP status code.
- `headers`: `get(name)`, `has(name)`, `getSetCookie()` and `entries()`. Names are case-insensitive.
- `url` and `redirected`: the final URL and whether a redirect was followed.
- `body`: a string, the parsed JSON, or a `Uint8Array`, depending on `responseType`.

Good to know:

- Text is decoded for you, including GBK and Big5. Compressed responses are decompressed for you.
- With `responseType: "json"`, a body that isn't JSON makes the call fail with `BAD_RESPONSE`, whatever the status was. If your server's error pages aren't JSON, fetch as text, check `status`, then `JSON.parse`.
- The default `User-Agent` is `Lyrimuse/<version> (custom source)`. You can set your own headers, except `Host`, `Content-Length`, `Transfer-Encoding`, `Connection`, `Accept-Encoding` and `Proxy-*`.
- At most 5 redirects are followed. When a redirect goes to another host or port, the `Authorization` and `Cookie` headers aren't sent along.
- There is no cookie jar. Read cookies with `headers.getSetCookie()` and send them back in a `Cookie` header yourself.

The promise **rejects** when no response arrived or the request wasn't sent. The error has a numeric `code` and usually a `reason` or `limit`:

- `-32803`: not allowed.
- `-32804`: no response.
- `-32805`: held back by this source's own cooldown, budget or rate limit, with nothing sent.
- `-32802`: over a limit.
- `-32602`: invalid arguments (such as a URL that isn't an absolute http(s) URL).

[Rejection reasons](#rejection-reasons) says when each reason occurs.

If the call was cancelled, the error is named `AbortError`; if the lookup ran out of time, `TimeoutError`.

**Catch these rejections.** An error that escapes `search` or `getLyrics` counts as a script error, which is not what a server being down should look like. The one exception is `-32805`: when it escapes, Lyrimuse records the lookup as rate limited. Both example scripts wrap `ctx.fetch` in one small function for this:

```js
async function request(ctx, url, query) {
  let res;
  try {
    res = await ctx.fetch(url, { query });
  } catch (e) {
    if (e && e.code === -32803) throw ctx.error("NEEDS_SETUP");
    if (e && e.code === -32804) throw ctx.error("UNAVAILABLE");
    if (e && e.code === -32805) throw ctx.error("SKIPPED");
    throw e;
  }
  if (res.status === 404) return null;
  if (res.status === 401 || res.status === 403) throw ctx.error("AUTH_FAILED");
  if (res.status === 429) {
    const retryAfter = Number(res.headers.get("retry-after"));
    throw ctx.error("RATE_LIMITED", retryAfter > 0 ? { retryAfter } : undefined);
  }
  if (res.status >= 500) throw ctx.error("UNAVAILABLE");
  if (res.status !== 200) throw ctx.error("BAD_RESPONSE");
  try {
    return JSON.parse(res.body);
  } catch (e) {
    throw ctx.error("BAD_RESPONSE");
  }
}
```

### `ctx.storage`

A key-value store that survives restarts, for things like a session token. 256 KB per source, counting keys and values. Values are anything JSON can hold.

```js
async function sessionToken(ctx) {
  let token = await ctx.storage.get("token");
  if (token === undefined) {
    const res = await ctx.fetch(SERVER + "/api/session", { method: "POST", responseType: "json" });
    token = res.body.token;
    await ctx.storage.set("token", token, { ttlSecs: 3600 });
  }
  return token;
}
```

- `get(key)` resolves to the value, or `undefined` when the key is missing or expired.
- `set(key, value, { ttlSecs })` stores it; `ttlSecs` is optional. It rejects when the store would go over 256 KB.
- `delete(key)` resolves to whether the key existed. `keys()` resolves to all keys.
- Keys are strings of 1 to 256 bytes.
- The store is kept when the script is updated and deleted with the source. `plugin-test` on a file keeps it in memory only.

Module-level variables also stay alive between calls, but only as long as the script's process does. It is started on first use and stops after ten idle minutes, on update, and whenever Lyrimuse restarts it. Calls can overlap, so guard anything shared.

### Settings

Things that differ from one user to the next, such as a server address or an access token, don't belong in the file. Declare them in `settings` and the user fills them in inside Lyrimuse: the settings are listed when the script is added, and the source's details have a field for each.

```js
"settings": [
  { "name": "server", "type": "text", "label": "Server address", "placeholder": "https://lyrics.example.com", "required": true },
  { "name": "token", "type": "secret", "label": "Access token", "description": "From your server's admin page" }
]
```

| Key | Required | What it is |
|---|---|---|
| `name` | yes | The name the script reads the setting by: a letter followed by letters, digits, `-` or `_`, at most 32 characters |
| `type` | yes | `"text"` or `"secret"`, see below |
| `label` | yes | The field's title, 1 to 60 characters |
| `description` | no | A line of help under the title, at most 200 characters |
| `placeholder` | no | Placeholder text in the empty field, at most 100 characters |
| `required` | no | `true` when the source can't work without it. Until it's filled in, Lyrimuse doesn't call the script and marks the source as Setup Required |

**`text`** is for values the script needs to read. `await ctx.settings.get("server")` resolves to what the user entered (at most 1024 bytes, surrounding whitespace removed), or to `undefined` when the field is empty. The value is stored with the source on this Mac, in plain text.

**`secret`** is for credentials. Lyrimuse stores the value in the Keychain and doesn't hand it to the script: `ctx.settings.get` always resolves to `undefined` for a credential, and `ctx.settings.has("token")` tells whether it's filled in. To send it, write the placeholder `{{secret:<name>}}` in a request header value. Lyrimuse puts the value in as the request is sent:

```js
const headers = {};
if (await ctx.settings.has("token")) headers.Authorization = "Bearer {{secret:token}}";
const res = await ctx.fetch(server + "/api/search", { query, headers });
```

- A placeholder works only in a request header value. A request with one in its URL or body is refused (`-32803`, `secretPlacement`).
- The value is filled in only for requests to the hosts in `hosts`, over https or to a host on this Mac or your local network. A request to a public host over plain http is refused (`secretInsecure`).
- The name must be a `secret` setting of the manifest (`secretUnknown`), and the user must have filled it in (`secretNotSet`). When a `secretNotSet` rejection escapes `search` or `getLyrics`, Lyrimuse records the lookup as `NEEDS_SETUP`.
- When a redirect leaves the origin the request was sent to (another scheme, host or port), headers with a placeholder aren't sent along.
- If the server's response contains the value as is, Lyrimuse turns it back into the placeholder before the script sees it. Values shorter than 4 bytes are left alone.
- A credential is at most 1024 bytes. Every host in `hosts` can receive it, so declare only hosts you'd trust with it.
- [Rejection reasons](#rejection-reasons) lists when each of these reasons occurs and what an uncaught one is recorded as.

Changing a setting restarts the script's process, so module-level variables start over. Settings are kept when the script is updated; an update that declares a new `secret` setting asks for confirmation again. Removing the source deletes its settings and its Keychain item.

### Reading a folder

A script can't open files. When the lyrics you want to serve are files on the user's Mac, declare `folder`: the user chooses one folder in Lyrimuse, and Lyrimuse lists and reads the lyrics files in it for the script.

```js
"folder": { "description": "The folder with your .lrc files", "required": true }
```

| Key | Required | What it is |
|---|---|---|
| `description` | no | A line of help next to the folder in Lyrimuse, at most 200 characters |
| `required` | no | `true` when the source can't work without a folder. Until one is chosen, Lyrimuse doesn't call the script and marks the source as Setup Required |

An empty object, `"folder": {}`, is enough. The user sees that the script wants a folder when adding it, and can choose the folder right there or later in the source's details.

```js
async search(query, ctx) {
  const { entries } = await ctx.folder.list();
  // entries: [{ name: "Paper Lanterns.lrc", size: 1482, modifiedMs: 1764489600000 }, …]
  const wanted = (query.cleanTitle + ".lrc").toLowerCase();
  const hit = entries.find((e) => e.name.split("/").pop().toLowerCase() === wanted);
  return hit ? [{ id: hit.name, title: query.title, artist: query.artist }] : [];
},

async getLyrics(item, ctx) {
  const text = await ctx.folder.read(item.id);
  if (text === null) throw ctx.error("NOT_FOUND");
  return /^\[\d+:\d+/m.test(text) ? { lines: text } : { plain: text };
},
```

- `ctx.folder.list()` resolves to `{ entries, truncated }`.
  - Only files ending in `.lrc`, `.ttml` or `.txt` (any letter case) are listed, from the folder itself and two levels of subfolders. Hidden files and folders (names starting with `.`) and symbolic links are skipped.
  - `name` is the path relative to the chosen folder, with `/` between segments; the script never learns where the folder is.
  - At most 2000 entries come back; `truncated` is `true` when there were more.
- `ctx.folder.read(name)` resolves to the file's text, or to `null` when there is no such file. Pass a `name` from the listing. Lyrimuse decodes the file for you: UTF-8, UTF-16 with a byte order mark, and the older Chinese, Japanese and Korean encodings all arrive as ordinary strings.
- A file larger than 2 MB is refused (`-32802`, `fileBytes`). A name that isn't a listed kind of file, such as one with `..` in it, is refused (`-32803`, `nameNotAllowed`).
- One call can make 32 folder requests, `list` and `read` together; after that they are refused (`-32802`, `folderRequestsPerCall`). List once, pick, and read only what you return. `ctx.storage` is a good place to keep an index between calls; `modifiedMs` and `size` tell you when a file changed.
- When the user hasn't chosen a folder the requests are refused with `folderNotSet`, and when the folder was moved or deleted, macOS doesn't let Lyrimuse read it, or it is a location Lyrimuse won't use, with `folderUnavailable` (both `-32803`).
- When either rejection escapes `search` or `getLyrics`, Lyrimuse records the lookup as `NEEDS_SETUP`, and the source's details show that the folder needs attention. [Rejection reasons](#rejection-reasons) has all the codes.
- When the manifest doesn't declare `folder`, both methods are refused with `folderNotDeclared` (`-32803`). Uncaught, that is a script error.

Choosing another folder restarts the script's process. The folder is kept when the script is updated; an update that adds `folder` to a script that didn't have it asks for confirmation again. Lyrimuse won't use the home folder itself, a folder above it, the root of the disk or its own data folder: choose a folder of lyrics files.

Whatever the script reads from the folder it can also send to the hosts in `hosts`. That is why the folder is listed when the script is added.

## Globals

Available:

- `console`, `setTimeout` / `clearTimeout`
- `AbortController` / `AbortSignal`
- `URL` / `URLSearchParams`
- `TextEncoder` (UTF-8) and `TextDecoder` (`utf-8`, `utf-16le`, `gbk`, `big5`)
- `atob` / `btoa`
- `crypto.getRandomValues`, `crypto.randomUUID`, and `crypto.subtle` with `digest` (SHA-1, SHA-256, SHA-384, SHA-512), HMAC `sign` / `verify`, and AES-GCM / AES-CBC / AES-CTR `encrypt` / `decrypt` with keys imported in `raw` format

Not available:

- `require`, `process`, `Buffer`, and any file, environment or child-process access
- A global `fetch` or `XMLHttpRequest`: use `ctx.fetch`
- `setInterval`, `queueMicrotask`, `structuredClone`, `Intl`, `WeakRef`, the DOM
- ES module syntax, async generators
- `ctx.secrets`: a credential's value is never handed to the script. Use its placeholder in a request header, see [Settings](#settings)
- Cryptography beyond the list above: no key generation, derivation or export, and no asymmetric algorithms. A script that needs another algorithm has to carry its own implementation

Timers only run during a call. A timer set at the top level of the file never fires, and timers still pending when a call returns are cancelled, so a script can't do work in the background.

## Limits, timeouts and cooldown

Set in the manifest's `limits`:

| Limit | Default | You can declare | What it limits |
|---|---|---|---|
| `fetchTop` | 3 | 1 to 5 | How many items per search Lyrimuse fetches lyrics for |
| `maxRequestsPerCall` | 8 | 1 to 16 | Requests in one `search` or `getLyrics` call. Refused requests count too |
| `maxResponseBytes` | 2 MB | up to 16 MB | Size of one response after decompression |
| `ratePerSec` | 1 | 0.05 to 1 | Sustained request rate. Up to 5 requests can go out in a burst |

A value above the default for the first three is listed when the script is added.

Fixed:

| What it limits | Limit |
|---|---|
| One lookup (every `search` call and the `getLyrics` calls that follow) | 20 seconds, waiting included |
| One request | 6 seconds by default, 10 at most |
| JavaScript run time per call | 1 second. Time spent waiting for requests and timers doesn't count |
| Memory | About 200 MB. Going over ends the call and resets the script's state |
| Background requests per source | 60 per hour. Requests for the playing song and for searches the user starts aren't held back by this |
| A daily quota the server reports | Once 100 requests or fewer are left, they are kept for the playing song and for searches the user starts |
| Lookups running at once per source | 2, one of them reserved for the playing song and for searches the user starts |
| Unfinished requests per source at once (`ctx.fetch`, `ctx.match`, `ctx.storage`, `ctx.settings` and `ctx.folder` together) | 64 |
| Redirects followed for one request | 5 |
| What one call can return | 50 items; 2 MB per text field; 8 MB in total |
| Timers per call | 256 |
| Log lines per call | 100, 4096 bytes each. Lines beyond 20 in one second are dropped |

**Cooldown.** When a source pauses, and what happens while it does:

- When the server answers 429, or 503 with a `Retry-After` header, the source pauses for the time given (30 seconds if none is given, 25 hours at most).
- `RateLimit-*` and `X-RateLimit-*` headers that say nothing is left do the same, until the reset time.
- Repeated connection failures and 5xx answers lead to a short pause as well.
- While a source is paused, Lyrimuse doesn't call it, and a `ctx.fetch` made anyway is rejected with `-32805`.
- When `X-RateLimit-Remaining-Day` says 100 requests or fewer are left for the day, background requests (prefetching the queue, filling in the library) are rejected with `-32805` (`budget`) until the reset, while requests for the playing song and for a search the user starts still go out.
- When a search finds nothing and one of its requests got a 429 or was held back, Lyrimuse doesn't go on to the next spelling: the lookup ends as `RATE_LIMITED`.
- A cooldown only ever affects the source that caused it.

You don't have to wait and retry yourself. Throw `RATE_LIMITED` (see [Errors](#errors)) and Lyrimuse does the waiting: for the playing song, or a search the user starts, it retries once when the wait is 2 seconds or less.

## Sandbox

Each source runs in its own process, inside a macOS sandbox that denies everything: no files, no network, no other processes. The script never opens a connection itself. `ctx.fetch` hands the request to Lyrimuse, which checks it against `hosts` and the limits before sending it.

So a script can only reach the hosts it declares, and can't read your files or your Keychain:

- A `secret` setting stays on Lyrimuse's side: the script only ever handles its placeholder.
- A script that declares `folder` still can't open files: Lyrimuse reads the `.lrc`, `.ttml` and `.txt` files in the one folder you chose and hands their names and text to the script, which can send them on to its hosts.

What it does receive is what [`query`](#query) holds:

- The title, artist, album and duration of the songs it's asked about
- The ISRC and the song's language when Lyrimuse knows them
- The interface and translation languages
- The two kinds of track IDs it declared and the user confirmed ([from the player](#track-ids) and [from other sources](#ids-found-by-other-sources))

Whatever it sends to its hosts is up to the script.

The protocol between Lyrimuse and that process is specified in [protocol.md](protocol.md). It is written for people who want to build another script runtime; you don't need it to write a script.

## Errors

To report a failure, throw `ctx.error(code)`:

```js
async getLyrics(item, ctx) {
  const res = await ctx.fetch(SERVER + "/api/get/" + encodeURIComponent(item.id));
  if (res.status === 404) throw ctx.error("NOT_FOUND");
  if (res.status === 401) throw ctx.error("AUTH_FAILED");
  if (res.status === 429) throw ctx.error("RATE_LIMITED", { retryAfter: 30 });
  if (res.status !== 200) throw ctx.error("UNAVAILABLE");
  const record = JSON.parse(res.body);
  return { lines: record.syncedLyrics || undefined, plain: record.plainLyrics || undefined };
}
```

| Code | Use it when | What Lyrimuse does |
|---|---|---|
| `NOT_FOUND` | The server answered and doesn't have the song. Returning `[]` from `search` means the same | Remembers the answer like any source's "no lyrics", and tries another spelling if there is one |
| `SKIPPED` | The script chose not to ask this time | Nothing is remembered; the source is asked again next time |
| `RATE_LIMITED` | The server is throttling you. Pass `{ retryAfter: seconds }` if you know | Pauses the source; see [Cooldown](#limits-timeouts-and-cooldown) |
| `UNAVAILABLE` | The server can't be reached or answered 5xx | Not remembered. Repeated failures pause the source briefly |
| `AUTH_FAILED` | The server rejected your credentials | Shown to the user (below) |
| `NEEDS_SETUP` | The script isn't configured yet, for example a setting it needs is empty | Shown to the user (below) |
| `BAD_RESPONSE` | The server answered with something you can't parse | Counts as a script error |

Any other thrown error, a code not in this table, a result of the wrong shape, running out of the 1-second budget, and an uncaught rejection of `ctx.fetch` or a similar request all count as a **script error** (`PLUGIN_ERROR` in `plugin-test`).

Two uncaught rejections are exceptions: `-32805` is recorded as `RATE_LIMITED`, and a request refused because a credential isn't filled in, or the folder isn't chosen or can't be opened, is recorded as `NEEDS_SETUP`. [Rejection reasons](#rejection-reasons) lists what each uncaught rejection is recorded as.

**Repeated errors turn a source off.**

- **What turns it off**: script errors in more than 5 lookups within 10 minutes, or going over the memory limit twice in a row. Lyrimuse may call a script several times while looking up one song; errors in those calls count once. A lookup that still has no result when its 20 seconds are up counts as an error too.
- **Which errors aren't counted**:
  - Errors aren't counted when a request in the same lookup got no response, a 5xx or a 429, or was held back with `-32805`, so a server that is down doesn't turn the source off. Running out of run time or memory is counted regardless.
  - Neither are errors from the Test button, `plugin-test` or `plugin-validate`.
- **How it comes back**: Settings shows the reason, and the source stays off until the user switches it on again or installs an update of the script.

**What the user sees.** When a source gives no result, the **Search Lyrics…** window shows one of three reasons for it:

| Outcome | Shown as |
|---|---|
| `NEEDS_SETUP` | "The script still needs setup (an address or token). Add it as the script’s instructions say" |
| `AUTH_FAILED` | "The service rejected the script’s credentials. Check the token or account" |
| `BAD_RESPONSE` or a script error | "The script ran into an error, so it couldn’t be searched this round. You can test it in Labs › Custom Lyrics Sources" |

**Lyrimuse double-checks "nothing found".** When a lookup ends with no lyrics (`[]`, `NOT_FOUND`, an empty result, `noLyrics`), Lyrimuse looks at the requests the script actually made:

- At least one got a real answer (2xx, 3xx, 404 or 410): your answer stands.
- No request was made at all: recorded as `SKIPPED`.
- No real answer, and a 429 was seen or a request was held back with `-32805`: recorded as `RATE_LIMITED`.
- Otherwise (only 5xx or failed requests): recorded as `UNAVAILABLE`.

This keeps a network problem from being remembered as "this song has no lyrics". In `plugin-test`, `outcome.corrected` is `true` when it happened.

### Rejection reasons

When a `ctx.fetch`, `ctx.folder`, `ctx.storage` or `ctx.match` promise rejects, the error has a numeric `code`:

- With `-32803`, `-32804` and `-32805` the reason is in `reason`. `-32805` also has `retryAfterMs`, how long until the request can be made.
- With `-32802` the limit that was exceeded is in `limit`.

The last column says what Lyrimuse records the lookup as when the script doesn't catch the rejection and it escapes `search` or `getLyrics`. If the script catches it and throws `ctx.error(…)` instead, that code is recorded.

| `reason` / `limit` | `code` | When it occurs | Recorded as, if uncaught |
|---|---|---|---|
| `hostNotAllowed` | `-32803` | The scheme, host and port of the URL aren't in `hosts` | script error |
| `addressNotAllowed` | `-32803` | While connecting, a host declared as public resolved to a local or private address, or the other way round | script error |
| `forbiddenHeader` | `-32803` | A header that can't be set: `Host`, `Content-Length`, `Transfer-Encoding`, `Connection`, `Accept-Encoding`, `Proxy-*` | script error |
| `redirectNotAllowed` | `-32803` | The next hop of a redirect isn't in `hosts`, or isn't a valid URL | script error |
| `secretPlacement` | `-32803` | A `{{secret:…}}` placeholder in the URL or the body | script error |
| `secretInsecure` | `-32803` | A request with a placeholder would go to a public host over plain http | script error |
| `secretUnknown` | `-32803` | The placeholder names no `secret` setting of the manifest, or is malformed | script error |
| `secretNotSet` | `-32803` | The user hasn't filled in the credential the placeholder names, or it can't be read from the Keychain | `NEEDS_SETUP` |
| `folderNotDeclared` | `-32803` | `ctx.folder`: the manifest doesn't declare `folder` | script error |
| `folderNotSet` | `-32803` | `ctx.folder`: the manifest declares `folder` and the user hasn't chosen one | `NEEDS_SETUP` |
| `folderUnavailable` | `-32803` | `ctx.folder`: the chosen folder can't be opened (moved, deleted, or macOS doesn't allow access), or it is a location Lyrimuse won't use | `NEEDS_SETUP` |
| `nameNotAllowed` | `-32803` | `ctx.folder.read`: the name isn't a file of a listed kind inside the folder | script error |
| `network` | `-32804` | The connection couldn't be made, or it broke | script error |
| `timeout` | `-32804` | The request's own time limit (`timeoutMs`) ran out | script error |
| `tooManyRedirects` | `-32804` | More than 5 redirects | script error |
| `cooldown` | `-32805` | The source is cooling down | `RATE_LIMITED` |
| `budget` | `-32805` | The hourly budget for background requests is used up, or what is left of a daily quota the server reports is kept for foreground requests | `RATE_LIMITED` |
| `rate` | `-32805` | Requests come faster than `ratePerSec`, and this one's turn would come after the lookup's time limit | `RATE_LIMITED` |
| `requestsPerCall` | `-32802` | More `ctx.fetch` requests in this call than `maxRequestsPerCall` | script error |
| `responseBytes` | `-32802` | The response is larger than `maxResponseBytes` after decompression | script error |
| `folderRequestsPerCall` | `-32802` | More than 32 `ctx.folder.list` and `read` requests in this call | script error |
| `fileBytes` | `-32802` | `ctx.folder.read`: the file is larger than 2 MB | script error |
| `storageQuota` | `-32802` | `ctx.storage.set`: the store would go over 256 KB | script error |
| `inFlightHostRequests` | `-32802` | More than 64 unfinished requests of this source at once | script error |
| `lineBytes` | `-32802` | The response is too large for one message from Lyrimuse to the script's process | script error |
| none | `-32602` | Invalid arguments: the URL isn't an absolute http(s) URL or carries a user name or password, or a header, `method`, storage key or `ttlSecs` is malformed | script error |
| none | `-32603` | Something failed on Lyrimuse's side, such as writing the store | script error |
| none | `-32601` | This Lyrimuse doesn't offer what was called | script error |
| none | `-32800` | The call was cancelled. The error is named `AbortError` | The lookup ends as cancelled; not an error |
| none | `-32801` | The lookup ran out of time. The error is named `TimeoutError` | `TIMEOUT` |

- Whether a script error or a `TIMEOUT` counts toward turning the source off, as described above, depends on whether a request in the same lookup went unanswered. The three `-32804` reasons are unanswered requests themselves, so they don't count.
- A few limits never reach the script as a rejected promise. The call just ends, as a script error: running out of run time, going over the memory limit, and returning more than 8 MB.

## Debugging

**`plugin-validate <file>`** checks the manifest and loads the script once, in the sandbox, without network access. Add `--no-load` to check the manifest only. For a script with a `publicKey`, it also checks the signature and reports it as `signature`. When `updateURL` is on a host that isn't in `hosts` but is the host the script is downloaded from, add `--source-url <download URL>`, or that field is rejected.

**`plugin-test <file> --title … [--artist …] [--album …] [--duration <seconds>] [--isrc <code>] [--external-id <key>=<id>] [--peer-id <key>=<id>] [--setting <name>=<value>] [--secret <name>=<environment variable>] [--folder <path>]`** runs one real lookup, with real requests, exactly as Lyrimuse would. Nothing is written to your lyrics. In the report:

- `outcome.status`: `FOUND`, `INSTRUMENTAL`, `NO_LYRICS`, `NOT_FOUND`, one of the error codes above, `PLUGIN_ERROR` (a script error), `TIMEOUT` or `CANCELLED`.
- `searches`: every `search` call with the words it was given, each item it returned, whether the item was `accepted`, and the `reason` if not.
- `requests`: every `ctx.fetch` with its URL, status and error.
- `logs`: what the script logged.
- `picked` and `lyrics`: the chosen item, what kinds of lyrics it has, and the first lines.

Settings, credentials and the folder are given with options:

- `--setting` gives a `text` setting.
- `--secret` names an environment variable that holds a credential, so the value isn't on the command line: `TOKEN=… "$ENGINE" plugin-test self-hosted.js --secret token=TOKEN --title …`.
- `--folder` gives the folder for a script that declares `folder`.
- With the `id` of an installed source instead of a file, the settings and the folder set in Lyrimuse are used and these options override them.

**`plugin-test <file> --batch <tracks.jsonl>`** asks about many songs and prints totals: how many were found, why the others weren't, and how many requests it took.

- The file has one JSON object per line, for example `{"title": "Paper Lanterns", "artist": "Lyrimuse Test Band", "durationSecs": 214}`; only `title` is required, and `album`, `isrc`, `externalIds` and `peerIds` can be added.
- One file holds at most 5000 songs.
- One malformed line keeps the whole batch from running, and the report names the line.
- A batch stops early when the source goes into cooldown.

**`plugin-sign --new-key <key file>`** creates a signing key, and **`plugin-sign --key <key file> [--out <file>] <file>`** signs a script with it. See [Signing updates](#signing-updates).

Exit codes for these commands: `0` the check passed, the lookup ran (read `outcome.status` for the result) or the file was signed; `1` a problem with the script, such as an invalid manifest, a syntax error or a signature that doesn't match; `2` a problem with the tool, such as a wrong argument or an unreadable file.

**In the app**, the source's details have a **Test** button that runs the same lookup and shows the outcome, the items, the first lines, the script's log and the requests.

The report includes the full URLs the script requested and everything it logged. If your script puts a token in a URL, cover it before sharing a report or a screenshot. A `secret` setting appears only as its placeholder.

## Publishing and updates

How a finished script gets to other people, and how it is updated later. Skip this section if the script is only for you. A Mac can have up to 10 sources enabled at the same time.

### Adding from a URL

A script that's hosted at an `https://` address can be added without saving it first: click **Paste URL…** (under **Add…** once you have sources) and enter the address. Lyrimuse downloads the file and shows the same confirmation as for a file. The download is a single request with no cookies, the file can be up to 512 KB, the response has to be a 200, and a redirect is followed only to an https address on the same host and port.

For a script on GitHub, enter the raw file address, `https://raw.githubusercontent.com/<owner>/<repo>/<branch>/<path>.js`. The page that shows the file on `github.com` (with `/blob/` in the address) is a web page and can't be added, and both `github.com/<owner>/<repo>/raw/…` and release asset downloads redirect to another host, which Lyrimuse doesn't follow. With a branch name in the address, both **Check for Updates** and the daily automatic check find a new version once the author pushes it, but GitHub caches the file at that address for about 5 minutes, so the first few minutes after a push may still return the old version; with a commit hash, the content stays at that commit and there are no updates.

### Updating

The **⋯** button at the end of each source's row in the list and the menu you get by right-clicking the row have the same items: **Details…**, **Check for Updates** (**Update…** once a new version has been found), **Show in Finder** and **Delete…**. The **⋯** at the bottom of a source's details has them too, without **Details…**.

- **Replace the file.** Click **Add…** again and choose the new file or paste its URL: a file with the same `id` replaces the old one. This way you tick the acknowledgment again every time.
- **Check for Updates.** A source that was added from a URL, or whose manifest has an `updateURL`, also has **Check for Updates** in its **⋯** menu. Lyrimuse downloads the script again and, when it has changed, shows the old and new version and checksum before you replace it.
  - The address checked is the manifest's `updateURL`, both when you click **Check for Updates** and in the daily automatic check. Without it, a source added from a URL is checked at that URL, and a source added from a file has no update check.
  - This way you tick the acknowledgment again only when the new version asks for more than you confirmed: more hosts, more lyrics types, higher limits, `rounds` going from `"onDemand"` to `"all"`, more `externalIds`, more `peerIds`, a new `secret` setting, or a `folder` it didn't have before.
  - A script at the update address whose `id` isn't this source's isn't installed.
- The script's stored data, its switch, the settings that were filled in, the chosen folder and the lyrics it found stay as they are.

### Automatic update checks

Lyrimuse also looks for updates on its own: while **Check for Updates Automatically** on the Custom Lyrics Sources page is on (it is by default), at most once a day for each source that has an update address and is switched on, or was switched off automatically (an update may be what fixes it). A **Check for Updates** you click counts as that day's check.

- The automatic check sends the same single request.
- When the script at that address has changed, Lyrimuse checks its manifest and its signature without running it and marks the source **Update Available** in the list. Nothing is replaced until you open the update and click **Update Now**.
- A check that fails isn't tried again until the next day, and the source's details show when it was last checked and what was found.
- To stop the automatic checks, turn **Check for Updates Automatically** off; **Check for Updates** keeps working.

A script can also be signed, so that an update is accepted only when it comes from the same author: see the next subsection.

### Signing updates

Signing is optional. It lets the people who use your script know that an update comes from you: once a source has been added with a public key, Lyrimuse replaces it only with a script signed with the same key, whichever way the new version arrives (**Check for Updates**, the automatic check, or a file chosen with **Add…**).

**How it works**

- The manifest carries your public key in `publicKey`: an Ed25519 public key, as the 32 raw bytes in standard base64 (44 characters).
- The last line of the file is the signature: `// @lyrimuse-signature ed25519:<signature>`, where `<signature>` is the 64-byte Ed25519 signature in standard base64 (88 characters). It signs every byte of the file before that line, including the line break in front of it. The line starts in the first column, and nothing follows it except one optional line break.
- A script that declares a `publicKey` must carry a valid signature to be added at all. `plugin-validate` reports `"signature": "valid"`; a missing or wrong signature is an error (`signature_missing`, `signature_invalid`). A signature line on a script without a `publicKey` only produces a `signature_unused` warning, and the signature isn't checked.
- Lyrimuse remembers the key when the source is first added. For every later version:

| The new version | What Lyrimuse does |
|---|---|
| has the same `publicKey` and a valid signature | Offers the update |
| has a missing or invalid signature | Refuses it |
| has a different `publicKey` | Refuses it, even when the signature matches the new key |
| has no `publicKey` any more | Refuses it |
| adds a `publicKey` to a source that had none | Offers the update when the signature is valid, and remembers the key from then on |

- A source without a `publicKey` works as before: an update shows the old and new checksum, and the user decides.
- The key of an installed source can't be changed. If you lose your private key or have to replace it, the people who use your script have to delete the source and add it again, so say so wherever you publish it. Keep the private key out of the repository that hosts the script.
- A source's details show **Signature**: **Signed** with the first 16 digits of the key's fingerprint, or **Not Signed**. The fingerprint is the SHA-256 of the 32 key bytes; `plugin-sign` and `plugin-validate` print it in full, so you can publish it for users to compare.

**Sign with `plugin-sign`.** It comes with Lyrimuse.

```sh
ENGINE=/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine

# 1. Once: create a key. The file is your private key; the report shows the public key.
"$ENGINE" plugin-sign --new-key my-source.key

# 2. Add the public key from the report to the manifest:   "publicKey": "…"

# 3. Sign. Do this last, after every change to the file, including a new version number.
"$ENGINE" plugin-sign --key my-source.key my-source.js

# 4. Check.
"$ENGINE" plugin-validate my-source.js
```

Step 1 prints the key to put in the manifest:

```json
{
  "ok": true,
  "publicKey": "pcnkUCdbMzOUpb8ezGx1AOqykHh3nX+5djG2eXVi/h4=",
  "fingerprint": "21c8aecc93dc3e3fb2d5b7a5b8cc56ad8a9a0bfdeb1c3514a417f5e7986989f5",
  "file": "my-source.key",
  "errors": []
}
```

Step 1 never overwrites an existing file. Step 3 rewrites the script in place (`--out <file>` writes the signed copy somewhere else) and replaces a signature line that's already there. It refuses to sign when the manifest's `publicKey` isn't this key's public key; the error shows the line to paste. After step 4 the report has `"signature": "valid"`, and the file ends like this (the every-field example in [The manifest](#the-manifest) is signed with this key):

```js
// @lyrimuse-signature ed25519:2WbK+2qRxBeqQv0ud9ZsIZ0Bv4dxfnBRP0RYdRp03k43Go4XbxxIgGK+7aUB81Or3eCmuAKl4T4yXMOBYWifCA==
```

**Sign with OpenSSL.** You need OpenSSL 3.0 or later; the `openssl` that ships with macOS is LibreSSL and can't create Ed25519 keys.

```sh
# Once: the key, and the value for "publicKey".
openssl genpkey -algorithm ed25519 -out my-source.key
openssl pkey -in my-source.key -pubout -outform DER | tail -c 32 | base64

# After adding "publicKey" to the manifest. The file must end with a line break and have no signature line yet.
SIG=$(openssl pkeyutl -sign -inkey my-source.key -rawin -in my-source.js | base64 | tr -d '\n')
printf '// @lyrimuse-signature ed25519:%s\n' "$SIG" >> my-source.js
```

Both tools use the same key file (PKCS #8 in PEM), and an Ed25519 signature of the same bytes with the same key is always the same, so either tool produces the same line.

**What breaks a signature**: editing the file after signing it, and anything that changes its bytes on the way to the user, such as a tool or a Git setting that converts line endings. Publish the signed file byte for byte.

## Common problems

**A request is refused with `hostNotAllowed`, but the server is on this Mac.** `localhost` and `127.0.0.1` are different hosts. Use the same spelling in `hosts` and in the URL you fetch. See [Hosts](#hosts).

**The manifest is rejected with `hosts_private_port`.** A host on this Mac or your local network must name its port, as in `"http://127.0.0.1:8765"` or `"https://nas.local:8443"`. See [Hosts](#hosts).

**`search` returned items, but some are missing from `searches` in `plugin-test`.** An item's `id` has to be a string, and an item with a number there is dropped. Write `String(record.id)`. See [Items](#items).

**The script returned `lines`, but the outcome says there are no lyrics.** `lines` counts as synced lyrics only with at least three timed lines. See [The lyrics result](#the-lyrics-result).

**`plugin-validate` reports `SYNTAX_ERROR`.** A script uses CommonJS (`module.exports`). ES module syntax such as `export default` is a syntax error. See [The shape of a script](#the-shape-of-a-script).

**The server is down, and the outcome is `PLUGIN_ERROR`.** The `ctx.fetch` rejection wasn't caught. Wrap it and throw `ctx.error("UNAVAILABLE")` when no response arrived, like the `request` function at the end of [`ctx.fetch`](#ctxfetchurl-init).

**The server answered with an error page, and the outcome is `BAD_RESPONSE`.** With `responseType: "json"`, a body that isn't JSON fails the call, whatever the status was. Fetch as text, check `status`, then `JSON.parse`. See [`ctx.fetch`](#ctxfetchurl-init).

**`pageURL` or `coverURL` has no effect.** The address has to be `https` on a host listed in `hosts`, even if the script never requests that host. See [The lyrics result](#the-lyrics-result).

**A timer set at the top level of the file never fires.** Timers only run during a call, and timers still pending when a call returns are cancelled. See [Globals](#globals).

**After signing, `plugin-validate` reports `signature_invalid`.** The file changed after it was signed: its content or version number was edited, or a tool converted its line endings. Sign again after every change, and publish the signed file byte for byte. See [Signing updates](#signing-updates).

## Type declarations

[`lyrimuse-plugin.d.ts`](lyrimuse-plugin.d.ts) declares the script interface for TypeScript: the manifest, `query`, items, the lyrics result, every member of `ctx`, and the errors. To get completion and checking in your editor, copy the file next to your script and annotate the two functions:

```js
// @ts-check
module.exports = {
  lyrics: {
    /** @type {import("./lyrimuse-plugin").Search} */
    async search(q, ctx) {
      return [];
    },
    /** @type {import("./lyrimuse-plugin").GetLyrics} */
    async getLyrics(item, ctx) {
      return {};
    },
  },
};
```

- These lines are comments and don't change what the script does. `// @ts-check` goes below the manifest comment, which has to stay first in the file.
- A helper function that takes `ctx` can say so with `/** @param {import("./lyrimuse-plugin").Context} ctx */`.
- Both example scripts are annotated this way. To check a script from the command line: `tsc --noEmit --allowJs --checkJs --target es2020 my-script.js`.

## Experimental status

- The feature is in Labs, and nothing runs until you add a source. The interface in this guide is version `0.1`.
- A script must declare `"apiVersion": "0.1"` exactly. When the interface changes, the version changes with it, and scripts written for an older version stop loading until they're updated. They aren't deleted, and the lyrics they found stay.
- The table below lists changes by interface version: one row each time the version changes. `0.1` is the first version, and adjustments made before it was settled aren't listed separately.

| Version | Changes |
|---|---|
| `0.1` | First experimental version |
