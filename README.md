<div align="center">

<img src="docs/images/app-icon.png" width="120" alt="Lyrimuse icon">

# Lyrimuse

**Desktop lyrics, reimagined for the Mac.**

[![Download](https://img.shields.io/badge/Download-Latest%20version-c9365c?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Yudaotor/lyrimuse/releases/latest) [![Homebrew](https://img.shields.io/badge/Homebrew-One--line%20install-555?style=for-the-badge&logo=homebrew&logoColor=white)](#getting-started) [![Website](https://img.shields.io/badge/Website-lyrimuse-555?style=for-the-badge)](https://yudaotor.github.io/lyrimuse/)

**Language:** **English** | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-Hant.md) | [日本語](README.ja.md) | [한국어](README.ko.md) | [Español](README.es.md) | [Français](README.fr.md) | [Deutsch](README.de.md) | [Italiano](README.it.md) | [Português (Brasil)](README.pt-BR.md) | [Tiếng Việt](README.vi.md) | [Русский](README.ru.md) | [Українська](README.uk.md) | [ไทย](README.th.md) | [Türkçe](README.tr.md) | [हिन्दी](README.hi.md) | [Bahasa Indonesia](README.id.md)

![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)
![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon%20%2B%20Intel-blue)
[![Latest release](https://img.shields.io/github/v/release/Yudaotor/lyrimuse)](https://github.com/Yudaotor/lyrimuse/releases/latest)
[![Last commit](https://img.shields.io/github/last-commit/Yudaotor/lyrimuse/dev)](https://github.com/Yudaotor/lyrimuse/commits/dev)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Sponsor](https://img.shields.io/badge/Sponsor-%E2%9D%A4-ea4aaa?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/Yudaotor)
[![Discord](https://img.shields.io/badge/Discord-Join-5865F2?logo=discord&logoColor=white)](https://discord.gg/N7gVy66Gp3)
[![Telegram](https://img.shields.io/badge/Telegram-Join-26A5E4?logo=telegram&logoColor=white)](https://t.me/lyrimuse)
[![QQ](https://img.shields.io/badge/QQ-Join-1EBAFC?logo=qq&logoColor=white)](https://qm.qq.com/q/Nb4TlwfnQy)

</div>

https://github.com/user-attachments/assets/88b951ee-4ecf-4985-b1cb-eee6afdd5510

<p align="center">If you like Lyrimuse, a <a href="https://github.com/Yudaotor/lyrimuse">star</a> ⭐ helps more people find it</p>

<p align="center"><a href="#features">Features</a> · <a href="#getting-started">Install</a> · <a href="#faq">FAQ</a> · <a href="#troubleshooting">Troubleshooting</a> · <a href="#uninstalling">Uninstalling</a> · <a href="#license-and-copyright">Privacy and copyright</a></p>

Lyrimuse is an open-source desktop lyrics app for macOS. It lives in the menu bar and highlights lyrics word by word as the song plays: floating always on top of your windows, in the menu bar, in a Dynamic-Island-style capsule under the notch, on the Touch Bar, or in a full lyrics window. It works with thirty-one players, including Apple Music, Spotify, Amazon Music and the YouTube Music app Kaset, plus web players in your browser, and picks the best match from eighteen lyrics sources, with translation and romanization when you want them. It also keeps a Last.fm listening profile and scrobbles your plays.

**Coming from LyricsX?** It hasn't had a new release since April 2022. Lyrimuse covers what it did, keeps getting updates, and adds support for Chinese-language players, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead and web players. For the details, see the fact-checked [comparison with LyricsX and Lyric Fever](docs/lyrics-apps-comparison.md).

**Install** with Homebrew, on Apple Silicon or Intel. It also clears the first-launch Gatekeeper warning for you. Prefer to download it yourself? Grab the [latest release](https://github.com/Yudaotor/lyrimuse/releases/latest) and see [Getting Started](#getting-started).

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-surfaces-dark.jpg">
  <img src="docs/images/hero-surfaces.jpg" alt="Lyrimuse lyrics surfaces — Apple-Music-style lyrics window, Dynamic-Island-style capsule, floating overlay with word-by-word highlight, menu-bar lyrics, Touch Bar lyrics">
</picture>

<p align="center"><sub>Five ways to show lyrics: the Lyrics Window, the Dynamic-Island-style capsule, the floating overlay with word-by-word highlight, the menu bar, and the Touch Bar</sub></p>

<img src="docs/images/hero-engine.jpg" alt="Lyrimuse lyrics engine — Lyrics Manager, per-track resolution decision panel with every candidate scored">
<p align="center"><sub>Lyrics Manager, and the panel that shows why a song got the lyrics it got, with a score for every candidate</sub></p>

<img src="docs/images/hero-profile.jpg" alt="Lyrimuse listening profile — Last.fm stats, top charts, idle listening overview, yearly listening heatmap">
<p align="center"><sub>Your Last.fm numbers and charts, the overview you see when nothing's playing, and a GitHub-style heatmap of your year</sub></p>

<img src="docs/images/hero-customize.jpg" alt="Lyrimuse settings — live-preview editors, multi-select player picker with web players, Touch Bar lyrics">
<p align="center"><sub>The floating lyrics and the Dynamic Island both show a live preview while you edit them, you can pick more than one player, and the Touch Bar shows lyrics too</sub></p>

## Features

> Where every feature lives in Settings, and whether it is on or off after you install: see the **[feature list](docs/feature-list.md)**.

### Word-by-word synced lyrics, matched automatically
- **Word-by-word highlighting** that keeps up with the song as it plays.
- **Eighteen lyrics sources, searched for you**: NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind (through YouTube Music), Deezer, AMLL (a hand-curated word-by-word lyrics database), Soda Music (its own word-by-word timing), VIBE and Genie (both strong on Korean songs), PetitLyrics (strong on Japanese songs), Zing MP3 (strong on Vietnamese songs), Megalobiz (synced by its users, checked only for songs you play), Better Lyrics (the public lyrics cache of an open-source browser extension), Unison (the open lyrics database built by its community), and Apple Music's lyrics if you connect your account in Settings. Apple Music's lyrics need a subscription, and many of its tracks have word timing. You never have to search yourself.
- **Translation and romanization** under the original lyrics. If the source has a community translation, you get that. If not, turn on Translate When None Is Provided in Settings (it's off by default) and your Mac translates the lyrics with Apple's Translation framework, so they never leave your computer, with an online translator stepping in when that can't. Under Translation Sources you choose which translators run and in what order; the list also has Bergamot, which translates on your Mac, Microsoft Translator, DeepL, Niutrans and Google with your own API key, and any AI model you connect. There are 20 target languages. Romanization is decided line by line: a Chinese song with one Japanese line gets a reading on that line only, not pinyin all over the rest. Cantonese songs get Jyutping that understands whole words. Hokkien songs get the source's Hokkien reading, or Tâi-lô when it has none. For Japanese you can pick furigana instead: hiragana over the kanji only, handy if you're learning Japanese from songs. Eighteen more languages, including Russian, Thai, Greek and Hindi, get readings too, following each language's official romanization or an ISO standard. Per-word readings such as furigana, pinyin and Jyutping sit below the text, or above it if you set Reading Position to Above.
- **Duets split by singer.** When the source (or an AMLL entry) marks who sings which line, each part is shown on its own instead of two voices mashed into one block.
- **The Apple Music touches in the Lyrics Window**: background vocals on their own line under the main one, overlapping duet lines lit up together until both finish, and long held English words that swell and glow the way Apple Music does it.
- **Simplified or Traditional Chinese** for the lyrics, set separately from the app's own language.
- **Lyrics Manager**, for when you want to tidy up. Browse, edit, delete or search again for any song, delete many at once, and clear out the empty entries that ads and podcasts leave behind. If one song's timing is off, shift just that song. One button retries every song that still has no lyrics, and a full rescan re-picks your whole library with the current matching rules. Anything you fixed by hand is left alone. A Low Confidence filter lists the auto-matched lyrics with the lowest scores, so you can check them one by one. You can also import .lrc files or a whole folder, even for songs you haven't played yet, or have it watch a folder. While a local MP3, M4A, FLAC or other audio file is playing, it can also write the lyrics into the file, so other players show them too.
- **One song, one set of lyrics.** The same song played in different players or from different releases is recognized as one: its entries share the lyrics and your hand edits, and their play counts are added up. Entries for This Song in Lyrics Manager compares them line by line and splits off one that was matched by mistake.
- **Fix lyrics right from the Lyrics Window.** Search for other lyrics, re-match the song, or edit it in your own text editor. Editing word-by-word lyrics changes only the words, so every word keeps its timing.
- **Works offline** for any song whose lyrics are already cached.

### Listening profile and scrobbling: Last.fm and ListenBrainz
- **A full listening profile.** Connect Last.fm in one click from the Last.fm row at the top of the Settings sidebar (no API key to apply for, no token to copy and paste), or ListenBrainz by pasting its token, and you get today, last-7-days and all-time totals, what's playing right now, and your recent plays with covers, each with a heart for loving it (or taking the love back) on that service. The Lyrics Window, the capsule and Web Lyrics can show which listen of the song this is. By default each play is sent to Last.fm as the matching track in its catalogue, so duet credits, Simplified / Traditional spellings and tails like " - Single" or "(Remastered)" land on the real track page; switch to Raw in Settings to send exactly what the player reported. ListenBrainz has the same Matching Mode: it sends the same artist and title spelling as Last.fm and also adds MusicBrainz IDs ([how scrobbling works](docs/scrobbling.md)).
- **Top artists, albums and tracks** for the last 7 days, 30 days, year or all time, on Last.fm and ListenBrainz alike, each with how far it moved since the previous period. ListenBrainz charts are counted on your Mac from your listening history, the same way Last.fm counts them. Click an artist to see the songs of theirs you play most.
- **Footprint**, a tab of its own on both services' pages. It opens with your running totals: how many days since your first scrobble, how many of them had plays and the daily average, your biggest day, your current and longest streak, this year so far against the same stretch of an earlier year, and how far you are from the next round-number milestone. Below that come a GitHub-style heatmap of the year (click a day to see what you played most), when you listen by hour and weekday, where your top artists are from, and "On This Day", with what you played on this date in years past.
- **Every play is saved on your Mac first**, even before you connect Last.fm. Connect later and send the last two weeks or so with one click (Last.fm doesn't accept older plays). ListenBrainz has its own Backfill for the plays your Mac kept while it was paused or not connected.
- **You decide when a play counts**: at 50% like Last.fm's default, at 75% or 90%, or only when the song actually finishes, and whether tracks under 30 seconds count. Last.fm and ListenBrainz each have their own setting for both. You can also keep a player out of either service, so its plays never show up in that history.
- **The same history shows up in the Lyrics Window** when nothing's playing, so you get an overview instead of a blank screen (more on that below). With both services connected, Stats Source picks which one it comes from.

### Floating overlay, menu bar lyrics, Dynamic Island, Touch Bar, or a full lyrics window
- **Use several players, or let it pick.** Apple Music, Spotify and Kaset are read with Automation access. QQ Music, NetEase Cloud Music, Kugou Music (its iPad app and Kugou Concept on Apple Silicon Macs too), Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music and LX Music are read through macOS's MediaRemote and need no permission. Turn on any mix in Settings, or leave it on auto-detect and it follows whatever macOS shows as Now Playing.
- **Apple Music radio works too.** The lyrics keep up with each song on a station. While the host is talking you see the station's name and logo, not the song before. Radio gets its own timing offset, so you can fix a station once and forget about it.
- **So do players in your browser.** Pair your browser once and YouTube Music or Spotify Web works like any other player, with lyrics synced to the page's own progress bar. YouTube Music and Spotify installed as apps from Chrome, Edge or Brave count too. A one-click test tells you up front whether the browser can be controlled at all. Firefox, Zen and other Firefox-based browsers work too, once you install the [Lyrimuse extension](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/). During an ad the capsule turns black and shows how long is left and which ad of how many this is. YouTube Music ads get a skip button, or can be skipped automatically.
- **Pick how you want to see it**, any combination or none at all:
  - a desktop overlay you can drag anywhere, or pin to the top center or just above the Dock, and it stays above games running in borderless full screen;
  - a Dynamic-Island-style capsule at the top of the screen. Start from a style preset (Default, Minimal, Flush or Full) or save your own, and use Show Lyrics In to put the lyrics below the notch, in the ears on either side of it, in the middle of the menu bar row, or nowhere. It can show the album art and blur it behind the capsule, fade its lyric row so clicks pass through, and show on the Lock Screen if you turn that on. Expanded, it has a row of quick-action buttons you lay out yourself, or long-press or right-click to add, remove and move them right there; one of them, Open Menu Bar Panel, opens the panel right below the capsule. Click its audio wave to switch output devices and set the volume;
  - the Touch Bar on a MacBook Pro that has one, with the line scrolling along as it's sung, plus the album art and playback controls if you want them, and it steps aside while you type so typing suggestions show;
  - a resizable Lyrics Window modelled on Apple Music's lyrics page, with two columns, a blurred cover in the background, the whole song scrolling along to the current line, moving album art when Apple Music has a motion cover for the record, and the song's looping Spotify Canvas video as the background when it has one. Words fill in as they're sung, with your own weight, sung color and alignment, and HDR Highlight can light the sung part past white on an HDR display. Font Scale, spacing, dimming and Blur sliders set how big the lines are, how far apart, and how much the ones not being sung fade, and the romanization and translation can each have their own font, weight and color.
- **Menu bar lyrics (text mode).** The current line sits right in the menu bar. Long lines scroll instead of getting cut off halfway (you can switch back to cutting them off). A second row can show the next line, the translation or the romanization, and the capsule can do the same.
- **A menu bar panel you arrange like Control Center.** Click the menu bar icon for the song, playback controls and a grid of tiles. Drag, resize, add or remove tiles, long-press one for its settings and rearrange the bottom bar. You can lay out the tiles from Settings too. A shortcut opens the panel, and it works from the keyboard.
- **Drag the progress bar to seek**, in the Lyrics Window and in the capsule.
- **Shuffle, repeat, Favorite and volume** right in the Lyrics Window, wherever the player allows it: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Bodian Music, Amazon Music and YouTube Music in the browser each support some or all of them, and NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music and LX Music have Favorite. Favorite is in the expanded capsule too, and can have a shortcut.
- **Open the song where it lives** from the "⋯" menu or the info panel. Apple Music opens in the app, Spotify jumps to the track that's playing, and KKBOX opens the song, album or artist in its own app. QQ Music, Soda Music, Spotify, Amazon Music and YouTube Music (when you play it in Kaset) open the song, album or artist page on the web, and NetEase Cloud Music opens the song page. Lyrimuse found the link while fetching lyrics or read it from the player's own data on your Mac, so there's nothing to search.
- **When nothing's playing**, the Lyrics Window shows today's and this week's totals, an "On This Day" card, and your recent plays with covers, each one linking to its album or artist page in Apple Music.
- **A mini Lyrics Window**: a small card showing one line, two lines or the full scrolling lyrics, with its own background, text color, font, weight and sung color; word-by-word karaoke can be turned off for it alone.
- **Web Lyrics on your phone, tablet or stream.** Open the Lyrics Window in a browser on another device and use it as a second screen, with playback controls and tap-to-jump if you allow them. OBS Output puts the floating lyrics on your stream as a transparent browser source. Both stay on this Mac until you allow local network access, and other devices connect by scanning a QR code.
- **Song notes, album notes and artist bios.** Click the title, artist or album name in the Lyrics Window or the expanded capsule to read about them. Album notes and artist bios come from Apple Music, or, when it has nothing, from Soda Music (songs played in Soda Music, Chinese interface only), Kugou Music (songs played in Kugou Music, Chinese interface only), NetEase Cloud Music (Chinese interface only), the Wikipedia articles YouTube Music shows (in the interface language) or Last.fm; song notes come from QQ Music (Chinese interface only) or Last.fm.
- **Make it look the way you like**: the font (the system one, or your own .ttf / .otf files), size, text / background / shadow colors, saved themes or a color taken from the current album art, and the overlay's width, plus a flowing rainbow lyric color.
- **Hidden in screenshots, recordings and screen shares.** You still see it. Nobody else does.
- **Hides itself when you pause**, so it isn't sitting on your desktop doing nothing. It can also step aside for instrumentals, songs without lyrics and full-screen apps, and the overlay can follow you to the screen of the window you're using.

### Everyday details
- **English, Simplified Chinese, Traditional Chinese, Japanese, Korean, Spanish, French, German, Italian, Brazilian Portuguese, Vietnamese, Russian, Ukrainian, Thai, Turkish and Hindi**, and switching takes effect right away, no restart. Spotted a clumsy translation? Pull requests are welcome; each language has a style guide in `lyrimuse/Localization/`.
- **Liquid Glass on macOS 26.** Settings, the menu bar panel, the Lyrics Window, Lyrics Manager and the setup guide are built with it, and most of them can stay light or dark instead of following the system.
- **Keyboard shortcuts** for every action, from hiding all lyrics to liking the song. None are set out of the box, so you pick the keys. Every action also has a `lyrimuse://` link you can call from Shortcuts, Raycast or Alfred, and from Shortcuts a link can hand back the song that's playing ([URL Scheme](docs/url-scheme.md)).
- **Search in Settings.** Type in the sidebar and it scrolls to the matching row and highlights it, opening a collapsed group if it needs to.
- **Updates itself.** It checks on its own, or when you ask from the menu bar. Updates install from the Software Update page in Settings, with the release notes and progress right there, and you can opt in to beta builds. A downloaded update installs by itself when you're away and nothing is playing, and if one goes a day without installing, or a new version comes out while automatic downloads are off, a dot appears on the menu bar icon and a notification lets you know.
- **Start together with your players**, set per player and in either direction: open them when Lyrimuse opens, open Lyrimuse when they open, and if you like, quit Lyrimuse once all the players it follows have quit.
- **Launch Silently** if you'd rather it start with no windows at all, just the menu bar icon.
- **Moving to a new Mac?** Export your whole setup and import it there. If something goes wrong, there's also a one-click diagnostics export.

### Optional extras

<details>
<summary>ListenBrainz, Discord status, a shareable now-playing page, and daily / weekly / monthly / yearly digests</summary>

All of these are off until you turn them on in Settings:

- **Scrobble to [ListenBrainz](https://listenbrainz.org) as well.** Every play goes to both services from the same read of your player, so the two histories stay in step. With Last.fm Pro, plays from your iPhone (recorded through Last.fm) get copied into ListenBrainz too, so you end up with one history across both devices instead of two. You can also import your Last.fm history from an exported file. Its page has the same stats, charts and footprint as the Last.fm page, and you can delete a listen there; ListenBrainz removes it at the top of the hour. You can pause submitting, and plays stay on your Mac until you backfill them. A listen that fails to send waits in a queue and is sent again later. ListenBrainz has its own list of players to submit (separate from Last.fm's), and warns you when ListenBrainz is also connected to Spotify or importing from Last.fm, which would record every song twice.
- **A public "now playing" page you can share**: live playback, history, a guestbook, reactions, a visitor counter, a top-10 artists board, a vinyl record look, light and dark themes, and proper link previews in chat apps. The **[Web Features Guide](https://github.com/Yudaotor/nowplaying-workers#readme)** walks through it with screenshots.
- **Daily, weekly, monthly and yearly listening digests**, pushed to as many channels as you like: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack or a generic webhook. Each channel can send a test, and a delivery history shows what arrived.
- **Show what you're listening to on Discord.** Your profile and friends list show the player you're using, the song, the artist, the album art and a progress bar, and the song title and artist link to their pages on that player's site. The album line can show the line being sung, and you can add up to two buttons. A small Lyrimuse or player badge sits on the cover corner (or none), and a paused song can stay up with a pause icon. You choose which players count, can show only the player without naming the song, and can hide it for a while.

ListenBrainz and Discord sit under **Linked Platforms** at the top of the Settings sidebar, below Last.fm, Web Push is under **Labs**, and Push Alerts sits with the other sections. Each card comes with its own setup steps: where to get an API key or token, how to connect an account, how to get a webhook URL for your push service. The web page is the only one with a separate guide, and you don't need all of it. With just ListenBrainz set up, the page already shows live playback and history, no Cloudflare Worker needed. Deploy one if you also want the guestbook, reactions, visitor counter, top-10 board and faster updates; the guide covers that.

</details>

**Custom lyrics sources (experimental).** Under **Settings › Labs › Custom Lyrics Sources** you can add a lyrics source by choosing a JavaScript file on your Mac or pasting a script's https URL, and Lyrimuse then queries it alongside the built-in sources. The hosts a script declares, and any track IDs it asks to receive, are listed before you add it, and it is added only after you confirm. Each source runs in its own restricted process and can reach only those hosts, and you can test it with a song title from its detail panel. A script can come with settings, such as the address and access token of a server you run, which you fill in from the source's detail panel; credentials among them are stored in Keychain, and Lyrimuse puts them into the requests the script sends to its declared hosts without handing them to the script. A script can also ask you to choose a folder and read the .lrc, .ttml and .txt lyrics files in it. These, too, are listed before you add the source. Along with lyrics, a script can provide a link to the song's page, a cover and the usual spelling of the artist's name; the cover and the name are used when Lyrimuse has found none elsewhere. With Matching Algorithm set to Priority Order, sources that are turned on can be placed anywhere in the order. A source that provides its own lyrics rather than relaying another source's can be marked as an Independent Source in its detail panel (off by default), so that it and the other lyrics sources can confirm each other. A source added from a URL, or whose script names an update URL, is checked for updates at most once a day while it is turned on, or after it was turned off automatically (you can turn off Check for Updates Automatically), and you can click Check for Updates at any time; a new version is only announced, updating is up to you, and an update that asks for more access has to be confirmed again. When a script is signed, Lyrimuse remembers its public key and from then on accepts only updates signed with the same key. A source that keeps failing or uses too much memory is turned off automatically, and the list shows why; the lyrics it already found are kept, checking it again under Lyrics › Source brings it back, and errors while you're offline or its server is down don't count. When a server reports that 100 or fewer of the day's requests are left, they are kept for the song that's playing and for manual search, and background lookups wait until the quota resets. Any number can be added, and up to 10 can be turned on at once. The repository includes two example scripts, one for LRCLIB and a template for a server you run yourself. You can use them as they are or as a starting point for your own; the [script guide](docs/plugins/README.md) explains how to write one. Other scripts are yours to choose and add, and Lyrimuse doesn't review them; for problems with a script itself, please contact its author. This feature is still experimental, and the script interface may change in future versions.

## Getting Started

Releases are signed with the project's own certificate, not an Apple Developer ID, so none of the options below involve an Apple Developer account. The catch is that the first time you open the app, Gatekeeper says it's "from an unidentified developer". Homebrew (Option A) clears that for you. With the other options it's expected, not a bug, and Option B shows how to get past it once.

### Option A: Install via Homebrew (recommended)

```bash
brew install --cask yudaotor/lyrimuse/lyrimuse
```

This clears the one-time Gatekeeper quarantine automatically as part of installing, so there's no follow-up step. Open Lyrimuse from `/Applications` (or Spotlight) right after `brew install` finishes. `brew upgrade --cask lyrimuse` picks up new releases the same way.

### Option B: Download a pre-built release manually

1. Grab it from the [Releases page](https://github.com/Yudaotor/lyrimuse/releases). **Check which Mac you have first** ( → About This Mac → "Chip": `Apple M…` is Apple Silicon, `Intel Core…` is Intel):

   | Your Mac | Download |
   | --- | --- |
   | Apple Silicon (M1 and later) | `Lyrimuse-*-macos-apple-silicon.dmg` or `.zip` |
   | Intel | `Lyrimuse-*-macos-intel.dmg` or `.zip` |
   | Both kinds, from one download (several Macs) | `Lyrimuse-*-macos-universal.dmg` |

   With the dmg, double-click to mount and drag `Lyrimuse.app` onto the `Applications` shortcut next to it; with the zip, unzip and drag `Lyrimuse.app` into `/Applications`. Both formats install exactly the same app, and the zip comes with a `.sha256` if you want to verify the download (`shasum -c Lyrimuse-*.zip.sha256` from the same folder).

   The first two carry only the code for that chip, so take the one that matches your Mac. `-universal` carries both. Most people don't need it: it's for installing the same copy on several Macs with different chips. It's about twice the size, and on Apple Silicon, macOS 27 and later may warn that the app "needs to be updated" because it contains Intel code (Apple is removing Rosetta in macOS 28; nothing is actually wrong with the app).

   **Both architectures get in-app auto-updates.** The feed lists two entries for the same version, one per architecture: Apple Silicon is served the `-apple-silicon` build, Intel is served the `-intel` one, and Sparkle picks per machine on its own. If you installed `-universal`, the next update switches that Mac to the build for its chip. (v1.4.0 and earlier served Apple Silicon only; Intel users had to come back here by hand.)
2. On first launch, macOS will refuse to open it, with "Lyrimuse can't be opened because Apple cannot check it for malicious software" or "is from an unidentified developer." Clear it once, with whichever of these you're more comfortable with:

   - **Terminal (recommended, always works):**
     ```bash
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
     ```
     Then open the app normally. You only need to do this once per download.
   - **System Settings → Privacy & Security:** Try opening the app once (it'll be blocked), then open **System Settings → Privacy & Security**, scroll to the bottom, and click **Open Anyway** next to the Lyrimuse warning. Confirm once more if prompted.
   - **Right-click → Open (macOS 14 only):** In Finder, right-click `Lyrimuse.app` and choose **Open**, then confirm once more in the dialog. Apple removed this shortcut in macOS 15.

   Only do this for a build you actually trust: the one from this repo's Releases page, or one you built yourself.

### After any option

Open Lyrimuse from `/Applications`. The first-run wizard walks you through picking a player (Apple Music, QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Spotify, Kaset, Pear Desktop, Aeri, Spotube, Reamp, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana, Serato DJ, IINA, Any Listen, VLC, LX Music, WeRead, Apple Podcasts, or auto-detect), granting Automation access if you picked Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana or VLC (the others need no permission to read basic track information), and enabling its lyrics engine (so lyrics/artwork keep resolving even when the window's closed). Complete the wizard and lyrics will appear right away (see [lyrimuse/README.md](lyrimuse/README.md) for more build options).

That's all you need for lyrics. The optional extras can be set up later from Settings, whenever you want them.

<details>
<summary><b>Hand the install to an AI</b></summary>

Running an AI agent that can use the terminal on your Mac (Claude Code, Codex CLI, Gemini CLI, …)? Paste the block below into it as-is, and it will do everything in Options A/B for you. The instructions only let it install this one app. It won't use `sudo` or touch system-wide security settings:

```text
Please install Lyrimuse — an open-source macOS menu-bar lyrics app
(https://github.com/Yudaotor/lyrimuse) — on this Mac, following these rules exactly:

1. Preferred path (if `brew` exists):
     brew tap yudaotor/lyrimuse
     brew trust --cask yudaotor/lyrimuse/lyrimuse
     brew install --cask lyrimuse
   If this Homebrew doesn't know the `trust` subcommand, skip that line — older
   versions don't need it.
2. If Homebrew is not installed, do NOT install Homebrew. Instead: check the CPU
   with `uname -m`, download the latest release asset from
   https://github.com/Yudaotor/lyrimuse/releases — `Lyrimuse-v<version>-macos-apple-silicon.zip`
   for arm64, `Lyrimuse-v<version>-macos-intel.zip` for x86_64 — verify it against
   its `.sha256` file (`shasum -c`), unzip, move `Lyrimuse.app` into
   /Applications, then clear the Gatekeeper quarantine flag on that one app only:
     xattr -dr com.apple.quarantine /Applications/Lyrimuse.app
3. Safety rails: no `sudo` anywhere (nothing here needs it); never run
   `spctl --master-disable` or otherwise weaken Gatekeeper system-wide; never
   remove the quarantine flag from anything except /Applications/Lyrimuse.app.
4. Do not build from source unless I explicitly ask.
5. Launch it (`open -a Lyrimuse`) and verify it is running (`pgrep -x lyrimuse`
   prints a PID).
6. A first-run wizard will appear — that part is mine to click through. Tell me
   it will ask me to pick a music player, to grant Automation access (only if I
   pick Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana or VLC), and to
   enable the background lyrics engine — then hand control back to me.
Finally, report what you did and anything that failed.
```

</details>

<details>
<summary><b>Build from source</b></summary>

**One-time prerequisites** (skip anything you already have):

```bash
xcode-select --install
brew install go
```

The first command installs Xcode's Command Line Tools; if `swift --version` already works, you have them. The second installs Go. Any version from 1.21 up will do, and `build.sh` switches to 1.27.4 on its own.

Then `build.sh` builds both the app and its lyrics engine (the background process named `lyrimuse-engine`) in one shot:

```bash
git clone https://github.com/Yudaotor/lyrimuse.git
cd lyrimuse/lyrimuse
./build.sh
```

By default it builds for this machine's architecture. `./build.sh --universal` builds one app with both arm64 and x86_64.

`build.sh` ends by listing the architectures of every binary in the bundle and flags anything that doesn't match the target, whether a slice is missing or there's an extra one. Don't assemble release assets by hand: `./package.sh` builds each architecture once and produces a zip + sha256 + dmg for each, plus a dmg with both, refusing to package if the architectures are wrong.

Auto-detect and every player except Apple Music, Audirvana and Serato DJ also need [ungive/media-control](https://github.com/ungive/media-control). `build.sh` installs it via Homebrew automatically if it's missing, so this isn't a step you need to do yourself either.

</details>

## FAQ

### How do I get floating Apple Music lyrics on my Mac desktop, always on top?
Turn on the desktop overlay in Settings. It stays above every window, on every Space. Drag it wherever you like, or pin it to the top center or just above the Dock. If the lyrics have word timing, each word fills in as it's sung. You can hide it from screenshots, recordings and screen shares, and have it disappear while the music is paused. Every other supported player works the same way, and so do web players; [the question below](#does-it-work-with-spotify-qq-music-or-netease-cloud-music-or-only-apple-music) lists them all.

### Can I show Spotify lyrics in the Mac menu bar?
Yes. Turn on menu bar text mode and the current line appears in the menu bar, for Spotify or any other supported player. Long lines scroll instead of being cut off, and a second row can show the next line, the translation or the romanization. You don't need to connect a Spotify account. Lyrimuse asks once for Automation access to Spotify, which gives it the exact playback position and makes the playback buttons work. If you say no, the lyrics still show, but the timing comes from macOS's MediaRemote and can be about a second off.

### Does it show word-by-word lyrics for QQ Music, NetEase Cloud Music, Kugou or Soda Music?
Yes, as long as the lyrics have word timing. NetEase Cloud Music, QQ Music, Kugou, Soda Music, AMLL and Apple Music often do, and those lines fill in word by word. Lyrics with only line timing light up a whole line at once. The player doesn't limit where lyrics come from, either: a song playing in Soda Music can end up with QQ Music's word-by-word lyrics if those score best.

### Do I need an Apple Developer account to install this?
No. Releases are signed with the project's own certificate instead of an Apple Developer ID, so neither you nor the project needs one. It's also why there's a one-time Gatekeeper step, described in Getting Started above.

### Is Lyrimuse on the Mac App Store?
No. Install it with Homebrew (Option A above) or download it from the [Releases page](https://github.com/Yudaotor/lyrimuse/releases) (Option B). Either way, updates come through the app after that.

### Is Lyrimuse free?
Yes. It's open source under GPL-3.0. There's no paid version, no in-app purchase and no account to sign up for. Last.fm and the other services are up to you. If it's useful to you and you'd like to support it, you can [sponsor it on GitHub](https://github.com/sponsors/Yudaotor) or [buy the author a coffee](https://yudaotor.github.io/donate/) with Alipay or WeChat Pay.

### Can I control QQ Music, NetEase Cloud Music or Soda Music when another app holds system media focus?
Yes. When something like a browser video holds macOS's Now Playing, the system's media keys go to it; Lyrimuse then presses play/pause, previous and next in QQ Music's, NetEase Cloud Music's, Kuwo Music's, MyGo Music's or Cog's own menu bar, on Soda Music's or Bodian Music's play bar, in IINA's music mode window, or on Any Listen's player bar, instead, leaving the player in the background. This needs Accessibility access (Settings → Players); without it, those buttons open that page. Seeking isn't available in this state. On macOS 27.3 and later the permission lives in **System Settings → Privacy & Security → System & App Protection Override**, where you can allow all apps or only the players you choose; macOS 27.0–27.2 call the page **Device Control and Data Access**, and earlier releases **Accessibility**. VLC is sent the same commands through its own AppleScript instead, which needs Automation access.

### Does it work with Spotify, QQ Music, or NetEase Cloud Music, or only Apple Music?
All of those, plus Kugou Music, Kuwo Music, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset (a YouTube Music app), the open-source YouTube Music desktop app Pear Desktop, the native YouTube Music client Aeri (formerly ytm-rs), written in Rust, the open-source music client Spotube, which gets its catalog from plugins, the Winamp-style player Reamp, the lossless and hi-res local player VOX, the free local player Pine Player, which plays nearly every format, the classic local player foobar2000, ported from Windows, the open-source local player Cog, which handles chiptune and tracker formats too, the local player Swinsian, built for large libraries, Plexamp, Plex's music player for your own server, the open-source MyGo Music, which plays local files and adds other sources through plugins, the audiophile hi-res player Audirvana, the DJ software Serato DJ, widely used by professional DJs, the open-source mpv-based media player IINA, the open-source LX Music, the open-source private music player Any Listen, the open-source media player VLC from VideoLAN, WeRead for audiobooks, and Apple Podcasts, built into macOS, whose episodes aren’t treated as songs, but when Podcasts has cached an episode’s transcript, it shows word by word (needs Full Disk Access), so thirty-one players in all. Or let it auto-detect whatever macOS shows as Now Playing. Spotify podcast episodes show the episode title, show name and artwork, and if Spotify has a synced transcript, it shows word by word. Apple Music, Spotify, Kaset, VOX, Swinsian, Audirvana and VLC ask for Automation access (Spotify, Kaset, VOX and Swinsian use it for exact timing and the playback buttons; Audirvana reports nothing to Now Playing, so the track, its position and the playback buttons all go through it; VLC uses it only for volume and for the playback buttons while another app holds Now Playing). The other twenty-four need no permission to read basic track information through macOS's MediaRemote; shuffle, repeat and like buttons for QQ Music, NetEase Cloud Music, Kugou Music, Kuwo Music, Bodian Music, Soda Music and Amazon Music, and the shuffle, repeat and volume of Reamp, foobar2000 and Cog, need Accessibility access; Pine Player uses it to read its progress bar, since it reports the position only to the second. IINA uses it to read its progress bar too, since the position it reports when a track starts runs a few tenths of a second late. With its music mode window open, Lyrimuse also uses it to press that window's loop button, and its play/pause, previous and next buttons when another app holds Now Playing. Any Listen uses it to press the play-order and favorite buttons on its player bar, and its play/pause, previous and next buttons when another app holds Now Playing. VLC's shuffle and repeat buttons, and reading its playlist to fetch lyrics for the next songs ahead of time, use it too, but only when Lyrimuse already has this permission; it is never requested for VLC. With KKBOX, StreetVoice, Amazon Music, LX Music or Any Listen, the lyrics that app already saved for the song are considered too, and none of them is ever contacted.

### Can I show KKBOX or Amazon Music lyrics on my Mac?
Yes. Both are read through macOS's MediaRemote, so there's nothing to grant, and their lyrics show in the overlay, the menu bar, the capsule and the Lyrics Window like any other player's. If KKBOX or Amazon Music already saved lyrics for the song, those are considered too and get extra weight. Lyrimuse never signs in to either service or sends them anything. The other sources are still searched, so if one of them has something better, like word-by-word timing, that one wins.


### Does it work with LX Music (洛雪音乐)?
Yes. LX Music is read through macOS's MediaRemote, so there's nothing to grant. When you play a song in LX Music, the lyrics it saved for that song (word by word when the platform has them) are considered too and get extra weight, and the next songs in the list you're playing get their lyrics ready ahead of time. Lyrimuse only reads LX Music's data on your Mac and never sends it anything.

### Does it work with a YouTube Music desktop app?
Yes, with [Kaset](https://github.com/sozercan/kaset), a native, open-source YouTube Music app for the Mac. Kaset is read with Automation access, which gives exact timing and working playback buttons, and YouTube Music's own lyrics are among the candidates. [Pear Desktop](https://github.com/pear-devs/pear-desktop), an open-source desktop client, works too, through macOS Now Playing with no extra permission. [Aeri](https://github.com/grapedjuice/ytm-rs) (formerly ytm-rs), a native YouTube Music client written in Rust, works the same way. YouTube Music in the browser works too, see below.

### What do the desktop lyrics look like?
Like karaoke on your desktop. The current line floats over your windows, each word fills in as it's sung when the lyrics have word timing, and the translation or romanization can sit alongside. You can change the font, size, text, background and shadow colors, and width, and let the text color follow the album art. The same lyrics can also go in the menu bar, in a Dynamic-Island-style capsule under the notch, or in a full Apple-Music-style lyrics window, in any combination.

### Does the Dynamic Island capsule work on a Mac without a notch?
Yes. On a screen without a notch, like an older MacBook or an external display, the capsule sits at the top center, as tall as the menu bar. You choose which screen it goes on in Settings.

### Will lyrics work without an internet connection?
Yes, for any song it has already found lyrics for, since those are cached on your Mac. The first lookup for a song needs a connection, and so does online translation.

### Does any of my data leave my Mac?
To find lyrics, it has to ask the lyric sources about the song that's playing: NetEase, QQ, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz, Better Lyrics, Unison, and Apple Music if you connected it. If you have added custom lyrics sources and they are turned on, the details of the song being looked up also go to the scripts you added, together with the track IDs the player provides and the ones other lyrics sources found for the song, when a script declares them and you confirmed it, and each script can reach only the hosts it declares. The settings you fill in for a script and the lyrics files in a folder you choose for it can also be sent to those hosts. Cover art, Apple Music links and a song's credited artists come from the iTunes Search API, and other spellings of an artist's name come from MusicBrainz. For the occasional song whose title is written differently across services and can't be matched any other way, up to two lines of the lyrics found so far are sent to NetEase as search terms; with NetEase turned off under Lyrics Sources, they aren't. Machine translation is off by default; with Translate When None Is Provided turned on, lyrics are translated on your Mac first, and only the lines it can't translate go to an online translator (by default Google's web translation, then MyMemory). Microsoft, DeepL, Niutrans, Google with your own API key, or an AI model get lyrics only if you set them up under Translation Sources. Your listening history, cached lyrics and settings stay in files on your Mac unless you connect Last.fm, ListenBrainz or the optional web relay. Anonymous usage data (versions, which features are on, crash summaries; never song titles or accounts) is sent once a day by default, and you can turn it off in Settings › About. The full list is under [License and Copyright](#license-and-copyright) below.

### Can I get Japanese/Korean romanization or Chinese translation of the lyrics?
Yes. Romanization is decided line by line, so a song that mixes languages only gets readings where they belong. Japanese can show romaji or furigana (hiragana over the kanji). Translation comes from the lyric source's community translation when there is one, otherwise from on-device or online machine translation once you turn on Translate When None Is Provided (off by default), into any of 20 languages.

### Which macOS versions does it support?
macOS 14 Sonoma or later (Sequoia, Tahoe and newer), on Apple Silicon or Intel. Apple's on-device translation needs macOS 15 Sequoia or later; on macOS 14, turn on Bergamot under Translation Sources to translate on your Mac.

### Does it support Intel Macs?
Yes, with a package of its own (see Option B above). Auto-updates work on Intel too, since v1.5.0, so new versions show up just like they do on Apple Silicon.

### Can it show lyrics for YouTube Music or Spotify playing in a browser?
Yes. Pair your browser once in Settings and YouTube Music or Spotify Web works like any other player. The lyrics follow the page's own progress bar instead of guessing, and a one-click test tells you before you commit whether your browser can be controlled. In Firefox, Zen and other Firefox-based browsers, install the [Lyrimuse extension](https://addons.mozilla.org/firefox/addon/lyrimuse-bridge/) first.

### Can it scrobble Apple Music to Last.fm on a Mac?
Yes, that's the other half of the app. Connect Last.fm in one click from Settings and every play from Apple Music (or any other supported player) gets scrobbled, with a live "now playing" status. Plays are saved on your Mac first, so the ones from before you connected aren't lost: once connected, click Backfill to send those from the last two weeks or so. You pick when a play counts (50%, 75%, 90% or the whole song), can leave some players out, and can send to ListenBrainz at the same time.

### How does Lyrimuse avoid picking the wrong lyrics?
It doesn't just take the first source that answers. Every result from every source is scored the same way: how well the title, artist, album and length match, plus things like whether it has word timing. The highest score wins. You can look at that decision for any song, with every candidate's score and the reason the winner won. If a better match turns up later, Lyrimuse can switch to it by itself, but lyrics you picked by hand are locked and never replaced. Manual search shows the same scores and labels, so a wrong version is easy to spot before you pick it.

### What if the lyrics are out of sync or wrong?
If the timing's off, shift it for that song; the offset is remembered. If it's the wrong lyrics or the wrong version, open manual search. You'll see every result from every source with its score, and whatever you pick is locked, so automatic matching won't swap it out. You can also edit any song's lyrics by hand in Lyrics Manager.

### Can I save the lyrics as .lrc files?
They already are. Every song with lyrics gets a `.lrc` file with line timing, plus `.tr.lrc` for the translation and `.roma.lrc` for the romanization when those exist. Word-by-word timing is saved separately, as TTML by default. In Settings you can switch it to `.yrc` (NetEase's YRC format), Enhanced LRC, QRC or KRC so other players can read it, and keep more than one. The files are in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/`, and you can move the folder in Settings.

### Is LyricsX still maintained, and how is Lyrimuse different from LyricsX or Lyric Fever?
LyricsX's last release was v1.6.3, in April 2022. It runs on macOS 10.11 and later and works with Apple Music, Spotify and a few older players. Lyric Fever focuses on Spotify and Apple Music and needs macOS 15. Lyrimuse needs macOS 14 and adds QQ Music, NetEase Cloud Music, Kugou, Kuwo, Bodian Music, Soda Music, KKBOX, StreetVoice, Amazon Music, Kaset, Pear Desktop, Aeri, Spotube, Reamp, Pine Player, foobar2000, Cog, Plexamp, MyGo Music, Serato DJ, IINA, Any Listen, VLC, WeRead and LX Music, players in your browser, per-line pinyin / Cantonese Jyutping / Hokkien Tâi-lô / Japanese and Korean romanization plus readings for eighteen more languages such as Russian and Thai, and Last.fm / ListenBrainz scrobbling with your own listening stats. The side-by-side table is on [the comparison page](docs/lyrics-apps-comparison.md).

## Troubleshooting

If lyrics don't show up, open **Lyrics Sources** in Settings and click **Test** to see which source can't be reached. If that doesn't sort it out, use **Export Diagnostics** and attach the file to an [issue](https://github.com/Yudaotor/lyrimuse/issues); it already includes the full self-check of the background service.

<details>
<summary>Command-line self-check</summary>

The same check, run from Terminal:

```sh
/Applications/Lyrimuse.app/Contents/Resources/lyrimuse-engine healthcheck
```

Add `-local-only` to skip the network, or `-json` for JSON output.

</details>

## Feedback

- **Problems and ideas**: in the app, open Settings › About › **Report an Issue**, or right-click the menu bar icon and choose **Help › Report an Issue…**. It opens a new GitHub issue with your version, macOS and current player already filled in; pick the kind of report: bug, lyrics missing or wrong, player request, or feature request.
- **Wrong lyrics for one song**: open **Search for Lyrics** for that song in the **Lyrics Manager** and click **Can't find the right lyrics? Report it on GitHub** at the bottom left. The song details, the lyrics source in use and the sources that returned results come along.
- **Questions**: ask in the [Q&A category](https://github.com/Yudaotor/lyrimuse/discussions/categories/q-a) of Discussions.
- **Chat with other users**: join the [Discord server](https://discord.gg/N7gVy66Gp3), the [Telegram group](https://t.me/lyrimuse) or the [QQ group](https://qm.qq.com/q/Nb4TlwfnQy) (791558369, in Chinese). Ask questions, report problems or suggest features there too; Chinese has its own chat channel and feedback forum on Discord.
- **No GitHub account**: email yudaotor@qq.com. The envelope button on the **Report an Issue** row in Settings › About fills in your version and macOS; right-click it to copy the address.
- **Security issues**: report them privately as described in [SECURITY.md](SECURITY.md), not in a public issue.

## Uninstalling

If you installed with Homebrew, one command is enough. It stops the background lyrics engine too:

```bash
brew uninstall --cask lyrimuse
```

To delete your settings, lyrics cache, logs and Keychain credentials as well, use `brew uninstall --zap --cask lyrimuse` instead.

If you installed by hand, **dragging `Lyrimuse.app` to the Trash is not enough**: the background lyrics engine stays registered with the system. Download the uninstall script first and see what is installed:

```bash
curl -fsSLO https://raw.githubusercontent.com/Yudaotor/lyrimuse/main/lyrimuse/scripts/uninstall.sh
zsh uninstall.sh
```

- `zsh uninstall.sh --services`: stops the background services and keeps your data
- `zsh uninstall.sh --purge`: deletes settings, caches and logs as well; it lists everything first and asks you to type `yes`

Then drag `Lyrimuse.app` to the Trash.

## License and Copyright

- **Lyrimuse itself is [GPL-3.0](LICENSE).** The open-source components and dictionary data shipped inside the app (media-control, Sparkle, KeyboardShortcuts, and the OpenCC, rime-cantonese and taibun dictionaries) keep their own licenses; the full texts are in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES), which is also bundled into the app and can be opened from **Settings → About → Third-party licenses**.
- **Lyrics, artwork and track metadata belong to their respective rights holders.** Lyrimuse only looks them up, caches them and displays them: whatever the public lyric APIs return is stored on your own Mac (`~/Library/Application Support/me.yudaotor.lyrimuse/`) for your own viewing. The cache can be deleted at any time from Lyrics Manager or by removing that folder. Lyrics leave your Mac only through features you turn on: listens sent to ListenBrainz include the song's lyrics, the web relay sends the current lyrics to your own now-playing page, your Discord status can show the line being sung, and online fallback translation sends the lines to the translator. The one exception is part of the lyrics search itself: with the NetEase source on, when nothing else matches a song's title, up to two lines of the lyrics found so far are sent to NetEase as search terms. Lyrics from Megalobiz come through its public API, which is for personal, non-commercial use: Lyrimuse asks it only about songs you play or search for yourself, never downloads its catalog in bulk, and links to the song's lyrics page on megalobiz.com from the Lyrics Window's song info, the web lyrics page, Lyrics Manager and lyrics search. Lyrics from Better Lyrics are read from the public cache of that open-source browser extension, without an API key; most of what it has cached originally comes from Apple Music. Lyrics from [Unison](https://unison.betterlyrics.org/) come from its public API without an API key; wherever they appear, Lyrimuse shows “Lyrics from Unison” and who submitted them, and it removes its local copy when Unison takes a lyric down. They are not sent to ListenBrainz, the web relay or Discord.
- **Lyrimuse is an independent open-source project.** It is not affiliated with, endorsed by or connected to Apple, Tencent (QQ Music), NetEase (NetEase Cloud Music), Kugou, Kuwo, Douyin (Soda Music), KKBOX, Amazon (Amazon Music), China Mobile (Migu Music), Spotify, Kaset, LX Music, Google (YouTube Music, Google Translate), Microsoft, DeepL, Niutrans, Last.fm, ListenBrainz, MusicBrainz, LRCLIB, LyricFind, Deezer, Naver (VIBE), KT (Genie), SyncPower (PetitLyrics), VNG (Zing MP3), Megalobiz, Better Lyrics, Unison, AMLL or SponsorBlock. Their names and trademarks belong to their owners and appear here only to say which players, lyric sources and services are involved.
- **This is everything that leaves your Mac.** Every outbound request is written to a local audit log — host and operation only, never parameters or credentials — which "Export diagnostics" includes. Open any item for the details:

<details>
<summary>Looking up lyrics</summary>

Lyrics resolution sends the track's artist, title and album (plus the duration, for sources that accept it) to the eighteen lyric sources above; a source you turn off under Lyrics Sources is no longer asked for lyrics, and lyrics already cached stay in use. Three of the sources do more than supply lyrics while they are on, and that stops as well when you turn them off. NetEase is asked for the track list of the song's album; when too few sources return lyrics, the artist, album and title are also used to look up the title NetEase lists for the song, and if that still finds nothing and some lyric text is already at hand, up to two lines of it are sent to NetEase as search terms. QQ Music is asked for the usual spelling of an artist's name (only the artist name is sent) and for the song's QQ Music page link and a backup cover (artist and title, then the song's details by its QQ Music ID); when the player reports no artist, only the title is sent. The Apple Music catalog is asked for the song's original-language title, its credited artists and the language it is sung in, by the song's ISRC or Apple Music track ID; these requests are anonymous and need no connected account. MusicBrainz and the iTunes Search API are not lyric sources and have no switch. MusicBrainz is asked by artist name: once for a Chinese name for each new artist whose name has no Chinese characters, and for the artist's other registered spellings when a lyrics search comes up short (Last.fm's Smart matching does the same when it finds no proper entry for a song in Last.fm's catalog, and then also sends the artist and title to the iTunes Search API and, when the artist's name is in Chinese, Japanese or Korean, to YouTube Music search, to find the name the artist is credited under in English); with Last.fm connected, the charts also look up their artists there by MusicBrainz ID for country/region and links, and their albums by the artist's MusicBrainz ID plus the album name for the album's Spotify link. Once an album is found, its public Spotify embed page (open.spotify.com) is requested by that Spotify album ID to get Spotify links for the songs in the charts, with no sign-in; this too happens only with Last.fm connected.

</details>

<details>
<summary>Covers, artist bios and track details</summary>

In the background, Lyrimuse also checks the songs in its cache to recognize different versions and spellings of the same song: by ISRC with MusicBrainz, by Apple Music track ID with the Apple Music catalog, and by NetEase song ID with NetEase. Only those IDs are sent, and this runs even when the lyric sources are off. The iTunes Search API receives the artist, title and album (or an Apple Music track or album ID when one is known): once per new song for cover art and the Apple Music link, to fill in the album when the player reports none, and, when a lyrics search comes up short, to check the song's credited artists and original-language title in a few regional stores; the app's cover art and idle page also send artist + title to it. With Kaset or Pear Desktop, the cover it reports is downloaded from YouTube Music's image server (googleusercontent.com), and each new video ID it plays is sent to YouTube Music once to check whether it is a podcast episode (those aren't treated as songs). With Aeri, a video ID Lyrimuse can identify is checked the same way, and with its Stream Deck connection turned on, Lyrimuse only talks to Aeri's own port on this Mac. With LX Music's Open API turned on, Lyrimuse only talks to LX Music's own port on this Mac, and when the system has no cover for the song it downloads the one LX Music points to, once. Album notes and artist bios request the album's and artist's public Apple Music pages by their Apple Music IDs — no Apple account involved; when the interface is in Chinese and Apple Music has no artist bio or album notes, the song's NetEase Cloud Music ID is used to look up its credited artists and its album, then NetEase's introduction of that artist or album is fetched by its ID, again without signing in. With the interface in Chinese, song notes also request the song's details from QQ Music by its QQ Music song ID, likewise without signing in. While QQ Music is playing, the same details are requested once per song in any interface language, to tell audiobooks and other spoken programs apart from songs (their subtitles still show, but they aren't scrobbled or shown as a song). An artist's birth or formation date and genres are requested from the Apple Music catalog by the artist's ID, anonymously. NetEase's artist and album introductions, QQ Music's song notes and that Apple Music catalog request are skipped while the corresponding lyric source is turned off; what has already been fetched still shows. When Apple Music has no moving album art for the album, its QQ Music album ID is sent to QQ Music to check for an animated cover; if there is one, the video's address is requested by its QQ Music video ID while the Lyrics Window is open, and the video is downloaded from QQ Music's video server (tencentmusic.com), without signing in. If QQ Music has none either, the song's NetEase Cloud Music ID is sent to NetEase to check for one, under the anonymous guest identity NetEase gives visitors without an account; the video comes from NetEase's video server (126.net). While Kugou is playing, the artist and title go to Kugou's web search once to find the song's web page, with no sign-in. While Kuwo Music is playing something it reports without an album, the artist and title go to Kuwo's search, and the album ID found there goes to Kuwo once for that album's details, to spot spoken content such as stories and audiobooks (not counted as listens or treated as songs), with no sign-in. While Bodian Music is playing, the Kuwo album ID of the song goes to Kuwo once per album for the same purpose, also with no sign-in. The Lyrics Window's Spotify Canvas background only reads the cache Spotify keeps on your Mac and asks Spotify for nothing; a video found there is downloaded once from Spotify's CDN (canvaz.scdn.co), sending only the video's address. Album notes and artist bios may also search YouTube Music for the album by artist and album name (songs played in Kaset or YouTube Music on the web use the album and artist IDs the player reports) and fetch the Wikipedia description on its album and artist pages; for songs played in Soda Music, the album's and artist's public share pages are requested by the IDs Soda Music reports. Neither needs an account. With the interface in Chinese, for songs played in Bodian Music and songs LX Music plays from Kuwo, the song's Kuwo ID is sent to Kuwo to look up its album and artist IDs, and the album's and artist's introductions are then requested by those IDs, again without signing in. For songs played in Kugou Music, the engine asks Kugou once which album the playing file belongs to; with the interface in Chinese, Kugou's album introduction is then requested by that album ID and the artist's by the album artist's ID, again without signing in.

</details>

<details>
<summary>Translation</summary>

The machine-translation fallback (off by default, and used only when on-device Apple translation is unavailable) sends the **lyric text itself**, in chunks, to Google's web translation endpoint first and whatever is still untranslated to MyMemory; the MyMemory request carries a randomly generated e-mail parameter — never yours. Downloading a Bergamot translation model (the feature is off by default) fetches it from Mozilla's servers, which see your IP address and which languages you pick. That order is the default: under Translation Sources you can reorder the sources and turn each one on or off, and with every online source off, no lyrics are sent out for translation. Microsoft Translator, DeepL and Niutrans are in the same list, off by default; turn one on and the lyric text also goes to it when its turn comes, together with the API key you entered, which is kept in the macOS keychain. The Google row in that list also takes your own Google Cloud Translation API key: with one entered, Google's turn sends the lyric text and the key to the Cloud Translation API (translation.googleapis.com) first, and to the web endpoint only if the key is rejected or unavailable; that key is kept in the keychain as well. The AI Model row (also off by default) sends the lyric text, and the API key if you entered one, to the OpenAI-compatible address you fill in, such as OpenAI, Gemini, Claude, DeepSeek, OpenRouter or Groq; point it at a model running on this Mac (Ollama, LM Studio) and the lyrics stay on your Mac. That key is kept in the keychain too.

</details>

<details>
<summary>Music video segments, DNS lookups and update checks</summary>

While a music video plays in YouTube Music, the first four characters of the video ID's SHA-256 hash go to SponsorBlock to find the video's non-music segments so the lyrics line up with the picture; SponsorBlock can't tell from that which video it is. When the system DNS can't resolve a lyric source's domain, it is looked up over DNS-over-HTTPS via Cloudflare (1.1.1.1) and Google (8.8.8.8). The About page asks the GitHub API for the star count at most once every six hours, and, if you opt into beta updates, for the release list at most once an hour; update checks fetch the appcast and the update from GitHub Releases, or from the author’s mirror at dl.yudaotor.me (Software Update › Update Source; on Automatic, the mirror is tried first in mainland China), and send no system profile. While Last.fm is connected with the built-in API Key and that key has Pro, the Last.fm page reads a small file from the same mirror at most once every six hours to show when Pro runs out; the request carries nothing about you.

</details>

<details>
<summary>Anonymous usage data</summary>

“Share Anonymous Usage Data” is on by default (Settings › About › Diagnostics & Data; the welcome screen on first launch has the same switch). At most once a day it sends the author's own server (telemetry.yudaotor.me, a Cloudflare Worker) a random install ID generated on your Mac, whether Lyrimuse was freshly installed or upgraded from an older version, the Lyrimuse and macOS versions, the chip, the Mac model identifier (such as `Mac17,3`) and, when the built-in display has a notch, its size, whether the display supports touch, and the layer, position and size of system windows near the notch that sit above normal windows (only Apple's own processes are named), the interface and system languages, the region set in macOS settings, which features are on (display surfaces, selected players, which built-in lyric sources are turned off, which matching algorithm is selected, the translation and pronunciation switches, whether Lyrimuse shows in the Dock, opens at login and gets beta updates, whether accounts such as Last.fm are connected, which third-party players and browsers you trust (bundle IDs only), which web players you paired, whether Lyrimuse came from Homebrew or a direct download, which formats word-by-word timing is saved in (TTML, YRC and so on), the names of settings you changed from their defaults (not the values), which option is selected in multiple-choice settings such as the menu bar icon style, the range that the width, expanded width and font size of Notch Lyrics fall into, and which permissions the selected players are missing), the state of software updates (whether automatic checks and automatic download and install are on, how long a downloaded update has been waiting, the result of the last update check, which update sources the last check and the last download used and which one is selected, whether Lyrimuse runs from an Applications folder, a disk image, a copy macOS moved to a temporary location or elsewhere (never the path), and how long it has been running), which players played music on previous days, how many times the app hung (for the first few hangs each day, also how long it lasted, how soon after launch or wake, the last player used, which Lyrimuse windows were open, which page of Settings was showing and how many times it was laid out during the hang, if Settings was open, the system thermal state and memory pressure, how many memory pages Lyrimuse had to read back from disk meanwhile, how much memory Lyrimuse was using at that moment (as a range), how much CPU time Lyrimuse’s main thread used during the hang, whether that thread was waiting for something or for its turn on the processor and at what priority, how late Lyrimuse’s own hang check ran, whether it was a test hang started on purpose from a debug link, whether the screen was locked or off, how long it had been since the Mac was unlocked, whether macOS had lowered Lyrimuse’s priority, and the main thread’s call stack: system function names and code offsets inside Lyrimuse, along with the build ID of the running program; for a hang that never recovered, also the call stacks of up to four other threads in the same form, with their thread or queue names) and how many of those hangs came while the screen was locked or the priority lowered, how many times macOS stopped a Lyrimuse window’s layout from looping endlessly (which window, its class name and the layout pass), and how many times you opened the lyrics window, picked lyrics yourself, adjusted the timing, shared a lyric card, wrote lyrics into a song file or expanded Notch Lyrics (and how many of those by touch), and how many of the songs you played had word-synced, line-synced or plain-text lyrics, were instrumental or got no lyrics (and how many of those because no lyric source responded, because a source lists the song but has no lyrics, or because no source has it), which lyric source the word-synced, line-synced and plain-text ones came from, whether the word-synced and line-synced ones were read from your Mac or fetched online, and how many of those with lyrics were in each language (judged from the lyrics); when Lyrimuse or the lyrics engine crashes, it also sends a crash summary (the exception type and signal, the reason macOS gave for ending the process (paths removed; it can include a window’s position and size), the day it happened, the function names on the stack with paths removed, the build ID of the crashed program, which kinds of Lyrimuse windows were open and which Settings page was showing if it was open, and whether it was a test crash started on purpose from a debug link). Along with the earlier days' activity it also sends, as ranges only (such as 200–400 MB) and never exact figures, the most memory Lyrimuse and the lyrics engine used each day, how much each usually used through the day, how much CPU time each used per hour of running, and how long the Lyrics Window and the Settings window were visible on screen each day. It also sends, per player and as ranges only, the lyrics timing offsets: how many songs showed time-synced lyrics in that player and, for each song's final offset, whether it was adjusted by hand that day, kept from an earlier calibration or set for a radio station, whether it shows the lyrics earlier or later, and how large it is (under 0.3 s, 0.3–1 s, 1–3 s, 3 s or more), plus the range of the timing offset Settings applies to that player. It also counts, per day, what happened when lyrics were written into song files, separately for “Write to Song Files Automatically” and “Write to Song File…”: how many writes succeeded, how many replaced lyrics written by another app, and how many were skipped or failed, with only the kind of reason (such as the file being in cloud storage or its format not being supported), plus the file extension (such as M4P) when the format or its tags can’t be written, and never the file name or path. On the day Lyrimuse is freshly installed (not after an update), it also sends a one-time summary of that day: how far the setup guide got and whether it was finished, whether a player was detected, a song played, lyrics were shown and the lyrics window was opened, how many songs were played and how many of them got no lyrics (as ranges only), and whether each permission the guide asked for was granted, denied, asked for with no answer yet, or skipped. It never sends song titles, artists, albums, local paths, account names or credentials; the server keeps no IP addresses, only the country or region Cloudflare derives from them. Turn it off and nothing is sent.

</details>

<details>
<summary>Accounts you connect: Last.fm, ListenBrainz, Discord</summary>

Beyond that, only the services you connect yourself: Last.fm, ListenBrainz, push-notification platforms, the optional web relay (whose Top-10 artists page looks up artist avatars on Deezer). With ListenBrainz connected, Lyrimuse reads your public listen counts, recent listens, the charts and artist-region stats ListenBrainz computes, and your listens on the days shown in On This Day or opened from the heatmap, all by user name (without your token); the covers for those listens and charts come from the Cover Art Archive (coverartarchive.org), which receives only the release's MusicBrainz ID. To count how many times you've played a song and draw your listening heatmap, Lyrimuse asks ListenBrainz once to export your listening history (with your token; ListenBrainz emails you when the export is ready, and Lyrimuse deletes it after downloading), or reads your public listens page by page if the export fails; after that only new listens are read. When you backfill the plays kept on your Mac, Lyrimuse first reads your public listens for the same period (to skip the ones ListenBrainz already has) and then sends the rest with your token. When you import a Last.fm history file (exported with lastfm.ghan.nl or lastfmstats.com), the file is read only on your Mac and never uploaded: Lyrimuse reads your public listens for the same period and sends only the listens ListenBrainz doesn't have, with your token. To warn about duplicates it asks ListenBrainz, with your token, which music services your account is connected to. While the website imports from Last.fm, or while you follow the website import steps, it also asks ListenBrainz, without your token, how far that import has got. With Matching Mode set to Smart or Custom, the artist, title and album of each listen are looked up on ListenBrainz, with your token, before it is sent, to find its MusicBrainz IDs. When the title or artist is matched to a catalogue entry (Smart always does this), the artist and title are also looked up on Last.fm, the same way as for Last.fm's Smart matching above, even if Last.fm is not connected. Deleting a listen sends its time and ListenBrainz's ID for it, with your token. When you love a song on ListenBrainz, its MusicBrainz recording ID or ListenBrainz's ID for those tags is sent with your token; if neither is known yet, a "now playing" with the artist, title and album is sent first to get one. With "Show on Discord" on in the Discord settings, the title, artist, album, player name, playback progress, cover URL and links to the song and the artist (plus the line being sung and your buttons' links, if you turn those on) are handed to the Discord app on your Mac, which shows them on your profile; the cover is the one your player itself provides, the one already on your own web relay, or the same picture on NetEase Cloud Music, QQ Music or Apple Music (when the engine switches to your player's own cover, it downloads a thumbnail of that picture once to check they match) when possible; otherwise it is looked up on iTunes by the Apple Music track or album ID (or by artist + title), and for a video with nothing else, the video's YouTube thumbnail URL is used. With Apple Music, the track-ID lookup also runs when the relay already has the cover, to get the artist's page. Once connected, the Discord avatar shown in Settings (and, if you wear one, your avatar decoration for the preview) is downloaded from Discord's image server (cdn.discordapp.com), and while the Discord page in Settings is open, its preview downloads the cover from the URL in your status to draw it.

</details>

<details>
<summary>Sharper covers when the player’s own is too small</summary>

When the player's own cover is small, the engine downloads thumbnails of the matching cover on NetEase Cloud Music, QQ Music or Apple Music, of the cover the player itself keeps (including KKBOX's and Amazon Music's image servers, and the Kuwo and Migu image servers behind LX Music's and Bodian Music's covers), and of the covers that come with the lyric sources' results (such as Kugou's, Soda Music's and Deezer's image servers), to check whether they are the same picture; when a cover URL doesn't state its size, it also fetches the start of the image to read its dimensions. Only the image URL is sent.

</details>

<details>
<summary>Web Lyrics and OBS Output</summary>

With Web Lyrics or OBS Output on (both off by default), Lyrimuse serves a page on this Mac (ports 3939 and 3940 unless you change them); only this Mac can open it until you turn on "Allow Local Network Access", after which devices on your network that have the link (it carries a random key) can see the current lyrics, cover and progress, and, with "Allow Remote Control" on, control playback. It sends nothing anywhere by itself.

</details>

<details>
<summary>Custom lyrics sources</summary>

If you have added custom lyrics sources and they are turned on (in Labs; there are none until you add one), each script you added receives the title, artist, album and duration of the song being looked up and its ISRC when known, along with the interface language, the translation language you chose and the song's language when known; a script can send requests only to the hosts it declares, and what it sends them is up to the script. A script can also declare that it wants track IDs: the Track IDs row shown before you add it lists the kinds it asks for, and once you confirm, Lyrimuse also gives it the matching IDs the player provides when it looks up lyrics for the song that's playing or the songs queued after it. There are ten kinds: the track's ID in the Apple Music catalog, the Spotify track ID, the YouTube video ID, the Amazon Music ASIN, and the song's ID on NetEase, QQ Music, Soda Music, Kugou, Kuwo and KKBOX. A script gets only the kinds it declared and Lyrimuse knows at that moment; they come from the player and the data it keeps on this Mac, and Lyrimuse makes no request to find them. The kind of ID a script receives also tells it which service the song is playing on. An ISRC can tell it the same, because Lyrimuse gets one from the player only with Spotify and Amazon Music. A script can also declare that it wants the IDs other lyrics sources find, listed in the IDs from Other Sources row: once you confirm, those same lookups also give it the NetEase and QQ Music song IDs that the built-in NetEase and QQ Music sources found for the song during that lookup. There is none when that source is turned off or didn't find the song, and Lyrimuse makes no extra request for them. Other lookups (retries under another spelling of the artist or title, background lookups, manual search and the Test button) still send only the song details above; if you'd rather not share track IDs, don't add a script that declares them, or turn the source off or remove it. A script can ask for songs that already use its lyrics to be fetched again, for example once it starts providing more: the next time such a song plays, Lyrimuse asks the script for its lyrics again, sending the song details above and the search result the script returned for that song before. A script's lyrics can come with the address of a cover on one of its declared hosts. Lyrimuse downloads the image from that address when it has found no cover elsewhere and uses this one, and when the cover the player provides is small, to check whether the script's is a sharper copy of the same picture; if it is, that copy is used. The Lyrics Manager also downloads it to show the cover next to the script's results, for example when you search for lyrics. All of these downloads go only to the script's declared hosts, and none are made while the source is turned off. The address itself is never sent to ListenBrainz or Discord, and the web relay shows a copy that the engine downloaded and uploaded to your relay. A script can declare settings, which you fill in from the source's detail panel: text values are stored unencrypted on this Mac and the script can read them; credentials are stored in your login keychain, one item per source, deleted when you remove the source, and Lyrimuse doesn't hand their values to the script but only puts them, where the script asks, into the headers of requests going to the hosts it declared. A script can also declare that it reads a folder: once you choose one, the script can read the names (subfolder names included), sizes, modification times and contents of the .lrc, .ttml and .txt files in that folder and in subfolders up to two levels down, and may send them to its declared hosts; the folder's location and the other files in it are not given to it. When you add a source with Paste URL…, Lyrimuse downloads the script from the https URL you entered; to check for updates, it downloads it once more from the update URL the script names (or, if it names none, the URL it was added from): when you click Check for Updates or Update…, and, while Check for Updates Automatically is on (it is by default), at most once a day for each source that is turned on or was turned off automatically. These requests carry Lyrimuse's version number and nothing else: no cookies, no account, no song or device details, and not the version of the script you have installed. Anonymous usage data never includes the names, addresses or hosts of your scripts, and counts the lyrics they return under a single label.

</details>

## Project Layout

This repo is the app:

- [`lyrimuse/`](lyrimuse) — the app itself (Swift, SwiftUI + AppKit)
- [`lyrimuse-engine/`](lyrimuse-engine) — the background engine that resolves lyrics/artwork and feeds them to the app (Go); built and bundled into the app automatically

<details>
<summary>The optional web page: two sibling repos</summary>

The optional web experience lives in two sibling repos, so you can fork either without touching the app:

| Repo | Role |
|---|---|
| [`Yudaotor/nowplaying`](https://github.com/Yudaotor/nowplaying) | The shareable "now playing" web page itself, plus a fork-ready template |
| [`Yudaotor/nowplaying-workers`](https://github.com/Yudaotor/nowplaying-workers) | The Cloudflare Worker relay + live README badge behind it, with a complete from-scratch setup guide |

```
this repo (app + engine)  ──push──▶  nowplaying-workers (relay)  ◀──read──  nowplaying (web page)
```

</details>

## Credits

Thanks to [LyricsX](https://github.com/ddddxxx/LyricsX), which showed what desktop lyrics on the Mac could be.

<details>
<summary>Open-source projects and community data Lyrimuse is built on</summary>

- [media-control](https://github.com/ungive/media-control) and [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter): reading what's playing on macOS
- [Sparkle](https://github.com/sparkle-project/Sparkle): in-app updates
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts): global shortcuts
- [OpenCC](https://github.com/BYVoid/OpenCC): Simplified / Traditional Chinese conversion
- [rime-cantonese](https://github.com/rime/rime-cantonese): Cantonese Jyutping
- [taibun](https://github.com/andreihar/taibun) and [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase): Hokkien Tâi-lô
- [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db): community-made word-by-word lyrics
- [LRCLIB](https://lrclib.net): open synced-lyrics database
- [Better Lyrics](https://better-lyrics.boidu.dev/): the public lyrics cache of an open-source browser extension
- [Unison](https://unison.betterlyrics.org/): the open lyrics database built by its community; its data is used under the Unison Community License 1.0
- [SponsorBlock](https://sponsor.ajay.app): non-music segments in music videos

</details>

License texts are in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).
