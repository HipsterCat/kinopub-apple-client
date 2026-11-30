/**
 * soap4.me, the subscription TV-series service (Sasha, 2026-11-29: «Встроим и его? Оценки
 * оттуда, как провайдера»; «Где смотреть, и тд»; per-episode ratings «в моменте только
 * получать и кешировать»). Provider sheet: docs/providers/soap4me.md. API as the TVML app
 * a-ignatov-parc/tvos-soap4.me (src/request/soap.js) calls it, probed from Sasha's Mac.
 *
 * Unlike SakhTV, soap4.me answers WITHOUT an account and its catalogue carries real ids:
 * GET /v2/soap/ is every series (2 179 on 2026-11-29) in one call, each with imdb_id,
 * kinopoisk_id, tvdb_id, tvmaze_id and soap / imdb / kinopoisk ratings with votes. So the
 * catalogue is kept in D1 `soap4me_title` (cron, once a day) and a title is matched by id, never
 * by name. Films (/movies/) need a signed-in account with the 4K plan (the TVML app's
 * user.isExtended4k): read with the worker's account into D1 `soap4me_movie`, once a day.
 *
 * GET /v1/soap4me?imdb=tt…&kp=…&tvdb=…&tvmaze=…&kinopub=…[&fresh=1]
 *   `{ sid, url, title, titleRu, year, status, ids: { imdb, kp, tvdb, tvmaze },
 *      rating: { soap, soapVotes, imdb, imdbVotes, kp, kpVotes }, likes, reviewsCount,
 *      reviews: [{ id, text, date, likes, dislikes, user }] }`
 *   The row from D1, then the title's page (/soap/description/{sid}/) and its reviews read live
 *   when the title is opened and kept 12 h; the fresh numbers are written back to the row.
 * GET /v1/soap4me/{sid}/episodes
 *   `{ sid, episodes: [{ season, episode, title, titleRu, spoiler, airDate, rating, votes, still }] }`
 *   Read when asked, kept 12 h (no crawl).
 * GET /v1/soap4me/{sid}/comments/{season}/{episode}
 *   `{ sid, season, episode, comments: [{ id, parent, date, text, rating, user }] }`, read with the
 *   worker's own account (secrets SOAP4ME_LOGIN / SOAP4ME_PASSWORD, src/soap4meauth.js), 12 h.
 * GET /v1/soap4me/status  the table's counts and the last catalogue run.
 *
 * Links: the page is `link` from the description (soap4youand.me/soap/{url_name}/), else
 * https://soap4.me/soap/{title with spaces as _}/. Numbers arrive as strings.
 */

import { keysOfKinopub, linkTitles } from "./titles.js";
import { authorized } from "./admin.js";
import { compactComments, compactFiles, soapAuthed, soapPlay, soapProgress } from "./soap4meauth.js";

export const SOAP_API = "https://api.soap4uand.me/v2";
const USER_AGENT = "ATV: soap4atv 1.0";
const TIMEOUT_MS = 10000;
const CATALOG_DAYS = 1;
// The series catalogue is read every 3 h: its `updated` is how a new episode is noticed.
const SERIES_EVERY = 3 * 60 * 60 * 1000;
const LIVE_TTL = 60 * 60 * 12;
const MISS_TTL = 60 * 60 * 24;
const REVIEWS = 30;
const LAST_KEY = "soap4me:catalog:last";
const MOVIES_KEY = "soap4me:movies:last";
const DAY = 86400 * 1000;
const HINT = "/v1/soap4me?imdb=tt…&kp=…&tvdb=…&tvmaze=…&kinopub=… | /v1/soap4me/{sid}/episodes | /v1/soap4me/status";

export const SOAP4ME_SCHEMA = [
  `CREATE TABLE IF NOT EXISTS soap4me_title (
     sid INTEGER PRIMARY KEY,
     title TEXT,
     title_ru TEXT,
     year INTEGER,
     imdb_id TEXT,
     kp_id INTEGER,
     tvdb_id INTEGER,
     tvmaze_id INTEGER,
     status INTEGER,          -- 0 running, 1 ended, 2 closed
     network TEXT,
     country TEXT,
     episode_runtime INTEGER,
     soap_rating REAL,
     soap_votes INTEGER,
     imdb_rating REAL,
     imdb_votes INTEGER,
     kp_rating REAL,
     kp_votes INTEGER,
     likes INTEGER,
     link TEXT,               -- from the description; null until a title is opened
     reviews INTEGER,
     soap_updated INTEGER,    -- soap4.me's own 'updated' (unix)
     scores_at TEXT,          -- when the numbers were read (catalogue or live)
     found_at TEXT,
     seen_at TEXT
   )`,
  "CREATE INDEX IF NOT EXISTS soap4me_title_imdb ON soap4me_title(imdb_id)",
  "CREATE INDEX IF NOT EXISTS soap4me_title_kp ON soap4me_title(kp_id)",
  "CREATE INDEX IF NOT EXISTS soap4me_title_tvdb ON soap4me_title(tvdb_id)",
  "CREATE INDEX IF NOT EXISTS soap4me_title_tvmaze ON soap4me_title(tvmaze_id)",
  // Films: GET /movies/ signed in (the worker's account has the 4K plan, which carries them).
  `CREATE TABLE IF NOT EXISTS soap4me_movie (
     id INTEGER PRIMARY KEY,
     title TEXT,
     title_ru TEXT,
     year INTEGER,
     imdb_id TEXT,
     kp_id INTEGER,
     soap_rating REAL,
     soap_votes INTEGER,
     imdb_rating REAL,
     imdb_votes INTEGER,
     kp_rating REAL,
     kp_votes INTEGER,
     link TEXT,
     found_at TEXT,
     seen_at TEXT
   )`,
  "CREATE INDEX IF NOT EXISTS soap4me_movie_imdb ON soap4me_movie(imdb_id)",
  "CREATE INDEX IF NOT EXISTS soap4me_movie_kp ON soap4me_movie(kp_id)",
];

