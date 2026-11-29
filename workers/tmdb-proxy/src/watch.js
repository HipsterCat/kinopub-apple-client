/**
 * GET /v1/watch?tmdb=movie/278&imdb=tt0111161&title=…&year=1994[&kp=326][&country=AE|ALL][&near=AE][&fresh=1]
 *
 * Where a title streams, rents and sells, by country (Sasha, 2026-11-29: «Где смотреть»).
 *
 *   TMDB  `/3/{movie|tv}/{id}/watch/providers`: every country in one call (JustWatch's data),
 *         providers with TMDB logos, no deep links. 1 day.
 *   JustWatch GraphQL (keyless, unofficial: apis.justwatch.com/graphql): the same providers
 *         (`packageId` = TMDB `provider_id`) with prices and links to the title on the
 *         service, web and tvOS. The node is found by title and matched on the IMDb / TMDB
 *         id (30 days); offers per country (1 day). Asked for the chosen country, or for
 *         ALL for `near` plus US, GB, DE.
 *   poiskkino (Russia): Okko, Иви, Кинопоиск HD… when JustWatch has nothing there (it left
 *         Russia). Through /v1/poiskkino, kept 7 days there.
 *
 * `country=ALL` lists each service once with the countries it has the title in (a VPN
 * reaches any of them). Answer: `{ country, offers: [{ provider: {id, name, logo}, kinds,
 * countries, price, url, tvos }], sources }`, best first: subscription, free, ads, rent, buy.
 */
import { handlePoiskkino } from "./poiskkino.js";

const JW = "https://apis.justwatch.com/graphql";
const JW_IMAGES = "https://images.justwatch.com";
const TMDB_LOGO = "https://image.tmdb.org/t/p/w154";
const TTL = 60 * 60 * 24;
const NODE_TTL = 60 * 60 * 24 * 30;
const TIMEOUT_MS = 8000;
const ALL_COUNTRIES = ["US", "GB", "DE"];
const KIND_ORDER = ["flatrate", "free", "ads", "rent", "buy"];
const HINT = "/v1/watch?tmdb=movie/278&imdb=tt…&title=…&year=…&country=AE|ALL";

const JW_SEARCH = `query S($country: Country!, $language: Language!, $first: Int!, $filter: TitleFilter) { popularTitles(country: $country, first: $first, filter: $filter) { edges { node { id objectType content(country: $country, language: $language) { title originalReleaseYear externalIds { imdbId tmdbId } } } } } }`;
const JW_OFFERS = `query O($id: ID!, $country: Country!, $language: Language!) { node(id: $id) { id ... on MovieOrShow { offers(country: $country, platform: WEB) { monetizationType presentationType standardWebURL tvosDeeplink: deeplinkURL(platform: TVOS) retailPrice(language: $language) retailPriceValue package { packageId clearName icon(profile: S100, format: PNG) } } } } }`;

export async function handleWatch(url, env, ctx) {
  const params = url.searchParams;
  const tmdb = /^(movie|tv)\/\d+$/.test(params.get("tmdb") || "") ? params.get("tmdb") : null;
  const imdb = /^tt\d{5,10}$/.test(params.get("imdb") || "") ? params.get("imdb") : null;
  if (!tmdb && !imdb) return json({ error: "bad_request", hint: HINT }, 400);
  const raw = (params.get("country") || "ALL").toUpperCase();
  const country = /^[A-Z]{2}$/.test(raw) ? raw : "ALL";
  const near = /^[A-Z]{2}$/.test((params.get("near") || "").toUpperCase()) ? params.get("near").toUpperCase() : null;
  const title = (params.get("title") || "").trim().slice(0, 120);
  const year = Number(params.get("year")) || null;
  const kp = /^\d{1,9}$/.test(params.get("kp") || "") ? params.get("kp") : null;
  const fresh = params.get("fresh") === "1";
  const store = { env, ctx, fresh };

  const sources = [];
  const regions = tmdb ? await cached(store, `watch:tmdb:${tmdb}`, TTL, () => tmdbProviders(env, tmdb)) : null;
  if (regions) sources.push("tmdb");

  const wanted = country === "ALL"
    ? [...new Set([near, ...ALL_COUNTRIES].filter(Boolean))].filter((c) => !regions || regions[c])
    : [country];
  let jw = {};
  const node = (title && wanted.length)
    ? await cached(store, `watch:jw:node:${imdb || tmdb}`, NODE_TTL, () => justWatchNode({ title, year, imdb, tmdb }))
    : null;
  if (node?.id) {
    const lists = await Promise.all(wanted.map((c) =>
      cached(store, `watch:jw:${node.id}:${c}`, TTL, () => justWatchOffers(node.id, c)).then((offers) => [c, offers])));
    jw = Object.fromEntries(lists.filter(([, offers]) => offers));
    if (Object.keys(jw).length) sources.push("justwatch");
  }

  let poiskkino = null;
  if (kp && (country === "RU" || country === "ALL")) {
    try {
      const response = await handlePoiskkino(new URL(`https://w/v1/poiskkino/${kp}`), env, ctx);
      if (response.ok) poiskkino = (await response.json()).watch || null;
      if (poiskkino?.length) sources.push("poiskkino");
    } catch {
      // Russia's list is a bonus; nothing to add.
    }
  }

  const offers = mergeOffers({ country, regions, jw, poiskkino, near });
  return json({ country, offers, sources }, 200);
}

// MARK: - Merge

