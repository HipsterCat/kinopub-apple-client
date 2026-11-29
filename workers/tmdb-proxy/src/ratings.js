/**
 * Live ratings the app cannot get fresh from kino.pub (Sasha, 2026-11-29).
 *
 * GET /v1/ratings/kinopoisk/{kinopoiskId}
 *   Kinopoisk and IMDb, value + vote count, as Kinopoisk shows them right now.
 *   1. Kinopoisk's own GraphQL (graphql.kinopoisk.ru, header `service-id: 25`, no key).
 *      It only runs allowlisted operations, so the two query texts below are copied
 *      verbatim from the Kinopoisk app (via github.com/dav2010ID/reyohoho
 *      backend/graphql/, commit 70c1426a): removing a field gives 400 "the query is
 *      not allowed". Base carries the Kinopoisk rating, Extended the IMDb one.
 *   2. kinopoiskapiunofficial.tech `/api/v2.2/films/{id}` with Sasha's key
 *      (`KINOPOISK_API_KEY`, then `KINOPOISK_UNOFFICIAL_API_KEY` when the first is spent)
 *      for whatever GraphQL did not answer.
 *   Kept in KV 6 h (a miss 1 h). A failing upstream serves the last copy.
 *
 * GET /v1/ratings/anime?mal=&title=&title_ru=&year=
 *   MyAnimeList's score for an anime, in the shape of MAL API v2's anime details
 *   (`id, title, mean, num_scoring_users, rank, popularity, statistics.num_list_users`)
 *   so the app reads it with the decoder it already has.
 *   Id: `mal` when the app knows it; else AniList search by the original title (its
 *   `idMal`), then Shikimori search by the Russian one (Shikimori ids are MAL ids).
 *   A match needs the same year or the exact title. Ids kept 30 days, misses 7.
 *   Score: MAL API v2 when the `MAL_CLIENT_ID` secret is set, else MAL's own page
 *   (schema.org ratingValue / ratingCount), else Jikan (often times out from Cloudflare),
 *   else Shikimori (MAL's score, no vote count; rate-limits shared IPs with 429).
 *   AniList's own score rides along as `anilist` (`Media(idMal:)`, no key): its average
 *   0…100, the voters (the sum of its score distribution), list users, favourites and
 *   the distribution itself. AniList's id is filed under our title.
 *   AniLibria (anilibria.top/api/v1, no key) by `title` / `title_ru`, the hit whose `mal.id`
 *   is ours: its release (`anilibria`: id, alias, page, its viewers' score, episodes) and the
 *   numbers it embeds for Shikimori (`shikimori`: its users' own score and votes, not MAL's
 *   copy that Shikimori's API calls `score`) and MAL (score + votes: the MAL answer when
 *   MAL's page, Jikan and the API gave no vote count). Release id kept 30 days.
 *   Kept in KV 12 h; an answer without votes 1 h.
 */

import { handleCritics } from "./critics.js";
import { handleYandex } from "./yandex.js";
import { kinopubKey, remember } from "./remember.js";

const KP_GRAPHQL = "https://graphql.kinopoisk.ru/graphql/";
const KP_UNOFFICIAL = "https://kinopoiskapiunofficial.tech/api/v2.2/films";
const ANILIST = "https://graphql.anilist.co";
const SHIKIMORI = "https://shikimori.io/api";
const ANILIBRIA = "https://anilibria.top/api/v1";
const ANILIBRIA_WEB = "https://anilibria.top";
const JIKAN = "https://api.jikan.moe/v4";
const MAL_API = "https://api.myanimelist.net/v2";
const MAL_WEB = "https://myanimelist.net";
const BROWSER_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const USER_AGENT = "Piratic/1.0 (+https://github.com/HipsterCat/kinopub-apple-client)";
const TIMEOUT_MS = 8000;

const KP_TTL = 60 * 60 * 6;
const KP_MISS_TTL = 60 * 60;
const ANIME_TTL = 60 * 60 * 12;
const ANIME_MISS_TTL = 60 * 60 * 6;
const ID_TTL = 60 * 60 * 24 * 30;
const ID_MISS_TTL = 60 * 60 * 24 * 7;

const HINT = "/v1/ratings/kinopoisk/{id} · /v1/ratings/anime?mal=&title=&title_ru=&year= · /v1/ratings/critics?imdb=&wikidata=&type= · /v1/ratings/yandex?kp=&imdb=&wikidata=&offset=&limit=";