let schemaReady = null;
export async function ensureSoapSchema(db) {
  if (!schemaReady) {
    schemaReady = db.batch(SOAP4ME_SCHEMA.map((sql) => db.prepare(sql))).then(async () => {
      // Columns added after the table first shipped; each fails harmlessly once it exists.
      for (const column of ["original_title TEXT", "tmdb_id INTEGER", "described_at TEXT", "match_method TEXT"]) {
        await db.prepare(`ALTER TABLE soap4me_movie ADD COLUMN ${column}`).run().catch(() => null);
      }
    }).catch((error) => {
      schemaReady = null;
      throw error;
    });
  }
  return schemaReady;
}
/** Tests only. */
export function resetSoapSchemaForTests() { schemaReady = null; }

// MARK: - Routes

/**
 * Films, owner only: GET /v1/soap4me/movie/play?imdb=&kp=  `{ id, stream, startFrom, title,
 * qualities, subs }` from the film's description (it carries `stream_url` and `start_from`
 * outright, no hash); POST /v1/soap4me/movie/{id}/progress {time, watched?} saves the position
 * (POST /movies/savets/{id}/ {time}) and marks it seen (POST /movies/watch/{id}/), as the TVML
 * app does (src/request/soap.js saveMovieTime, markMovieAsWatched).
 */
async function handleMoviePlay(request, url, env) {
  if (!env.SOAP4ME_LOGIN) return json({ error: "no_account" }, 503, "no-store");
  const db = env.CATALOG;
  if (db) await ensureSoapSchema(db);
  try {
    if (url.pathname === "/v1/soap4me/movie/play") {
      const params = url.searchParams;
      const id = /^\d{1,9}$/.test(params.get("id") || "") ? Number(params.get("id"))
        : (await soapMovieRow(db, { imdb: imdbId(params.get("imdb")),
                                    kp: /^\d{1,9}$/.test(params.get("kp") || "") ? Number(params.get("kp")) : null }))?.id;
      if (!id) return json({ error: "not_found" }, 404, "no-store");
      const r = await soapAuthed(env, `movies/description/${id}/`);
      if (r.status === 404) return json({ error: "not_found" }, 404, "no-store");
      if (r.status !== 200) throw new Error(`soap4me movie ${r.status}`);
      const d = JSON.parse(r.text || "{}");
      const stream = text(d.stream_url);
      if (!stream) return json({ error: "no_stream", id }, 404, "no-store");
      return json({ id, stream, startFrom: num(d.start_from) || 0, title: text(d.title_ru) || text(d.title),
                    qualities: d.qualities ?? null, subs: d.subs ?? null }, 200, "no-store");
    }
    const progress = url.pathname.match(/^\/v1\/soap4me\/movie\/(\d{1,9})\/progress\/?$/);
    if (progress) {
      if (request.method !== "POST") return json({ error: "method_not_allowed" }, 405, "no-store");
      const id = Number(progress[1]);
      let body = {};
      try { body = await request.json(); } catch { /* empty */ }
      const time = Number(body.time);
      if (!Number.isFinite(time) || time < 0) return json({ error: "bad_request", hint: "{time, watched?}" }, 400, "no-store");
      const saved = await soapAuthed(env, `movies/savets/${id}/`, { method: "POST", form: { time: String(Math.floor(time)) } });
      if (saved.status !== 200) throw new Error(`soap4me movie savets ${saved.status}`);
      let watched = null;
      if (body.watched === true) watched = (await soapAuthed(env, `movies/watch/${id}/`, { method: "POST" })).status === 200;
      return json({ ok: true, id, time: Math.floor(time), watched }, 200, "no-store");
    }
    return json({ error: "bad_request" }, 400, "no-store");
  } catch (error) {
    return json({ error: "upstream_failed", message: error?.message || String(error) }, 502, "no-store");
  }
}

/**
 * GET /v1/soap4me/{sid}/play/{s}/{e}[?eid=]  the episode's files (quality, audio kind) and the
 * stream of `eid` or the best one. POST /v1/soap4me/{sid}/progress/{s}/{e} {eid, time, watched?}
 * saves where the account stopped (and marks the episode watched). Bearer ADMIN_TOKEN only
 * (404 otherwise); never cached.
 */
