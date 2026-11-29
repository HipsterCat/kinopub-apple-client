/**
 * GET /v1/ratings/yandex?kp=&imdb=&wikidata=&kinopub=[&offset=0&limit=20&ranking=&fresh=1]
 *
 * Yandex's own viewer reviews and 1–5 star rating of a film or series: the «Отзывы · 13 270»
 * block of the film card in Yandex search (Sasha, 2026-11-29). Not Kinopoisk's reviews: other
 * authors («Кинокритик 30 уровня», Yandex's UGC levels), many more of them (Dune 2021:
 * 13 270 reviews, 225 125 ratings, avg 4.1/5 on 2026-11-29).
 *
 * Source (measured in Sasha's browser, 2026-11-29; sheet docs/providers/yandex-reviews.md):
 *   GET https://yandex.ru/ugcpub/digest?objectId={ontoid}&otype=Film/Film
 *       &appId=serp-desktop-ontodb&offset=&limit=&add_rating_stats=1&use_export_rating_stats=0
 *   No cookie, no key, no csrf. `otype` is required (any `Film/…`); without it the answer is
 *   empty. `ranking=by_time` gives newest first; empty = Yandex's own order.
 *   Answer: view.views[] (`/ugc/review`: author, text, rating {val,max 5}, time ms,
 *   reactions), ratingStats {one…five,total,avgRating}, pager {totalCount, realCount ≤1000}.
 *
 * Ids: Yandex's object id (ontoid) for a title with a Wikipedia article is that article's page
 * id with the wiki's prefix: `ruw7709371` = ru.wikipedia pageid 7709371 (Дюна, 2021),
 * `enw75366143` = en.wikipedia pageid (Elsbeth). Titles with no article have Yandex-only ids
 * we cannot derive; those answer not_found. Path: Wikidata item (hint, else
 * haswbstatement P2603 Kinopoisk id, else P345 IMDb id) → ruwiki/enwiki sitelinks → page ids.
 * ruw first; enw when ruw has no ratings. Ids kept 30 days, answers 12 h.
 */

import { kinopubKey, remember } from "./remember.js";

const UGC = "https://yandex.ru/ugcpub/digest";
const WIKIDATA_API = "https://www.wikidata.org/w/api.php";
const WIKIDATA_ENTITY = "https://www.wikidata.org/wiki/Special:EntityData";
const BROWSER_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const BOT_UA = "Piratic/1.0 (+https://github.com/HipsterCat/kinopub-apple-client)";
const TIMEOUT_MS = 8000;
const TTL = 60 * 60 * 12;
const MISS_TTL = 60 * 60 * 24;
const ID_TTL = 60 * 60 * 24 * 30;
const HINT = "/v1/ratings/yandex?kp=&imdb=tt…&wikidata=Q…&kinopub=&offset=0&limit=20&ranking=by_time";