// Verbatim allowlisted operations. Do not reformat field order or drop fields.
export const KP_RATING_BASE = `query MovieDetailsMobileRatingBase(
  $movieId: Long!
  $includePlannedToWatch: Boolean!
) {
  movie(id: $movieId) {
    __typename
    ...movieDetailsMobileRatingBaseFragment
  }
}

fragment ratingValueFragment on RatingValue {
  isActive
  count
  value(precision: 1)
}

fragment movieDetailsMobileRatingBaseFragment on Movie {
  rating {
    kinopoisk {
      __typename
      ...ratingValueFragment
    }
    plannedToWatch @include(if: $includePlannedToWatch) {
      __typename
      ...ratingValueFragment
    }
  }
}
`;

export const KP_RATING_EXTENDED = `query MovieDetailsMobileRatingExtended($movieId: Long!) {
  movie(id: $movieId) {
    __typename
    ...movieDetailsMobileRatingExtendedFragment
  }
}

fragment ratingValueFragment on RatingValue {
  isActive
  count
  value(precision: 1)
}

fragment movieDetailsMobileRatingExtendedFragment on Movie {
  rating {
    imdb {
      __typename
      ...ratingValueFragment
    }
    positiveReviewRate {
      __typename
      ...ratingValueFragment
    }
    russianCritics {
      __typename
      ...ratingValueFragment
    }
    worldwideCritics {
      isActive
      count
      value
    }
    reviewCount {
      __typename
      ...ratingValueFragment
    }
  }
}
`;

export async function handleRatings(url, env, ctx) {
  const kp = url.pathname.match(/^\/v1\/ratings\/kinopoisk\/(\d{1,9})$/);
  if (kp) return kinopoiskRoute(Number(kp[1]), url, env, ctx);
  if (url.pathname === "/v1/ratings/anime") return animeRoute(url, env, ctx);
  if (url.pathname === "/v1/ratings/critics") return handleCritics(url, env, ctx);
  if (url.pathname === "/v1/ratings/yandex") return handleYandex(url, env, ctx);
  return json({ error: "bad_request", hint: HINT }, 400);
}

// MARK: - Kinopoisk

