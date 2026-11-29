/**
 * Characters of an animated title, each with its art and who voices it (Sasha, 2026-11-29:
 * «красиво у твдб есть чарактерс у мультиков (аниме) и их голоса снизу показывает кто
 * озвучивал … откуда можно взять для мультиков обычных?»). Provider sheet:
 * docs/providers/characters.md.
 *
 * GET /v1/characters?kinopub=&imdb=&tvdb=&mal=&series=1|0[&fresh=1]
 *
 *   mal   → MyAnimeList through Jikan (`/anime/{id}/characters`): character art, Main /
 *           Supporting, voice actors per language. Shikimori (`/animes/{id}/roles`) shares
 *           MAL's character and person ids and adds Russian names, but lists characters and
 *           seiyuu apart, so the pairing is MAL's and the Russian names are Shikimori's.
 *   tvdb  → TheTVDB v4 `/series/{id}/extended` or `/movies/{id}/extended` `characters`: a
 *           community-edited character list with its own art, each linked to a person. TVDB
 *           has no "voice" flag; on a cartoon the person on a character is its voice.
 *           A movie (and a series without a tvdb id) is found by IMDb id (`/search/remoteid`).
 *
 * Ids the app does not send are read from our title entity (`title_key`, by kino.pub id).
 *
 * Answer: `{ source: "mal"|"shikimori"|"tvdb"|null, characters: [{ name, name_ru?, image?, main,
 *   voices: [{ name, name_ru?, image?, lang?, mal?, tvdb? }] }] }`, kept in D1
 * (`character_cache`) for 14 days, a miss for 3.
 */
import { keysOfKinopub } from "./titles.js";
import { sourceKeys, tvdbToken } from "./sources.js";

const JIKAN = "https://api.jikan.moe/v4";
const SHIKIMORI = "https://shikimori.io";
const TVDB_API = "https://api4.thetvdb.com/v4";
const USER_AGENT = "Piratic/1.0 (+https://github.com/HipsterCat/kinopub-apple-client)";
const TIMEOUT_MS = 8000;
const JIKAN_TIMEOUT_MS = 3000;
const HIT_TTL = 14 * 86400 * 1000;
const MISS_TTL = 3 * 86400 * 1000;
const LIMIT = 40;
const HINT = "/v1/characters?kinopub=&imdb=tt…&tvdb=&mal=&series=1";
/** Jikan's language names → ISO 639-1; the app picks the first voice. */
const LANGUAGES = { Japanese: "ja", English: "en", Russian: "ru", Korean: "ko", Chinese: "zh",
  Mandarin: "zh", French: "fr", German: "de", Spanish: "es", Italian: "it", Portuguese: "pt" };

export const CHARACTER_SCHEMA = [
  `CREATE TABLE IF NOT EXISTS character_cache (
     key TEXT PRIMARY KEY,      -- mal:{id} | tvdb:series:{id} | tvdb:movie:{id} | imdb:{tt}:{s|m}
     source TEXT,               -- mal | tvdb | null on a miss
     body TEXT NOT NULL,        -- the answer, JSON
     fetched_at INTEGER NOT NULL
   )`,
];

let schemaReady = null;
async function ensureCharacterSchema(db) {
  if (!schemaReady) {
    schemaReady = db.batch(CHARACTER_SCHEMA.map((sql) => db.prepare(sql))).catch((error) => {
      schemaReady = null;
      throw error;
    });
  }
  return schemaReady;
}
/** Tests only. */
export function resetCharacterSchemaForTests() { schemaReady = null; }

const digits = (value) => (/^\d{1,9}$/.test(String(value ?? "").trim()) ? String(value).trim() : null);
const nonEmpty = (value) => (typeof value === "string" && value.trim() ? value.trim() : null);

export async function handleCharacters(url, env, ctx) {
  const params = url.searchParams;
  const kinopub = digits(params.get("kinopub"));
  let imdb = /^tt\d{5,10}$/.test(params.get("imdb") || "") ? params.get("imdb") : null;
  let tvdb = digits(params.get("tvdb"));
  let mal = digits(params.get("mal"));
  const series = params.get("series") === "1";
  if (kinopub && env.CATALOG && (!mal || !tvdb || !imdb)) {
    const keys = await keysOfKinopub(env.CATALOG, kinopub);
    mal ||= digits(keys.mal?.value);
    if (series) tvdb ||= digits(keys.tvdb?.value);
    imdb ||= /^tt\d{5,10}$/.test(keys.imdb?.value || "") ? keys.imdb.value : null;
  }
  if (!mal && !tvdb && !imdb) return json({ error: "bad_request", hint: HINT }, 400);
  const answer = await characters({ env, ctx, fresh: params.get("fresh") === "1" }, { mal, tvdb, imdb, series });
  return json(answer, 200);
}

/** MAL first (anime), else TVDB. Each lookup is cached on its own key. */
export async function characters(store, { mal, tvdb, imdb, series }) {
  if (mal) {
    const fromMAL = await cached(store, `mal:${mal}`, () => malCharacters(mal));
    if (fromMAL.characters.length) return fromMAL;
  }
  const key = tvdb ? `tvdb:series:${tvdb}` : (imdb ? `imdb:${imdb}:${series ? "s" : "m"}` : null);
  if (!key) return { source: null, characters: [] };
  return cached(store, key, () => tvdbCharacters(store.env, { tvdb, imdb, series }));
}

