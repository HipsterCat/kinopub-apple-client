/**
 * GET /v1/poiskkino/{kinopoiskId}[?kinopub=…][&fresh=1]
 *
 * What poiskkino.dev (formerly kinopoisk.dev) knows about a Kinopoisk title that our other
 * paths do not (Sasha, 2026-11-29):
 *   watch      where it streams legally (Okko, Иви, Кинопоиск HD…): `watchability.items`
 *   critics    Kinopoisk's own critics' ratings: world (`rating.filmCritics`, out of 10)
 *              and Russian (`rating.russianFilmCritics`, a percentage), with their counts
 *   ids        IMDb and TMDB ids (`externalId`), filed under our own title
 *   money      budget and box office (`budget`, `fees.world|russia|usa`)
 *
 * API: `GET https://api.poiskkino.dev/v1.5/movie?id=…&selectFields=…`, header `X-API-KEY`
 * (secret POISKKINO_API_KEY). The list endpoint is used because `/movie/{id}` takes no
 * selectFields (github.com/mdwitr0/poiskkino_mcp, the API author's own client).
 *
 * The free plan allows 200 requests a day, so answers are kept 7 days (misses 1 day) and the
 * worker stops asking for the day at DAILY_CAP, serving the last copy instead.
 */
import { kinopubKey, remember } from "./remember.js";

const API = "https://api.poiskkino.dev/v1.5/movie";
const FIELDS = ["id", "externalId", "type", "isSeries", "rating", "votes", "watchability", "budget", "fees"];
const TTL = 60 * 60 * 24 * 7;
const MISS_TTL = 60 * 60 * 24;
const DAILY_CAP = 180;
const TIMEOUT_MS = 8000;

export async function handlePoiskkino(url, env, ctx) {
  const match = url.pathname.match(/^\/v1\/poiskkino\/(\d{1,9})$/);
  if (!match) return json({ error: "bad_request", hint: "/v1/poiskkino/{kinopoiskId}" }, 400);
  const id = Number(match[1]);
  const key = `poiskkino:${id}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body ? TTL : MISS_TTL) * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found" }, 404);
  }
  if (!env.POISKKINO_API_KEY) {
    return stored?.body ? json({ ...stored.body, stale: true }, 200) : json({ error: "not_configured" }, 503);
  }
  if (!(await spend(env, ctx))) {
    return stored?.body ? json({ ...stored.body, stale: true }, 200) : json({ error: "quota" }, 429);
  }
  let doc;
  try {
    doc = await fetchMovie(id, env.POISKKINO_API_KEY);
  } catch (error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream", message: String(error?.message || error) }, 502);
  }
  const body = doc ? fromMovie(doc) : null;
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  if (!body) return json({ error: "not_found" }, 404);
  await remember(env, ctx, titleEntry(url, body));
  return json(body, 200);
}

async function fetchMovie(id, apiKey) {
  const params = new URLSearchParams([["id", String(id)], ...FIELDS.map((f) => ["selectFields", f])]);
  const response = await fetch(`${API}?${params}`, {
    headers: { "X-API-KEY": apiKey, Accept: "application/json" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const data = await response.json();
  return data?.docs?.[0] ?? null;
}

const positive = (value) => {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? number : null;
};

function score(value, votes, digits = 1) {
  const v = positive(value);
  if (v == null) return null;
  const scale = 10 ** digits;
  return { value: Math.round(v * scale) / scale, votes: positive(votes) };
}

function money(item) {
  const value = positive(item?.value);
  return value == null ? null : { value, currency: item?.currency || null };
}

/** A poiskkino movie → our answer. Exported for tests. */
export function fromMovie(doc) {
  const rating = doc.rating || {};
  const votes = doc.votes || {};
  const watch = (doc.watchability?.items || [])
    .filter((item) => item?.name && /^https?:\/\//.test(item?.url || ""))
    .map((item) => ({ name: item.name, url: item.url, logo: item.logo?.url || null }));
  const tmdb = positive(doc.externalId?.tmdb);
  const series = doc.isSeries === true || /series/.test(doc.type || "");
  return {
    kinopoisk_id: doc.id,
    imdb: /^tt\d+$/.test(doc.externalId?.imdb || "") ? doc.externalId.imdb : null,
    tmdb: tmdb ? `${series ? "tv" : "movie"}/${tmdb}` : null,
    critics: {
      world: score(rating.filmCritics, votes.filmCritics),
      russia: score(rating.russianFilmCritics, votes.russianFilmCritics, 0),
    },
    watch,
    budget: money(doc.budget),
    fees: {
      world: money(doc.fees?.world),
      russia: money(doc.fees?.russia),
      usa: money(doc.fees?.usa),
    },
  };
}

export function titleEntry(url, body) {
  const keys = [...kinopubKey(url), { source: "kinopoisk", value: String(body.kinopoisk_id), method: "kinopoisk" }];
  if (body.imdb) keys.push({ source: "imdb", value: body.imdb, method: "poiskkino" });
  if (body.tmdb) keys.push({ source: "tmdb", value: body.tmdb, method: "poiskkino" });
  return {
    keys,
    scores: { kinopoisk_critics: body.critics.world, kinopoisk_critics_ru: body.critics.russia },
  };
}

/** One request off today's allowance; false once DAILY_CAP is spent (UTC day). */
async function spend(env, ctx) {
  const key = `poiskkino:spent:${new Date().toISOString().slice(0, 10)}`;
  const spent = Number(await env.DOCUMENTS.get(key)) || 0;
  if (spent >= DAILY_CAP) return false;
  const write = env.DOCUMENTS.put(key, String(spent + 1), { expirationTtl: 60 * 60 * 48 });
  if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  return true;
}

async function keep(env, ctx, key, value) {
  const write = env.DOCUMENTS.put(key, JSON.stringify(value));
  if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
  });
}
