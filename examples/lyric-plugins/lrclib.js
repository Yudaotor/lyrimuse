/* @lyrimuse-plugin
{
  "id": "me.yudaotor.lyrimuse.example.lrclib",
  "name": "LRCLIB (example)",
  "version": "1.0.0",
  "apiVersion": "0.1",
  "author": "Lyrimuse",
  "description": "Synced and plain lyrics from LRCLIB, a free and open lyrics database",
  "homepage": "https://lrclib.net",
  "hosts": ["lrclib.net"],
  "provides": ["line", "plain", "instrumental"],
  "limits": { "maxRequestsPerCall": 2, "ratePerSec": 0.5 },
  "probe": { "title": "I Want to Live", "artist": "Borislav Slavov", "durationSecs": 233 }
}
*/

// Official Lyrimuse example: a custom lyrics source for LRCLIB's public API (https://lrclib.net/docs).
// The guide is docs/plugins/README.md.
//
// Each call asks LRCLIB at most twice: an exact lookup by title, artist, album and duration, then
// a keyword search if the exact lookup has no synced lyrics. Search records already carry their
// lyrics, so every item is returned with `lyrics` attached and there is no `getLyrics`.

"use strict";

// The @type and @param comments below are optional. They give an editor that understands TypeScript
// the types in docs/plugins/lyrimuse-plugin.d.ts. If you move this file, copy that file along and
// change the paths.

const API = "https://lrclib.net/api";

// Error codes of a rejected ctx.fetch.
const NO_RESPONSE = -32804; // network error, timeout, too many redirects
const HELD_BACK = -32805; // this source's own cooldown, hourly budget, daily quota or rate limit; nothing was sent

// LRCLIB asks every client to name itself: application, version and a link.
/** @param {import("../../docs/plugins/lyrimuse-plugin").Context} ctx */
function userAgent(ctx) {
  return "Lyrimuse/" + ctx.host.version + " lrclib-example/1.0.0 (+https://github.com/Yudaotor/lyrimuse)";
}

// GET one API path. Resolves to the parsed JSON body, or to null when LRCLIB says it has no such
// track. Anything else is thrown as an error code Lyrimuse understands.
/** @param {import("../../docs/plugins/lyrimuse-plugin").Context} ctx */
async function request(ctx, path, query) {
  let res;
  try {
    res = await ctx.fetch(API + path, {
      query,
      headers: { "User-Agent": userAgent(ctx), Accept: "application/json" },
    });
  } catch (e) {
    if (e && e.code === NO_RESPONSE) throw ctx.error("UNAVAILABLE");
    if (e && e.code === HELD_BACK) throw ctx.error("SKIPPED");
    throw e;
  }
  if (res.status === 404) return null;
  const retryAfter = Number(res.headers.get("retry-after"));
  if (res.status === 429 || (res.status === 503 && retryAfter > 0)) {
    throw ctx.error("RATE_LIMITED", retryAfter > 0 ? { retryAfter } : undefined);
  }
  // 401 and 403 mean LRCLIB is refusing this client, so back off like for a server error.
  if (res.status >= 500 || res.status === 401 || res.status === 403) throw ctx.error("UNAVAILABLE");
  if (res.status !== 200) throw ctx.error("BAD_RESPONSE");
  // Parse after the status check: an error page is not always JSON.
  try {
    return JSON.parse(res.body);
  } catch (e) {
    throw ctx.error("BAD_RESPONSE");
  }
}

function hasText(value) {
  return typeof value === "string" && value.trim() !== "";
}

function hasLyrics(record) {
  return hasText(record.syncedLyrics) || hasText(record.plainLyrics);
}

// One LRCLIB record as a Lyrimuse item, lyrics attached. `exact` says the record came from the
// exact lookup. Only then is its instrumental flag passed on: a keyword search can also match a
// record that is flagged instrumental although the song has lyrics.
function toItem(record, exact) {
  const lyrics = {};
  if (hasText(record.syncedLyrics)) lyrics.lines = record.syncedLyrics;
  if (hasText(record.plainLyrics)) lyrics.plain = record.plainLyrics;
  if (exact && record.instrumental === true) lyrics.instrumental = true;
  return {
    id: String(record.id),
    title: record.trackName || record.name || "",
    artist: record.artistName || "",
    album: record.albumName || undefined,
    durationSecs: record.duration > 0 ? record.duration : undefined,
    hasSynced: hasText(record.syncedLyrics),
    lyrics,
  };
}

// Lyrimuse takes the first items that pass its checks, so the best guess goes first: the record
// whose duration is closest to the song that is playing. Records without a duration go last.
function byDurationDistance(durationSecs) {
  const distance = (record) => (record.duration > 0 ? Math.abs(record.duration - durationSecs) : Infinity);
  return (a, b) => {
    const da = distance(a);
    const db = distance(b);
    return da === db ? 0 : da < db ? -1 : 1;
  };
}

module.exports = {
  lyrics: {
    /** @type {import("../../docs/plugins/lyrimuse-plugin").Search} */
    async search(q, ctx) {
      const items = [];
      const seen = new Set();

      // Exact lookup, on the first attempt only. LRCLIB needs both title and artist for it, and
      // accepts a duration from 1 to 3600 seconds.
      if (q.attempt.index === 1 && q.title && q.artist) {
        const exact = await request(ctx, "/get", {
          track_name: q.title,
          artist_name: q.artist,
          album_name: q.album || undefined,
          duration: q.durationSecs >= 1 && q.durationSecs <= 3600 ? q.durationSecs : undefined,
        });
        if (exact && typeof exact === "object") {
          if (hasText(exact.syncedLyrics)) return [toItem(exact, true)];
          items.push(toItem(exact, true));
          seen.add(exact.id);
        }
      }

      // Keyword search with the words Lyrimuse suggests for this attempt. When nothing passes its
      // checks, Lyrimuse calls search again with another spelling in q.search.
      const found = await request(ctx, "/search", {
        track_name: q.search.title,
        artist_name: q.search.artist || undefined,
      });
      // Records without any lyrics are left out, so they don't take the place of ones that have some.
      const others = (Array.isArray(found) ? found : []).filter(
        (record) => record && !seen.has(record.id) && hasLyrics(record),
      );
      if (q.durationSecs > 0) others.sort(byDurationDistance(q.durationSecs));
      return items.concat(others.map((record) => toItem(record, false)));
    },
  },
};
