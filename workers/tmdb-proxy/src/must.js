/**
 * Must (mustapp.com), the social watch-list app (Sasha, 2026-11-29: «MUSTAPP_BEARER добавил,
 * подебажь их урлы»). Its web site's JSON API, unofficial. Worth having for:
 *   - its own score (users' 1–10 rates, `rate.mustapp`) with the number of rates, plus the
 *     IMDb and Rotten Tomatoes figures it relays;
 *   - viewers' reviews, many of them in Russian (rate + text + date + who);
 *   - watch / want counters;
 *   - streamings: services with links and prices, for the country of the CALLER's IP
 *     (Must has no country parameter; from the worker it is the Cloudflare colo's country:
 *     AE for Sasha in Dubai). `rate.mustapp` is null on many titles that do have rates
 *     (Anora: 10 498 rates, no score), so `votes` alone is not a promise of a score.
 * Must exposes no TMDB / IMDb ids (posters are TMDB files, but they drift), so a title is
 * found by name: search, then one batch call for the hits, matched on type, year, name and
 * runtime.
 *
 * GET /v1/must?tmdb=movie/27205&imdb=tt1375666&title=Inception&title_ru=Начало&year=2010[&runtime=148][&fresh=1]
 * GET /v1/must/{id}   (`kinopub=` or `imdb=` first look up the cron's match in D1, src/mustcatalog.js)
 * GET /v1/must/{id}/reviews?type=movie|show&offset=40   the next page of reviews, Must's own order:
 *   `{ total, offset, next, reviews: [same shape] }`, `next` null at the end. Not stored: the app
 *   pages a reviews list on demand (Sasha, 2026-11-30), kept an hour at the edge.
 *   `{ id, url, type, title, titleOriginal, year, rating: { must, votes, imdb, rottenTomatoes },
 *      watchCount, wantCount, reviewsCount, reviews: [{ rate, body, date, season, likes,   (Russian first)
 *      user: { uri, name } }], streamings: [{ name, type, subscription, price, url }] }`
 *   Match kept 30 days (a miss 3 days), the title 1 day; `?fresh=1` asks again.
 *
 * Endpoints (all GET unless noted; every public one also answers without the bearer):
 *   /api/products/{id}                 title; `movie` or `show` holds counts, cast, crew, seasons
 *   /api/products/{id}/streamings      services for the caller's country
 *   /api/products/{id}/watches?limit=&offset=&with_reviews=true | with_rates=true   (films)
 *   /api/products/{id}/seasons/watches?…  the same for a series, each with `season`
 *   POST /api/products {ids:[…]}       short titles in one call
 *   POST /api/search {query, types:["products"]}   ids only
 *   /api/users/uri/{name}, POST /api/users/id/{id}/products?embed=review {ids:[…]},
 *   POST /api/users/id/{id}/shows/watched_stats {ids:[…]}: one user's marks (not used here).
 * Headers as the site sends them: `Bearer` (secret MUSTAPP_BEARER, optional),
 * `Content-Type: application/json;v=1873`, `X-Client-Version`, `Accept-Language` (ru gives
 * Russian titles and overviews).
 */

import { mustStatus, storedMustId } from "./mustcatalog.js";

export const MUST_API = "https://mustapp.com/api";
const CLIENT_VERSION = "frontend_site/2.24.3-395.395";
const TIMEOUT_MS = 8000;
const MATCH_TTL = 60 * 60 * 24 * 30;
const MISS_TTL = 60 * 60 * 24 * 3;
const TITLE_TTL = 60 * 60 * 24;
export const SEARCH_HITS = 6;
const REVIEWS = 20;
const HINT = "/v1/must?tmdb=movie/27205&imdb=tt…&title=…&title_ru=…&year=…&runtime=… | /v1/must/{id}";