async function kinopoiskRoute(id, url, env, ctx) {
  const key = `ratings:kp:${id}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body ? KP_TTL : KP_MISS_TTL) * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found" }, 404);
  }
  const body = await kinopoiskRatings(id, env);
  if (body.error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json(body, 502);
  }
  const found = body.kinopoisk || body.imdb ? body : null;
  await keep(env, ctx, key, { fetchedAt: Date.now(), body: found });
  if (found) {
    await remember(env, ctx, {
      keys: [...kinopubKey(url), { source: "kinopoisk", value: String(id), method: "kinopoisk" }],
      scores: { kinopoisk: found.kinopoisk, imdb: found.imdb,
                kinopoisk_critics: found.critics?.world, kinopoisk_critics_ru: found.critics?.russia },
    });
  }
  return found ? json(found, 200) : json({ error: "not_found" }, 404);
}

/** Both sources, GraphQL first. `{ kinopoisk, imdb, source }` or `{ error }`. */
export async function kinopoiskRatings(id, env) {
  const errors = [];
  let kinopoisk = null;
  let imdb = null;
  let critics = { world: null, russia: null };
  const sources = [];
  try {
    const live = await kinopoiskGraphQL(id);
    kinopoisk = live.kinopoisk;
    imdb = live.imdb;
    critics = live.critics;
    if (kinopoisk || imdb) sources.push("graphql");
  } catch (error) {
    errors.push(`graphql: ${error?.message || error}`);
  }
  // Sasha has two keys (500 requests a day each): KINOPOISK_API_KEY first, then
  // KINOPOISK_UNOFFICIAL_API_KEY when the first is out of quota or refused.
  const keys = [...new Set([env.KINOPOISK_API_KEY, env.KINOPOISK_UNOFFICIAL_API_KEY].filter(Boolean))];
  if (!kinopoisk || !imdb) {
    for (const apiKey of keys) {
      try {
        const fallback = await kinopoiskUnofficial(id, apiKey);
        if (fallback) {
          if (!kinopoisk && fallback.kinopoisk) { kinopoisk = fallback.kinopoisk; sources.push("unofficial"); }
          if (!imdb && fallback.imdb) { imdb = fallback.imdb; if (!sources.includes("unofficial")) sources.push("unofficial"); }
        }
        break;
      } catch (error) {
        errors.push(`unofficial: ${error?.message || error}`);
        // 401/402/429: this key is refused or spent, try the next. Anything else is the service.
        if (!/HTTP (401|402|403|429)/.test(String(error?.message))) break;
      }
    }
  }
  if (!kinopoisk && !imdb && errors.length) return { error: "upstream", detail: errors.join("; ") };
  return { kinopoisk_id: id, kinopoisk, imdb, critics, source: sources.join("+") || null };
}

async function kinopoiskGraphQL(id) {
  const [base, extended] = await Promise.all([
    kpOperation("MovieDetailsMobileRatingBase", KP_RATING_BASE, { movieId: id, includePlannedToWatch: false }),
    kpOperation("MovieDetailsMobileRatingExtended", KP_RATING_EXTENDED, { movieId: id }).catch(() => null),
  ]);
  return {
    kinopoisk: ratingValue(base?.data?.movie?.rating?.kinopoisk),
    imdb: ratingValue(extended?.data?.movie?.rating?.imdb),
    // Kinopoisk's own critics' ratings, as its page shows them (Sasha, 2026-11-29).
    critics: {
      world: ratingValue(extended?.data?.movie?.rating?.worldwideCritics),
      russia: ratingValue(extended?.data?.movie?.rating?.russianCritics),
    },
  };
}

async function kpOperation(operationName, query, variables) {
  const response = await fetch(`${KP_GRAPHQL}?operationName=${operationName}`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json",
      "service-id": "25",
      "User-Agent": USER_AGENT,
    },
    body: JSON.stringify({ operationName, variables, query }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const body = await response.json();
  if (body?.errors?.length && !body?.data?.movie) throw new Error(body.errors[0]?.message || "graphql error");
  return body;
}

/** `{ value, count, isActive }` → `{ value, votes }`; a 0 or missing value is no rating. */
export function ratingValue(node) {
  const value = Number(node?.value);
  if (!node || !Number.isFinite(value) || value <= 0) return null;
  const votes = Number(node.count);
  return { value: Math.round(value * 10) / 10, votes: Number.isFinite(votes) && votes > 0 ? votes : null };
}

async function kinopoiskUnofficial(id, apiKey) {
  const response = await fetch(`${KP_UNOFFICIAL}/${id}`, {
    headers: { "X-API-KEY": apiKey, Accept: "application/json" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const film = await response.json();
  return {
    kinopoisk: ratingValue({ value: film.ratingKinopoisk, count: film.ratingKinopoiskVoteCount }),
    imdb: ratingValue({ value: film.ratingImdb, count: film.ratingImdbVoteCount }),
  };
}

// MARK: - Anime

async function animeRoute(url, env, ctx) {
  const params = url.searchParams;
  const year = Number(params.get("year")) || null;
  const title = (params.get("title") || "").trim();
  const titleRu = (params.get("title_ru") || "").trim();
  let mal = Number(params.get("mal")) || null;
  const malMethod = mal ? "given" : "anilist";
  if (!mal) {
    if (title.length < 2 && titleRu.length < 2) return json({ error: "bad_request", hint: HINT }, 400);
    mal = await resolvedMAL(env, ctx, { title, titleRu, year });
    if (!mal) return json({ error: "not_found" }, 404);
  }

  // v3 (v2 + AniList fixes): answers carry `anilist`, `anilibria` and `shikimori` (2026-11-29).
  const key = `ratings:anime:v3:${mal}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  if (stored && Date.now() - stored.fetchedAt < (stored.body ? ANIME_TTL : ANIME_MISS_TTL) * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found", id: mal }, 404);
  }
  let aniListError = null;
  const [malBody, anilist, libria] = await Promise.all([
    animeRatings(mal, env),
    aniListByMAL(mal).catch((error) => { aniListError = String(error?.message || error); return null; }),
    aniLibriaByMAL(env, ctx, mal, [title, titleRu]).catch(() => null),
  ]);
  let body = malBody;
  const extras = {
    ...(anilist ? { anilist } : {}),
    // Why AniList is missing, so a Cloudflare-side refusal shows in the answer.
    ...(aniListError ? { anilist_error: aniListError.slice(0, 200) } : {}),
    ...(libria ? { anilibria: libria.release, ...(libria.shikimori ? { shikimori: libria.shikimori } : {}) } : {}),
  };
  if (body.error) {
    if (stored?.body) return json({ ...stored.body, ...extras, stale: true }, 200);
    if (!anilist && !libria) return json(body, 502);
    // MAL silent, AniList answered: the MAL v2 shape with no mean still carries AniList.
    body = { id: mal, title: null, mean: null, num_scoring_users: null, rank: null, popularity: null,
             statistics: null, start_date: null, source: null };
  }
  // MAL's own numbers as AniLibria relays them, when MAL itself gave no vote count.
  if (!body.num_scoring_users && libria?.mal?.votes) {
    body = { ...body, mean: libria.mal.score, num_scoring_users: libria.mal.votes, source: "anilibria" };
  }
  body = { ...body, ...extras };
  // An answer without a vote count (Shikimori) is kept 1 h, so MAL's own numbers get another try soon.
  // An answer without a vote count (Shikimori), or with AniList failing, is kept 1 h.
  const fetchedAt = body.num_scoring_users && !aniListError ? Date.now() : Date.now() - (ANIME_TTL - 60 * 60) * 1000;
  await keep(env, ctx, key, { fetchedAt, body });
  const keys = [...kinopubKey(url), { source: "mal", value: String(mal), method: malMethod }];
  const scores = {};
  if (body.mean) scores.mal = { value: body.mean, votes: body.num_scoring_users };
  if (anilist) {
    keys.push({ source: "anilist", value: String(anilist.id), method: "mal" });
    if (anilist.score) scores.anilist = { value: anilist.score, votes: anilist.votes };
  }
  if (libria) {
    keys.push({ source: "anilibria", value: String(libria.release.id), method: "mal" });
    if (libria.release.score) scores.anilibria = { value: libria.release.score, votes: libria.release.votes };
    if (libria.shikimori) {
      keys.push({ source: "shikimori", value: String(libria.shikimori.id), method: "anilibria" });
      if (libria.shikimori.score) scores.shikimori = { value: libria.shikimori.score, votes: libria.shikimori.votes };
    }
  }
  await remember(env, ctx, { keys, scores });
  return json(body, 200);
}

