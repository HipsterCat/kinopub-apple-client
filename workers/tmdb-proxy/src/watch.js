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
 *   poiskkino (Russia): START, Wink, Иви, Okko… (Kinopoisk's own list). Through
 *         /v1/poiskkino, kept 7 days there. A service JustWatch already lists is merged by name.
 *   Our own catalog (D1 c2_card, by `kinopub` / `kp` / `imdb`): the Кинопоиск HD film id and
 *         the TVOE id (Sasha, 2026-11-29: «у нас и самих есть где смотреть»). TVOE's page
 *         needs its slug: c2_card.tvoe_alias (from api.tvoe.live/movies).
 *   SakhTV (sakh.tv, subscription): its page by kp / imdb from D1 sakhtv_title (src/sakhtv.js).
 *   AniLibria (free Russian dub of anime): the release /v1/ratings/anime matched by MAL id
 *         (KV ids:anilibria:{mal}), the MAL id from our title's keys (title_key).
 *
 * GET /v1/watch/providers?country=RU|ALL: the services a viewer can tick in Settings (TMDB's
 * list for the country, 7 days, plus Russia's own: START, Wink, Иви, TVOE…). Ids are the ones
 * /v1/watch answers with, so a Russian service has one id on every title.
 *
 * `country=ALL` lists each service once with the countries it has the title in (a VPN
 * reaches any of them). Answer: `{ country, offers: [{ provider: {id, name, logo}, kinds,
 * countries, price, url, tvos }], sources }`, best first: subscription, free, ads, rent, buy.
 */
import { ownLogo } from "./watchlogos.js";
import { handlePoiskkino } from "./poiskkino.js";
import { sakhtvOffer, sakhtvPage } from "./sakhtv.js";
import { linkTitles, manualKeysOfKinopub } from "./titles.js";

const JW = "https://apis.justwatch.com/graphql";
const JW_IMAGES = "https://images.justwatch.com";
const TMDB_LOGO = "https://image.tmdb.org/t/p/w154";
const TTL = 60 * 60 * 24;
const NODE_TTL = 60 * 60 * 24 * 30;
const TIMEOUT_MS = 8000;
const ALL_COUNTRIES = ["RU", "US", "GB", "DE"];
// Discs and books JustWatch lists as "buy": not a way to watch tonight.
const PHYSICAL = /dvd|blu-?ray|barnes|thalia|b(ue|ü)cher|\bjpc\b|hugendubel/i;
const KINOPOISK_HD = "117"; // TMDB / JustWatch provider id of Kinopoisk HD.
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
  // The title in Russian (kino.pub's own name), for Russia's catalogues that know no ids.
  const ru = (params.get("ru") || "").trim().slice(0, 120);
  const year = Number(params.get("year")) || null;
  const kp = /^\d{1,9}$/.test(params.get("kp") || "") ? params.get("kp") : null;
  const kinopub = /^\d{1,9}$/.test(params.get("kinopub") || "") ? params.get("kinopub") : null;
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

  let own = [];
  if (country === "RU" || country === "ALL") {
    own = await ownOffers(env, { kinopub, kp, imdb, titles: [title, ru], year,
                                 series: tmdb ? tmdb.startsWith("tv/") : null }).catch(() => []);
    if (own.length) sources.push("catalog");
  }

  const catalog = (poiskkino?.length || own.length)
    ? await providerCatalog(store, "RU").catch(() => null) : null;
  const offers = mergeOffers({ country, regions, jw, poiskkino, own, near, catalog });
  for (const o of offers) o.provider.logo = withOwnLogo(o.provider, url.origin);
  return json({ country, offers, sources }, 200);
}

// MARK: - Merge

/** Exported for tests. */
export function mergeOffers({ country, regions, jw, poiskkino, own, near, catalog }) {
  const byProvider = new Map();
  const entry = (id, rawName, logo) => {
    const key = String(id);
    const name = OWN_NAMES[key] || rawName;
    if (PHYSICAL.test(name || "")) return null;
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
        if (!item) continue;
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
      if (!item) continue;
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
  // Russia's lists name services in their own way ("PREMIER", "Kinopoisk HD", "Иви"):
  // one that JustWatch / TMDB already has joins it, keeping JustWatch's cleaner link.
  const byName = new Map([...byProvider.values()].map((item) => [serviceKey(item.provider.name), item]));
  const russian = (id, name, logo, kind, url, preferUrl) => {
    const known = (id && byProvider.get(String(id))) || byName.get(serviceKey(name));
    // Not on this title in TMDB's list, but a service TMDB knows: its id and logo, so the
    // viewer's ticks in Settings hold on every title.
    const listed = known ? null : (catalog || []).find((p) => serviceKey(p.name) === serviceKey(name));
    const item = known || entry(id || listed?.id || `kp:${name}`, listed?.name || name, listed?.logo || logo);
    if (!item) return;
    if (!known) byName.set(serviceKey(name), item);
    if (!item.provider.logo && logo) item.provider.logo = logo;
    item.kinds.add(kind);
    item.countries.add("RU");
    if (url && (preferUrl || !item.url || item.linkCountry !== "RU")) {
      item.url = url;
      item.linkCountry = "RU";
    }
  };
  for (const w of own || []) russian(w.id, w.name, w.logo || null, w.kind || "flatrate", w.url, true);
  for (const w of poiskkino || []) russian(null, w.name, w.logo || null, "flatrate", w.url, false);
  const nearFirst = country === "ALL" && near;
  return withoutMoreTv([...byProvider.values()], (item) => item.provider)
    .filter((item) => item.kinds.size)
    .map((item) => ({
      provider: item.provider,
      kinds: KIND_ORDER.filter((kind) => item.kinds.has(kind)),
      countries: [...item.countries].sort(),
      // A price only where it is the way in: Okko's subscription beside a 1 ₽ rental is free.
      price: ["flatrate", "free", "ads"].some((kind) => item.kinds.has(kind)) ? null : item.price,
      near: nearFirst ? item.countries.has(near) : false,
      url: item.url,
      tvos: item.tvos,
      rank: item.rank,
    }))
    .sort((a, b) => KIND_ORDER.indexOf(a.kinds[0]) - KIND_ORDER.indexOf(b.kinds[0])
      || Number(b.near) - Number(a.near)
      || b.countries.length - a.countries.length || a.rank - b.rank)
    .map(({ rank, near: _near, ...rest }) => rest);
}

// More TV is Wink now (Sasha, 2026-11-29).
const ALIASES = { "moretv": "wink", "амедиатека": "amediateka", "amediatekaru": "amediateka",
                  "vkвидео": "vkvideo", "vkvideoru": "vkvideo", "вквидео": "vkvideo", "рутуб": "rutube",
                  "смотрим": "smotrim", "smotrimru": "smotrim", "зона": "zona", "сахтв": "sakhtv",
                  "анилибрия": "anilibria", "aniliberty": "anilibria", "иви": "ivi", "iviru": "ivi", "кинопоиск": "kinopoisk", "кинопоискhd": "kinopoisk", "kinopoiskhd": "kinopoisk",
                  "окко": "okko", "старт": "start", "премьер": "premier", "винк": "wink", "кион": "kion", "твое": "tvoe" };
/**
 * More TV became Wink (Sasha, 2026-11-29): where Wink is already listed More TV is dropped,
 * otherwise it is listed as Wink. `provider` reads an item's provider. Exported for tests.
 */
export function withoutMoreTv(items, provider = (item) => item) {
  const isMore = (item) => /^more\s*\.?\s*tv$/i.test(String(provider(item).name || "").trim());
  const hasWink = items.some((item) => !isMore(item) && serviceKey(provider(item).name) === "wink");
  return items.flatMap((item) => {
    if (!isMore(item)) return [item];
    if (hasWink) return [];
    provider(item).name = "Wink";
    return [item];
  });
}

/** "PREMIER", "Premier" → "premier"; "Kinopoisk HD", "Кинопоиск" → "kinopoisk". Exported for tests. */
export function serviceKey(name) {
  const key = String(name || "").toLowerCase().replace(/ё/g, "е").replace(/[^a-zа-я0-9+]/g, "");
  return ALIASES[key] || key;
}

// Russia's services, in the order a Russian viewer looks for them; ids as /v1/watch makes them.
// Logos are the ones Kinopoisk itself shows (poiskkino `watchability`), for those TMDB lacks.
const YA = "https://avatars.mds.yandex.net/get-ott";
const ANILIBRIA_LOGO = "https://anilibria.top/static/pwa-512x512.png";
const RUSSIAN = [
  { id: KINOPOISK_HD, name: "Кинопоиск" },
  { name: "Okko", logo: `${YA}/1531675/2a0000019a114417ae7542d841d9a7f2d8c4/orig` },
  { name: "Иви", logo: `${YA}/13051577/2a0000019a11424a34e2675121f09c5eb67e/orig` },
  { name: "Wink", logo: `${YA}/12808873/2a0000019a11483419003432be1a853544cb/orig` },
  { name: "START", logo: `${YA}/200035/8470c7cf-55e7-4054-9b22-c37b9bd1d026/orig` },
  { name: "PREMIER", logo: `${YA}/1648503/2a0000019a1146e27e6ff69c217b579a6350/orig` },
  { name: "KION" },
  { id: "tvoe", name: "TVOE" },
  { id: "anilibria", name: "AniLibria", logo: ANILIBRIA_LOGO },
  { id: "sakhtv", name: "SakhTV" },
  // Search buttons the app adds itself (Sasha, 2026-11-29); listed so they can be unticked.
  { id: "rutube", name: "Rutube" },
  { id: "vkvideo", name: "VK Видео" },
];
// The name a Russian viewer knows the service by.
const OWN_NAMES = { [KINOPOISK_HD]: "Кинопоиск" };

export async function handleWatchProviders(url, env, ctx) {
  const raw = (url.searchParams.get("country") || "RU").toUpperCase();
  const country = /^[A-Z]{2}$/.test(raw) ? raw : "ALL";
  const near = /^[A-Z]{2}$/.test((url.searchParams.get("near") || "").toUpperCase())
    ? url.searchParams.get("near").toUpperCase() : null;
  const store = { env, ctx, fresh: url.searchParams.get("fresh") === "1" };
  const codes = country === "ALL" ? [...new Set([near, ...ALL_COUNTRIES].filter(Boolean))] : [country];
  const lists = await Promise.all(codes.map((code) => providerCatalog(store, code).catch(() => null)));
  const providers = providerList(lists, country === "ALL" || country === "RU")
    .map((p) => ({ ...p, logo: withOwnLogo(p, url.origin) }));
  return json({ country, providers }, 200);
}

/** The worker's own logo where it has one (Wink), else the service's known logo. */
export function withOwnLogo(provider, origin) {
  return ownLogo(serviceKey(provider.name), origin) || provider.logo || null;
}

/** Lists in their countries' order, each service once at its best place; Russia's added. Exported for tests. */
export function providerList(lists, russian) {
  const seen = new Map();
  for (const list of lists) {
    for (const p of list || []) {
      const prev = seen.get(p.id);
      if (!prev || p.rank < prev.rank) seen.set(p.id, p);
    }
  }
  let out = [...seen.values()].sort((a, b) => a.rank - b.rank);
  if (russian) {
    // Russia's own first, in RUSSIAN's order, then everything else as TMDB orders it.
    const first = RUSSIAN.map((extra) => {
      const known = out.find((p) => p.id === extra.id || p.name === extra.name)
        || out.find((p) => serviceKey(p.name) === serviceKey(extra.name));
      return known ? { ...known, logo: known.logo || extra.logo || null }
        : { id: extra.id || `kp:${extra.name}`, name: extra.name, logo: extra.logo || null };
    });
    const taken = new Set(first.map((p) => p.id));
    out = [...first, ...out.filter((p) => !taken.has(p.id))];
  }
  return withoutMoreTv(out).map(({ rank, ...rest }) => ({ ...rest, name: OWN_NAMES[rest.id] || rest.name }));
}

/** TMDB's services for one country, films and series together, by its display order. */
function providerCatalog(store, country) {
  return cached(store, `watch:providers:${country}`, TTL * 7, async () => {
    const env = store.env;
    if (!env.TMDB_READ_TOKEN) throw new Error("no TMDB token");
    const lists = await Promise.all(["movie", "tv"].map(async (kind) => {
      const response = await fetch(`https://api.themoviedb.org/3/watch/providers/${kind}?watch_region=${country}`, {
        headers: { Accept: "application/json", Authorization: `Bearer ${env.TMDB_READ_TOKEN}` },
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
      if (!response.ok) throw new Error(`TMDB ${response.status}`);
      return (await response.json())?.results || [];
    }));
    const byId = new Map();
    for (const p of lists.flat()) {
      if (PHYSICAL.test(p.provider_name || "")) continue;
      const id = String(p.provider_id);
      const rank = p.display_priorities?.[country] ?? p.display_priority ?? 999;
      if (!byId.has(id) || rank < byId.get(id).rank) {
        byId.set(id, { id, name: p.provider_name, logo: p.logo_path ? `${TMDB_LOGO}${p.logo_path}` : null, rank });
      }
    }
    return [...byId.values()].sort((a, b) => a.rank - b.rank);
  });
}

/** Кинопоиск HD and TVOE from our own catalog. */
async function ownOffers(env, { kinopub, kp, imdb, titles = [], year = null, series = null }) {
  const db = env.CATALOG;
  if (!db || !(kinopub || kp || imdb || titles.some(Boolean))) return [];
  const where = [["kinopub_id", kinopub], ["kinopoisk_id", kp], ["imdb_id", imdb]].filter(([, v]) => v);
  const match = where.map(([c]) => `${c} = ?`).join(" OR ");
  const values = where.map(([, v]) => v);
  // tvoe_alias is TVOE's page slug (api.tvoe.live/movies: _id → alias); pages exist only by
  // slug, never by id. Before the column is there, the same row without it. No ids: no card.
  const row = !where.length ? null : await db.prepare(`SELECT kinopoisk_hd_id, tvoe_alias, kinopoisk_id, imdb_id FROM c2_card WHERE ${match} LIMIT 1`)
    .bind(...values).first()
    .catch(() => db.prepare(`SELECT kinopoisk_hd_id FROM c2_card WHERE ${match} LIMIT 1`).bind(...values).first());
  const offers = [];
  const libria = await aniLibriaOffer(env, kinopub).catch(() => null);
  if (libria) offers.push(libria);
  // Pages set by hand in Title IDs (title_key, method manual) win over the matches below.
  const manual = kinopub ? await manualKeysOfKinopub(db, kinopub) : {};
  // SakhTV by kp / imdb, the card's ids when the app sent only the kino.pub one. A match is
  // kept as the title's `sakhtv` key (show/{slug} · movie/{slug}), so Title IDs shows it.
  let sakhtv = sakhtvPage(manual.sakhtv);
  if (!sakhtv) {
    sakhtv = await sakhtvOffer(db, { kp: kp || row?.kinopoisk_id, imdb: imdb || row?.imdb_id });
    if (sakhtv && kinopub) {
      await linkTitles(db, [{ kind: null, keys: [
        { source: "kinopub", value: String(kinopub), method: "kinopub" },
        { source: "sakhtv", value: sakhtv.key, method: kp ? "kp" : "imdb" },
      ] }]).catch(() => null);
    }
  }
  if (sakhtv) {
    const { key: _key, ...offer } = sakhtv;
    offers.push(offer);
  }
  const hd = manual.kinopoisk_hd || row?.kinopoisk_hd_id;
  if (/^[0-9a-z]{6,40}$/i.test(hd || "")) {
    offers.push({ id: KINOPOISK_HD, name: "Кинопоиск", kind: "flatrate", url: `https://hd.kinopoisk.ru/film/${hd}` });
  }
  // TVOE pages exist only by slug: a manual `tvoe_alias` key, else the card's, else its own
  // catalogue by name and year (a title newer than our cards, «Фонари» 2026: no tvoe_id there).
  const alias = manual.tvoe_alias || row?.tvoe_alias
    || await tvoeAliasByTitle(db, { titles, year, series }).catch(() => null);
  if (/^[0-9a-z][0-9a-z._-]{0,120}$/i.test(alias || "")) {
    offers.push({ id: "tvoe", name: "TVOE", kind: "free", url: `https://tvoe.live/p/${alias}` });
  }
  return offers;
}

/** Exported for tests. Lower case, «ё» as «е», letters and digits only: «Фонари» = «фонари». */
export function titleKey(text) {
  return String(text || "").toLowerCase().replace(/ё/g, "е").replace(/[^\p{L}\p{N}]+/gu, "");
}

/**
 * TVOE's page for a title its catalogue (tvoe_title, src/tvoecatalog.js) has under the same
 * original or Russian name, released the same year or a year either side. TVOE has no outside
 * ids, so a name alone never decides: the year must be known, and of several matches the one
 * of the right kind (film / series), then of the very year, wins; still several, none. Exported for tests.
 */
export async function tvoeAliasByTitle(db, { titles, year, series }) {
  const keys = new Set(titles.map(titleKey).filter((k) => k.length >= 2));
  if (!db || !keys.size || !(year > 1900)) return null;
  const { results } = await db.prepare(
    "SELECT alias, category, name, orig_name, year FROM tvoe_title WHERE year BETWEEN ? AND ?")
    .bind(year - 1, year + 1).all();
  let hits = (results || []).filter((r) => keys.has(titleKey(r.orig_name)) || keys.has(titleKey(r.name)));
  if (hits.length > 1 && series !== null) {
    const kind = hits.filter((r) => r.category === (series ? "serialy" : "filmy"));
    if (kind.length) hits = kind;
  }
  if (hits.length > 1) {
    const same = hits.filter((r) => r.year === year);
    if (same.length) hits = same;
  }
  if (hits.length === 1) return hits[0].alias;
  if (hits.length > 1) return null;
  return tvoeAliasBySlug(db, { titles, year });
}

const TRANSLIT = { а: "a", б: "b", в: "v", г: "g", д: "d", е: "e", ё: "e", ж: "zh", з: "z", и: "i", й: "y",
  к: "k", л: "l", м: "m", н: "n", о: "o", п: "p", р: "r", с: "s", т: "t", у: "u", ф: "f", х: "h", ц: "ts",
  ч: "ch", ш: "sh", щ: "sch", ъ: "", ы: "y", ь: "", э: "e", ю: "yu", я: "ya" };

/** TVOE's slug of a Russian name: «Фонари» → fonari, «Слово пацана» → slovo-patsana. Exported for tests. */
export function tvoeSlugOf(text) {
  return String(text || "").toLowerCase().split("").map((c) => TRANSLIT[c] ?? c).join("")
    .replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
}

/**
 * A title TVOE has not described yet (its row has no name or year: the cron fills a few a run)
 * is still in the sitemap by its slug, the Russian name in Latin letters. The slug alone, or
 * with the year, as TVOE tells same-named titles apart; a known year must agree.
 */
async function tvoeAliasBySlug(db, { titles, year }) {
  const bases = [...new Set(titles.filter((t) => /[а-яё]/i.test(t || "")).map(tvoeSlugOf).filter((s) => s.length >= 3))];
  if (!bases.length) return null;
  const wanted = bases.flatMap((b) => [b, `${b}-${year}`]);
  const marks = wanted.map(() => "?").join(", ");
  const { results } = await db.prepare(
    `SELECT s.alias AS alias, t.year AS year FROM tvoe_slug s LEFT JOIN tvoe_title t ON t.alias = s.alias
      WHERE s.alias IN (${marks}) AND (s.status IS NULL OR s.status = 200)
     UNION SELECT alias, year FROM tvoe_title WHERE alias IN (${marks})`)
    .bind(...wanted, ...wanted).all();
  const fits = (results || []).filter((r) => !r.year || Math.abs(r.year - year) <= 1);
  const dated = fits.find((r) => r.alias.endsWith(`-${year}`));
  if (dated) return dated.alias;
  const plain = [...new Set(fits.map((r) => r.alias))];
  return plain.length === 1 ? plain[0] : null;
}

/** The AniLibria release of our kino.pub title, when the anime route has matched one. */
async function aniLibriaOffer(env, kinopub) {
  if (!kinopub || !env.DOCUMENTS) return null;
  const mal = await env.CATALOG.prepare(
    `SELECT value FROM title_key WHERE source = 'mal'
       AND title_id = (SELECT title_id FROM title_key WHERE source = 'kinopub' AND value = ?) LIMIT 1`)
    .bind(String(kinopub)).first();
  if (!/^\d{1,7}$/.test(mal?.value || "")) return null;
  const known = await env.DOCUMENTS.get(`ids:anilibria:${mal.value}`, { type: "json" });
  const alias = known?.hit?.alias;
  if (!/^[0-9a-z][0-9a-z._-]{0,120}$/i.test(alias || "") || known.hit.is_blocked_by_copyrights) return null;
  return { id: "anilibria", name: "AniLibria", logo: ANILIBRIA_LOGO, kind: "free",
           url: `https://anilibria.top/anime/releases/release/${alias}` };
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
