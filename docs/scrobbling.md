# How Lyrimuse scrobbles to Last.fm and ListenBrainz

***English** · [简体中文](scrobbling.zh-CN.md) · [日本語](scrobbling.ja.md) · [한국어](scrobbling.ko.md) · [Español](scrobbling.es.md) · [Français](scrobbling.fr.md) · [Deutsch](scrobbling.de.md) · [Italiano](scrobbling.it.md) · [Português (Brasil)](scrobbling.pt-BR.md) · [Tiếng Việt](scrobbling.vi.md) · [Русский](scrobbling.ru.md) · [Українська](scrobbling.uk.md) · [ไทย](scrobbling.th.md) · [Türkçe](scrobbling.tr.md) · [हिन्दी](scrobbling.hi.md)*

Lyrimuse can submit your plays to Last.fm, ListenBrainz or both. The rules in §1 decide whether a
play counts for either service, and both get it from the same reading of your player. Each service
has its own scrobble point, short-track switch, player list and matching mode. §2, §4 and §5
describe Last.fm only; §7 describes ListenBrainz.

## 1. When a play counts

A play is submitted once **all** of these hold:

| Rule | Value |
|---|---|
| Played long enough | half the track, capped at 240s — or 240s if the length is unknown. Each service can be set to wait longer — see §1b |
| Track is long enough | `≥ 30s` (tracks of unknown length are allowed through). Can be switched off — see §1a |
| Not an ad | Spotify ad breaks are detected and skipped |

Playback is sampled every 5 seconds and elapsed time accrues from the wall clock, so pausing stops
the count and seeking does not inflate it. If two samples end up more than 60 seconds apart — the
machine slept, or the engine was restarted — that gap is discarded rather than credited.