export async function handleSoap4mePlay(request, url, env) {
  if (!authorized(request, env)) return json({ error: "not_found" }, 404, "no-store");
  if (url.pathname.startsWith("/v1/soap4me/movie/")) return handleMoviePlay(request, url, env);
  const progress = url.pathname.match(/^\/v1\/soap4me\/(\d{1,7})\/progress\/(\d{1,3})\/(\d{1,4})\/?$/);
  if (progress) {
    if (request.method !== "POST") return json({ error: "method_not_allowed" }, 405, "no-store");
    if (!env.SOAP4ME_LOGIN) return json({ error: "no_account" }, 503, "no-store");
    const [, sid, season, episode] = progress.map(Number);
    let body = {};
    try { body = await request.json(); } catch { /* empty */ }
    const eid = Number(body.eid) || null;
    const time = Number(body.time);
    if (!eid || !Number.isFinite(time) || time < 0) return json({ error: "bad_request", hint: "{eid, time, watched?}" }, 400, "no-store");
    try {
      return json(await soapProgress(env, { sid, season, episode, eid, time, watched: body.watched === true }), 200, "no-store");
    } catch (error) {
      return json({ error: "upstream_failed", message: error?.message || String(error) }, 502, "no-store");
    }
  }
  const m = url.pathname.match(/^\/v1\/soap4me\/(\d{1,7})\/play\/(\d{1,3})\/(\d{1,4})\/?$/);
  if (!m) return json({ error: "bad_request" }, 400, "no-store");
  if (!env.SOAP4ME_LOGIN) return json({ error: "no_account" }, 503, "no-store");
  const [, sid, season, episode] = m.map(Number);
  const eid = Number(url.searchParams.get("eid")) || null;
  try {
    const body = await soapPlay(env, { sid, season, episode, eid });
    return body ? json(body, 200, "no-store") : json({ error: "not_found" }, 404, "no-store");
  } catch (error) {
    return json({ error: "upstream_failed", message: error?.message || String(error) }, 502, "no-store");
  }
}

export async function handleSoap4me(url, env, ctx) {
  const db = env.CATALOG;
  if (!db) return json({ error: "no_catalog" }, 503);
  await ensureSoapSchema(db);
  const params = url.searchParams;
  const fresh = params.get("fresh") === "1";
  if (url.pathname === "/v1/soap4me/status") return json(await soapStatus(env), 200, "no-store");

  const episodes = url.pathname.match(/^\/v1\/soap4me\/(\d{1,7})\/episodes\/?$/);
  if (episodes) {
    const sid = Number(episodes[1]);
    try {
      const body = await cached({ env, ctx, fresh }, `soap4me:episodes:${sid}`,
        (value) => (value ? LIVE_TTL : MISS_TTL), async () => {
          // Signed in (worker secrets) the list also counts each episode's comments.
          const raw = await signedOrAnonymous(env, `/episodes/${sid}/`);
          return raw ? { sid, episodes: compactEpisodes(raw) } : null;
        });
      return body ? json(body, 200) : json({ error: "not_found" }, 404);
    } catch (error) {
      return json({ error: "upstream_failed", message: error?.message || String(error) }, 502);
    }
  }

  const comments = url.pathname.match(/^\/v1\/soap4me\/(\d{1,7})\/comments\/(\d{1,3})\/(\d{1,4})\/?$/);
  if (comments) {
    const [, sid, season, episode] = comments.map(Number);
    if (!env.SOAP4ME_LOGIN) return json({ error: "no_account" }, 503);
    try {
      const body = await cached({ env, ctx, fresh }, `soap4me:comments:${sid}:${season}:${episode}`, () => LIVE_TTL, async () => {
        const r = await soapAuthed(env, `comments/${sid}/${season}/${episode}/`);
        if (r.status === 404) return { sid, season, episode, comments: [] };
        if (r.status !== 200) throw new Error(`soap4me comments ${r.status}`);
        return { sid, season, episode, comments: compactComments(JSON.parse(r.text || "[]")) };
      });
      return json(body, 200);
    } catch (error) {
      return json({ error: "upstream_failed", message: error?.message || String(error) }, 502);
    }
  }

  if (url.pathname !== "/v1/soap4me" && url.pathname !== "/v1/soap4me/") {
    return json({ error: "bad_request", hint: HINT }, 400);
  }
  const wanted = parseIds(params);
  const kinopub = /^\d{1,9}$/.test(params.get("kinopub") || "") ? params.get("kinopub") : null;
  // A sid set by hand in Title IDs (title_key source soap4me, method manual) wins.
  const keys = kinopub ? await keysOfKinopub(db, kinopub) : {};
  const manual = keys.soap4me?.method === "manual" ? Number(keys.soap4me.value) : null;
  if (!manual && !Object.values(wanted).some(Boolean)) return json({ error: "bad_request", hint: HINT }, 400);

  // An empty table (first ask after deploy) fills itself once, in the background.
  if (ctx?.waitUntil) ctx.waitUntil(refreshCatalogIfStale(env).catch(() => null));
  const row = manual ? await rowBySid(db, manual) : await soapRow(db, wanted);
  if (!row) return json({ error: "not_found" }, 404);
  if (kinopub && !manual && ctx?.waitUntil) {
    ctx.waitUntil(linkTitles(db, [{ kind: "tv", keys: [
      { source: "kinopub", value: String(kinopub), method: "kinopub" },
      { source: "soap4me", value: String(row.sid), method: wanted.imdb && wanted.imdb === row.imdb_id ? "imdb" : "id" },
    ] }]).catch(() => null));
  }
  let live = null;
  try {
    live = await cached({ env, ctx, fresh }, `soap4me:title:${row.sid}`, () => LIVE_TTL, async () => {
      const [description, reviews] = await Promise.all([
        soapGet(`/soap/description/${row.sid}/`),
        soapGet(`/reviews/${row.sid}/`).catch(() => []),
      ]);
      return { description, reviews: Array.isArray(reviews) ? reviews : [] };
    });
  } catch {
    live = null;
  }
  if (live?.description) {
    const write = writeLive(db, row.sid, live.description);
    if (ctx?.waitUntil) ctx.waitUntil(write.catch(() => null)); else await write.catch(() => null);
  }
  return json(compactTitle(row, live?.description, live?.reviews), 200);
}

