# Lyrimuse Bridge (Firefox and Firefox-based browsers)

Firefox and browsers built on it (Zen, LibreWolf, Floorp, Waterfox, Developer Edition, Nightly…) don't let other apps run
scripts in their tabs, so Lyrimuse can't read YouTube Music or the Spotify web player the way it does in Safari and Chromium
browsers. This extension reads the page instead and talks to Lyrimuse on the same Mac over `ws://127.0.0.1:47317/bridge`.
The extension itself only talks to that local app; what Lyrimuse does with the track afterwards (scrobbling, Discord) is
up to its own settings. The manifest declares `websiteContent` under `data_collection_permissions` for that reason: AMO
counts data handed to a local app as transmitted.

What it sends, per tab: title, artist and album from Media Session, whether it's paused, the elapsed and total time on the
progress text; on YouTube Music also whether an ad is showing, the album link on the player bar, the video's current time,
the artwork URL and the video ID.

Lyrimuse also asks it to run named commands on the page — read or change like, volume, repeat and shuffle on YouTube Music,
read the up-next queue, check whether the skip-ad button is out, read the Spotify web player's position, track and ad state,
read which podcast episode it's playing and its transcript, open that episode's page in a hidden frame on the same site and click its Transcript tab when the page
hasn't loaded one yet (the page does the downloading; the extension sends no requests of its own, and removes the frame when done),
bring the playing tab to the front, and switch to the tab showing an ad for a moment and back (only the switch it just made). Each command is a fixed function in the extension; the app never sends code. The skip
button itself only reacts to real input, so Lyrimuse presses it with macOS Accessibility.

## Files

- `manifest.json` — MV3. `content_security_policy.extension_pages` must stay without `upgrade-insecure-requests`
  (Firefox's MV3 default has it and turns `ws://127.0.0.1` into `wss://`, which fails).
- `content.js` — runs on `https://music.youtube.com/*`, reads the page every 500 ms and sends a report when something
  changes, or every second while playing (every 2 s while paused), and runs the YouTube Music commands.
- `content-spotify.js` — the same for `https://open.spotify.com/*`.
- `background.js` — keeps the WebSocket to Lyrimuse (it counts as connected once the app answers `welcome`), forwards
  reports, runs commands in the matching tabs (read-only ones in all tabs at once, writes one tab at a time; current tabs
  first, a paused tab only if nothing is playing, like the app's AppleScript path), switches tabs, reconnects with backoff
  (1, 2, then every 5 s; every 60 s after the app turned it away five times in a row) while a YouTube Music or Spotify tab
  reported in the last 10 s, and connects once when the browser starts or the extension is installed. Firefox suspends
  the idle background after about 30 s, which closes the socket; the next report or opening the popup wakes it.
- `popup.html` / `popup.js` — shows whether the extension is connected to Lyrimuse, and asks for site access if it was
  taken away in Firefox's extension settings.

The port, the path and the protocol version are also in the app (`BrowserExtensionBridge`); change them together.
The page reading and every command mirror the JavaScript the app injects in Safari and Chromium browsers
(`YouTubeMusicAdProbe`, `BrowserPositionProbe`, `YouTubeMusicWebControls`, `YouTubeMusicAdSkipper`, `SpotifyWebAdProbe`,
`SpotifyWebEpisodeProbe`, `PlayerQueryServer`) and return the same strings; the selftest group `browser-extension` checks the shared markers and that
every command the app sends exists here. Page objects (player API, queue data, React fiber) are read through
`wrappedJSObject`; copy page arrays with `Array.from` before iterating them.

## Try it locally

1. In Firefox open `about:debugging#/runtime/this-firefox` → Load Temporary Add-on → pick `manifest.json`.
2. In Lyrimuse, Settings › Players › Web, pair the browser with YouTube Music or Spotify.
3. Play something on music.youtube.com or open.spotify.com.

## Package and submit

```sh
cd browser-extension/firefox
rm -f ../lyrimuse-bridge-firefox.zip
zip -r -X ../lyrimuse-bridge-firefox.zip manifest.json background.js content.js content-spotify.js popup.html popup.js _locales icons -x '*.DS_Store'
```

Upload the zip at https://addons.mozilla.org/developers/ (listed). The code isn't minified or bundled, so no separate
source upload is needed. Check it first with Mozilla's linter (`npx addons-linter browser-extension/firefox`).
