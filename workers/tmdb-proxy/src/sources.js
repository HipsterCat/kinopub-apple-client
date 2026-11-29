/**
 * Image sources beyond TMDB for the Change Images picker
 * (`POST /admin/kinopub/{id}/images?…&sources=1`).
 *
 *   tvoe, kinopoisk  Our own rows: D1 c2_image (offline card pipeline) and the KV
 *                    document's stored artwork. Kinopoisk's ru logos live here.
 *   upload, admin    Pictures an admin uploaded (`/img/upload/…`) or pinned by link.
 *   fanart           fanart.tv v3. Needs a personal API key.
 *   tvdb             TheTVDB v4. Needs a project API key.
 *   tvmaze           TVmaze's show images (poster, background, typography) in their
 *                    original_untouched files, by IMDb or TVDB id. Series only, no key.
 *   wikidata         The logo statement (P154) of the title's Wikidata item. No key.
 *   tpdb             ThePosterDB posters. No API and no key: the search page lists
 *                    title pages (/posters/{mediaId}), a title page names its TMDB id
 *                    (data-media-id) and its posters (data-poster-id), and
 *                    /api/assets/{posterId} is the original file (rate limit 30).
 *
 * Keys come from Worker secrets (FANART_API_KEY, TVDB_API_KEY) or, without them,
 * from what an admin saved with `POST /admin/keys` (KV `config:source-keys`).
 * ThePosterDB's Cloudflare refuses clients without a name, so every request names
 * this worker (the same fix as Silo's netguard, Silo-Server/silo-server#4451).
 *
 * Every file is `{ url, preview, lang, source, width, height, vote, votes }`,
 * `lang` an iso 639-1 code or null for no language. One slow source never holds
 * the others: each answers within SOURCE_TIMEOUT_MS or is reported as `failed`.
 */

export const SOURCE_KEYS_KEY = "config:source-keys";
const TVDB_TOKEN_KEY = "config:tvdb-token";
const SOURCE_TIMEOUT_MS = 8000;
const FANART_API = "https://webservice.fanart.tv/v3";
const TVDB_API = "https://api4.thetvdb.com/v4";
const WIKIDATA_ENTITY = "https://www.wikidata.org/wiki/Special:EntityData";
const COMMONS_FILE = "https://commons.wikimedia.org/wiki/Special:FilePath";
const TPDB = "https://theposterdb.com";
const TVMAZE_API = "https://api.tvmaze.com";
const MUSICBRAINZ = "https://musicbrainz.org/ws/2";
// A concert with no fanart.tv artist is asked again after a week, not on every open.
export const MUSIC_RECHECK_MS = 7 * 24 * 3600 * 1000;
// Title pages a TPDB lookup opens at most, to stay well inside its rate limit.
const TPDB_PAGES = 3;
// Wikimedia asks every client to name itself.
const USER_AGENT = "PiraticImageWorker/1.0 (+https://github.com/HipsterCat/kinopub-apple-client)";

/** Display order of the source chips after TMDB. */
export const SOURCE_ORDER = ["tmdb", "fanart", "tvdb", "tvmaze", "tpdb", "tvoe", "kinopoisk", "wikidata", "upload", "admin"];

export async function sourceKeys(env) {
  let saved = {};
  try {
    saved = (await env?.DOCUMENTS?.get(SOURCE_KEYS_KEY, { type: "json" })) || {};
  } catch {
    saved = {};
  }
  return {
    fanart: nonEmpty(env?.FANART_API_KEY) || nonEmpty(saved.fanart),
    tvdb: nonEmpty(env?.TVDB_API_KEY) || nonEmpty(saved.tvdb),
  };
}

/** `POST /admin/keys { fanart, tvdb }`: an empty string removes a saved key. */
export async function saveSourceKeys(env, body) {
  if (!env?.DOCUMENTS) return { error: "no KV" };
  const saved = (await env.DOCUMENTS.get(SOURCE_KEYS_KEY, { type: "json" })) || {};
  for (const name of ["fanart", "tvdb"]) {
    if (!(name in (body || {}))) continue;
    const value = nonEmpty(body[name]);
    if (value) saved[name] = value;
    else delete saved[name];
    if (name === "tvdb") await env.DOCUMENTS.delete?.(TVDB_TOKEN_KEY);
  }
  await env.DOCUMENTS.put(SOURCE_KEYS_KEY, JSON.stringify(saved));
  const keys = await sourceKeys(env);
  return { configured: Object.keys(keys).filter((name) => keys[name]) };
}