// MARK: - Catalogue

/** The whole catalogue into D1, when the last run is older than a day. */
export async function refreshCatalogIfStale(env, now = Date.now()) {
  const movies = env.SOAP4ME_LOGIN
    ? await whenStale(env, MOVIES_KEY, now, () => runSoapMovies(env, now)).catch((e) => ({ error: e?.message || String(e) }))
    : { skipped: true, reason: "no account" };
  const series = await whenStale(env, LAST_KEY, now, () => runSoapCatalog(env, now), SERIES_EVERY);
  // Films still without ids, a few each run (see matchSoapMovies).
  const matched = env.SOAP4ME_LOGIN
    ? await matchSoapMovies(env, now).catch((e) => ({ error: e?.message || String(e) }))
    : null;
  return { ...series, movies, matched };
}

async function whenStale(env, key, now, run, every = CATALOG_DAYS * DAY) {
  const last = await env.DOCUMENTS?.get(key, { type: "json" }).catch(() => null);
  if (last?.at && now - Date.parse(last.at) < every && !last.error) return { skipped: true };
  if (last?.error && now - Date.parse(last.at) < DAY / 24) return { skipped: true, backoff: true };
  return run();
}

/**
 * Every film (GET /movies/, signed in) into D1 `soap4me_movie`. The report keeps the first
 * item's field names, so /v1/soap4me/status shows the shape soap4.me answers.
 */
export async function runSoapMovies(env, now = Date.now(), load = null) {
  const db = env.CATALOG;
  await ensureSoapSchema(db);
  const at = new Date(now).toISOString();
  let list;
  try {
    if (load) {
      list = await load();
    } else {
      const r = await soapAuthed(env, "movies/");
      if (r.status !== 200) throw new Error(`soap4me movies ${r.status}: ${r.text.slice(0, 80)}`);
      list = JSON.parse(r.text || "[]");
    }
  } catch (error) {
    const report = { at, error: error?.message || String(error) };
    await env.DOCUMENTS?.put(MOVIES_KEY, JSON.stringify(report)).catch(() => null);
    return report;
  }
  const items = Array.isArray(list) ? list : Array.isArray(list?.movies) ? list.movies : [];
  const rows = items.map(movieRow).filter(Boolean);
  const statements = rows.map((r) => db.prepare(
    `INSERT INTO soap4me_movie (id, title, title_ru, year, imdb_id, kp_id, soap_rating, soap_votes,
       imdb_rating, imdb_votes, kp_rating, kp_votes, link, found_at, seen_at, original_title)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET title = excluded.title, title_ru = excluded.title_ru, year = excluded.year,
       original_title = excluded.original_title,
       imdb_id = COALESCE(excluded.imdb_id, imdb_id), kp_id = COALESCE(excluded.kp_id, kp_id),
       soap_rating = excluded.soap_rating, soap_votes = excluded.soap_votes, imdb_rating = excluded.imdb_rating, imdb_votes = excluded.imdb_votes,
       kp_rating = excluded.kp_rating, kp_votes = excluded.kp_votes, link = COALESCE(excluded.link, link),
       seen_at = excluded.seen_at`,
  ).bind(r.id, r.title, r.title_ru, r.year, r.imdb_id, r.kp_id, r.soap_rating, r.soap_votes,
    r.imdb_rating, r.imdb_votes, r.kp_rating, r.kp_votes, r.link, at, at, r.original_title));
  for (let i = 0; i < statements.length; i += 400) {
    await db.batch(statements.slice(i, i + 400));
  }
  const report = { at, movies: rows.length, withImdb: rows.filter((r) => r.imdb_id).length,
                   withKp: rows.filter((r) => r.kp_id).length,
                   keys: items[0] && typeof items[0] === "object" ? Object.keys(items[0]).sort() : [] };
  await env.DOCUMENTS?.put(MOVIES_KEY, JSON.stringify(report)).catch(() => null);
  return report;
}