export async function handleYandex(url, env, ctx) {
  const p = url.searchParams;
  const kp = /^\d{1,9}$/.test(p.get("kp") || "") ? p.get("kp") : null;
  const imdb = /^tt\d{5,10}$/.test(p.get("imdb") || "") ? p.get("imdb") : null;
  const wikidata = /^Q\d+$/.test(p.get("wikidata") || "") ? p.get("wikidata") : null;
  const pinned = /^(ruw|enw)\d+$/.test(p.get("object") || "") ? p.get("object") : null;
  if (!kp && !imdb && !wikidata && !pinned) return json({ error: "bad_request", hint: HINT }, 400);
  const offset = clamp(p.get("offset"), 0, 990, 0);
  const limit = clamp(p.get("limit"), 1, 50, 20);
  const ranking = p.get("ranking") === "by_time" ? "by_time" : "";
  const fresh = p.get("fresh") === "1";

  const idKey = `ids:yandex:${pinned || wikidata || (kp ? `kp${kp}` : imdb)}`;
  let ids = fresh ? null : await env.DOCUMENTS.get(idKey, { type: "json" });
  if (!ids || Date.now() - ids.fetchedAt > ID_TTL * 1000) {
    try {
      ids = { fetchedAt: Date.now(), ...(pinned ? { candidates: [pinned] } : await resolveIds({ kp, imdb, wikidata })) };
      await keep(env, ctx, idKey, ids);
    } catch (error) {
      if (!ids) return json({ error: "upstream", detail: String(error?.message || error) }, 502);
    }
  }
  if (!ids.candidates?.length) return json({ error: "not_found", wikidata: ids.wikidata || null }, 404);

  const key = `ratings:yandex:${ids.candidates.join(",")}:${ranking}:${offset}:${limit}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body ? TTL : MISS_TTL) * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found" }, 404);
  }

  let body = null;
  try {
    for (const objectId of ids.candidates) {
      const raw = await getJSON(ugcURL(objectId, { offset, limit, ranking }), BROWSER_UA, { "Accept-Language": "ru" });
      const parsed = fromDigest(raw, objectId);
      if (parsed) { body = parsed; break; }
    }
  } catch (error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream", detail: String(error?.message || error) }, 502);
  }
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  if (!body) return json({ error: "not_found", candidates: ids.candidates }, 404);
  body.wikidata = ids.wikidata || null;

  if (offset === 0) {
    const keys = [...kinopubKey(url), { source: "yandex", value: body.object_id, method: "wikidata" }];
    if (kp) keys.push({ source: "kinopoisk", value: kp, method: "kinopoisk" });
    if (imdb) keys.push({ source: "imdb", value: imdb, method: "imdb" });
    if (ids.wikidata) keys.push({ source: "wikidata", value: ids.wikidata, method: "wikidata" });
    await remember(env, ctx, {
      kind: null,
      keys,
      scores: { yandex: body.rating ? { value: body.rating.value, votes: body.rating.votes } : null },
    });
  }
  return json(body, 200);
}

export function ugcURL(objectId, { offset = 0, limit = 20, ranking = "" } = {}) {
  const params = new URLSearchParams({
    objectId, otype: "Film/Film", appId: "serp-desktop-ontodb", offset: String(offset), limit: String(limit),
    ranking, add_rating_stats: "1", use_export_rating_stats: "0", notEscapeUserDisplayName: "1",
  });
  return `${UGC}?${params}`;
}

/** The digest → our shape; null when Yandex has nothing for this id. Exported for tests. */
export function fromDigest(raw, objectId) {
  const stats = raw?.ratingStats;
  const total = Number(raw?.pager?.totalCount) || 0;
  const votes = Number(stats?.total) || 0;
  if (!votes && !total) return null;
  const reviews = (raw?.view?.views || [])
    .filter((v) => v?.type === "/ugc/review" && v.text)
    .map((v) => ({
      id: v.id,
      author: v.author?.name || null,
      avatar: v.author?.pic ? `https://avatars.mds.yandex.net/get-yapic/${v.author.pic}/islands-68` : null,
      level: v.author?.professionLevel || null,
      author_reviews: Number.isInteger(v.author?.reviewsCount) ? v.author.reviewsCount : null,
      verified: v.author?.verified === true,
      text: String(v.text).trim(),
      rating: Number.isFinite(v.rating?.val) ? v.rating.val : null,
      date: Number.isFinite(v.time) ? new Date(v.time).toISOString() : null,
      likes: v.reactions?.likesCount ?? null,
      dislikes: v.reactions?.dislikesCount ?? null,
      language: v.textLanguage || null,
    }));
  return {
    object_id: objectId,
    rating: votes ? {
      value: Number(stats.avgRating) || null,
      max: 5,
      votes,
      distribution: [stats.one, stats.two, stats.three, stats.four, stats.five].map((n) => Number(n) || 0),
    } : null,
    reviews_total: total,
    reviews_pageable: Number(raw?.pager?.realCount) || Math.min(total, 1000),
    reviews,
  };
}

// MARK: - Ids

async function resolveIds({ kp, imdb, wikidata }) {
  let qid = wikidata;
  if (!qid && kp) qid = await wikidataBy("P2603", kp);
  if (!qid && imdb) qid = await wikidataBy("P345", imdb);
  if (!qid) return { wikidata: null, candidates: [] };
  const entity = await getJSON(`${WIKIDATA_ENTITY}/${qid}.json`, BOT_UA);
  const links = entity?.entities?.[qid]?.sitelinks || {};
  const candidates = [];
  for (const [site, prefix, host] of [["ruwiki", "ruw", "ru"], ["enwiki", "enw", "en"]]) {
    const title = links[site]?.title;
    if (!title) continue;
    const pageid = await pageId(host, title);
    if (pageid) candidates.push(`${prefix}${pageid}`);
  }
  return { wikidata: qid, candidates };
}

async function wikidataBy(property, value) {
  const params = new URLSearchParams({
    action: "query", list: "search", srsearch: `haswbstatement:${property}=${value}`, srlimit: "1", format: "json",
  });
  const body = await getJSON(`${WIKIDATA_API}?${params}`, BOT_UA);
  return body?.query?.search?.[0]?.title || null;
}

async function pageId(host, title) {
  const params = new URLSearchParams({ action: "query", titles: title, redirects: "1", format: "json" });
  const body = await getJSON(`https://${host}.wikipedia.org/w/api.php?${params}`, BOT_UA);
  const page = Object.values(body?.query?.pages || {})[0];
  return page && page.pageid > 0 ? page.pageid : null;
}

// MARK: - Plumbing

function clamp(raw, min, max, fallback) {
  const n = Number.parseInt(raw ?? "", 10);
  return Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : fallback;
}

async function getJSON(url, userAgent, extra = {}) {
  const response = await fetch(url, {
    headers: { Accept: "application/json", "User-Agent": userAgent, ...extra },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const text = await response.text();
  try { return JSON.parse(text); } catch { throw new Error(`not JSON (captcha?): ${text.slice(0, 80)}`); }
}

async function keep(env, ctx, key, value) {
  const write = env.DOCUMENTS.put(key, JSON.stringify(value));
  if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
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