/**
 * Files of `kind` from every source but TMDB, and a status per source:
 * `{ files, sources: { fanart: { status: "ok" | "no_key" | "no_id" | "failed", count } } }`.
 */
export async function extraImageFiles(env, id, stored, kind, options = {}) {
  const fetchImpl = options.fetch || fetch;
  const keys = options.keys || await sourceKeys(env);
  const ids = stored?.ids || {};
  const tmdbRef = parseTmdb(ids.tmdb?.value);
  const isShow = stored?.kind === "show" || tmdbRef?.type === "tv";
  const context = {
    env, kind, keys, fetch: fetchImpl, isShow,
    tmdbId: tmdbRef?.id || null,
    imdb: idString(ids.imdb?.value),
    tvdb: idString(ids.tvdb?.value),
    wikidata: idString(ids.wikidata?.value),
    title: stored?.title?.original || stored?.title?.en || null,
    musicbrainz: idString(ids.musicbrainz?.value),
  };
  const jobs = {
    stored: () => storedFiles(env, id, stored, kind, fetchImpl),
    fanart: () => fanartFiles(context),
    tvdb: () => tvdbFiles(context),
    tvmaze: () => tvmazeFiles(context),
    wikidata: () => wikidataFiles(context),
    tpdb: () => tpdbFiles(context),
  };
  const names = Object.keys(jobs);
  const settled = await Promise.all(names.map((name) => withTimeout(jobs[name]())
    .catch((error) => ({ status: "failed", message: error?.message || String(error) }))));

  const sources = {};
  const files = [];
  const seen = new Set(options.exclude || []);
  names.forEach((name, index) => {
    const result = settled[index];
    for (const file of result.files || []) {
      const key = urlKey(file.url);
      if (seen.has(key)) continue;
      seen.add(key);
      files.push(file);
    }
    if (name !== "stored") sources[name] = { status: result.status || "ok" };
  });
  for (const file of files) {
    const slot = sources[file.source] || (sources[file.source] = { status: "ok" });
    slot.count = (slot.count || 0) + 1;
  }
  for (const slot of Object.values(sources)) slot.count = slot.count || 0;
  return { files, sources };
}

/** Same file whatever size token or extension TMDB's URL names. */
export function urlKey(url) {
  const raw = String(url || "");
  const tmdb = raw.match(/image\.tmdb\.org\/t\/p\/[^/]+\/([^/.?]+)/);
  if (tmdb) return `tmdb:${tmdb[1]}`;
  return raw;
}

// MARK: - Our own rows

const OWN_SOURCES = new Set(["tvoe", "kinopoisk", "upload", "admin", "wikidata", "fanart", "tvdb", "tpdb"]);

async function storedFiles(env, id, stored, kind, fetchImpl = fetch) {
  const files = [];
  const push = (asset, rowKind) => {
    if (!asset?.url) return;
    // The URL names the source best: a link pin is stored as "admin", and the card
    // pipeline writes its Kinopoisk / tvoe picks to c2_image as source "card".
    const source = inferOwnSource(asset.url) || asset.source;
    if (!OWN_SOURCES.has(source)) return;
    if (!sameKind(kind, rowKind, source, asset.lang)) return;
    files.push(file({
      url: asset.url, lang: asset.lang ?? null, source,
      width: asset.width, height: asset.height,
    }));
  };
  for (const upload of stored?.uploads || []) push({ ...upload, source: "upload" }, upload.kind);
  for (const rowKind of ["logo", "poster", "backdrop", "cover"]) {
    for (const asset of stored?.artwork?.[rowKind] || []) push(asset, rowKind);
  }
  if (env?.CATALOG) {
    try {
      const { results } = await env.CATALOG.prepare(
        `SELECT kind, lang, url, source, width, height FROM c2_image
          WHERE kinopub_id = ? AND person_id IS NULL AND season IS NULL AND episode IS NULL`,
      ).bind(Number(id)).all();
      for (const row of results || []) push(row, row.kind);
    } catch (error) {
      console.warn("c2_image sources", id, error?.message || error);
    }
  }
  // Our rows are old picks: a Kinopoisk poster can be its grey «no poster» GIF and a
  // tvoe file can be gone. A file that does not answer as a picture is not offered,
  // so the picker never starts on an empty tile (Sasha 2026-11-29, «Шаги»).
  const alive = await Promise.all(files.map((f) => f.source === "upload" ? true : loadsAsImage(f.url, fetchImpl)));
  return { files: files.filter((_, i) => alive[i]) };
}

