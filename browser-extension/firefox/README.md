# Lyrimuse Bridge (Firefox / Zen)

Firefox and Zen don't let other apps run scripts in their tabs, so Lyrimuse can't read the YouTube Music page the way it
does in Safari and Chromium browsers. This extension reads the page instead and sends it to Lyrimuse on the same Mac over
`ws://127.0.0.1:47317/bridge`. Nothing leaves the Mac.

What it sends, per YouTube Music tab: title, artist and album from Media Session, whether an ad is showing, the album link
on the player bar, the video's current time and the elapsed and total time on the progress text, the artwork URL and the video ID.

## Files

- `manifest.json` — MV3. `content_security_policy.extension_pages` must stay without `upgrade-insecure-requests`
  (Firefox's MV3 default has it and turns `ws://127.0.0.1` into `wss://`, which fails).
- `content.js` — runs on `https://music.youtube.com/*`, reads the page every 500 ms and sends a report when something
  changes, or every second while playing (every 2 s while paused).
- `background.js` — keeps the WebSocket to Lyrimuse, forwards reports, reconnects with backoff (1, 2, then every 5 s)
  while a YouTube Music tab is open, and connects once when the browser starts. Firefox suspends the idle background
  after about 30 s, which closes the socket; the next report or opening the popup wakes it.
- `popup.html` / `popup.js` — shows whether the extension is connected to Lyrimuse.

The port, the path and the protocol version are also in the app (`BrowserExtensionBridge`); change them together.
The page reading mirrors `YouTubeMusicAdProbe.probeJS` and `BrowserPositionProbe.youtubeMusicScript`; the selftest group
`browser-extension` checks the shared markers.

## Try it locally

1. In Firefox open `about:debugging#/runtime/this-firefox` → Load Temporary Add-on → pick `manifest.json`.
2. In Lyrimuse, Settings › Players › Web, pair Firefox (or Zen) with YouTube Music.
3. Play something on music.youtube.com.

## Package and submit

```sh
cd browser-extension/firefox
zip -r -X ../lyrimuse-bridge-firefox.zip manifest.json background.js content.js popup.html popup.js _locales icons
```

Upload the zip at https://addons.mozilla.org/developers/ (listed). The code isn't minified or bundled, so no separate
source upload is needed. Check it first with Mozilla's linter (`npx addons-linter browser-extension/firefox`).