const MATCH_KEY = "soap4me:movies:match";
const MATCH_BATCH = 30;

/**
 * /movies/ carries no imdb / kinopoisk ids (2026-11-30: only their ratings), so each film is
 * matched a few at a time, every cron: its description (/movies/description/{id}/) first, in
 * case it has them; else TMDB's search by original title and year — one hit of that year with
 * the same title — and its imdb id. A film tried once is not tried again (`described_at`).
 */
export async function matchSoapMovies(env, now = Date.now(), fetchImpl = fetch) {
  const db = env.CATALOG;
  await ensureSoapSchema(db);
  const pending = await db.prepare(
    `SELECT id, title, original_title, year FROM soap4me_movie WHERE described_at IS NULL
     ORDER BY soap_votes DESC LIMIT ?`).bind(MATCH_BATCH).all().catch(() => null);
  const rows = pending?.results || [];
  if (!rows.length) return { pending: 0 };
  const at = new Date(now).toISOString();
  const tally = { tried: 0, soap: 0, tmdb: 0, none: 0 };
  let descriptionKeys = null;
  for (const row of rows) {
    tally.tried += 1;
    let imdb = null;
    let kp = null;
    let tmdb = null;
    let link = null;
    let method = "none";
    try {
      const r = await soapAuthed(env, `movies/description/${row.id}/`, { fetchImpl });
      if (r.status === 200) {
        const d = JSON.parse(r.text || "{}");
        descriptionKeys ??= Object.keys(d).sort();
        imdb = imdbId(d.imdb_id ?? d.imdb);
        kp = int(d.kinopoisk_id ?? d.kp_id);
        link = text(d.link) || text(d.url);
        if (imdb || kp) method = "soap";
      }
    } catch { /* the TMDB match below still runs */ }
    if (!imdb && !kp && env.TMDB_READ_TOKEN) {
      const hit = await tmdbMovieMatch(env, row, fetchImpl).catch(() => null);
      if (hit) { imdb = hit.imdb; tmdb = hit.tmdb; method = "tmdb"; }
    }
    tally[method] += 1;
    await db.prepare(
      `UPDATE soap4me_movie SET imdb_id = COALESCE(?, imdb_id), kp_id = COALESCE(?, kp_id),
         tmdb_id = COALESCE(?, tmdb_id), link = COALESCE(?, link), match_method = ?, described_at = ? WHERE id = ?`,
    ).bind(imdb, kp, tmdb, link, method, at, row.id).run();
  }
  const previous = await env.DOCUMENTS?.get(MATCH_KEY, { type: "json" }).catch(() => null);
  const report = { at, ...tally, descriptionKeys: descriptionKeys || previous?.descriptionKeys || null };
  await env.DOCUMENTS?.put(MATCH_KEY, JSON.stringify(report)).catch(() => null);
  return report;
}

/** TMDB's film for an original title and year: the one result of that year with that title. */
export async function tmdbMovieMatch(env, { title, original_title: original, year }, fetchImpl = fetch) {
  const query = original || title;
  if (!query || !year) return null;
  const headers = { Accept: "application/json", Authorization: `Bearer ${env.TMDB_READ_TOKEN}` };
  const search = await fetchImpl(`https://api.themoviedb.org/3/search/movie?query=${encodeURIComponent(query)}&year=${year}&include_adult=false`,
    { headers, signal: AbortSignal.timeout(TIMEOUT_MS) });
  if (!search.ok) return null;
  const same = (a, b) => normalTitle(a) && normalTitle(a) === normalTitle(b);
  const hits = ((await search.json())?.results || []).filter((m) =>
    String(m.release_date || "").startsWith(String(year)) && (same(m.original_title, query) || same(m.title, query) || same(m.title, title)));
  if (hits.length !== 1) return null;
  const detail = await fetchImpl(`https://api.themoviedb.org/3/movie/${hits[0].id}/external_ids`,
    { headers, signal: AbortSignal.timeout(TIMEOUT_MS) });
  if (!detail.ok) return null;
  const imdb = imdbId((await detail.json())?.imdb_id);
  return imdb ? { imdb, tmdb: hits[0].id } : null;
}

function normalTitle(value) {
  return String(value || "").toLowerCase().normalize("NFKD").replace(/[\u0300-\u036f]/g, "")
    .replace(/&/g, "and").replace(/[^\p{L}\p{N}]+/gu, "");
}

/** One film of /movies/ → a row; null without an id. Exported for tests. */
export function movieRow(item) {
  const id = int(item?.id ?? item?.mid);
  if (!id) return null;
  return {
    id,
    title: text(item.title) || text(item.title_en) || text(item.title_original),
    original_title: text(item.title_original) || text(item.original_title),
    title_ru: text(item.title_ru),
    year: int(item.year),
    imdb_id: imdbId(item.imdb_id ?? item.imdb),
    kp_id: int(item.kinopoisk_id ?? item.kp_id),
    soap_rating: num(item.soap_rating),
    soap_votes: int(item.soap_votes),
    imdb_rating: num(item.imdb_rating),
    imdb_votes: int(item.imdb_votes),
    kp_rating: num(item.kinopoisk_rating),
    kp_votes: int(item.kinopoisk_votes),
    link: text(item.link) || text(item.url),
  };
}

