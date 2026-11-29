/**
 * Kinopoisk into D1, on the worker (Sasha 2026-11-29: "чтоб все у нас таки сохранялось
 * там и информация и картинки"). Replaces the daily crawler on the Mac
 * (tools/kinopoisk-metadata/bulk_films.py), which only ever queued movies and
 * serials from 2000 on and never retried a failed id.
 *
 * Per title, kinopoiskapiunofficial.tech `/api/v2.2/films/{id}` (+ `/seasons` for a
 * series), with KINOPOISK_API_KEY then KINOPOISK_UNOFFICIAL_API_KEY (500 a day each).
 *
 *   kp_raw        the answer, untouched — re-derive later without spending quota
 *   kp_fetch      one row per Kinopoisk id: done | miss (404) | error (retried later)
 *   c2_card       empty columns filled (never overwrites); Kinopoisk's own scores fresh
 *   c2_image      Kinopoisk poster / cover / logo links, when that URL is not there yet
 *   c2_episode    Russian episode names where TMDB had none
 *   title_ids     one row per external id (imdb, kinopoisk, tvmaze, mal, douban, …)
 *   title_ratings one row per score source
 *
 * Who asks:
 *   - opening a title (`/v2/title/by/kinopub/{id}`) whose card has a Kinopoisk id and
 *     no kp_fetch row: fetched behind the response;
 *   - the scheduled run (wrangler.toml [triggers]): a few titles every 15 minutes,
 *     newest kino.pub ids first, until the keys are spent for the day; then errors
 *     whose retry time has come; then `title_ids` backfill from c2_card columns.
 *
 * Writes never replace a value someone chose: ids with method "manual" are kept, card
 * columns are only filled when empty.
 */

const KP_API = "https://kinopoiskapiunofficial.tech/api/v2.2/films";
const TIMEOUT_MS = 10000;
const SERIES_TYPES = new Set(["TV_SERIES", "MINI_SERIES", "TV_SHOW"]);
const RETRY_HOURS = [6, 24, 72, 24 * 7];
// Per scheduled run. Each title is 1–2 calls; free Workers allow 50 subrequests.
export const SCHEDULED_TITLES = 8;
const BACKFILL_CARDS = 500;
// Scheduled titles per UTC day (~1.2 calls each): leaves part of the 2×500 calls
// for titles opened in the app and the live-ratings fallback (src/ratings.js).
export const SCHEDULED_DAILY_TITLES = 350;
const SPENT_KEY = "kp:spent";
const CURSOR_KEY = "kp:cursor";
const BACKFILL_KEY = "kp:ids-backfill";

export const SCHEMA = [
  `CREATE TABLE IF NOT EXISTS title_ids (
     kinopub_id INTEGER NOT NULL,
     source TEXT NOT NULL,
     value TEXT NOT NULL,
     method TEXT,
     confidence REAL,
     updated_at TEXT,
     PRIMARY KEY (kinopub_id, source)
   )`,
  "CREATE INDEX IF NOT EXISTS title_ids_lookup ON title_ids(source, value)",
  `CREATE TABLE IF NOT EXISTS title_ratings (
     kinopub_id INTEGER NOT NULL,
     source TEXT NOT NULL,
     value REAL,
     votes INTEGER,
     updated_at TEXT,
     PRIMARY KEY (kinopub_id, source)
   )`,
  `CREATE TABLE IF NOT EXISTS kp_raw (
     kinopoisk_id INTEGER NOT NULL,
     endpoint TEXT NOT NULL,
     status INTEGER,
     body TEXT,
     fetched_at TEXT NOT NULL,
     PRIMARY KEY (kinopoisk_id, endpoint)
   )`,
  `CREATE TABLE IF NOT EXISTS kp_fetch (
     kinopoisk_id INTEGER PRIMARY KEY,
     kinopub_id INTEGER,
     state TEXT NOT NULL,
     attempts INTEGER NOT NULL DEFAULT 0,
     last_error TEXT,
     next_at TEXT,
     fetched_at TEXT
   )`,
  "CREATE INDEX IF NOT EXISTS kp_fetch_retry ON kp_fetch(state, next_at)",
  // Run state (cursor, backfill position, keys spent) in D1, not KV: KV has a daily write cap.
  `CREATE TABLE IF NOT EXISTS worker_state (
     key TEXT PRIMARY KEY,
     value TEXT,
     expires_at TEXT
   )`,
  // upload_card2.py drops c2_card with its indexes; recreated here.
  "CREATE INDEX IF NOT EXISTS c2_card_kinopoisk ON c2_card(kinopoisk_id)",
];