These thresholds match [Last.fm's scrobbling guidelines](https://www.last.fm/api/scrobbling).

### 1a. Tracks under 30 seconds

Settings → Last.fm → *Rules* → **Scrobble Tracks Under 30 Seconds** (`scrobble_short_tracks`,
default **off**). Last.fm's rule *"The track must be longer than 30 seconds"* is a client-side rule —
the server does not reject short tracks and has no "too short" ignore code — and every mainstream
scrobbler honours it, so Lyrimuse does too by default. Turning it on lets short tracks count once
they pass the half-played rule (a 20-second track needs 10 seconds). This switch is for Last.fm
only. ListenBrainz has its own, **Submit Tracks Under 30 Seconds** (§7b), also off by default.

### 1b. Scrobble point

Settings → Last.fm → *Rules* → **Scrobble At** (`lastfm_scrobble_point`, default
**50%**). How far into a track a play must get before it is scrobbled to Last.fm:

| Setting | Value | Scrobbled when |
|---|---|---|
| **50%** (default) | `50` | Last.fm's rule above: half the track, capped at 4 minutes |
| 75% / 90% | `75` / `90` | 75% / 90% of the track's length has been played — played time only, no 4-minute cap |
| Track End | `end` | the track plays through to its end; skipping ahead does not count |

Last.fm's rule is a floor, so there is no setting below 50%. This setting is for Last.fm only:
ListenBrainz has its own **Submit At** with the same four choices (§7b), and the web relay always
submits at the 50% point. A track skipped before the point sends nothing to that service — that is
the setting doing its job, not a lost scrobble. Tracks of unknown length follow the default rule.

*Track End* is judged from the last observed playback position when the track changes: within 12
seconds of the end (10% of the length for short tracks) counts as played through, so a player's
crossfade or a gapless transition does not withhold the scrobble.

## 2. What gets sent to Last.fm

`track.scrobble` writes the permanent entry in your history; `track.updateNowPlaying` sets the
"listening now" indicator and stores nothing.

| Field | `track.scrobble` | `track.updateNowPlaying` |
|---|---|---|
| `artist` | ✅ | ✅ |
| `track` | ✅ | ✅ |
| `timestamp` | ✅ | — |
| `album` | when non-empty | when non-empty |
| `duration` | when known | when known |

Nothing else reaches Last.fm. Their API also accepts `mbid`, `albumArtist`, `trackNumber`,
`chosenByUser`, `streamId` and `context` on a scrobble; Lyrimuse sends none of them.

## 3. What is not rewritten

In *Raw* mode, on either service, artist, track and album names are submitted exactly as the
player reported them. (*Smart* and *Custom* can change the names on either service — see §4 and §7c.)
The only processing applied is invisible-character cleanup: non-breaking and full-width spaces
become ordinary spaces, zero-width characters and BOMs are removed, runs of whitespace collapse to
one, and leading/trailing whitespace is trimmed. Without it, an invisible non-breaking space
creates a separate artist entity on Last.fm.

Nothing visible is changed — not capitalisation, not Traditional vs Simplified Chinese, not
parenthetical subtitles, not multi-artist credits. `PRINCE` stays `PRINCE`, `無所謂` stays
`無所謂`, and `一口 (The Day You Left Me)` keeps its subtitle.

Why existing installs stay on *Raw*, and why *Smart* only takes an entry the catalogue already lists (§4):

- Lyrimuse used to do exactly that. An audit of a real ~2,500-track library found roughly 200
  rewritten artist names, including `USA for Africa` → `Xtc Planet` and `LBI利比` → `Safehse`.
  Scrobbles already written to a public Last.fm artist page cannot be corrected afterwards — the
  correction database is frozen.
- Last.fm's scrobbling guide states, twice: *"Do not use the corrections returned by the now
  playing service as input for the scrobble request, unless they have been explicitly approved by
  the user."* Its `autocorrect` flag is
  [documented as legacy](https://support.last.fm/t/scrobbles-of-japanese-artists-getting-separated-by-romanization-of-their-name/119906).
- Of nine open-source scrobblers surveyed (Web Scrobbler, Pano Scrobbler, Navidrome, Maloja,
  rescrobbled, mpdscribble, mpdas, Koito, multi-scrobbler), none rewrites artist names from an
  external lookup by default.

## 4. Matching mode

This section is about Last.fm. ListenBrainz uses the same modes, the same catalogue lookup and the same spelling (§7c).
Settings → Last.fm → *Rules* → **Matching Mode**
(`lastfm_match_mode` in `~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-features.json`):

| Mode | Value | Effect |
|---|---|---|
| **Smart** (default on fresh installs) | `smart` | Finds this track's entry in Last.fm's catalogue and sends that entry's artist and title (below) |
| Custom | `custom` | Pick which parts may change — see below |
| **Raw** (default on existing installs) | `raw` | Exactly what the player reports, no network call |

*Custom* adds two rows, one for each field:

| Row | Option | Effect |
|---|---|---|
| **Title** | Match | The title may be replaced with the catalogue entry's spelling, and ` - Single` / ` - EP` is dropped from the album (`lastfm_match_track`) |
| | Raw | The title is sent as reported |
| **Artist** | Match | The artist may be replaced with the catalogue entry's spelling (`lastfm_match_artist`) |
| | First Only | Truncates a joint credit to its first artist (`Khalil Fong & Fiona Sit` → `Khalil Fong`) — pure string handling, no network call (`lastfm_match_first_artist_only`) |
| | Raw | The artist is sent as reported |

With *Match* chosen on only one of the two rows, **a candidate is only accepted if the other field already
matches** — otherwise the result would be a combination that does not exist in the catalogue, which
lands back on a ghost entry with one listener: you.

*First Only* differs from *Match*: it applies **only when nothing was matched**. A
matched spelling is already the entry Last.fm recognises, and truncating it would turn it into an
entry that does not exist — `Hall & Oates / Maneater` (800k listeners) would become `Hall`. So Title
*Raw* with Artist *First Only* is byte-for-byte the old *First only* mode, still without a network call.

*Raw* stays the default wherever a `lyrimuse-features.json` already exists, because truncating a
credit is irreversible — it removes Fiona Sit from your history. Navidrome's option of the same name
(`Lastfm.ScrobbleFirstArtistOnly`) also defaults to off.

Splitting is conservative: `/` is handled separately from `,` and `&`, so `K/DA` and `AC/DC` are not
split into `K` and `AC`.

### Smart mode

What the player reports and what Last.fm's catalogue calls the same recording are often not the
same characters, and submitting as-is lands the play on a "ghost" entry — no MBID, no album, zero
duration, one listener: you. Measured on David Tao's 《那个女孩》: the player reports
`陶喆, 卢广仲 / 那个女孩`, which Last.fm does not have at all; the Simplified `陶喆 / 那个女孩` has
126 listeners; and the track's actual entry is the Traditional **`陶喆 / 那個女孩` — 889 listeners,
4,580 plays, with a catalogue duration**. Last.fm's own `autocorrect` does not help: it does not map
between Traditional and Simplified Chinese.

So *Smart* looks the track up before submitting:

1. `track.getInfo` as reported. **If it has an MBID**, nothing is touched, forever. An MBID is the
   strongest signal of a real catalogue identity, and it is what keeps a properly credited
   collaboration (Hall & Oates) from being moved onto a solo page by "more listeners".
2. Otherwise candidates are collected from **exactly three places**: as reported, the first credited
   artist, and entries under that artist whose title folds to the same key
   (`artist.getTopTracks`, which is already ordered by listeners).
3. Among the candidates Last.fm actually has catalogued (an MBID, or ≥ 500 listeners, or a catalogue
   duration — a ghost entry has none of the three), the most-listened one wins, its duration is
   verified, and its artist and track are what get submitted — decided once, kept forever. If no
   candidate qualifies, it is sent as reported and re-checked after 90 days.

It deliberately does **not** use `track.search`: that searches the literal string, which neither
finds the Traditional entry nor excludes same-title-different-song hits like
`张泽熙 / 那个女孩`. Title folding only folds spelling differences of one recording — Traditional
vs Simplified, variant characters, diacritics, featured credits (`(feat. X)`) and reissue tags
(`(Remastered 2014)`, `(Bonus Track)`). **Live, Remix, acoustic and instrumental markers are always
kept**: those are different recordings. The winning candidate also has to pass a duration check
(rejected if both sides know a duration and they differ by more than 8 seconds).

Measured over 240 real tracks: 33 rewritten, 162 sent as-is, 45 undecidable. Examples:

| Reported | Sent | Listeners |
|---|---|---|
| `周杰倫 / 手写的从前` | `周杰倫 / 手寫的從前` | 100 → 4,515 |
| `Wang Leehom / 奇遇的起点` | `王力宏 / 奇遇的起點` | 1 → 144 |
| `SZA & Phoebe Bridgers / Ghost in the Machine` | `SZA / Ghost in the Machine (feat. Phoebe Bridgers)` | 175 → 856,376 |
| `PRINCE / Walk Don't Walk (2023 Remaster)` | `Prince / Walk Don't Walk` | 231 → 16,178 |

Any lookup failure (network, rate limit, malformed answer, unreachable track list) sends the tags as
reported and caches nothing, so a hiccup never becomes a permanent decision. Decisions live in
`~/Library/Application Support/me.yudaotor.lyrimuse/lyrimuse-lastfm-catalog.json` with the evidence that produced them; delete the
file to re-decide everything.

The legacy keys are still read but no longer written, and migrate without changing behaviour:
`lastfm_scrobble_artist_mode` maps `smart` → Smart, `all` → Raw, and `first` → Custom with Title
set to Raw and Artist to First Only; the older boolean `lastfm_scrobble_first_artist_only=true` is
equivalent to `first`.

## 5. If a Last.fm scrobble fails

Failures are classified, because the correct response differs. "Record it" below means the play is
written to a local log, which a **backfill** — started manually with **Backfill** beside the "plays to submit"
count under your recent plays — can submit later.

| What happened | What we do |
|---|---|
| Request provably never left your machine (DNS, dial failure) | Record it; backfill can submit it |
| Server refused it for a reason that means it definitely wasn't stored (bad credentials, rate limit) | Record it; backfill can submit it |
| Sent, but the outcome is unknown (timeout, dropped connection, ambiguous server error) | Record it, but backfill will **never** retry it automatically |
| Server received the track and rejected the content itself | Don't record it; surface the server's actual reason |

The third row exists because a timeout may mean Last.fm stored the play and only the receipt was
lost. Retrying would create a duplicate that has to be deleted by hand, so an ambiguous failure is
never retried automatically.

Backfill only reaches back **13 days**. Once a play has been attempted, the real-time path never
sends it again: the play is marked as attempted *before* the request goes out, not after it
succeeds, so a crash mid-request cannot produce a second submission.

## 6. Where merging happens

Last.fm receives what the player reported, so a library that reports the same person as both
`Khalil Fong` and `方大同` will show two artists there.

Inside Lyrimuse, play counts, charts and "Nth listen" numbers merge them — via
Traditional/Simplified folding, romanised-name aliases, catalogue-noise stripping
(`(Remastered 2014)`, `(feat. …)`, `(Explicit)`) and a per-artist alias table. Merging is done
locally rather than before submission because a wrong merge locally is undone by a refresh, while a
wrong scrobble is a permanent edit to a public page.

## 7. ListenBrainz

Settings → Linked Platforms → ListenBrainz. You connect by pasting your user token; Lyrimuse checks it
with ListenBrainz before saving it. Whether a play counts follows §1. The settings below belong to
ListenBrainz alone, so changing them leaves Last.fm as it is.

### 7a. What gets sent

A finished play is sent as a `single` listen with its `listened_at` time. `playing_now` sets the
"playing now" line on your profile and stores nothing.

| Field | When |
|---|---|
| `artist_name`, `track_name` | always |
| `release_name` | when the player reported an album, or one was found in the Apple Music catalogue |
| `duration_ms` | when known |
| `media_player`, `submission_client`, `submission_client_version`, `source` | always; `source` is `mac`, or `iphone` for plays copied from your iPhone |
| `isrc` | when the player reported the ISRC or it was verified |
| `recording_mbid` | when that ISRC matches exactly one MusicBrainz recording, or when *Smart* / *Custom* finds the recording (§7c) |
| `artist_mbids`, `release_mbid` | when *Smart* / *Custom* finds them (§7c) |
| `spotify_id`, `origin_url`, `music_service` | only when this play was on Spotify, in the app or the web player |
| `lyrics`, `lyrics_tr`, `lyrics_roma`, `lyrics_yrc` | when cached: the lyrics, translation, romanization and word timing. A listen may be at most 10 KB, so they are dropped from the end of this list until it fits |
| `cover_url`, `accent_color`, song links (`apple_music_url`, `spotify_url` and so on), `cover_source`, `lyrics_source` | when known. A cover from a custom lyrics source is never sent, and a custom source's name is sent only as `plugin` |
| `progress_ms`, `progress_ts`, `playback_rate` | the playback position, for live progress bars |

### 7b. Rules

Everything here is on the ListenBrainz page: the first switch at the top, under the account, the rest under
*Rules*. Keys are in `lyrimuse-features.json`.

| Setting | Key | Default | Effect |
|---|---|---|---|
| **Submit Listens to ListenBrainz** | `listenbrainz_submit` | on | Off: nothing is sent, not even "playing now", and the retry queue waits. Each play that reaches the submit point goes into the local log instead; send them anytime with **Backfill Local Listens** (§7e), even while the switch is off |
| **Submit At** | `listenbrainz_scrobble_point` | 50% | 50% / 75% / 90% / Track End, judged as in §1b |
| **Submit Tracks Under 30 Seconds** | `listenbrainz_short_tracks` | off | as in §1a |
| **Players to Submit** | `listenbrainz_excluded_bundles` | every player | A player switched off here sends nothing to ListenBrainz. Separate from Last.fm's *Players to Scrobble* |
| **Matching Mode** | `listenbrainz_write_mode` | Smart | see §7c |

Without a token, plays go into the local log the same way as while submitting is paused.

### 7c. Matching mode

| Mode | Value | Effect |
|---|---|---|
| **Smart** (default) | `smart` | Artist, title and album spelled exactly as with Last.fm's *Smart* (§4): the artist and title of the Last.fm catalogue entry, ` - Single` / ` - EP` dropped from the album; the catalogue is looked up even when Last.fm is not connected. The recording ListenBrainz finds for the reported tags adds `recording_mbid` and `artist_mbids`, plus `release_mbid` when the album name matches; if the artist or title was changed, only when the recording also matches the new spelling || Custom | `custom` | *Title* and *Artist* set separately, with the same options and results as Last.fm's *Custom* (§4); MusicBrainz IDs are added as in Smart || Raw | `raw` | Exactly what the player reports, no lookup |

The lookup is ListenBrainz's own `GET /1/metadata/lookup/`, sent with your token and given at most
3 seconds. Results are cached for 7 days, or 1 day when nothing was found. A timeout, an error, no
result, or a result whose artist and title both differ from the tags means the listen goes out without these IDs. If the ISRC already points to a different recording, the ISRC wins. The mode is applied
when a listen is actually sent, so queued listens and backfill use the mode chosen at that moment.
Listens already submitted are never changed. Smart is the default on existing installs too.

### 7d. If a submission fails

| What happened | What we do |
|---|---|
| The song is still playing | Retry after 15 s, 30 s and 1 min, then every 2 min |
| The song is over | The listen goes into a retry queue (`lyrimuse-lb-retry.json`), resent in order every 5 minutes |
| The queue holds more than 1,000 listens | The oldest move to an archive (`lyrimuse-lb-unsent.jsonl`) and move back, 200 at a time, once the queue is empty |
| ListenBrainz rejected the content (400 / 413) | Not retried; the original payload stays in the archive |
| Token rejected (401 / 403) | Listens wait in the queue, a notification appears and the ListenBrainz row in the sidebar turns red. A new token resumes sending |
| Rate limited (429) | Every submission waits out a shared cooldown: 30 s, then 1, 2, 4 and 8 minutes |

Resending is safe because ListenBrainz keeps one listen per user, timestamp and track name: if a
listen did arrive and only the reply was lost, the resend does not add a second one. The sidebar row
turns orange once the oldest queued listen has waited 30 minutes.

### 7e. Backfill Local Listens

**Backfill Local Listens**, under the account at the top of the page, sends the plays in the local log that ListenBrainz doesn't have
yet: those from while submitting was paused or no token was set, and those logged because Last.fm
wasn't connected or a scrobble failed. It skips test tracks, tracks under 30 seconds (unless
*Submit Tracks Under 30 Seconds* is on), plays from players switched off in *Players to Submit*, and
listens still in the retry queue or the archive. Before sending, it reads your public listens for
the same period; a listen at the same second, or within 10 seconds with the same title or artist,
counts as already there. The rest go out as `import` listens, up to 1,000 per request. The pill
under the account shows how many listens are waiting; click it to list them (time, artist, title,
player) with their dates, and remove any you don't want sent (that only skips them for ListenBrainz).
Nothing is sent until you click **Backfill** next to it.

**Import from File**, in the Rules card, does the same for a Last.fm history you exported yourself: choose a JSON or CSV file exported with lastfm.ghan.nl or lastfmstats.com (Last.fm's own data export isn't supported). The file is read only on your Mac. Lyrimuse reads your public listens for the period the file covers and counts a listen as already there by the same rule as above; the row then shows how many listens aren't on ListenBrainz and their date range, and you can list them. Nothing is sent until you click **Backfill**: they go out as `import` listens, up to 1,000 per request, you can stop and continue later, and a listen sent once isn't sent again. While Last.fm importing is on for your account on the ListenBrainz website, the row stays disabled, because those listens would be recorded twice.

### 7f. Deleting a listen

On the ListenBrainz page, right-click a listen under recent listens and choose **Delete This
Listen…**. Lyrimuse sends `POST /1/delete-listen` with the listen's time and `recording_msid`, using
your token. ListenBrainz removes it at the top of the next hour; Lyrimuse takes it out of its own
counts right away. Last.fm has no public API for deleting a scrobble, so its page has no such item.

### 7g. Coming from Last.fm

ListenBrainz starts empty: it only has what is sent to it after you connect. If you've only used Last.fm so far:

1. Connect ListenBrainz. From then on every play goes to both services.
2. Export your Last.fm history as JSON or CSV with lastfm.ghan.nl or lastfmstats.com. **Open Export Page…** in the *Import from File* row lists both; they're third-party tools made by individuals. On lastfmstats.com, wait until the page has finished loading before you download, or the file comes out incomplete.
3. Choose the file under **Import from File** and click **Backfill** (§7e). Listens already on ListenBrainz are skipped.

While Last.fm is connected and nothing has been imported, *Suggestions* on the ListenBrainz page points to these steps; hide it there once you don't need it.

If ListenBrainz has 200 listens or fewer, the same menu also offers **ListenBrainz Website Import…**: ListenBrainz's own Last.fm importer, no file needed. The importer keeps adding every new Last.fm scrobble, so each play would be recorded twice; *Suggestions* walks you through five steps instead: pause submitting to ListenBrainz (plays are still kept on this Mac), connect Last.fm on the website and leave "Start import from" empty, wait until it shows "Synced" (the row shows the import progress), disconnect Last.fm on the website, then resume submitting and backfill (§7e). If the website is importing from Last.fm while Lyrimuse is still submitting, the duplicate notice offers **Pause Submitting to ListenBrainz**.

With both accounts connected, **Sync from Last.fm** in the *Rules* card adds listens from the last 30 days that are only on Last.fm, by the same rule as §7e; use Import from File for older ones. It reads your Last.fm scrobbles, so it needs Last.fm Pro; without Pro the row points to Import from File. **Sync automatically** runs it once an hour, only for listens after you turn it on.

Lyrimuse reads your full listening history through a ListenBrainz export: the first time, and again (at most once a day) when ListenBrainz has many listens Lyrimuse hasn't seen, such as after an import. ListenBrainz emails you each time an export is ready; you don't need to do anything. Meanwhile the page header shows "Exporting listening history".

## 8. Common questions

**Can I use Lyrimuse without scrobbling?**
Yes, that's the default — nothing is scrobbled until you connect Last.fm or ListenBrainz in
Settings. Resolving lyrics and artwork is separate: it sends the artist and track
name to the public lyrics providers (Netease, QQ, Kugou, LRCLIB, AMLL) regardless of
whether an account is connected. Those sources can be narrowed or disabled in Settings.

**Why does the same artist appear twice on my Last.fm profile?**
Your player reported two different names, and both were submitted as reported. Lyrimuse merges them
in its own statistics; merging them on Last.fm requires editing the scrobbles there.

**Can names be cleaned up before sending?**
Yes, by matching against a catalogue rather than with rules you write. On Last.fm, *Smart* (the
default on fresh installs) sends the artist and title the way Last.fm's catalogue spells that track,
and *Custom* lets you choose the title, the artist, or only the first credited artist (§4). Existing
installs stay on *Raw*; change it under Settings → Last.fm → *Rules* → **Matching Mode**. ListenBrainz has the same modes and sends the same spelling (§7c). There is no table of your own
find-and-replace rules.

**What about plays from my iPhone?**
Lyrimuse never submits them to Last.fm; they get there through Apple's own scrobbling. Lyrimuse
reads them back so they appear in its statistics alongside Mac plays. With ListenBrainz connected,
it also copies them into ListenBrainz, with `source` set to `iphone`. Both need Last.fm Pro, because they read your scrobbles back from Last.fm; without it, iPhone plays stay only on Last.fm.

**Can artists be merged on Last.fm without rewriting names?**
Not through the API. Last.fm's `mbid` parameter identifies a *track*, not an artist, so there is no
field for saying "these two names are the same person" while leaving both names intact.

**Does the local listening log duplicate my scrobbles?**
No. It records a play only when Last.fm isn't connected or a scrobble to it failed, or when
ListenBrainz is paused or not connected at the moment the play reaches its submit point. Those
lines stay on your Mac until you click Backfill. With both services connected and working it stays
empty.

---

*Implementation: [`lyrimuse-engine/lastfm.go`](../lyrimuse-engine/lastfm.go)
(`resolveScrobbleArtist`, `scrobble`, `updateNowPlaying`),
[`lyrimuse-engine/poller.go`](../lyrimuse-engine/poller.go)
(`listenThreshold`, `recordFailedMirror`),
[`lyrimuse-engine/lb.go`](../lyrimuse-engine/lb.go) (`lbMetaWith`, `submit`),
[`lyrimuse-engine/lbwritemode.go`](../lyrimuse-engine/lbwritemode.go) (`applyLBWriteMode`),
[`lyrimuse-engine/lbpending.go`](../lyrimuse-engine/lbpending.go) (`settleLBPending`),
[`lyrimuse-engine/lbretry.go`](../lyrimuse-engine/lbretry.go),
[`lyrimuse-engine/lbbackfill.go`](../lyrimuse-engine/lbbackfill.go).*