/** The film's row for imdb / kinopoisk. */
export async function soapMovieRow(db, { imdb, kp }) {
  for (const [column, value] of [["imdb_id", imdb], ["kp_id", kp]]) {
    if (!value) continue;
    const row = await db.prepare(`SELECT * FROM soap4me_movie WHERE ${column} = ? ORDER BY soap_votes DESC LIMIT 1`)
      .bind(value).first().catch(() => null);
    if (row) return row;
  }
  return null;
}

export async function runSoapCatalog(env, now = Date.now(), load = () => soapGet("/soap/")) {
  const db = env.CATALOG;
  await ensureSoapSchema(db);
  const at = new Date(now).toISOString();
  let list;
  try {
    list = await load();
  } catch (error) {
    const report = { at, error: error?.message || String(error) };
    await env.DOCUMENTS?.put(LAST_KEY, JSON.stringify(report)).catch(() => null);
    return report;
  }
  const rows = (Array.isArray(list) ? list : []).map(catalogRow).filter(Boolean);
  // A series whose `updated` moved got a new episode (or file): its cached episode list goes,
  // so the next read lists it (Sasha, 2026-11-30: track new episodes through the API).
  const before = new Map();
  const known = await db.prepare("SELECT sid, soap_updated FROM soap4me_title").all().catch(() => null);
  for (const r of known?.results || []) before.set(r.sid, r.soap_updated);
  const changed = before.size
    ? rows.filter((r) => before.has(r.sid) && r.soap_updated && before.get(r.sid) !== r.soap_updated).map((r) => r.sid)
    : [];
  const statements = rows.map((r) => db.prepare(
    `INSERT INTO soap4me_title (sid, title, title_ru, year, imdb_id, kp_id, tvdb_id, tvmaze_id, status,
       network, country, episode_runtime, soap_rating, soap_votes, imdb_rating, imdb_votes, kp_rating,
       kp_votes, likes, soap_updated, scores_at, found_at, seen_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(sid) DO UPDATE SET title = excluded.title, title_ru = excluded.title_ru,
       year = excluded.year, imdb_id = excluded.imdb_id, kp_id = excluded.kp_id,
       tvdb_id = excluded.tvdb_id, tvmaze_id = excluded.tvmaze_id, status = excluded.status,
       network = excluded.network, country = excluded.country, episode_runtime = excluded.episode_runtime,
       soap_rating = excluded.soap_rating, soap_votes = excluded.soap_votes,
       imdb_rating = excluded.imdb_rating, imdb_votes = excluded.imdb_votes,
       kp_rating = excluded.kp_rating, kp_votes = excluded.kp_votes, likes = excluded.likes,
       soap_updated = excluded.soap_updated, scores_at = excluded.scores_at, seen_at = excluded.seen_at`,
  ).bind(r.sid, r.title, r.title_ru, r.year, r.imdb_id, r.kp_id, r.tvdb_id, r.tvmaze_id, r.status,
    r.network, r.country, r.episode_runtime, r.soap_rating, r.soap_votes, r.imdb_rating, r.imdb_votes,
    r.kp_rating, r.kp_votes, r.likes, r.soap_updated, at, at, at));
  // D1 batches are one call each; 400 rows a batch keeps every one well under its limits.
  for (let i = 0; i < statements.length; i += 400) {
    await db.batch(statements.slice(i, i + 400));
  }
  for (const sid of changed) await env.DOCUMENTS?.delete?.(`soap4me:episodes:${sid}`)?.catch?.(() => null);
  const report = { at, series: rows.length, withImdb: rows.filter((r) => r.imdb_id).length,
                   withKp: rows.filter((r) => r.kp_id).length, updated: changed.length,
                   updatedSids: changed.slice(0, 50) };
  await env.DOCUMENTS?.put(LAST_KEY, JSON.stringify(report)).catch(() => null);
  return report;
}

async function soapStatus(env) {
  const db = env.CATALOG;
  const counts = await db.prepare(
    `SELECT COUNT(*) AS series, COUNT(imdb_id) AS imdb, COUNT(kp_id) AS kp, COUNT(tvdb_id) AS tvdb,
            COUNT(link) AS opened, MAX(scores_at) AS scores_at FROM soap4me_title`).first().catch(() => null);
  const movieCounts = await db.prepare(
    `SELECT COUNT(*) AS movies, COUNT(imdb_id) AS imdb, COUNT(kp_id) AS kp, COUNT(described_at) AS tried,
            SUM(match_method = 'soap') AS bySoap, SUM(match_method = 'tmdb') AS byTmdb FROM soap4me_movie`).first().catch(() => null);
  const matchLast = await env.DOCUMENTS?.get(MATCH_KEY, { type: "json" }).catch(() => null);
  const last = await env.DOCUMENTS?.get(LAST_KEY, { type: "json" }).catch(() => null);
  const moviesLast = await env.DOCUMENTS?.get(MOVIES_KEY, { type: "json" }).catch(() => null);
  return { counts, last, movies: { counts: movieCounts, last: moviesLast, match: matchLast } };
}