let schemaReady = null;

export async function ensureSchema(db) {
  if (!schemaReady) {
    schemaReady = db.batch(SCHEMA.map((sql) => db.prepare(sql))).catch((error) => {
      schemaReady = null;
      throw error;
    });
  }
  return schemaReady;
}

/** Tests only. */
export function resetSchemaForTests() { schemaReady = null; }

export class QuotaSpent extends Error {
  constructor() { super("kinopoisk keys spent"); this.name = "QuotaSpent"; }
}

function apiKeys(env) {
  return [...new Set([env.KINOPOISK_API_KEY, env.KINOPOISK_UNOFFICIAL_API_KEY].filter(Boolean))];
}

/** `{ status, body }`; 404 is an answer. Throws QuotaSpent when every key is refused. */
export async function kpGet(env, path) {
  const keys = apiKeys(env);
  if (!keys.length) throw new Error("no kinopoisk key");
  for (const key of keys) {
    const response = await fetch(`${KP_API}${path}`, {
      headers: { "X-API-KEY": key, Accept: "application/json" },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if ([401, 402, 403, 429].includes(response.status)) continue;
    if (response.status === 404) return { status: 404, body: null };
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    return { status: response.status, body: await response.text() };
  }
  throw new QuotaSpent();
}

const nowISO = () => new Date().toISOString();

function number(value) {
  const n = Number(value);
  return value != null && value !== "" && Number.isFinite(n) && n > 0 ? n : null;
}

function text(value) {
  const s = typeof value === "string" ? value.trim() : "";
  return s || null;
}

export function ageLimit(raw) {
  const match = /^age(\d{1,2})$/.exec(String(raw || ""));
  return match ? Number(match[1]) : null;
}

function httpsURL(raw) {
  const s = text(raw);
  if (!s) return null;
  try {
    const url = new URL(s);
    return url.protocol === "https:" || url.protocol === "http:" ? url.toString().replace(/^http:/, "https:") : null;
  } catch {
    return null;
  }
}

/** The film answer, as rows. Pure, so tests read it without D1. */
export function filmFacts(film) {
  const countries = (film.countries || []).map((item) => text(item?.country)).filter(Boolean);
  const score = (value, votes) => (number(value) ? { value: number(value), votes: number(votes) } : null);
  return {
    card: {
      title_ru: text(film.nameRu),
      title_original: text(film.nameOriginal) || text(film.nameEn),
      year: number(film.year),
      runtime_min: number(film.filmLength),
      countries: countries.length ? countries.join(", ") : null,
      short_ru: text(film.shortDescription),
      slogan: text(film.slogan),
      synopsis_ru: text(film.description),
      imdb_id: /^tt\d+$/.test(film.imdbId || "") ? film.imdbId : null,
      kinopoisk_hd_id: text(film.kinopoiskHDId),
      rating_mpaa: text(film.ratingMpaa),
      rating_age_ru: ageLimit(film.ratingAgeLimits),
      reviews_count: number(film.reviewsCount),
      poster_ru: httpsURL(film.posterUrl),
      cover_ru: httpsURL(film.coverUrl),
      logo_ru: httpsURL(film.logoUrl),
    },
    ratings: {
      kinopoisk: score(film.ratingKinopoisk, film.ratingKinopoiskVoteCount),
      imdb: score(film.ratingImdb, film.ratingImdbVoteCount),
      kinopoisk_film_critics: score(film.ratingFilmCritics, film.ratingFilmCriticsVoteCount),
      kinopoisk_rf_critics: score(film.ratingRfCritics, film.ratingRfCriticsVoteCount),
      kinopoisk_await: score(film.ratingAwait, film.ratingAwaitCount),
      kinopoisk_good_review: score(film.ratingGoodReview, film.ratingGoodReviewVoteCount),
    },
    ids: {
      imdb: /^tt\d+$/.test(film.imdbId || "") ? film.imdbId : null,
      kinopoisk_hd: text(film.kinopoiskHDId),
    },
    images: [
      { kind: "poster", url: httpsURL(film.posterUrl) },
      { kind: "cover", url: httpsURL(film.coverUrl) },
      { kind: "logo", url: httpsURL(film.logoUrl) },
    ].filter((image) => image.url),
    series: Boolean(film.serial) || SERIES_TYPES.has(film.type),
  };
}

/** `/seasons` → `[{ season, number, name_ru }]`. */
export function episodeNames(body) {
  const rows = [];
  for (const season of body?.items || []) {
    for (const episode of season?.episodes || []) {
      const name = text(episode?.nameRu);
      if (name && Number.isInteger(episode.seasonNumber) && Number.isInteger(episode.episodeNumber)) {
        rows.push({ season: episode.seasonNumber, number: episode.episodeNumber, name_ru: name });
      }
    }
  }
  return rows;
}

function cardUpdate(db, kinopubId, kinopoiskId, facts) {
  const c = facts.card;
  const r = facts.ratings;
  const fill = ["title_ru", "title_original", "year", "runtime_min", "countries", "short_ru", "slogan",
    "synopsis_ru", "imdb_id", "kinopoisk_hd_id", "rating_mpaa", "rating_age_ru", "poster_ru", "cover_ru", "logo_ru"];
  const fresh = [
    ["kinopoisk", r.kinopoisk?.value], ["kinopoisk_votes", r.kinopoisk?.votes],
    ["film_critics", r.kinopoisk_film_critics?.value], ["film_critics_votes", r.kinopoisk_film_critics?.votes],
    ["rf_critics", r.kinopoisk_rf_critics?.value], ["rf_critics_votes", r.kinopoisk_rf_critics?.votes],
    ["rating_await", r.kinopoisk_await?.value], ["rating_await_count", r.kinopoisk_await?.votes],
    ["good_review", r.kinopoisk_good_review?.value], ["good_review_votes", r.kinopoisk_good_review?.votes],
    ["reviews_count", c.reviews_count],
  ];
  // IMDb's own numbers come from IMDb; Kinopoisk's copy only fills a gap.
  const gapOnly = [["imdb", r.imdb?.value], ["imdb_votes", r.imdb?.votes]];
  const sets = [
    ...fill.map((column) => `${column} = COALESCE(${column}, ?)`),
    ...gapOnly.map(([column]) => `${column} = COALESCE(${column}, ?)`),
    ...fresh.map(([column]) => `${column} = COALESCE(?, ${column})`),
  ];
  return db.prepare(
    `UPDATE c2_card SET kinopoisk_id = CASE WHEN kinopoisk_id IS NULL OR kinopoisk_id = '' THEN ? ELSE kinopoisk_id END, ${sets.join(", ")}
      WHERE kinopub_id = ? AND (kinopoisk_id IS NULL OR kinopoisk_id = '' OR kinopoisk_id = ?)`,
  ).bind(
    String(kinopoiskId),
    ...fill.map((column) => c[column] ?? null),
    ...gapOnly.map(([, value]) => value ?? null),
    ...fresh.map(([, value]) => value ?? null),
    kinopubId, String(kinopoiskId),
  );
}

/** One external id. The first value stays; only a manual one replaces it, and nothing replaces a manual one. */
export function idStatement(db, kinopubId, source, value, method, confidence = 1) {
  return db.prepare(
    `INSERT INTO title_ids (kinopub_id, source, value, method, confidence, updated_at)
     VALUES (?, ?, ?, ?, ?, ?)
     ON CONFLICT(kinopub_id, source) DO UPDATE SET
       value = excluded.value, method = excluded.method,
       confidence = excluded.confidence, updated_at = excluded.updated_at
     WHERE title_ids.method IS NOT 'manual' AND excluded.method = 'manual'`,
  ).bind(kinopubId, source, String(value), method, confidence, nowISO());
}

function ratingStatement(db, kinopubId, source, score, at) {
  return db.prepare(
    `INSERT INTO title_ratings (kinopub_id, source, value, votes, updated_at) VALUES (?, ?, ?, ?, ?)
     ON CONFLICT(kinopub_id, source) DO UPDATE SET
       value = excluded.value, votes = excluded.votes, updated_at = excluded.updated_at`,
  ).bind(kinopubId, source, score.value, score.votes ?? null, at);
}

function fetchState(db, kinopoiskId, kinopubId, state, error = null, attempts = 0) {
  const at = nowISO();
  const hours = RETRY_HOURS[Math.min(attempts, RETRY_HOURS.length - 1)];
  const nextAt = state === "error" ? new Date(Date.now() + hours * 3600 * 1000).toISOString() : null;
  return db.prepare(
    `INSERT INTO kp_fetch (kinopoisk_id, kinopub_id, state, attempts, last_error, next_at, fetched_at)
     VALUES (?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(kinopoisk_id) DO UPDATE SET
       kinopub_id = excluded.kinopub_id, state = excluded.state, attempts = excluded.attempts,
       last_error = excluded.last_error, next_at = excluded.next_at, fetched_at = excluded.fetched_at`,
  ).bind(kinopoiskId, kinopubId, state, attempts, error, nextAt, at);
}

/**
 * Fetches and stores one title. `{ state }`: done | miss | error | spent.
 * QuotaSpent is not an attempt: the id stays as it was for the next run.
 */
export async function collectTitle(env, kinopubId, kinopoiskId, { attempts = 0 } = {}) {
  const db = env.CATALOG;
  const kp = Number(kinopoiskId);
  const pub = Number(kinopubId);
  if (!db || !Number.isInteger(kp) || kp <= 0) return { state: "skipped" };
  await ensureSchema(db);
  let details;
  try {
    details = await kpGet(env, `/${kp}`);
  } catch (error) {
    if (error instanceof QuotaSpent) {
      await markSpent(env);
      return { state: "spent" };
    }
    await fetchState(db, kp, pub, "error", String(error?.message || error), attempts + 1).run();
    return { state: "error" };
  }
  const at = nowISO();
  if (details.status === 404) {
    await db.batch([
      db.prepare(
        `INSERT OR REPLACE INTO kp_raw (kinopoisk_id, endpoint, status, body, fetched_at) VALUES (?, 'details', 404, NULL, ?)`,
      ).bind(kp, at),
      fetchState(db, kp, pub, "miss"),
    ]);
    return { state: "miss" };
  }

  let film;
  try {
    film = JSON.parse(details.body);
  } catch {
    await fetchState(db, kp, pub, "error", "bad json", attempts + 1).run();
    return { state: "error" };
  }
  const facts = filmFacts(film);

  let seasons = null;
  if (facts.series) {
    try {
      const answer = await kpGet(env, `/${kp}/seasons`);
      if (answer.status !== 404) seasons = answer.body;
    } catch (error) {
      if (error instanceof QuotaSpent) await markSpent(env);
      // The film is stored either way; seasons come with the next refresh.
    }
  }

  const statements = [
    db.prepare(
      `INSERT OR REPLACE INTO kp_raw (kinopoisk_id, endpoint, status, body, fetched_at) VALUES (?, 'details', ?, ?, ?)`,
    ).bind(kp, details.status, details.body, at),
    cardUpdate(db, pub, kp, facts),
    idStatement(db, pub, "kinopoisk", kp, "kinopoisk"),
  ];
  if (facts.ids.imdb) statements.push(idStatement(db, pub, "imdb", facts.ids.imdb, "kinopoisk", 0.9));
  if (facts.ids.kinopoisk_hd) statements.push(idStatement(db, pub, "kinopoisk_hd", facts.ids.kinopoisk_hd, "kinopoisk"));
  for (const [source, score] of Object.entries(facts.ratings)) {
    if (score) statements.push(ratingStatement(db, pub, source, score, at));
  }
  for (const image of facts.images) {
    statements.push(db.prepare(
      `INSERT INTO c2_image (kinopub_id, kind, lang, url, source)
       SELECT ?, ?, 'ru', ?, 'kinopoisk'
        WHERE NOT EXISTS (SELECT 1 FROM c2_image WHERE kinopub_id = ? AND kind = ? AND url = ?)`,
    ).bind(pub, image.kind, image.url, pub, image.kind, image.url));
  }
  if (seasons) {
    statements.push(db.prepare(
      `INSERT OR REPLACE INTO kp_raw (kinopoisk_id, endpoint, status, body, fetched_at) VALUES (?, 'seasons', 200, ?, ?)`,
    ).bind(kp, seasons, at));
    let parsed = null;
    try { parsed = JSON.parse(seasons); } catch { /* raw kept */ }
    for (const row of episodeNames(parsed)) {
      statements.push(db.prepare(
        `UPDATE c2_episode SET name_ru = ? WHERE kinopub_id = ? AND season = ? AND number = ?
           AND (name_ru IS NULL OR name_ru = '')`,
      ).bind(row.name_ru, pub, row.season, row.number));
    }
  }
  statements.push(fetchState(db, kp, pub, "done"));
  await runBatch(db, statements);
  return { state: "done", series: facts.series };
}

async function runBatch(db, statements) {
  for (let index = 0; index < statements.length; index += 50) {
    await db.batch(statements.slice(index, index + 50));
  }
}

export async function readState(db, key) {
  const row = await db.prepare("SELECT value, expires_at FROM worker_state WHERE key = ?").bind(key).first();
  if (!row || (row.expires_at && row.expires_at <= nowISO())) return null;
  return row.value;
}

export async function writeState(db, key, value, ttlSeconds = null) {
  const expires = ttlSeconds ? new Date(Date.now() + ttlSeconds * 1000).toISOString() : null;
  await db.prepare(
    "INSERT OR REPLACE INTO worker_state (key, value, expires_at) VALUES (?, ?, ?)",
  ).bind(key, String(value), expires).run();
}

// Both keys refused: nobody asks Kinopoisk for an hour.
async function markSpent(env) {
  try { await writeState(env.CATALOG, SPENT_KEY, nowISO(), 3600); } catch { /* next run tries again */ }
}

async function spent(env) {
  try { return Boolean(await readState(env.CATALOG, SPENT_KEY)); } catch { return false; }
}

/**
 * After a card answered: a title with a Kinopoisk id and nothing fetched yet is
 * fetched behind the response. Cheap when known (one indexed read).
 */
export async function collectIfMissing(env, kinopubId, kinopoiskId) {
  const db = env?.CATALOG;
  const kp = Number(kinopoiskId);
  if (!db || !apiKeys(env).length || !Number.isInteger(kp) || kp <= 0) return null;
  await ensureSchema(db);
  const known = await db.prepare(
    "SELECT state, attempts, next_at FROM kp_fetch WHERE kinopoisk_id = ?",
  ).bind(kp).first();
  if (known && (known.state !== "error" || (known.next_at && known.next_at > nowISO()))) return null;
  if (await spent(env)) return null;
  return collectTitle(env, kinopubId, kp, { attempts: known?.attempts || 0 });
}

/**
 * Scheduled run: `title_ids` backfill step, then up to SCHEDULED_TITLES titles.
 * Order: cards never fetched, newest kino.pub id first (a cursor in D1 walks down
 * c2_card so each run reads a few rows, not the table); then errors that are due.
 */
export async function scheduledRun(env, scheduledTime = Date.now()) {
  const db = env?.CATALOG;
  if (!db) return { skipped: "no CATALOG" };
  await ensureSchema(db);
  // Backfill once an hour (the first quarter): ~2.5k id rows, well under D1's daily write budget.
  const backfill = new Date(scheduledTime).getUTCMinutes() < 15;
  const report = { backfilled: backfill ? await backfillIds(env) : 0, titles: [] };
  if (!apiKeys(env).length) return { ...report, skipped: "no kinopoisk key" };
  if (await spent(env)) return { ...report, skipped: "spent" };

  const dayKey = `kp:scheduled:${new Date(scheduledTime).toISOString().slice(0, 10)}`;
  const today = Number(await readState(db, dayKey)) || 0;
  const room = Math.min(SCHEDULED_TITLES, SCHEDULED_DAILY_TITLES - today);
  if (room <= 0) return { ...report, skipped: "daily share used" };

  const queue = await nextTitles(env, room);
  for (const item of queue) {
    const result = await collectTitle(env, item.kinopub_id, item.kinopoisk_id, { attempts: item.attempts || 0 });
    report.titles.push({ kinopub_id: item.kinopub_id, kinopoisk_id: Number(item.kinopoisk_id), ...result });
    if (result.state === "spent") break;
  }
  const asked = report.titles.filter((item) => item.state !== "spent").length;
  if (asked) await writeState(db, dayKey, today + asked, 2 * 86400);
  return report;
}

async function nextTitles(env, limit) {
  const db = env.CATALOG;
  const items = [];
  const cursor = await readState(db, CURSOR_KEY);
  // A full pass done: start again from the top a week later, for new titles.
  const below = cursor && /^\d+$/.test(cursor) ? Number(cursor) : Number.MAX_SAFE_INTEGER;
  if (cursor !== "done") {
    const { results } = await db.prepare(
      `SELECT c.kinopub_id, c.kinopoisk_id FROM c2_card c
        WHERE c.kinopub_id < ? AND c.kinopoisk_id IS NOT NULL AND c.kinopoisk_id <> ''
          AND NOT EXISTS (SELECT 1 FROM kp_fetch f WHERE f.kinopoisk_id = CAST(c.kinopoisk_id AS INTEGER))
        ORDER BY c.kinopub_id DESC LIMIT ?`,
    ).bind(below, limit).all();
    items.push(...(results || []));
    const last = items.length ? items[items.length - 1].kinopub_id : null;
    if (items.length < limit) await writeState(db, CURSOR_KEY, "done", 7 * 86400);
    else if (last != null) await writeState(db, CURSOR_KEY, last);
  }
  if (items.length < limit) {
    const { results } = await db.prepare(
      `SELECT kinopub_id, kinopoisk_id, attempts FROM kp_fetch
        WHERE state = 'error' AND next_at <= ? ORDER BY next_at LIMIT ?`,
    ).bind(nowISO(), limit - items.length).all();
    items.push(...(results || []).filter((row) => row.kinopub_id != null));
  }
  return items;
}

// c2_card id columns → title_ids, a slice per run (D1 counts every row written).
const CARD_ID_COLUMNS = [
  ["imdb", "imdb_id"], ["tmdb", "tmdb_id"], ["tvdb", "tvdb_id"], ["kinopoisk", "kinopoisk_id"],
  ["kinopoisk_hd", "kinopoisk_hd_id"], ["tvoe", "tvoe_id"], ["wikidata", "wikidata_id"], ["myshows", "myshows_id"],
];

export async function backfillIds(env, size = BACKFILL_CARDS) {
  const db = env.CATALOG;
  const stored = await readState(db, BACKFILL_KEY);
  if (stored === "done") return 0;
  const from = Number(stored) || 0;
  const range = await db.prepare(
    "SELECT MAX(kinopub_id) AS top FROM (SELECT kinopub_id FROM c2_card WHERE kinopub_id > ? ORDER BY kinopub_id LIMIT ?)",
  ).bind(from, size).first();
  const top = range?.top;
  if (top == null) {
    await writeState(db, BACKFILL_KEY, "done");
    return 0;
  }
  const at = nowISO();
  await db.batch(CARD_ID_COLUMNS.map(([source, column]) => db.prepare(
    `INSERT OR IGNORE INTO title_ids (kinopub_id, source, value, method, confidence, updated_at)
     SELECT kinopub_id, ?, ${column}, 'card', 1, ? FROM c2_card
      WHERE kinopub_id > ? AND kinopub_id <= ? AND ${column} IS NOT NULL AND ${column} <> ''`,
  ).bind(source, at, from, top)));
  await writeState(db, BACKFILL_KEY, top);
  return top - from;
}
