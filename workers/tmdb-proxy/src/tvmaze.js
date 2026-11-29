/**
 * TVmaze, keyless (Sasha, 2026-11-29): when each episode airs, to the minute, in the
 * channel's own time zone. TMDB has only a calendar date, which for a US evening show
 * is the day before the one a viewer in Moscow sees it. TVmaze also names and
 * describes episodes TMDB does not know.
 *
 * GET /v1/tvmaze/show?imdb=tt0944947 (or ?tvdb=121361)
 *   `{ id, url, name, language, status, timezone, next, previous, episodes: [...] }`,
 *   each episode `{ id, season, number, name, type, airdate, airtime, airstamp,
 *   runtime, rating, image, summary }` (`summary` plain text, `image` the
 *   original_untouched file). Specials without a number are left out.
 *   One upstream call: /lookup/shows finds the show, /shows/{id}?embed[]=episodes&…
 *   carries everything. Kept in KV 6 h for a running show, 3 days for an ended one,
 *   a miss 1 day; `?fresh=1` asks again. A failing upstream serves the last copy.
 *
 * The public API allows 20 calls per 10 s per IP; the KV copy keeps us far below it.
 * Images for the Change Images picker are in src/sources.js (`tvmazeFiles`).
 */

export const TVMAZE_API = "https://api.tvmaze.com";
const USER_AGENT = "Piratic/1.0 (+https://github.com/HipsterCat/kinopub-apple-client)";
const TIMEOUT_MS = 8000;
const RUNNING_TTL = 60 * 60 * 6;
const ENDED_TTL = 60 * 60 * 24 * 3;
const MISS_TTL = 60 * 60 * 24;
const HINT = "/v1/tvmaze/show?imdb=tt… | ?tvdb=…";

export async function handleTVmaze(url, env, ctx) {
  if (url.pathname !== "/v1/tvmaze/show") return json({ error: "bad_request", hint: HINT }, 400);
  const imdb = (url.searchParams.get("imdb") || "").trim();
  const tvdb = (url.searchParams.get("tvdb") || "").trim();
  let lookup = null;
  if (/^tt\d{5,10}$/.test(imdb)) lookup = { name: "imdb", value: imdb };
  else if (/^\d{1,9}$/.test(tvdb)) lookup = { name: "thetvdb", value: tvdb };
  if (!lookup) return json({ error: "bad_request", hint: HINT }, 400);

  const key = `tvmaze:${lookup.name}:${lookup.value}`;
  const stored = await env.DOCUMENTS?.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < ttl(stored.body) * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found" }, 404);
  }
  let body;
  try {
    body = await tvmazeShow(lookup);
  } catch (error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream_failed", message: error?.message || String(error) }, 502);
  }
  if (env.DOCUMENTS) {
    const write = env.DOCUMENTS.put(key, JSON.stringify({ fetchedAt: Date.now(), body }));
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  }
  return body ? json(body, 200) : json({ error: "not_found" }, 404);
}

function ttl(body) {
  if (!body) return MISS_TTL;
  return body.status === "Ended" ? ENDED_TTL : RUNNING_TTL;
}

/** The show by an external id, or null when TVmaze does not know it. Throws on upstream errors. */
export async function tvmazeShow(lookup, fetchImpl = fetch) {
  const found = await getJSON(`${TVMAZE_API}/lookup/shows?${lookup.name}=${encodeURIComponent(lookup.value)}`,
                              fetchImpl);
  if (!found?.id) return null;
  const show = await getJSON(
    `${TVMAZE_API}/shows/${found.id}?embed[]=episodes&embed[]=nextepisode&embed[]=previousepisode`, fetchImpl);
  return show ? compactShow(show) : null;
}

/** `/shows/{id}?embed[]=…` → the route's shape. */
export function compactShow(show) {
  const embedded = show._embedded || {};
  const episodes = (embedded.episodes || []).map(compactEpisode).filter(Boolean);
  return {
    id: show.id,
    url: show.url || null,
    name: show.name || null,
    language: show.language || null,
    status: show.status || null,
    timezone: show.network?.country?.timezone || show.webChannel?.country?.timezone || null,
    network: show.network?.name || show.webChannel?.name || null,
    externals: show.externals || {},
    next: compactEpisode(embedded.nextepisode),
    previous: compactEpisode(embedded.previousepisode),
    episodes,
  };
}

export function compactEpisode(episode) {
  if (!episode || !Number.isInteger(episode.season) || !Number.isInteger(episode.number)) return null;
  return {
    id: episode.id,
    season: episode.season,
    number: episode.number,
    name: episode.name || null,
    type: episode.type || null,
    airdate: episode.airdate || null,
    airtime: episode.airtime || null,
    airstamp: episode.airstamp || null,
    runtime: Number.isFinite(episode.runtime) ? episode.runtime : null,
    rating: Number.isFinite(episode.rating?.average) ? episode.rating.average : null,
    image: episode.image?.original || null,
    summary: plainText(episode.summary),
  };
}

/** TVmaze summaries are HTML (`<p>…</p>`, `<i>`). */
export function plainText(html) {
  if (!html) return null;
  const text = String(html)
    .replace(/<\/p>\s*<p>/gi, "\n\n")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&amp;/g, "&").replace(/&quot;/g, "\"").replace(/&#39;|&apos;/g, "'")
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&nbsp;/g, " ")
    .trim();
  return text || null;
}

export async function getJSON(url, fetchImpl = fetch) {
  const response = await fetchImpl(url, {
    headers: { Accept: "application/json", "User-Agent": USER_AGENT },
    redirect: "follow",
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Access-Control-Allow-Origin": "*",
      "Cache-Control": status === 200 ? "public, max-age=1800" : "no-store",
    },
  });
}