/** One catalogue item → a row; null without a sid. Exported for tests. */
export function catalogRow(item) {
  const sid = int(item?.sid);
  if (!sid) return null;
  return {
    sid,
    title: text(item.title),
    title_ru: text(item.title_ru),
    year: int(item.year),
    imdb_id: imdbId(item.imdb_id),
    kp_id: int(item.kinopoisk_id),
    tvdb_id: int(item.tvdb_id),
    tvmaze_id: int(item.tvmaze_id),
    status: item.status == null || item.status === "" ? null : int(item.status) ?? 0,
    network: text(item.network),
    country: text(item.country),
    episode_runtime: int(item.episode_runtime),
    soap_rating: num(item.soap_rating),
    soap_votes: int(item.soap_votes),
    imdb_rating: num(item.imdb_rating),
    imdb_votes: int(item.imdb_votes),
    kp_rating: num(item.kinopoisk_rating),
    kp_votes: int(item.kinopoisk_votes),
    likes: int(item.likes),
    soap_updated: int(item.updated),
  };
}

// MARK: - Lookup

export function parseIds(params) {
  const imdb = imdbId(params.get("imdb"));
  const kp = /^\d{1,9}$/.test(params.get("kp") || params.get("kinopoisk") || "") ? Number(params.get("kp") || params.get("kinopoisk")) : null;
  const tvdb = /^\d{1,9}$/.test(params.get("tvdb") || "") ? Number(params.get("tvdb")) : null;
  const tvmaze = /^\d{1,9}$/.test(params.get("tvmaze") || "") ? Number(params.get("tvmaze")) : null;
  return { imdb, kp, tvdb, tvmaze };
}

/** The row for any of the ids; imdb first, then kinopoisk, tvdb, tvmaze. */
export async function soapRow(db, { imdb, kp, tvdb, tvmaze }) {
  for (const [column, value] of [["imdb_id", imdb], ["kp_id", kp], ["tvdb_id", tvdb], ["tvmaze_id", tvmaze]]) {
    if (!value) continue;
    const row = await db.prepare(`SELECT * FROM soap4me_title WHERE ${column} = ? ORDER BY soap_votes DESC LIMIT 1`)
      .bind(value).first().catch(() => null);
    if (row) return row;
  }
  return null;
}

async function rowBySid(db, sid) {
  if (!sid) return null;
  return db.prepare("SELECT * FROM soap4me_title WHERE sid = ?").bind(sid).first().catch(() => null);
}

/** «Где смотреть»: the soap4.me page for a title, by id; null when soap4.me has none. */
export async function soap4meOffer(db, { manualSid = null, imdb = null, kp = null, tvdb = null, film = false }) {
  if (!db) return null;
  if (film) {
    const movie = await soapMovieRow(db, { imdb: imdbId(imdb), kp: kp ? Number(kp) : null });
    if (!movie) return null;
    return { id: "soap4me", name: "soap4.me", kind: "flatrate", url: moviePageURL(movie), movieId: movie.id };
  }
  const row = manualSid ? await rowBySid(db, Number(manualSid))
    : await soapRow(db, { imdb: imdbId(imdb), kp: kp ? Number(kp) : null, tvdb: tvdb ? Number(tvdb) : null });
  if (!row) return null;
  return { id: "soap4me", name: "soap4.me", kind: "flatrate", url: pageURL(row), sid: row.sid };
}