/**
 * The picker's cover is a wide picture with lettering: Kinopoisk's "backdrop" rows are
 * its cover (text, Russian), and a backdrop with a language is a cover too.
 */
function sameKind(wanted, rowKind, source, lang) {
  if (wanted === rowKind) {
    if (wanted === "backdrop" && source === "kinopoisk") return false;
    return true;
  }
  if (wanted === "cover" && rowKind === "backdrop") return source === "kinopoisk" || lang != null;
  return false;
}

function inferOwnSource(url) {
  if (/\/img\/upload\//.test(url)) return "upload";
  if (/tvoe\.live/.test(url)) return "tvoe";
  if (/kinopoisk|yandex\.net/.test(url)) return "kinopoisk";
  if (/fanart\.tv/.test(url)) return "fanart";
  if (/thetvdb\.com/.test(url)) return "tvdb";
  if (/wikimedia\.org/.test(url)) return "wikidata";
  if (/theposterdb\.com/.test(url)) return "tpdb";
  return null;
}

// MARK: - fanart.tv

const FANART_FIELDS = {
  movie: {
    logo: ["hdmovielogo", "movielogo"],
    poster: ["movieposter"],
    backdrop: ["moviebackground"],
    cover: ["moviethumb"],
  },
  show: {
    logo: ["hdtvlogo", "clearlogo"],
    poster: ["tvposter"],
    backdrop: ["showbackground"],
    cover: ["tvthumb"],
  },
};

// fanart.tv sizes are fixed per type (their upload rules); the API sends none.
const FANART_SIZE = {
  hdmovielogo: [800, 310], movielogo: [400, 155], hdtvlogo: [800, 310], clearlogo: [400, 155],
  movieposter: [1000, 1426], tvposter: [1000, 1426],
  moviebackground: [1920, 1080], showbackground: [1920, 1080],
  moviethumb: [1000, 562], tvthumb: [500, 281],
};

async function fanartFiles({ keys, fetch: fetchImpl, isShow, tmdbId, imdb, tvdb, kind, musicbrainz }) {
  if (!keys.fanart) return { status: "no_key" };
  // A concert: the artist's logos and backgrounds (fanart.tv music, by MusicBrainz id).
  if (musicbrainz && !tmdbId && !imdb) {
    const music = await fanartMusic(keys.fanart, musicbrainz, fetchImpl);
    if (!music) return { status: "failed" };
    return { status: "ok", files: music[kind] || [] };
  }
  const path = isShow ? (tvdb && `tv/${tvdb}`) : ((tmdbId || imdb) && `movies/${tmdbId || imdb}`);
  if (!path) return { status: "no_id" };
  const response = await fetchImpl(`${FANART_API}/${path}?api_key=${encodeURIComponent(keys.fanart)}`, {
    headers: { Accept: "application/json" },
  });
  if (response.status === 404) return { status: "ok", files: [] };
  if (response.status === 401 || response.status === 403) return { status: "bad_key" };
  if (!response.ok) return { status: "failed" };
  const body = await response.json();
  const files = [];
  for (const field of FANART_FIELDS[isShow ? "show" : "movie"][kind] || []) {
    const [width, height] = FANART_SIZE[field] || [];
    for (const item of body?.[field] || []) {
      if (!item?.url) continue;
      const lang = fanartLang(item.lang);
      // Thumbs carry the title, backgrounds rarely do: a cover is a thumb with a language.
      if (kind === "cover" && lang == null) continue;
      files.push(file({
        url: item.url,
        preview: item.url.replace("assets.fanart.tv/fanart/", "assets.fanart.tv/preview/"),
        lang, source: "fanart", width, height,
        votes: Number(item.likes) || 0,
      }));
    }
  }
  return { status: "ok", files: sortByVotes(files) };
}

const FANART_MUSIC = {
  logo: [["hdmusiclogo", 800, 310], ["musiclogo", 400, 155]],
  backdrop: [["artistbackground", 1920, 1080]],
};

/** `{ logo: [...], backdrop: [...] }` for a MusicBrainz artist, or null when fanart.tv failed. */
export async function fanartMusic(apiKey, mbid, fetchImpl = fetch) {
  const response = await fetchImpl(`${FANART_API}/music/${encodeURIComponent(mbid)}?api_key=${encodeURIComponent(apiKey)}`, {
    headers: { Accept: "application/json" },
  });
  if (response.status === 404) return { logo: [], backdrop: [] };
  if (!response.ok) return null;
  const body = await response.json();
  const out = {};
  for (const [kind, fields] of Object.entries(FANART_MUSIC)) {
    out[kind] = [];
    for (const [field, width, height] of fields) {
      for (const item of body?.[field] || []) {
        if (!item?.url) continue;
        out[kind].push(file({
          url: item.url,
          preview: item.url.replace("assets.fanart.tv/fanart/", "assets.fanart.tv/preview/"),
          // A band's logo is its name: no language. Backgrounds are photos.
          lang: null, source: "fanart", width, height, votes: Number(item.likes) || 0,
        }));
      }
    }
    sortByVotes(out[kind]);
  }
  return out;
}

/**
 * The MusicBrainz artist named exactly `name` (case and accents aside), best score
 * first. MusicBrainz asks for a named client and one request a second.
 */
export async function musicBrainzArtist(name, fetchImpl = fetch) {
  const wanted = foldName(name);
  if (!wanted) return null;
  const query = encodeURIComponent(`artist:"${name.replace(/"/g, "")}"`);
  const response = await fetchImpl(`${MUSICBRAINZ}/artist/?query=${query}&fmt=json&limit=5`, {
    headers: { Accept: "application/json", "User-Agent": USER_AGENT },
    cf: { cacheTtl: 60 * 60 * 24 * 7, cacheEverything: true },
  });
  if (!response.ok) return null;
  const body = await response.json();
  for (const artist of body?.artists || []) {
    if ((artist.score ?? 0) < 90) continue;
    const names = [artist.name, artist["sort-name"], ...(artist.aliases || []).map((a) => a.name)];
    if (names.some((candidate) => foldName(candidate) === wanted)) return { id: artist.id, name: artist.name };
  }
  return null;
}

function foldName(raw) {
  return String(raw || "").normalize("NFKD").replace(/[\u0300-\u036f]/g, "")
    .toLowerCase().replace(/^the\s+/, "").replace(/[^\p{L}\p{N}]+/gu, "");
}

/**
 * Concert artwork by the artist's name, for a title nothing else identifies: the
 * MusicBrainz id is stored on the document (ids.musicbrainz) and fanart.tv's logos
 * and backgrounds join its artwork. Returns the document to write, or null when
 * nothing changed. A miss is remembered for a week (`music_checked`).
 */
export async function withMusicArtwork(env, document, artist, options = {}) {
  const fetchImpl = options.fetch || fetch;
  const now = options.now ?? Date.now();
  const keys = options.keys || await sourceKeys(env);
  if (!keys.fanart || !artist) return null;
  const known = document?.ids?.musicbrainz?.value;
  if (!known && document?.music_checked && now - document.music_checked < MUSIC_RECHECK_MS) return null;
  const found = known ? { id: known } : await musicBrainzArtist(artist, fetchImpl);
  const next = { ...document, ids: { ...(document.ids || {}) }, artwork: { ...(document.artwork || {}) },
    music_checked: now };
  if (!found) return next;
  next.ids.musicbrainz = { value: found.id, confidence: 0.9, method: "musicbrainz:name" };
  const music = await fanartMusic(keys.fanart, found.id, fetchImpl);
  if (!music) return next;
  for (const kind of ["logo", "backdrop"]) {
    const kept = (next.artwork[kind] || []).filter((asset) => asset?.source !== "fanart");
    next.artwork[kind] = [...kept, ...music[kind].slice(0, 6).map((f) => ({
      source: "fanart", url: f.url, lang: null, width: f.width, height: f.height, votes: f.votes,
    }))];
  }
  return next;
}

function fanartLang(raw) {
  const tag = String(raw || "").trim().toLowerCase();
  return /^[a-z]{2}$/.test(tag) ? tag : null;   // "00" and "" are no language
}

// MARK: - TheTVDB

// v4 artwork types (GET /v4/artwork/types).
const TVDB_TYPES = {
  show: { poster: [2], backdrop: [3], logo: [23], cover: [3] },
  movie: { poster: [14], backdrop: [15], logo: [25], cover: [15] },
};

async function tvdbFiles({ env, keys, fetch: fetchImpl, isShow, tvdb, imdb, kind }) {
  if (!keys.tvdb) return { status: "no_key" };
  const token = await tvdbToken(env, keys.tvdb, fetchImpl);
  if (!token) return { status: "bad_key" };
  const get = async (path) => {
    const response = await fetchImpl(`${TVDB_API}${path}`, {
      headers: { Accept: "application/json", Authorization: `Bearer ${token}` },
    });
    if (response.status === 401) await env?.DOCUMENTS?.delete?.(TVDB_TOKEN_KEY);
    return response.ok ? (await response.json())?.data : null;
  };
  let series = isShow ? tvdb : null;
  let movie = null;
  if (!series && imdb) {
    const found = await get(`/search/remoteid/${encodeURIComponent(imdb)}`);
    for (const hit of Array.isArray(found) ? found : []) {
      if (isShow && hit?.series?.id) { series = hit.series.id; break; }
      if (!isShow && hit?.movie?.id) { movie = hit.movie.id; break; }
    }
  }
  if (!series && !movie) return { status: "no_id" };
  const data = series ? await get(`/series/${series}/artworks`) : await get(`/movies/${movie}/extended`);
  if (!data) return { status: "failed" };
  const types = new Set(TVDB_TYPES[series ? "show" : "movie"][kind] || []);
  const files = [];
  for (const art of data.artworks || []) {
    if (!types.has(art?.type) || !art.image) continue;
    const lang = tvdbLang(art.language);
    // A backdrop is textless and a cover has lettering; TVDB says which with includesText.
    if (kind === "backdrop" && (art.includesText === true || lang != null)) continue;
    if (kind === "cover" && !(art.includesText === true || lang != null)) continue;
    files.push(file({
      url: art.image, preview: art.thumbnail || art.image, lang, source: "tvdb",
      width: art.width, height: art.height, votes: Number(art.score) || 0,
    }));
  }
  return { status: "ok", files: sortByVotes(files) };
}

/** TVmaze image type per picker kind. Banners (758×140) fit none of them. */
const TVMAZE_TYPES = { poster: ["poster"], backdrop: ["background"], logo: ["typography"] };
const TVMAZE_LANGUAGES = {
  English: "en", Russian: "ru", Japanese: "ja", Korean: "ko", French: "fr", German: "de",
  Spanish: "es", Italian: "it", Chinese: "zh", Swedish: "sv", Danish: "da", Norwegian: "no",
};

async function tvmazeFiles({ fetch: fetchImpl, isShow, tvdb, imdb, kind }) {
  if (!isShow) return { status: "ok", files: [] };
  const types = new Set(TVMAZE_TYPES[kind] || []);
  if (!types.size) return { status: "ok", files: [] };
  const lookup = imdb ? `imdb=${encodeURIComponent(imdb)}` : (tvdb ? `thetvdb=${encodeURIComponent(tvdb)}` : null);
  if (!lookup) return { status: "no_id" };
  const headers = { headers: { Accept: "application/json", "User-Agent": USER_AGENT } };
  const found = await fetchImpl(`${TVMAZE_API}/lookup/shows?${lookup}`, headers);
  if (found.status === 404) return { status: "ok", files: [] };
  if (!found.ok) return { status: "failed" };
  const show = await found.json();
  if (!show?.id) return { status: "ok", files: [] };
  const response = await fetchImpl(`${TVMAZE_API}/shows/${show.id}/images`, headers);
  if (!response.ok) return { status: "failed" };
  const images = await response.json();
  // Posters and typography carry the title in the show's own language; backgrounds none.
  const showLang = TVMAZE_LANGUAGES[show.language] || null;
  const files = [];
  for (const image of Array.isArray(images) ? images : []) {
    if (!types.has(image?.type)) continue;
    const original = image.resolutions?.original;
    if (!original?.url) continue;
    files.push(file({
      url: original.url,
      preview: image.resolutions?.medium?.url || original.url,
      lang: image.type === "background" ? null : showLang,
      source: "tvmaze",
      width: original.width, height: original.height,
      // TVmaze marks one image per type as the show's main one; nothing else ranks them.
      votes: image.main ? 1 : 0,
    }));
  }
  return { status: "ok", files: sortByVotes(files) };
}

export async function tvdbToken(env, apikey, fetchImpl) {
  try {
    const cached = await env?.DOCUMENTS?.get(TVDB_TOKEN_KEY, { type: "json" });
    if (cached?.token && cached.key === hashKey(apikey)) return cached.token;
  } catch {
    // A missing cache is only one more login.
  }
  const response = await fetchImpl(`${TVDB_API}/login`, {
    method: "POST",
    headers: { Accept: "application/json", "Content-Type": "application/json" },
    body: JSON.stringify({ apikey }),
  });
  if (!response.ok) return null;
  const token = (await response.json())?.data?.token;
  if (!token) return null;
  // Tokens live a month; keep one for 25 days.
  await env?.DOCUMENTS?.put?.(TVDB_TOKEN_KEY, JSON.stringify({ token, key: hashKey(apikey) }),
    { expirationTtl: 25 * 24 * 3600 });
  return token;
}

const TVDB_LANGS = { eng: "en", rus: "ru", ukr: "uk", deu: "de", fra: "fr", spa: "es", ita: "it",
  jpn: "ja", kor: "ko", zho: "zh", por: "pt", pol: "pl" };

function tvdbLang(raw) {
  const tag = String(raw || "").trim().toLowerCase();
  if (!tag) return null;
  if (/^[a-z]{2}$/.test(tag)) return tag;
  return TVDB_LANGS[tag] || tag.slice(0, 2);
}

// MARK: - Wikidata

async function wikidataFiles({ fetch: fetchImpl, wikidata, kind }) {
  if (kind !== "logo") return { status: "ok", files: [] };
  if (!wikidata || !/^Q\d+$/.test(wikidata)) return { status: "no_id" };
  const response = await fetchImpl(`${WIKIDATA_ENTITY}/${wikidata}.json`, {
    headers: { Accept: "application/json", "User-Agent": USER_AGENT },
  });
  if (!response.ok) return { status: "failed" };
  const body = await response.json();
  const claims = body?.entities?.[wikidata]?.claims?.P154 || [];
  const files = [];
  for (const claim of claims) {
    const name = claim?.mainsnak?.datavalue?.value;
    if (typeof name !== "string" || !name) continue;
    const path = `${COMMONS_FILE}/${encodeURIComponent(name.replace(/ /g, "_"))}`;
    // FilePath renders an SVG to PNG at the asked width; the picker pins that PNG.
    files.push(file({
      url: `${path}?width=1200`, preview: `${path}?width=500`, lang: null, source: "wikidata",
    }));
  }
  return { status: "ok", files };
}

// MARK: - ThePosterDB

async function tpdbFiles({ fetch: fetchImpl, kind, tmdbId, isShow, title }) {
  if (kind !== "poster") return { status: "ok", files: [] };
  if (!tmdbId || !title) return { status: "no_id" };
  const page = async (path) => {
    const response = await fetchImpl(`${TPDB}${path}`, {
      headers: { Accept: "text/html", "User-Agent": USER_AGENT },
      cf: { cacheTtl: 60 * 60 * 24, cacheEverything: true },
    });
    return response.ok ? response.text() : null;
  };
  const section = isShow ? "shows" : "movies";
  const search = await page(`/search?term=${encodeURIComponent(title)}&section=${section}`);
  if (search == null) return { status: "failed" };
  const mediaIds = [...new Set([...search.matchAll(/theposterdb\.com\/posters\/(\d+)/g)].map((m) => m[1]))];
  for (const mediaId of mediaIds.slice(0, TPDB_PAGES)) {
    const html = await page(`/posters/${mediaId}`);
    if (!html) continue;
    const source = html.match(/data-media-source=["']tmdb["'][^>]*data-media-id=["'](\d+)["']/);
    if (source?.[1] !== String(tmdbId)) continue;
    return { status: "ok", files: tpdbPosters(html) };
  }
  return { status: "ok", files: [] };
}

/** Poster ids in page order, each with the optimized JPEG that precedes the next id. */
export function tpdbPosters(html) {
  const files = [];
  const marks = [...html.matchAll(/data-poster-id=["'](\d+)["']/g)];
  let from = 0;
  for (const mark of marks) {
    // A tile's picture sits before its overlay: take the last thumbnail since the
    // previous overlay, so a missing picture never shifts the rest.
    const slice = html.slice(from, mark.index);
    const thumbs = [...slice.matchAll(/https:\/\/images\.theposterdb\.com\/[^\s"',]+?\.jpg/g)];
    from = mark.index + mark[0].length;
    files.push(file({
      url: `${TPDB}/api/assets/${mark[1]}`,
      preview: thumbs.at(-1)?.[0] || null,
      // The site is English: its posters carry English titles.
      lang: "en",
      source: "tpdb",
    }));
  }
  return files;
}

// MARK: - Helpers

/**
 * False when the URL answers but not with a real picture: an error status, a non-image,
 * a GIF (Kinopoisk's «no poster» placeholder) or a redirect to a no-poster file.
 * A network error or timeout keeps the file: a slow host is not a missing picture.
 */
export async function loadsAsImage(url, fetchImpl = fetch) {
  let timer;
  try {
    const controller = new AbortController();
    timer = setTimeout(() => controller.abort(), 4000);
    const response = await fetchImpl(url, {
      method: "HEAD", redirect: "follow", signal: controller.signal,
      headers: { "User-Agent": USER_AGENT },
      cf: { cacheTtl: 60 * 60 * 24, cacheEverything: true },
    });
    const type = (response.headers.get("content-type") || "").toLowerCase();
    const finalURL = String(response.url || url).toLowerCase();
    if (!response.ok) return false;
    if (finalURL.includes("/no-poster") || finalURL.includes("no_poster")) return false;
    if (type && (!type.startsWith("image/") || type.startsWith("image/gif"))) return false;
    return true;
  } catch {
    return true;
  } finally {
    clearTimeout(timer);
  }
}

function file({ url, preview, lang, source, width, height, vote, votes }) {
  return {
    url,
    preview: preview || null,
    lang: lang ?? null,
    from: extension(url),
    source,
    width: positive(width),
    height: positive(height),
    vote: vote ?? null,
    votes: votes ?? null,
  };
}

function sortByVotes(files) {
  return files.sort((a, b) => (b.votes || 0) - (a.votes || 0) || (b.width || 0) - (a.width || 0));
}

function extension(url) {
  const path = String(url || "").split("?")[0];
  return (path.match(/\.([a-z0-9]{3,4})$/i) || [])[1]?.toLowerCase() || null;
}

function positive(raw) {
  const value = Number(raw);
  return Number.isFinite(value) && value > 0 ? Math.round(value) : null;
}

function parseTmdb(raw) {
  const match = String(raw || "").match(/^(movie|tv)\/(\d+)$/);
  return match ? { type: match[1], id: match[2] } : null;
}

function idString(raw) {
  if (raw == null || raw === "") return null;
  return String(raw);
}

function nonEmpty(raw) {
  const value = typeof raw === "string" ? raw.trim() : "";
  return value || null;
}

function hashKey(key) {
  let hash = 0;
  for (let i = 0; i < key.length; i++) hash = (hash * 31 + key.charCodeAt(i)) | 0;
  return String(hash);
}

function withTimeout(promise) {
  let timer;
  const timeout = new Promise((resolve) => {
    timer = setTimeout(() => resolve({ status: "failed", message: "timeout" }), SOURCE_TIMEOUT_MS);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}