export async function handleMust(url, env, ctx) {
  const params = url.searchParams;
  const fresh = params.get("fresh") === "1";
  const store = { env, ctx, fresh };
  if (url.pathname === "/v1/must/status") return json(await mustStatus(env), 200, "no-store");
  let id = null;
  const page = url.pathname.match(/^\/v1\/must\/(\d{1,10})\/reviews\/?$/);
  if (page) {
    const offset = Math.max(0, Math.min(Number(params.get("offset")) || 0, 100000));
    const show = params.get("type") === "show";
    try {
      return json(await mustReviewsPage(env, Number(page[1]), show, offset), 200);
    } catch (error) {
      return json({ error: "upstream_failed", message: error?.message || String(error) }, 502);
    }
  }
  const direct = url.pathname.match(/^\/v1\/must\/(\d{1,10})\/?$/);
  if (direct) {
    id = Number(direct[1]);
  } else if (url.pathname === "/v1/must" || url.pathname === "/v1/must/") {
    const tmdb = /^(movie|tv)\/\d+$/.test(params.get("tmdb") || "") ? params.get("tmdb") : null;
    const imdb = /^tt\d{5,10}$/.test(params.get("imdb") || "") ? params.get("imdb") : null;
    const kinopub = /^\d{1,9}$/.test(params.get("kinopub") || "") ? params.get("kinopub") : null;
    const wanted = {
      type: tmdb ? (tmdb.startsWith("tv/") ? "show" : "movie") : (params.get("type") === "show" ? "show" : params.get("type") === "movie" ? "movie" : null),
      titles: [params.get("title"), params.get("title_ru"), params.get("title_original")].map((t) => (t || "").trim().slice(0, 120)).filter(Boolean),
      year: Number(params.get("year")) || null,
      runtime: Number(params.get("runtime")) || null,
    };
    // The cron's match first (src/mustcatalog.js): no search when the card was crawled.
    const stored = fresh ? null : await storedMustId(env?.CATALOG, { kinopub, imdb });
    if (stored?.missing) return json({ error: "not_found", stored: true }, 404);
    id = stored?.id || null;
    if (!id) {
      if (!wanted.titles.length) return json({ error: "bad_request", hint: HINT }, 400);
      const key = `must:match:${imdb || tmdb || `${wanted.type || "any"}:${normalize(wanted.titles[0])}:${wanted.year || ""}`}`;
      try {
        const match = await cached(store, key, (body) => (body?.id ? MATCH_TTL : MISS_TTL), () => findProduct(env, wanted));
        id = match?.id || null;
      } catch (error) {
        return json({ error: "upstream_failed", message: error?.message || String(error) }, 502);
      }
      if (!id) return json({ error: "not_found" }, 404);
    }
  } else {
    return json({ error: "bad_request", hint: HINT }, 400);
  }
  try {
    const body = await cached(store, `must:title:${id}`, () => TITLE_TTL, () => mustTitle(env, id));
    return body ? json(body, 200) : json({ error: "not_found" }, 404);
  } catch (error) {
    return json({ error: "upstream_failed", message: error?.message || String(error) }, 502);
  }
}

/** Search by every name given, one batch call for the hits, best match or null. */
export async function findProduct(env, wanted) {
  const ids = [];
  for (const title of wanted.titles) {
    const found = await must(env, "/search", { method: "POST", body: { query: title, types: ["products"] } });
    for (const id of (found?.products || []).slice(0, SEARCH_HITS)) if (!ids.includes(id)) ids.push(id);
  }
  if (!ids.length) return null;
  const [en, ru] = await Promise.all([
    must(env, "/products", { method: "POST", body: { ids } }),
    must(env, "/products", { method: "POST", body: { ids }, language: "ru" }),
  ]);
  const ruTitles = new Map((ru || []).map((p) => [p.id, p.title]));
  const best = pickProduct((en || []).map((p) => ({ ...p, title_ru: ruTitles.get(p.id) })), wanted, ids);
  return best ? { id: best.id } : null;
}

/** Score candidates: the type must agree, the year within one, then name and runtime. */
export function pickProduct(products, wanted, order = []) {
  const names = new Set(wanted.titles.map(normalize).filter(Boolean));
  let best = null;
  for (const product of products) {
    if (wanted.type && product.type !== wanted.type) continue;
    const year = Number(String(product.release_date || "").slice(0, 4)) || null;
    if (wanted.year && year && Math.abs(year - wanted.year) > 1) continue;
    let score = 0;
    const named = names.has(normalize(product.title)) || names.has(normalize(product.title_ru));
    if (named) score += 3;
    if (wanted.year && year === wanted.year) score += 2;
    else if (wanted.year && year) score += 1;
    if (wanted.runtime && product.type === "movie" && product.runtime
        && Math.abs(product.runtime / 60 - wanted.runtime) <= 5) score += 1;
    if (score < 3 || (wanted.requireName && !named)) continue;
    const rank = order.indexOf(product.id);
    if (!best || score > best.score || (score === best.score && rank < best.rank)) best = { id: product.id, score, rank };
  }
  return best;
}

export async function mustTitle(env, id) {
  const [ru, en] = await Promise.all([
    must(env, `/products/${id}`, { language: "ru" }),
    must(env, `/products/${id}`),
  ]);
  if (!ru?.id) return null;
  const show = ru.type === "show";
  const watches = show ? `/products/${id}/seasons/watches` : `/products/${id}/watches`;
  const [reviews, rates, streamings] = await Promise.all([
    must(env, `${watches}?limit=${REVIEWS * 2}&offset=0&with_reviews=true`).catch(() => null),
    must(env, `/products/${id}/watches?limit=1&offset=0&with_rates=true`).catch(() => null),
    must(env, `/products/${id}/streamings`).catch(() => null),
  ]);
  return compactTitle(ru, en, reviews, rates, streamings);
}

