/**
 * GET /v1/ratings/critics?imdb=tt…[&wikidata=Q…][&type=movie|tv]
 *
 * Rotten Tomatoes (critics + audience), Metacritic and Letterboxd as their own sites show
 * them now (Sasha, 2026-11-29). Trakt and OMDb relay copies that lag by days.
 *
 * Ids: the title's Wikidata item (by `wikidata`, or found by IMDb id with
 * `haswbstatement:P345=`) gives P1258 Rotten Tomatoes (`m/shawshank_redemption`),
 * P1712 Metacritic (`movie/the-shawshank-redemption`) and P6127 Letterboxd. Kept 30 days.
 * Letterboxd also resolves by `letterboxd.com/imdb/{tt}/` (redirects to the film), so it
 * needs no Wikidata.
 *
 * Numbers (shapes measured on Sasha's Mac, 2026-11-29):
 *   RT page: `<script id="media-scorecard-json">` = criticsScore {scorePercent "89%",
 *     averageRating "8.40", ratingCount 147, certified} + audienceScore {scorePercent,
 *     averageRating, bandedRatingCount "250,000+ Ratings"}.
 *   Metacritic page: schema.org JSON-LD aggregateRating (Metascore + critic reviews).
 *   Letterboxd page: JSON-LD wrapped in `/* <![CDATA[ *\/` = aggregateRating
 *     {ratingValue 4.6, ratingCount, reviewCount}.
 *   MDBList (`MDBLIST_API_KEY` secret, optional) fills what the sites did not answer.
 * Kept in KV 24 h; a failing site serves the last copy.
 */

import { kinopubKey, remember } from "./remember.js";
import { manualKeysOfKinopub } from "./titles.js";
import { rememberTraktIds } from "./traktids.js";

const WIKIDATA_API = "https://www.wikidata.org/w/api.php";
const WIKIDATA_ENTITY = "https://www.wikidata.org/wiki/Special:EntityData";
const RT = "https://www.rottentomatoes.com";
const MC = "https://www.metacritic.com";
const EBERT = "https://www.rogerebert.com";
const LB = "https://letterboxd.com";
const MDBLIST = "https://api.mdblist.com";
const BROWSER_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const BOT_UA = "Piratic/1.0 (+https://github.com/HipsterCat/kinopub-apple-client)";
const TIMEOUT_MS = 8000;
const TTL = 60 * 60 * 24;
const ID_TTL = 60 * 60 * 24 * 30;
const HINT = "/v1/ratings/critics?imdb=tt…&wikidata=Q…&type=movie|tv";