async function cached({ env, ctx, fresh }, key, load) {
  const db = env?.CATALOG;
  if (db) {
    try {
      await ensureCharacterSchema(db);
      if (!fresh) {
        const row = await db.prepare("SELECT source, body, fetched_at FROM character_cache WHERE key = ?").bind(key).first();
        const ttl = row?.source ? HIT_TTL : MISS_TTL;
        if (row && Date.now() - Number(row.fetched_at) < ttl) return JSON.parse(row.body);
      }
    } catch {
      // No cache is one more fetch.
    }
  }
  let value;
  try {
    value = await load();
  } catch {
    // A failed source is not remembered as a miss.
    return { source: null, characters: [] };
  }
  if (db) {
    const write = db.prepare(
      `INSERT INTO character_cache (key, source, body, fetched_at) VALUES (?, ?, ?, ?)
       ON CONFLICT(key) DO UPDATE SET source = excluded.source, body = excluded.body, fetched_at = excluded.fetched_at`,
    ).bind(key, value.source, JSON.stringify(value), Date.now()).run().catch(() => null);
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  }
  return value;
}

async function getJSON(url, headers = {}, timeout = TIMEOUT_MS) {
  const response = await fetch(url, {
    headers: { Accept: "application/json", "User-Agent": USER_AGENT, ...headers },
    signal: AbortSignal.timeout(timeout),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

// MARK: - MyAnimeList (Jikan) + Shikimori

async function malCharacters(mal) {
  const [jikan, roles] = await Promise.all([
    // Jikan often does not answer Cloudflare at all (2026-11-29): a short wait, then Shikimori.
    getJSON(`${JIKAN}/anime/${mal}/characters`, {}, JIKAN_TIMEOUT_MS).catch(() => null),
    getJSON(`${SHIKIMORI}/api/animes/${mal}/roles`).catch(() => null),
  ]);
  const fromMAL = fromJikan(jikan?.data, roles);
  if (fromMAL.characters.length) return fromMAL;
  // Jikan timed out or is down (2026-11-29: 8 s and nothing from the worker): Shikimori alone,
  // each character's seiyuu from its own page (`/api/characters/{id}` → `seyu`).
  if (!Array.isArray(roles)) {
    if (!jikan) throw new Error("jikan and shikimori failed");
    return fromMAL;
  }
  const picked = shikimoriCharacters(roles).slice(0, SHIKIMORI_DETAILS);
  const details = await Promise.all(picked.map((role) =>
    getJSON(`${SHIKIMORI}/api/characters/${role.character.id}`).catch(() => null)));
  return fromShikimori(roles, details);
}

/** Shikimori asks one page per character: the first this many, main ones first. */
const SHIKIMORI_DETAILS = 16;

function shikimoriCharacters(roles) {
  return roles.filter((role) => role?.character?.id && nonEmpty(role.character.name))
    .map((role, index) => ({ role, index }))
    .sort((a, b) => (Number(isMainRole(b.role)) - Number(isMainRole(a.role))) || (a.index - b.index))
    .map(({ role }) => role);
}

const isMainRole = (role) => (role?.roles || []).includes("Main");

/** Shikimori roles + character pages (`seyu`, same order as the roles picked) → the answer. */
export function fromShikimori(roles, details = []) {
  const list = shikimoriCharacters(Array.isArray(roles) ? roles : []).slice(0, LIMIT).map((role, index) => {
    const page = details[index];
    const voices = (Array.isArray(page?.seyu) ? page.seyu : [])
      .filter((person) => nonEmpty(person?.name))
      .map((person) => clean({
        name: nonEmpty(person.name),
        name_ru: nonEmpty(person.russian) || undefined,
        image: shikimoriImage(person.image),
        // `seyu` mixes every dub and names no language; its first is the original voice.
        mal: Number(person.id) || undefined,
      }));
    return clean({
      name: nonEmpty(role.character.name),
      name_ru: nonEmpty(role.character.russian) || undefined,
      image: shikimoriImage(role.character.image),
      main: isMainRole(role),
      mal: Number(role.character.id) || undefined,
      voices,
    });
  });
  return { source: list.length ? "shikimori" : null, characters: list };
}

/** Jikan's `data` and Shikimori's roles → the answer. Exported for tests. */
export function fromJikan(data, roles) {
  const russian = { character: new Map(), person: new Map() };
  for (const role of Array.isArray(roles) ? roles : []) {
    if (role?.character?.id && nonEmpty(role.character.russian)) {
      russian.character.set(Number(role.character.id), {
        name: nonEmpty(role.character.russian), image: shikimoriImage(role.character.image),
      });
    }
    if (role?.person?.id && nonEmpty(role.person.russian)) {
      russian.person.set(Number(role.person.id), nonEmpty(role.person.russian));
    }
  }
  const list = (Array.isArray(data) ? data : [])
    .filter((entry) => nonEmpty(entry?.character?.name))
    .map((entry, index) => ({ entry, index }))
    .sort((a, b) => (Number(b.entry.role === "Main") - Number(a.entry.role === "Main"))
      || ((b.entry.favorites || 0) - (a.entry.favorites || 0)) || (a.index - b.index))
    .slice(0, LIMIT)
    .map(({ entry }) => {
      const id = Number(entry.character.mal_id) || null;
      const ru = id ? russian.character.get(id) : null;
      const voices = (entry.voice_actors || [])
        .filter((voice) => nonEmpty(voice?.person?.name))
        .map((voice) => ({
          name: westernOrder(voice.person.name),
          name_ru: russian.person.get(Number(voice.person.mal_id)) || undefined,
          image: malImage(voice.person.images),
          lang: LANGUAGES[voice.language] || nonEmpty(voice.language)?.toLowerCase() || undefined,
          mal: Number(voice.person.mal_id) || undefined,
        }))
        .sort((a, b) => Number(b.lang === "ja") - Number(a.lang === "ja"));
      return clean({
        name: westernOrder(entry.character.name),
        name_ru: ru?.name,
        image: malImage(entry.character.images) || ru?.image,
        main: entry.role === "Main",
        mal: id || undefined,
        voices: voices.map(clean),
      });
    });
  return { source: list.length ? "mal" : null, characters: list };
}

/** MAL writes people "Family, Given"; the page reads "Given Family". */
export function westernOrder(name) {
  const parts = String(name).split(",").map((part) => part.trim()).filter(Boolean);
  return parts.length === 2 ? `${parts[1]} ${parts[0]}` : String(name).trim();
}

function malImage(images) {
  const url = images?.webp?.image_url || images?.jpg?.image_url;
  // MAL's grey "no picture" silhouette.
  return url && !/questionmark|apple-touch-icon/.test(url) ? url : undefined;
}

function shikimoriImage(image) {
  const path = image?.original || image?.preview;
  if (!path || /missing_/.test(path)) return undefined;
  return path.startsWith("http") ? path : `${SHIKIMORI}${path.split("?")[0]}`;
}

// MARK: - TheTVDB

async function tvdbCharacters(env, { tvdb, imdb, series }) {
  const keys = await sourceKeys(env);
  if (!keys.tvdb) throw new Error("no tvdb key");
  const token = await tvdbToken(env, keys.tvdb, fetch);
  if (!token) throw new Error("tvdb login failed");
  const get = async (path) => (await getJSON(`${TVDB_API}${path}`, { Authorization: `Bearer ${token}` }))?.data ?? null;
  let seriesId = series ? tvdb : null;
  let movieId = null;
  if (!seriesId && imdb) {
    const found = await get(`/search/remoteid/${encodeURIComponent(imdb)}`);
    for (const hit of Array.isArray(found) ? found : []) {
      if (series && hit?.series?.id) { seriesId = hit.series.id; break; }
      if (!series && hit?.movie?.id) { movieId = hit.movie.id; break; }
    }
  }
  if (!seriesId && !movieId) return { source: null, characters: [] };
  const data = await get(seriesId ? `/series/${seriesId}/extended` : `/movies/${movieId}/extended`);
  return fromTVDB(data?.characters);
}

/** TVDB `characters` → the answer: actors only (type 3), featured first, then TVDB's sort. */
export function fromTVDB(list) {
  const seen = new Set();
  const characters = (Array.isArray(list) ? list : [])
    .filter((item) => (item?.type === 3 || item?.peopleType === "Actor") && nonEmpty(item?.name))
    .map((item, index) => ({ item, index }))
    .sort((a, b) => (Number(Boolean(b.item.isFeatured)) - Number(Boolean(a.item.isFeatured)))
      || (sortValue(a.item.sort) - sortValue(b.item.sort)) || (a.index - b.index))
    .filter(({ item }) => {
      const key = `${nonEmpty(item.name).toLowerCase()}|${item.peopleId || ""}`;
      return seen.has(key) ? false : (seen.add(key), true);
    })
    .slice(0, LIMIT)
    .map(({ item }) => clean({
      name: nonEmpty(item.name),
      image: tvdbImage(item.image),
      main: Boolean(item.isFeatured),
      tvdb: Number(item.id) || undefined,
      voices: nonEmpty(item.personName)
        ? [clean({ name: nonEmpty(item.personName), image: tvdbImage(item.personImgURL), tvdb: Number(item.peopleId) || undefined })]
        : [],
    }));
  return { source: characters.length ? "tvdb" : null, characters };
}

const sortValue = (value) => (Number.isFinite(Number(value)) && Number(value) > 0 ? Number(value) : 1e9);

function tvdbImage(url) {
  const value = nonEmpty(url);
  if (!value) return undefined;
  return value.startsWith("http") ? value : `https://artworks.thetvdb.com${value.startsWith("/") ? "" : "/"}${value}`;
}

function clean(object) {
  return Object.fromEntries(Object.entries(object).filter(([, value]) => value !== undefined && value !== null));
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "public, max-age=3600" },
  });
}