/** One page of a title's reviews: `REVIEWS * 2` watches from `offset`, those with words kept. */
export async function mustReviewsPage(env, id, show, offset) {
  const watches = show ? `/products/${id}/seasons/watches` : `/products/${id}/watches`;
  const limit = REVIEWS * 2;
  const answer = await must(env, `${watches}?limit=${limit}&offset=${offset}&with_reviews=true`);
  const got = answer?.watches?.length || 0;
  const total = typeof answer?.total === "number" ? answer.total : null;
  const next = got < limit || (total !== null && offset + got >= total) ? null : offset + got;
  return { total, offset, next, reviews: compactReviews(answer?.watches || []) };
}

/** Watches with a public review, as the app reads them, in the order given. */
export function compactReviews(watches) {
  return watches
    .map((w) => ({ w, body: plainText(w.review?.body) }))
    .filter(({ w, body }) => body && !w.user?.is_private)
    .map(({ w, body }) => ({
      rate: w.rate ?? null,
      body,
      date: w.review.reviewed_at || w.watched_at || null,
      season: w.season?.number ?? null,
      likes: w.discussion?.likes_count ?? 0,
      user: { uri: w.user?.uri || null, name: w.user?.name?.trim() || w.user?.uri || null },
    }));
}

export function compactTitle(ru, en, reviews, rates, streamings) {
  const detail = ru.movie || ru.show || {};
  const rate = ru.rate || {};
  return {
    id: ru.id,
    url: `https://mustapp.com/p/${ru.id}`,
    type: ru.type,
    title: ru.title || en?.title || null,
    titleOriginal: en?.title && en.title !== ru.title ? en.title : null,
    year: Number(String(ru.release_date || "").slice(0, 4)) || null,
    rating: {
      must: typeof rate.mustapp === "number" ? Math.round(rate.mustapp * 10) / 10 : null,
      votes: typeof rates?.total === "number" ? rates.total : null,
      imdb: rate.imdb ?? null,
      rottenTomatoes: rate.rotten_tomatoes ?? null,
    },
    watchCount: detail.watch_count ?? null,
    wantCount: detail.want_count ?? null,
    reviewsCount: detail.reviews_count ?? reviews?.total ?? null,
    // Russian ones first (the app is Russian), each group newest first as Must gives them.
    reviews: compactReviews(reviews?.watches || [])
      .sort((a, b) => Number(CYRILLIC.test(b.body)) - Number(CYRILLIC.test(a.body)))
      .slice(0, REVIEWS),
    streamings: (Array.isArray(streamings) ? streamings : [])
      .filter((s) => !s.coming_soon && s.link)
      .map((s) => ({
        name: s.name,
        type: s.type,
        subscription: !!s.subscription_required,
        price: s.price ? { min: s.price.min, max: s.price.max, currency: s.price.currency_code } : null,
        url: s.link,
      })),
  };
}

const CYRILLIC = /[а-яё]/i;
const MOJIBAKE = { "њ": "“", "ќ": "”", "™": "’", "˜": "‘", "”": "—", "“": "–", "¦": "…" };

/** Review text as plain text: Must lets a little HTML through (`<b> </b>`), and \r\n. */
export function plainText(text) {
  return String(text || "")
    // UTF-8 punctuation Must once stored read as Windows-1251 («вЂњinception»).
    .replace(/вЂ([њќ™˜”“¦])/g, (_, c) => MOJIBAKE[c]).replace(/<[^>]*>/g, "").replace(/\r\n?/g, "\n").replace(/[ \t]+\n/g, "\n").trim() || null;
}

export function normalize(text) {
  return String(text || "").toLowerCase().replace(/ё/g, "е").replace(/[^\p{L}\p{N}]+/gu, " ").trim();
}

export async function must(env, path, { method = "GET", body = null, language = "en" } = {}) {
  const headers = {
    Accept: "*/*",
    "Accept-Language": language,
    "Content-Type": "application/json;v=1873",
    "X-Client-Version": CLIENT_VERSION,
    "X-Requested-With": "XMLHttpRequest",
    Referer: "https://mustapp.com/",
  };
  if (typeof env?.MUSTAPP_BEARER === "string" && env.MUSTAPP_BEARER) headers.Bearer = env.MUSTAPP_BEARER;
  const response = await fetch(`${MUST_API}${path}`, {
    method, headers, body: body ? JSON.stringify(body) : null, signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`must ${path.split("?")[0]} ${response.status}`);
  return response.json();
}

async function cached({ env, ctx, fresh }, key, ttl, load) {
  const stored = await env.DOCUMENTS?.get(key, { type: "json" }).catch(() => null);
  if (!fresh && stored && Date.now() - stored.fetchedAt < ttl(stored.body) * 1000) return stored.body;
  let body;
  try {
    body = await load();
  } catch (error) {
    if (stored?.body) return stored.body;
    throw error;
  }
  if (env.DOCUMENTS) {
    const write = env.DOCUMENTS.put(key, JSON.stringify({ fetchedAt: Date.now(), body }));
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  }
  return body;
}

function json(body, status, cache = "public, max-age=3600") {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": cache },
  });
}