export async function handleCritics(url, env, ctx) {
  const imdb = url.searchParams.get("imdb");
  if (!/^tt\d{5,10}$/.test(imdb || "")) return json({ error: "bad_request", hint: HINT }, 400);
  const wikidataHint = /^Q\d+$/.test(url.searchParams.get("wikidata") || "") ? url.searchParams.get("wikidata") : null;
  const type = url.searchParams.get("type") === "tv" ? "tv" : url.searchParams.get("type") === "movie" ? "movie" : null;

  // Trakt's ids (Plex guid / slug, TheTVDB, Trakt) into our title, after the answer.
  const traktRun = rememberTraktIds(env, { kinopub: url.searchParams.get("kinopub"), imdb,
                                            kind: type === "tv" ? "show" : "movie" })
    .catch((error) => console.warn("trakt ids:", error?.message || error));
  if (ctx?.waitUntil) ctx.waitUntil(traktRun);

  // Slugs set by hand in Title IDs (title_key, method manual) win over Wikidata's, and a
  // copy read with other slugs is not served.
  const manual = await manualKeysOfKinopub(env.CATALOG, url.searchParams.get("kinopub"));
  const pinned = {};
  if (manual.rottentomatoes) pinned.rottenTomatoes = manual.rottentomatoes;
  if (manual.metacritic) pinned.metacritic = manual.metacritic;
  if (manual.letterboxd) pinned.letterboxd = manual.letterboxd;

  const key = `ratings:critics:${imdb}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const samePins = Object.entries(pinned).every(([name, slug]) => stored?.body?.slugs?.[name] === slug);
  if (url.searchParams.get("fresh") !== "1" && stored && samePins && Date.now() - stored.fetchedAt < TTL * 1000) {
    return json(stored.body, 200);
  }

  const ids = { ...(await resolvedIds(env, ctx, imdb, wikidataHint)), ...pinned };
  const body = await criticsRatings({ imdb, type, ids, env, previous: stored?.body });
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  await remember(env, ctx, titleEntry(url, type, ids, body));
  return json(body, 200);
}

/** The ids and scores this answer resolved, for linkTitles. */
export function titleEntry(url, type, ids, body) {
  const keys = [...kinopubKey(url), { source: "imdb", value: body.imdb, method: "imdb" }];
  if (ids.wikidata) keys.push({ source: "wikidata", value: ids.wikidata, method: "wikidata" });
  if (ids.rottenTomatoes) keys.push({ source: "rottentomatoes", value: ids.rottenTomatoes, method: "wikidata" });
  if (ids.metacritic) keys.push({ source: "metacritic", value: ids.metacritic, method: "wikidata" });
  if (ids.letterboxd) keys.push({ source: "letterboxd", value: ids.letterboxd, method: "wikidata" });
  if (ids.rogerEbert) keys.push({ source: "rogerebert", value: ids.rogerEbert, method: "wikidata" });
  const rt = body.rotten_tomatoes;
  return {
    kind: type === "tv" ? "show" : type === "movie" ? "movie" : null,
    keys,
    scores: {
      rotten_tomatoes: rt?.critics ? { value: rt.critics.score, votes: rt.critics.votes } : null,
      rotten_tomatoes_audience: rt?.audience ? { value: rt.audience.score, votes: rt.audience.votes } : null,
      metacritic: body.metacritic ? { value: body.metacritic.score, votes: body.metacritic.votes } : null,
      letterboxd: body.letterboxd ? { value: body.letterboxd.value, votes: body.letterboxd.votes } : null,
      roger_ebert: body.roger_ebert ? { value: body.roger_ebert.stars, votes: null } : null,
    },
  };
}

export async function criticsRatings({ imdb, type, ids, env, previous }) {
  const [rt, mc, lb] = await Promise.all([
    ids.rottenTomatoes ? rottenTomatoes(ids.rottenTomatoes).catch(() => undefined) : null,
    ids.metacritic ? metacritic(ids.metacritic).catch(() => undefined) : null,
    // Letterboxd lists films only.
    type === "tv" ? null : letterboxd(ids.letterboxd, imdb).catch(() => undefined),
  ]);
  // undefined = the site failed this time: keep what we had.
  const body = {
    imdb,
    rotten_tomatoes: rt === undefined ? previous?.rotten_tomatoes ?? null : rt,
    metacritic: mc === undefined ? previous?.metacritic ?? null : mc,
    letterboxd: lb === undefined ? previous?.letterboxd ?? null : lb,
    sources: [],
    slugs: { rottenTomatoes: ids.rottenTomatoes ?? null, metacritic: ids.metacritic ?? null,
             letterboxd: ids.letterboxd ?? null },
  };
  if (rt) body.sources.push("rottentomatoes");
  if (mc) body.sources.push("metacritic");
  if (lb) body.sources.push("letterboxd");

  // MDBList fills what the sites did not answer, and is our only source of Roger Ebert's
  // stars (rogerebert.com refuses plain requests; Sasha, 2026-11-29). Its quota is small, so
  // it is asked only for a title Rotten Tomatoes or Metacritic know: concerts and lesser anime
  // have neither, and Ebert never reviewed them (Sasha, 2026-11-29).
  body.roger_ebert = previous?.roger_ebert ?? null;
  const criticked = Boolean(ids.rottenTomatoes || ids.metacritic || body.rotten_tomatoes || body.metacritic);
  if (env.MDBLIST_API_KEY && criticked) {
    try {
      const extra = await mdblist(imdb, type, env.MDBLIST_API_KEY);
      if (extra) {
        if (!body.rotten_tomatoes?.critics && extra.rotten_tomatoes) {
          body.rotten_tomatoes = { ...extra.rotten_tomatoes, ...(body.rotten_tomatoes || {}),
                                   critics: extra.rotten_tomatoes.critics };
          if (!body.rotten_tomatoes.audience) body.rotten_tomatoes.audience = extra.rotten_tomatoes.audience;
        }
        if (!body.metacritic && extra.metacritic) body.metacritic = extra.metacritic;
        if (!body.letterboxd && extra.letterboxd && type !== "tv") body.letterboxd = extra.letterboxd;
        body.roger_ebert = extra.roger_ebert ?? null;
        body.sources.push("mdblist");
      }
    } catch {
      // MDBList is the spare; nothing to add.
    }
  }
  // Ebert's page: Wikidata's RogerEbert.com film id (P6932) when MDBList gave no link.
  if (body.roger_ebert && !body.roger_ebert.url && ids.rogerEbert) {
    body.roger_ebert = { ...body.roger_ebert, url: `${EBERT}/reviews/${encodeURI(ids.rogerEbert)}` };
  }
  body.slugs.rogerEbert = ids.rogerEbert ?? null;
  return body;
}

// MARK: - Ids

async function resolvedIds(env, ctx, imdb, wikidataHint) {
  const key = `ids:critics2:${imdb}`; // 2: with RogerEbert.com's id (P6932)
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  if (stored && Date.now() - stored.fetchedAt < ID_TTL * 1000) return stored.ids;
  let ids = {};
  let failed = false;
  try {
    const qid = wikidataHint || await wikidataByIMDb(imdb);
    if (qid) ids = { wikidata: qid, ...(await wikidataIds(qid)) };
  } catch {
    failed = true;
  }
  if (!failed) await keep(env, ctx, key, { fetchedAt: Date.now(), ids });
  return ids;
}

async function wikidataByIMDb(imdb) {
  const params = new URLSearchParams({
    action: "query", list: "search", srsearch: `haswbstatement:P345=${imdb}`, srlimit: "1", format: "json",
  });
  const body = await getJSON(`${WIKIDATA_API}?${params}`, BOT_UA);
  return body?.query?.search?.[0]?.title || null;
}

async function wikidataIds(qid) {
  const body = await getJSON(`${WIKIDATA_ENTITY}/${qid}.json`, BOT_UA);
  const claims = body?.entities?.[qid]?.claims || {};
  return {
    rottenTomatoes: claimValue(claims.P1258),
    metacritic: claimValue(claims.P1712),
    letterboxd: claimValue(claims.P6127),
    rogerEbert: claimValue(claims.P6932),
  };
}

/** The preferred statement's string, else the first normal one. */
export function claimValue(statements) {
  const list = (statements || []).filter((s) => s?.rank !== "deprecated");
  const pick = list.find((s) => s.rank === "preferred") || list[0];
  const value = pick?.mainsnak?.datavalue?.value;
  return typeof value === "string" && value ? value : null;
}

// MARK: - Rotten Tomatoes

async function rottenTomatoes(slug) {
  const page = `${RT}/${slug.replace(/^\/+/, "")}`;
  const html = await getText(page);
  if (html == null) return null;
  return fromRTPage(html, page);
}

export function fromRTPage(html, page) {
  const match = html.match(/<script[^>]*id="media-scorecard-json"[^>]*>([\s\S]*?)<\/script>/);
  if (!match) return null;
  let card;
  try { card = JSON.parse(match[1]); } catch { return null; }
  const critics = card.criticsScore;
  const audience = card.hideAudienceScore ? null : card.audienceScore;
  const criticsScore = percent(critics?.scorePercent);
  const audienceScore = percent(audience?.scorePercent);
  if (criticsScore == null && audienceScore == null) return null;
  return {
    url: page,
    critics: criticsScore == null ? null : {
      score: criticsScore,
      votes: positive(critics.ratingCount ?? critics.reviewCount),
      average: positive(critics.averageRating),
      certified: critics.certified === true,
      // Fresh and rotten reviews, for the critics' card tones (Sasha, 2026-11-29).
      positive: count(critics.likedCount),
      negative: count(critics.notLikedCount),
    },
    audience: audienceScore == null ? null : {
      score: audienceScore,
      votes: bandedCount(audience.bandedRatingCount),
      average: positive(audience.averageRating),
      verified: audience.certified === true,
    },
  };
}

function percent(raw) {
  const value = Number(String(raw ?? "").replace("%", ""));
  return Number.isFinite(value) && raw != null && raw !== "" ? value : null;
}

/** "250,000+ Ratings" → 250000 (a lower bound, as RT prints it). */
export function bandedCount(raw) {
  const match = String(raw || "").match(/([\d,]+)/);
  return match ? positive(match[1].replace(/,/g, "")) : null;
}

// MARK: - Metacritic

async function metacritic(slug) {
  const page = `${MC}/${slug.replace(/^\/+/, "").replace(/\/$/, "")}/`;
  const html = await getText(page);
  if (html == null) return null;
  const rating = aggregateRating(html);
  const score = positive(rating?.ratingValue);
  if (!score) return null;
  return { url: page, score, votes: positive(rating.reviewCount ?? rating.ratingCount),
           ...metacriticTones(html, page) };
}

/**
 * Positive, mixed and negative critic reviews from the page's Nuxt payload
 * (`__NUXT_DATA__`, devalue: an array whose objects hold indices into it). The page also lists
 * other titles' summaries, so the one whose `url` is this title's critic-reviews page.
 */
export function metacriticTones(html, page) {
  const match = html.match(/<script[^>]*id="__NUXT_DATA__"[^>]*>([\s\S]*?)<\/script>/);
  if (!match) return {};
  let data;
  try { data = JSON.parse(match[1]); } catch { return {}; }
  if (!Array.isArray(data)) return {};
  const path = new URL(page, MC).pathname.replace(/\/$/, "");
  for (const item of data) {
    if (!item || typeof item !== "object" || Array.isArray(item) || !("positiveCount" in item)) continue;
    const at = (key) => data[item[key]];
    if (String(at("url") || "").replace(/\/critic-reviews\/?$/, "") !== path) continue;
    const tones = { positive: count(at("positiveCount")), mixed: count(at("neutralCount")),
                    negative: count(at("negativeCount")) };
    return tones.positive == null && tones.mixed == null && tones.negative == null ? {} : tones;
  }
  return {};
}

// MARK: - Letterboxd

async function letterboxd(slug, imdb) {
  const page = slug ? `${LB}/film/${slug}/` : `${LB}/imdb/${imdb}/`;
  const response = await fetch(page, {
    headers: { Accept: "text/html", "User-Agent": BROWSER_UA, "Accept-Language": "en" },
    redirect: "follow",
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  // /imdb/{tt}/ for a title Letterboxd lacks lands on a search page, not a film.
  if (!/\/film\//.test(response.url || page)) return null;
  return fromLetterboxdPage(await response.text(), response.url || page);
}

export function fromLetterboxdPage(html, page) {
  const rating = aggregateRating(html);
  const value = positive(rating?.ratingValue);
  if (!value) return null;
  return {
    url: page,
    value,
    votes: positive(rating.ratingCount),
    reviews: positive(rating.reviewCount),
  };
}

/** The first schema.org `aggregateRating` in the page's JSON-LD (CDATA comments allowed). */
export function aggregateRating(html) {
  const blocks = html.matchAll(/<script[^>]*type="application\/ld\+json"[^>]*>([\s\S]*?)<\/script>/g);
  for (const block of blocks) {
    const text = block[1].replace(/\/\*\s*<!\[CDATA\[\s*\*\//g, "").replace(/\/\*\s*\]\]>\s*\*\//g, "").trim();
    let data;
    try { data = JSON.parse(text); } catch { continue; }
    for (const node of [data, ...(Array.isArray(data) ? data : []), ...(data?.["@graph"] || [])]) {
      if (node?.aggregateRating) return node.aggregateRating;
    }
  }
  return null;
}

// MARK: - MDBList (spare)

async function mdblist(imdb, type, apiKey) {
  const kind = type === "tv" ? "show" : "movie";
  const body = await getJSON(`${MDBLIST}/imdb/${kind}/${imdb}?apikey=${encodeURIComponent(apiKey)}`, BOT_UA);
  return body ? fromMDBList(body) : null;
}

export function fromMDBList(body) {
  const by = {};
  for (const row of body.ratings || []) by[row.source] = row;
  const value = (row) => positive(row?.value);
  const result = {};
  const tomatoes = value(by.tomatoes);
  const popcorn = value(by.popcorn);
  if (tomatoes != null || popcorn != null) {
    result.rotten_tomatoes = {
      url: by.tomatoes?.url || null,
      critics: tomatoes == null ? null : { score: tomatoes, votes: positive(by.tomatoes.votes), average: null, certified: false },
      audience: popcorn == null ? null : { score: popcorn, votes: positive(by.popcorn.votes), average: null, verified: false },
    };
  }
  if (value(by.metacritic) != null) {
    result.metacritic = { url: null, score: value(by.metacritic), votes: positive(by.metacritic.votes) };
  }
  if (value(by.letterboxd) != null) {
    result.letterboxd = { url: null, value: value(by.letterboxd), votes: positive(by.letterboxd.votes), reviews: null };
  }
  // Roger Ebert's stars, 0…4 (MDBList's `value`; `score` is the same on 0…100).
  const ebert = value(by.rogerebert) ?? (positive(by.rogerebert?.score) != null ? by.rogerebert.score / 25 : null);
  if (ebert != null && ebert <= 4) {
    result.roger_ebert = { url: /^https?:\/\//.test(by.rogerebert?.url || "") ? by.rogerebert.url : null, stars: ebert };
  }
  return result;
}

// MARK: - Plumbing

async function getText(url) {
  const response = await fetch(url, {
    headers: { Accept: "text/html", "User-Agent": BROWSER_UA, "Accept-Language": "en" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.text();
}

async function getJSON(url, userAgent) {
  const response = await fetch(url, {
    headers: { Accept: "application/json", "User-Agent": userAgent },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

/** A count that may be zero; null when absent. */
function count(value) {
  if (value == null || value === "") return null;
  const number = Number(value);
  return Number.isInteger(number) && number >= 0 ? number : null;
}

function positive(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? number : null;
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
