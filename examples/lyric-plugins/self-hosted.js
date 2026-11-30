/* @lyrimuse-plugin
{
  "id": "com.example.my-lyrics-server",
  "name": "My Lyrics Server",
  "version": "1.0.0",
  "apiVersion": "0.1",
  "description": "Lyrics from a server I run myself",
  "hosts": ["http://127.0.0.1:8765"],
  "provides": ["line", "plain", "instrumental"],
  "settings": [
    {
      "name": "server",
      "type": "text",
      "label": "Server address",
      "description": "Leave empty to use http://127.0.0.1:8765",
      "placeholder": "http://127.0.0.1:8765"
    },
    {
      "name": "token",
      "type": "secret",
      "label": "Access token",
      "description": "Sent as Authorization: Bearer … when filled in"
    }
  ]
}
*/

// Official Lyrimuse template: a custom lyrics source for a server you run yourself.
// The guide is docs/plugins/README.md.
//
// Before you add it to Lyrimuse:
//   1. Put your server's scheme, host and port in "hosts" above. An address on this Mac or your local
//      network must name its port, for example "http://192.168.1.20:8765" or "https://nas.local:8443".
//      A public https server is written as the bare host name: "lyrics.example.com".
//   2. Change "id" (a reverse-domain name of your own) and "name".
// After you add it, open the source in Lyrimuse and fill in its settings:
//   - Server address: the same scheme, host and port as in "hosts". Empty means DEFAULT_SERVER below.
//   - Access token: optional. Lyrimuse keeps it in the Keychain and the script never sees it: the
//     script writes the placeholder {{secret:token}} in a request header, and Lyrimuse puts the value
//     in as the request is sent. A token is only sent over https, or to this Mac or your local network.
//
// The server is expected to answer like LRCLIB (https://lrclib.net/docs):
//   GET /api/search?track_name=…&artist_name=…   → a JSON array of records
//   GET /api/get/<id>                            → one record, or 404
// A record is { id, trackName, artistName, albumName, duration, instrumental, plainLyrics, syncedLyrics }.
// self-hosted-server/server.py is a minimal server of this kind that serves a folder of .lrc files.

"use strict";

// The @type and @param comments below are optional. They give an editor that understands TypeScript
// the types in docs/plugins/lyrimuse-plugin.d.ts. If you move this file, copy that file along and
// change the paths.

// Used while the Server address setting is empty.
const DEFAULT_SERVER = "http://127.0.0.1:8765";

// Error codes of a rejected ctx.fetch.
const NOT_ALLOWED = -32803; // the server address is not listed in "hosts", or resolves outside the declared network
const NO_RESPONSE = -32804; // network error, timeout, too many redirects
const HELD_BACK = -32805; // this source's own cooldown, hourly budget, daily quota or rate limit; nothing was sent

// GET one path on the server. Resolves to the parsed JSON body, or to null on 404. Anything else is
// thrown as an error code Lyrimuse understands.
/** @param {import("../../docs/plugins/lyrimuse-plugin").Context} ctx */
async function request(ctx, path, query) {
  const server = ((await ctx.settings.get("server")) || DEFAULT_SERVER).replace(/\/+$/, "");
  const headers = { Accept: "application/json" };
  if (await ctx.settings.has("token")) headers.Authorization = "Bearer {{secret:token}}";
  let res;
  try {
    res = await ctx.fetch(server + path, { query, headers });
  } catch (e) {
    if (e && e.code === NOT_ALLOWED) throw ctx.error("NEEDS_SETUP");
    if (e && e.code === NO_RESPONSE) throw ctx.error("UNAVAILABLE");
    if (e && e.code === HELD_BACK) throw ctx.error("SKIPPED");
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

module.exports = {
  lyrics: {
    // Returns candidates without lyrics. Lyrimuse checks title, artist, version and duration,
    // then calls getLyrics for the first few that pass.
    /** @type {import("../../docs/plugins/lyrimuse-plugin").Search} */
    async search(q, ctx) {
      const found = await request(ctx, "/api/search", {
        track_name: q.search.title,
        artist_name: q.search.artist || undefined,
      });
      return (Array.isArray(found) ? found : []).map((record) => ({
        id: String(record.id),
        title: record.trackName || "",
        artist: record.artistName || "",
        album: record.albumName || undefined,
        durationSecs: record.duration > 0 ? record.duration : undefined,
        hasSynced: hasText(record.syncedLyrics),
      }));
    },

    // `item` is one of the objects search returned, handed back as is.
    /** @type {import("../../docs/plugins/lyrimuse-plugin").GetLyrics} */
    async getLyrics(item, ctx) {
      const record = await request(ctx, "/api/get/" + encodeURIComponent(item.id));
      if (!record) throw ctx.error("NOT_FOUND");
      const lyrics = {};
      if (hasText(record.syncedLyrics)) lyrics.lines = record.syncedLyrics;
      if (hasText(record.plainLyrics)) lyrics.plain = record.plainLyrics;
      if (record.instrumental === true) lyrics.instrumental = true;
      return lyrics;
    },
  },
};