/** A film's page: its own link when /movies/ gave one, else the films section. */
export function moviePageURL(row) {
  const link = String(row?.link || "");
  const path = link.match(/^(?:https?:\/\/)?[a-z0-9.]*soap4[a-z0-9]*\.me(\/[^?#\s]+)/i)?.[1];
  return path ? `https://soap4.me${path}` : "https://soap4.me/movies/";
}

/** The title's page on soap4.me. Exported for tests. */
export function pageURL(row) {
  const link = String(row?.link || "");
  const path = link.match(/^(?:https?:\/\/)?[a-z0-9.]*soap4[a-z0-9]*\.me(\/soap\/[^?#\s]+)/i)?.[1];
  if (path) return `https://soap4.me${path.endsWith("/") ? path : `${path}/`}`;
  const name = String(row?.title || "").trim().replace(/\s+/g, "_");
  return name ? `https://soap4.me/soap/${encodeURI(name)}/` : "https://soap4.me/";
}

async function writeLive(db, sid, d) {
  const r = catalogRow({ ...d, sid });
  if (!r) return;
  const link = text(d.link);
  await db.prepare(
    `UPDATE soap4me_title SET soap_rating = COALESCE(?, soap_rating), soap_votes = COALESCE(?, soap_votes),
       imdb_rating = COALESCE(?, imdb_rating), imdb_votes = COALESCE(?, imdb_votes),
       kp_rating = COALESCE(?, kp_rating), kp_votes = COALESCE(?, kp_votes), likes = COALESCE(?, likes),
       link = COALESCE(?, link), reviews = COALESCE(?, reviews), scores_at = ? WHERE sid = ?`,
  ).bind(r.soap_rating, r.soap_votes, r.imdb_rating, r.imdb_votes, r.kp_rating, r.kp_votes, r.likes,
    link, int(d.reviews), new Date().toISOString(), sid).run();
}

// MARK: - Shapes

/** The answer: the row, its live description over it, Russian reviews newest first. */
export function compactTitle(row, description, reviews = []) {
  const r = { ...row, ...(description ? stripNulls(catalogRow({ ...description, sid: row.sid })) : {}) };
  if (description?.link) r.link = description.link;
  return {
    sid: r.sid,
    url: pageURL(r),
    title: r.title,
    titleRu: r.title_ru,
    year: r.year,
    status: ["running", "ended", "closed"][r.status] ?? null,
    ids: { imdb: r.imdb_id, kp: r.kp_id, tvdb: r.tvdb_id, tvmaze: r.tvmaze_id },
    rating: {
      soap: r.soap_rating, soapVotes: r.soap_votes,
      imdb: r.imdb_rating, imdbVotes: r.imdb_votes,
      kp: r.kp_rating, kpVotes: r.kp_votes,
    },
    likes: r.likes,
    reviewsCount: int(description?.reviews) ?? r.reviews ?? (reviews.length || null),
    reviews: (reviews || [])
      .map((review) => ({
        id: int(review.id),
        text: text(review.text),
        date: int(review.date) ? new Date(int(review.date) * 1000).toISOString() : null,
        likes: int(review.review_likes) ?? 0,
        dislikes: int(review.review_dislikes) ?? 0,
        user: text(review.user),
      }))
      .filter((review) => review.text)
      .sort((a, b) => (b.date || "").localeCompare(a.date || ""))
      .slice(0, REVIEWS),
  };
}

/** `/episodes/{sid}/` → numbered episodes, one per season/episode. Exported for tests. */
export function compactEpisodes(raw) {
  const seen = new Map();
  for (const e of raw?.episodes || []) {
    const season = int(e.season);
    const episode = int(e.episode);
    if (!season || episode == null) continue;
    const key = `${season}x${episode}`;
    if (seen.has(key)) continue;
    const rating = num(e.rating);
    seen.set(key, {
      season,
      episode,
      title: text(e.title_en),
      titleRu: text(e.title_ru),
      spoiler: text(e.spoiler),
      airDate: text(e.first_aired),
      rating: rating && rating > 0 ? rating : null,
      votes: int(e.votes),
      still: text(e.screenshots?.big) || text(e.screenshots?.small),
      comments: int(e.comments),
      // Signed in: which audio × quality files it has (no hashes; the play route hashes).
      ...(Array.isArray(e.files) && e.files.length ? { files: compactFiles(e.files) } : {}),
    });
  }
  return [...seen.values()].sort((a, b) => a.season - b.season || a.episode - b.episode);
}

// MARK: - Plumbing

/** With the worker's account when it has one (more fields), else anonymous. */
async function signedOrAnonymous(env, path) {
  if (env.SOAP4ME_LOGIN && env.SOAP4ME_PASSWORD) {
    try {
      const r = await soapAuthed(env, path.replace(/^\//, ""));
      if (r.status === 404) return null;
      if (r.status === 200) return JSON.parse(r.text);
    } catch {
      // Fall back to the anonymous answer.
    }
  }
  return soapGet(path);
}

export async function soapGet(path, fetchImpl = fetch) {
  const response = await fetchImpl(`${SOAP_API}${path}`, {
    headers: { "User-Agent": USER_AGENT, "X-User-Agent": USER_AGENT, Accept: "application/json" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`soap4me ${path.split("?")[0]} ${response.status}`);
  return response.json();
}

async function cached({ env, ctx, fresh }, key, ttl, load) {
  const stored = await env.DOCUMENTS?.get(key, { type: "json" }).catch(() => null);
  if (!fresh && stored && Date.now() - stored.fetchedAt < ttl(stored.value) * 1000) return stored.value;
  let value;
  try {
    value = await load();
  } catch (error) {
    if (stored?.value) return stored.value;
    throw error;
  }
  if (env.DOCUMENTS) {
    const write = env.DOCUMENTS.put(key, JSON.stringify({ fetchedAt: Date.now(), value }));
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  }
  return value;
}

function stripNulls(object) {
  return Object.fromEntries(Object.entries(object || {}).filter(([, v]) => v != null));
}

function int(value) {
  if (value == null || value === "") return null;
  const n = Number.parseInt(String(value), 10);
  return Number.isFinite(n) ? n : null;
}

function num(value) {
  if (value == null || value === "") return null;
  const n = Number(String(value).replace(",", "."));
  return Number.isFinite(n) && n > 0 ? n : null;
}

function text(value) {
  const s = value == null ? "" : String(value).trim();
  return s || null;
}

/** `tt0412142`, `412142` or `tt412142` → `tt0412142`; anything else null. */
export function imdbId(value) {
  const m = String(value || "").trim().match(/^(?:tt)?(\d{1,10})$/);
  if (!m || Number(m[1]) === 0) return null;
  return `tt${m[1].padStart(7, "0")}`;
}

function json(body, status, cache = "public, max-age=3600") {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": cache },
  });
}
