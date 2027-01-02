# Show lyrics for YouTube Music in your browser on Mac

**Language:** **English** | [简体中文](youtube-music-browser-lyrics.zh-CN.md)

Lyrimuse is a free, open source lyrics app for the Mac. When YouTube Music is playing in your browser, it shows the lyrics on your desktop, in the menu bar or in the notch. It needs macOS 14 or later.

<p align="center"><img src="images/hero-surfaces.jpg" width="720" alt="Lyrimuse showing lyrics on the desktop, in the menu bar, in the notch, in the Lyrics Window and on the Touch Bar"></p>

## Which browsers work

| Browser | What you need |
|---|---|
| Safari, Chrome, Edge, Brave | No extension. Pair the browser in Lyrimuse and turn on one option in the browser |
| Firefox, Zen and other Firefox-based browsers | The [Lyrimuse extension](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) |

## Install

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

You can also download it from the [Releases page](https://github.com/Yudaotor/lyrimuse/releases/latest) and follow [Getting Started](https://github.com/Yudaotor/lyrimuse/blob/main/README.md#getting-started).

## Safari, Chrome, Edge and Brave

1. Open Lyrimuse. In the setup guide, choose YouTube Music, then the browser you use. If you've already finished the guide, go to **Settings › Player › Web** and click **+** under YouTube Music.
2. Turn on **Allow JavaScript from Apple Events** in the browser. Lyrimuse uses it to read the playback position from the page.
   - Chrome, Edge, Brave: **View › Developer › Allow JavaScript from Apple Events** in the menu bar
   - Safari: select **Show features for web developers** in **Safari › Settings › Advanced**, then **Allow JavaScript from Apple Events** in the **Developer** pane
3. Quit the browser and open it again.
4. When macOS asks whether Lyrimuse may control the browser, click Allow.
5. Play a song in YouTube Music.

No lyrics? Click the browser's icon in **Settings › Player › Web**, then **Check If It Works**.

## Firefox and Zen

1. Open Lyrimuse and finish the setup guide.
2. Install the [Lyrimuse extension](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) in the browser. It connects to Lyrimuse by itself.
3. Play a song in YouTube Music.

## Main features

- Word-by-word highlighting, when the lyrics have word timing
- Translation and romanization
- Floating lyrics, on by default. Turn on menu bar and notch lyrics in **Settings › Lyrics Display**
- Scrobbling to Last.fm and ListenBrainz
- Works with 30 players, including the YouTube Music apps Kaset, Pear Desktop and ytm-rs

## Links

- [Lyrimuse for YouTube Music](https://yudaotor.github.io/lyrimuse/players/youtube-music/)
- [Download the latest version](https://github.com/Yudaotor/lyrimuse/releases/latest)
- [Lyrimuse compared with LyricsX and Lyric Fever](lyrics-apps-comparison.md)