/** Exported for tests. */
export function mergeOffers({ country, regions, jw, poiskkino, near }) {
  const byProvider = new Map();
  const entry = (id, name, logo) => {
    const key = String(id);
    if (!byProvider.has(key)) {
      byProvider.set(key, { provider: { id: key, name, logo }, kinds: new Set(), countries: new Set(),
                            price: null, url: null, tvos: null, rank: 999, linkCountry: null });
    }
    const item = byProvider.get(key);
    if (!item.provider.logo && logo) item.provider.logo = logo;
    return item;
  };
  const countries = country === "ALL" ? Object.keys(regions || {}) : [country];
  for (const code of countries) {
    const region = regions?.[code];
    if (!region) continue;
    for (const kind of KIND_ORDER) {
      for (const p of region[kind] || []) {
        const item = entry(p.provider_id, p.provider_name, p.logo_path ? `${TMDB_LOGO}${p.logo_path}` : null);
        item.kinds.add(kind);
        item.countries.add(code);
        item.rank = Math.min(item.rank, p.display_priority ?? 999);
      }
    }
  }
  // JustWatch: links and prices, from the chosen country first (then `near`, US, GB, DE).
  const order = [country, near, ...ALL_COUNTRIES].filter((c, i, all) => c && c !== "ALL" && all.indexOf(c) === i);
  for (const code of [...order, ...Object.keys(jw || {}).filter((c) => !order.includes(c))]) {
    for (const offer of jw?.[code] || []) {
      const kind = jwKind(offer.monetizationType);
      if (!kind || !offer.package) continue;
      const item = entry(offer.package.packageId, offer.package.clearName,
                         offer.package.icon ? `${JW_IMAGES}${offer.package.icon}` : null);
      item.kinds.add(kind);
      item.countries.add(code);
      if (!item.linkCountry || item.linkCountry === code) {
        item.linkCountry = code;
        item.url = item.url || offer.standardWebURL || null;
        item.tvos = item.tvos || offer.tvosDeeplink || null;
        // The lowest price this service asks there, as JustWatch writes it.
        if (offer.retailPrice && (item.priceValue == null || offer.retailPriceValue < item.priceValue)) {
          item.price = offer.retailPrice;
          item.priceValue = offer.retailPriceValue;
        }
      }
    }
  }
  for (const w of poiskkino || []) {
    const item = entry(`kp:${w.name}`, w.name, w.logo || null);
    item.kinds.add("flatrate");
    item.countries.add("RU");
    item.url = item.url || w.url;
  }
  return [...byProvider.values()]
    .filter((item) => item.kinds.size)
    .map((item) => ({
      provider: item.provider,
      kinds: KIND_ORDER.filter((kind) => item.kinds.has(kind)),
      countries: [...item.countries].sort(),
      price: item.price,
      url: item.url,
      tvos: item.tvos,
      rank: item.rank,
    }))
    .sort((a, b) => KIND_ORDER.indexOf(a.kinds[0]) - KIND_ORDER.indexOf(b.kinds[0])
      || b.countries.length - a.countries.length || a.rank - b.rank)
    .map(({ rank, ...rest }) => rest);
}

function jwKind(type) {
  switch (type) {
    case "FLATRATE": case "FLATRATE_AND_BUY": return "flatrate";
    case "FREE": return "free";
    case "ADS": return "ads";
    case "RENT": return "rent";
    case "BUY": return "buy";
    default: return null;
  }
}

// MARK: - Sources

async function tmdbProviders(env, tmdb) {
  if (!env.TMDB_READ_TOKEN) return null;
  const response = await fetch(`https://api.themoviedb.org/3/${tmdb}/watch/providers`, {
    headers: { Accept: "application/json", Authorization: `Bearer ${env.TMDB_READ_TOKEN}` },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`TMDB ${response.status}`);
  return (await response.json())?.results || {};
}

/** The JustWatch node whose IMDb or TMDB id is ours; `{ id: null }` when none matches. */
export async function justWatchNode({ title, year, imdb, tmdb }) {
  const body = await jwQuery(JW_SEARCH, { country: "US", language: "en", first: 8, filter: { searchQuery: title } });
  const tmdbId = tmdb ? tmdb.split("/")[1] : null;
  const wantedType = tmdb ? (tmdb.startsWith("tv/") ? "SHOW" : "MOVIE") : null;
  for (const edge of body?.data?.popularTitles?.edges || []) {
    const node = edge?.node;
    const ids = node?.content?.externalIds || {};
    if (wantedType && node?.objectType !== wantedType) continue;
    if ((imdb && ids.imdbId === imdb) || (tmdbId && String(ids.tmdbId) === tmdbId)) {
      return { id: node.id, year: node.content?.originalReleaseYear ?? year };
    }
  }
  return { id: null };
}

async function justWatchOffers(id, country) {
  const body = await jwQuery(JW_OFFERS, { id, country, language: country === "RU" ? "ru" : "en" });
  return body?.data?.node?.offers || [];
}

async function jwQuery(query, variables) {
  const response = await fetch(JW, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json", "User-Agent": "Mozilla/5.0" },
    body: JSON.stringify({ query, variables }),
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`JustWatch ${response.status}`);
  return response.json();
}

// MARK: - Plumbing

/** KV-cached value; a failing source answers null and keeps the last copy. */
async function cached({ env, ctx, fresh }, key, ttl, load) {
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  if (!fresh && stored && Date.now() - stored.fetchedAt < ttl * 1000) return stored.value;
  try {
    const value = await load();
    const write = env.DOCUMENTS.put(key, JSON.stringify({ fetchedAt: Date.now(), value }));
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
    return value;
  } catch {
    return stored?.value ?? null;
  }
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
  });
}