/** MAL v2 shape. Official API, then Jikan, then Shikimori. */
export async function animeRatings(mal, env) {
  const errors = [];
  if (env.MAL_CLIENT_ID) {
    try {
      const official = await getJSON(
        `${MAL_API}/anime/${mal}?fields=mean,rank,popularity,num_scoring_users,statistics,start_date`,
        { "X-MAL-CLIENT-ID": env.MAL_CLIENT_ID });
      if (official) return { ...official, source: "mal" };
    } catch (error) { errors.push(`mal: ${error?.message || error}`); }
  }
  try {
    const page = await malPage(mal);
    if (page?.mean) return page;
  } catch (error) { errors.push(`mal page: ${error?.message || error}`); }
  try {
    const jikan = await getJSON(`${JIKAN}/anime/${mal}`);
    if (jikan?.data) return fromJikan(jikan.data);
  } catch (error) { errors.push(`jikan: ${error?.message || error}`); }
  try {
    const shiki = await getJSON(`${SHIKIMORI}/animes/${mal}`);
    if (shiki) return fromShikimori(shiki, mal);
  } catch (error) { errors.push(`shikimori: ${error?.message || error}`); }
  return { error: "upstream", detail: errors.join("; ") || "no source answered" };
}

/** MAL's own anime page: schema.org microdata carries the score and its vote count. */
async function malPage(mal) {
  const response = await fetch(`${MAL_WEB}/anime/${mal}`, {
    headers: { Accept: "text/html", "User-Agent": BROWSER_UA, "Accept-Language": "en" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return fromMALPage(await response.text(), mal);
}

export function fromMALPage(html, mal) {
  const number = (re) => {
    const match = html.match(re);
    return match ? positive(match[1].replace(/[,\s]/g, "")) : null;
  };
  const mean = number(/itemprop="ratingValue"[^>]*>\s*([\d.]+)/);
  if (!mean) return null;
  const title = html.match(/<meta property="og:title" content="([^"]*)"/)?.[1] || null;
  const members = number(/class="numbers members">[^<]*<strong>([\d,]+)</);
  return {
    id: mal,
    title,
    mean,
    num_scoring_users: number(/itemprop="ratingCount"[^>]*>\s*([\d,]+)/),
    rank: number(/class="numbers ranked"[^>]*>[^<]*<strong>#([\d,]+)</),
    popularity: number(/class="numbers popularity">[^<]*<strong>#([\d,]+)</),
    statistics: members ? { num_list_users: members } : null,
    start_date: null,
    source: "mal-page",
  };
}

export function fromJikan(data) {
  return {
    id: data.mal_id,
    title: data.title,
    mean: positive(data.score),
    num_scoring_users: positive(data.scored_by),
    rank: positive(data.rank),
    popularity: positive(data.popularity),
    statistics: data.members ? { num_list_users: data.members } : null,
    start_date: data.aired?.from ? String(data.aired.from).slice(0, 10) : null,
    source: "jikan",
  };
}

export function fromShikimori(anime, mal) {
  return {
    id: anime.myanimelist_id || anime.id || mal,
    title: anime.name,
    // Shikimori's API `score` is MAL's, refreshed by Shikimori; it has no MAL vote count.
    mean: positive(Number(anime.score)),
    num_scoring_users: null,
    rank: null,
    popularity: null,
    statistics: null,
    start_date: anime.aired_on || null,
    source: "shikimori",
  };
}

async function resolvedMAL(env, ctx, { title, titleRu, year }) {
  const key = `ids:mal:${normalize(title || titleRu)}:${normalize(titleRu)}:${year || ""}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  if (stored && Date.now() - stored.fetchedAt < (stored.mal ? ID_TTL : ID_MISS_TTL) * 1000) return stored.mal;
  let mal = null;
  let failed = false;
  if (title) {
    try { mal = pickAnime(await aniListSearch(title), { title, year }); } catch { failed = true; }
  }
  if (!mal && titleRu) {
    try { mal = pickAnime(await shikimoriSearch(titleRu), { title: titleRu, year }); } catch { failed = true; }
  }
  // A network failure is not a miss: do not remember it for a week.
  if (mal || !failed) await keep(env, ctx, key, { fetchedAt: Date.now(), mal });
  return mal;
}

/** AniList's own numbers for a MAL id. Null when AniList has no such anime. */
async function aniListByMAL(mal) {
  const response = await fetch(ANILIST, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json", "User-Agent": USER_AGENT },
    body: JSON.stringify({
      query: `query($id:Int){Media(idMal:$id,type:ANIME){id siteUrl averageScore meanScore popularity favourites stats{scoreDistribution{score amount}}}}`,
      variables: { id: mal },
    }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  // AniList answers an unknown id with 404 and `Media: null`.
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}: ${(await response.text()).slice(0, 120)}`);
  return fromAniList((await response.json())?.data?.Media);
}

/**
 * AniList's site shows `averageScore` (weighted, 0…100) as the score; `meanScore` is the
 * plain mean. Voters are not published as a number: the score distribution sums to them.
 */
export function fromAniList(media) {
  if (!media || !Number.isInteger(media.id)) return null;
  const distribution = (media.stats?.scoreDistribution || [])
    .filter((row) => Number.isFinite(row?.score) && Number.isFinite(row?.amount))
    .map((row) => ({ score: row.score, amount: row.amount }));
  const votes = distribution.reduce((sum, row) => sum + row.amount, 0);
  return {
    id: media.id,
    url: media.siteUrl || `https://anilist.co/anime/${media.id}`,
    score: positive(media.averageScore) || positive(media.meanScore),
    mean: positive(media.meanScore),
    votes: votes || null,
    popularity: positive(media.popularity),
    favourites: positive(media.favourites),
    distribution,
  };
}

/**
 * The AniLibria release for a MAL id: searched by each title, the hit whose `mal.id` (or
 * `shikimori.id`, the same number) is ours. Nothing on a title alone.
 */
async function aniLibriaByMAL(env, ctx, mal, queries) {
  const idKey = `ids:anilibria:${mal}`;
  const known = await env.DOCUMENTS.get(idKey, { type: "json" });
  const fresh = known && Date.now() - known.fetchedAt < (known.hit ? ID_TTL : ID_MISS_TTL) * 1000;
  if (fresh && !known.hit) return null;
  if (fresh) return fromAniLibria(known.hit);
  let failed = false;
  for (const query of queries.map((q) => (q || "").trim()).filter((q) => q.length >= 2)) {
    let rows;
    try {
      rows = await getJSON(`${ANILIBRIA}/app/search/releases?query=${encodeURIComponent(query.slice(0, 80))}`);
    } catch { failed = true; continue; }
    const hit = (Array.isArray(rows) ? rows : []).find((row) =>
      Number(row?.mal?.id) === mal || Number(row?.shikimori?.id) === mal);
    if (hit) {
      await keep(env, ctx, idKey, { fetchedAt: Date.now(), hit });
      return fromAniLibria(hit);
    }
  }
  // Without a title to search there is nothing to remember; a network failure is not a miss.
  if (!failed && queries.some((q) => (q || "").trim().length >= 2)) {
    await keep(env, ctx, idKey, { fetchedAt: Date.now(), hit: null });
  }
  return null;
}

export function fromAniLibria(row) {
  if (!row || !Number.isInteger(Number(row.id)) || !row.alias) return null;
  const pair = (side) => side && positive(side.rating)
    ? { score: positive(side.rating), votes: positive(side.votes) }
    : null;
  const shiki = row.shikimori?.id ? {
    id: Number(row.shikimori.id),
    url: row.shikimori.url || `https://shikimori.io/animes/${row.shikimori.id}`,
    ...(pair(row.shikimori) || { score: null, votes: null }),
  } : null;
  return {
    release: {
      id: Number(row.id),
      alias: row.alias,
      url: `${ANILIBRIA_WEB}/anime/releases/release/${row.alias}`,
      name: row.name?.main || null,
      year: positive(row.year),
      score: positive(row.rating?.average),
      votes: positive(row.rating?.votes),
      episodes: positive(row.episodes_total),
      ongoing: Boolean(row.is_ongoing),
      geo_blocked: Boolean(row.is_blocked_by_geo),
    },
    shikimori: shiki,
    mal: pair(row.mal),
  };
}

async function aniListSearch(query) {
  const response = await fetch(ANILIST, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json", "User-Agent": USER_AGENT },
    body: JSON.stringify({
      query: `query($q:String){Page(perPage:10){media(search:$q,type:ANIME){idMal seasonYear startDate{year} title{romaji english native} synonyms}}}`,
      variables: { q: query.slice(0, 80) },
    }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  const body = await response.json();
  return (body?.data?.Page?.media || []).map((m) => ({
    mal: m.idMal,
    year: m.seasonYear || m.startDate?.year || null,
    titles: [m.title?.romaji, m.title?.english, m.title?.native, ...(m.synonyms || [])],
  }));
}

async function shikimoriSearch(query) {
  const rows = await getJSON(`${SHIKIMORI}/animes?limit=10&search=${encodeURIComponent(query.slice(0, 80))}`);
  return (rows || []).map((a) => ({
    mal: a.id,
    year: a.aired_on ? Number(String(a.aired_on).slice(0, 4)) : null,
    titles: [a.name, a.russian],
  }));
}

/** The hit with the same year, then the exact title. Nothing that matches neither. */
export function pickAnime(rows, { title, year }) {
  const needle = normalize(title);
  let best = null;
  for (const row of rows) {
    if (!row.mal) continue;
    const names = row.titles.filter(Boolean).map(normalize);
    let score = 0;
    if (year && row.year === year) score += 100;
    if (names.includes(needle)) score += 50;
    else if (names.some((n) => n && (n.includes(needle) || needle.includes(n)))) score += 10;
    // A same-year hit must still share some of the title; an exact title alone is enough.
    if (score < 50 || score === 100) continue;
    if (!best || score > best.score) best = { score, mal: row.mal };
  }
  return best?.mal || null;
}

function normalize(raw) {
  return String(raw || "").normalize("NFKD").replace(/[̀-ͯ]/g, "")
    .toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();
}

// MARK: - Plumbing

async function getJSON(url, headers = {}) {
  const response = await fetch(url, {
    headers: { Accept: "application/json", "User-Agent": USER_AGENT, ...headers },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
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
