/**
 * Must ids and scores for our cards, from a cron of its own (Sasha, 2026-11-29: «давай бд также
 * напарсим»). Must has no TMDB / IMDb / Kinopoisk ids, so every card is matched by name once:
 * search on the Russian name (then the original one), one batch call for the hits, the best one
 * on type, year ±1 and name (a name match is required here), then the title itself for the
 * score and counters, and one call for the number of rates.
 *
 * Stored:
 *   must_fetch (kinopub_id → must_id, state found | missing | error, next_at) — the queue;
 *   must_title (Must's own row: score, rates, IMDb / RT it relays, watch / want / reviews);
 *   title_key `must` and title_score `must` under our title (linkTitles), so /v1/must and
 *   /v1/title answer from D1 without a live search.
 *
 * Pace: Workers Free allows 50 subrequests per invocation and the quarter-hour cron already
 * spends them, so this runs on its own trigger (MUST_CRON, every 5 minutes, off the quarter hours):
 * at most CALLS_PER_RUN calls, a PAUSE_MS gap between titles. ~8 titles a run, ~2300 a day.
 * A 403 / 429 from Must pauses the crawl for an hour. Found titles are read again after
 * REFRESH_DAYS, misses retried after MISS_DAYS (Must adds titles).
 */
import { ensureSchema, readState, writeState } from "./kinopoisk.js";
import { linkTitles, manualKeysOfKinopub } from "./titles.js";
import { must, normalize, pickProduct, SEARCH_HITS } from "./must.js";

export const MUST_CRON = "2-57/5 * * * *";
const TITLES_PER_RUN = 8;
const CALLS_PER_RUN = 44;
const PAUSE_MS = 400;
const REFRESH_DAYS = 30;
const MISS_DAYS = 60;
const ERROR_DAYS = 1;
const CURSOR_KEY = "must:cursor";
const PAUSE_KEY = "must:paused";
const LAST_KEY = "must:last";
const DAY = 86400 * 1000;

const SCHEMA = [
  `CREATE TABLE IF NOT EXISTS must_fetch (
     kinopub_id INTEGER PRIMARY KEY,
     must_id INTEGER,
     state TEXT NOT NULL,
     score INTEGER,
     attempts INTEGER NOT NULL DEFAULT 0,
     last_error TEXT,
     fetched_at TEXT,
     next_at TEXT
   )`,
  "CREATE INDEX IF NOT EXISTS must_fetch_next ON must_fetch(next_at)",
  "CREATE INDEX IF NOT EXISTS must_fetch_must ON must_fetch(must_id)",
  `CREATE TABLE IF NOT EXISTS must_title (
     id INTEGER PRIMARY KEY,
     type TEXT,
     title TEXT,
     year INTEGER,
     runtime INTEGER,
     rate REAL,
     votes INTEGER,
     imdb REAL,
     rotten_tomatoes REAL,
     watch_count INTEGER,
     want_count INTEGER,
     reviews_count INTEGER,
     fetched_at TEXT
   )`,
];

let schemaReady = null;
export async function ensureMustSchema(db) {
  await ensureSchema(db);
  if (!schemaReady) {
    schemaReady = db.batch(SCHEMA.map((sql) => db.prepare(sql))).catch((error) => { schemaReady = null; throw error; });
  }
  return schemaReady;
}
export function resetMustSchemaForTests() { schemaReady = null; }

class Budget extends Error {}
class Refused extends Error {}

export async function runMustCatalog(env, now = Date.now(), options = {}) {
  let report;
  try {
    report = await crawl(env, now, options);
  } catch (error) {
    report = { failed: error?.message || String(error) };
  }
  // The last run, for GET /v1/must/status (cron logs are not at hand).
  if (env?.CATALOG) {
    await writeState(env.CATALOG, LAST_KEY, JSON.stringify({ at: iso(now), ...summary(report) })).catch(() => {});
  }
  return report;
}

function summary(report) {
  if (!report.titles) return report;
  const states = {};
  for (const item of report.titles) states[item.state] = (states[item.state] || 0) + 1;
  return { ...report, titles: undefined, states, errors: report.titles.filter((t) => t.state === "error").slice(0, 3) };
}

/** GET /v1/must/status: what the crawl holds, and its last run. */
export async function mustStatus(env) {
  const db = env?.CATALOG;
  if (!db) return { error: "no CATALOG" };
  const last = await readState(db, LAST_KEY).catch(() => null);
  let counts = null;
  try {
    const { results } = await db.prepare("SELECT state, COUNT(*) AS n FROM must_fetch GROUP BY state").all();
    counts = Object.fromEntries((results || []).map((row) => [row.state, row.n]));
  } catch (error) {
    counts = { error: error?.message || String(error) };
  }
  // The latest matches beside our names, to check the matching by eye.
  const recent = await db.prepare(
    `SELECT f.kinopub_id, f.state, f.must_id, f.score, c.title_ru, c.title_original, c.year, m.title AS must_title,
            m.year AS must_year, m.rate, m.votes
       FROM must_fetch f LEFT JOIN c2_card c ON c.kinopub_id = f.kinopub_id LEFT JOIN must_title m ON m.id = f.must_id
      ORDER BY f.fetched_at DESC LIMIT 20`,
  ).all().then((answer) => answer.results || []).catch(() => []);
  return { counts, last: last ? JSON.parse(last) : null, paused: await readState(db, PAUSE_KEY).catch(() => null), recent };
}

async function crawl(env, now, { pause = sleep } = {}) {
  const db = env?.CATALOG;
  if (!db) return { skipped: "no CATALOG" };
  await ensureMustSchema(db);
  if (await readState(db, PAUSE_KEY)) return { skipped: "paused" };
  const meter = { calls: 0, max: CALLS_PER_RUN };
  const call = (path, options = {}) => {
    if (meter.calls >= meter.max) throw new Budget();
    meter.calls += 1;
    return must(env, path, options).catch((error) => {
      if (/ (403|429)$/.test(error.message)) throw new Refused(error.message);
      throw error;
    });
  };
  const queue = await nextCards(db, TITLES_PER_RUN, now);
  const report = { titles: [] };
  for (const [index, card] of queue.entries()) {
    if (index > 0) await pause(PAUSE_MS);
    try {
      report.titles.push({ kinopub_id: card.kinopub_id, ...(await collectCard(db, call, card, now)) });
    } catch (error) {
      if (error instanceof Budget) break;
      if (error instanceof Refused) {
        await writeState(db, PAUSE_KEY, error.message, 3600);
        report.paused = error.message;
        break;
      }
      await markError(db, card, error, now);
      report.titles.push({ kinopub_id: card.kinopub_id, state: "error", message: error?.message || String(error) });
    }
  }
  report.calls = meter.calls;
  return report;
}

/** New cards first (newest kino.pub id down, by cursor), then whatever is due again. */
async function nextCards(db, limit, now) {
  const columns = "c.kinopub_id, c.type, c.title_ru, c.title_original, c.year, c.runtime_min";
  const items = [];
  const cursor = await readState(db, CURSOR_KEY);
  if (cursor !== "done") {
    const below = /^\d+$/.test(cursor || "") ? Number(cursor) : Number.MAX_SAFE_INTEGER;
    const { results } = await db.prepare(
      `SELECT ${columns} FROM c2_card c
        WHERE c.kinopub_id < ? AND (c.title_ru IS NOT NULL OR c.title_original IS NOT NULL)
          AND NOT EXISTS (SELECT 1 FROM must_fetch f WHERE f.kinopub_id = c.kinopub_id)
        ORDER BY c.kinopub_id DESC LIMIT ?`,
    ).bind(below, limit).all();
    items.push(...(results || []));
    // A full pass done: new cards are picked up again a week later.
    if (items.length < limit) await writeState(db, CURSOR_KEY, "done", 7 * 86400);
    else await writeState(db, CURSOR_KEY, items[items.length - 1].kinopub_id);
  }
  if (items.length < limit) {
    const { results } = await db.prepare(
      `SELECT ${columns}, f.must_id, f.attempts FROM must_fetch f JOIN c2_card c ON c.kinopub_id = f.kinopub_id
        WHERE f.next_at <= ? ORDER BY f.next_at LIMIT ?`,
    ).bind(new Date(now).toISOString(), limit - items.length).all();
    items.push(...(results || []));
  }
  return items;
}

/** One card: match (unless the id is known), then the title, stored. */
export async function collectCard(db, call, card, now) {
  let id = card.must_id || null;
  let score = null;
  if (!id) {
    const match = await matchCard(call, card);
    if (!match) {
      await db.prepare(
        `INSERT INTO must_fetch (kinopub_id, must_id, state, attempts, fetched_at, next_at) VALUES (?, NULL, 'missing', 0, ?, ?)
         ON CONFLICT(kinopub_id) DO UPDATE SET state = 'missing', fetched_at = excluded.fetched_at, next_at = excluded.next_at`,
      ).bind(card.kinopub_id, iso(now), iso(now + MISS_DAYS * DAY)).run();
      return { state: "missing" };
    }
    ({ id, score } = match);
  }
  const product = await call(`/products/${id}`, { language: "ru" });
  if (!product?.id) {
    // The id is gone on Must: match again next time.
    await db.prepare("UPDATE must_fetch SET must_id = NULL, state = 'missing', next_at = ? WHERE kinopub_id = ?")
      .bind(iso(now), card.kinopub_id).run();
    return { state: "gone", must_id: id };
  }
  const rates = await call(`/products/${id}/watches?limit=1&offset=0&with_rates=true`).catch((error) => {
    if (error instanceof Budget || error instanceof Refused) throw error;
    return null;
  });
  const row = titleRow(product, rates);
  await db.batch([
    db.prepare(
      `INSERT OR REPLACE INTO must_title (id, type, title, year, runtime, rate, votes, imdb, rotten_tomatoes,
         watch_count, want_count, reviews_count, fetched_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).bind(row.id, row.type, row.title, row.year, row.runtime, row.rate, row.votes, row.imdb, row.rotten_tomatoes,
      row.watch_count, row.want_count, row.reviews_count, iso(now)),
    db.prepare(
      `INSERT INTO must_fetch (kinopub_id, must_id, state, score, attempts, fetched_at, next_at) VALUES (?, ?, 'found', ?, 0, ?, ?)
       ON CONFLICT(kinopub_id) DO UPDATE SET must_id = excluded.must_id, state = 'found',
         score = COALESCE(excluded.score, must_fetch.score), attempts = 0, last_error = NULL,
         fetched_at = excluded.fetched_at, next_at = excluded.next_at`,
    ).bind(card.kinopub_id, id, score, iso(now), iso(now + REFRESH_DAYS * DAY)),
  ]);
  await linkTitles(db, [{
    kind: row.type,
    keys: [
      { source: "kinopub", value: String(card.kinopub_id), method: "kinopub" },
      { source: "must", value: String(id), method: "search", confidence: score ? Math.min(1, score / 6) : 1 },
    ],
    scores: { must: row.rate == null ? null : { value: row.rate, votes: row.votes } },
  }]);
  return { state: "found", must_id: id, score, rate: row.rate, votes: row.votes };
}

/** Search the Russian name, then the original one; a name match is required. */
export async function matchCard(call, card) {
  const kind = card.type ? kindOf(card.type) : null;
  const names = [card.title_ru, card.title_original].map((name) => (name || "").trim()).filter(Boolean);
  const wanted = { type: kind, titles: names, year: card.year || null, runtime: card.runtime_min || null, requireName: true };
  const tried = new Set();
  for (const name of names) {
    if (tried.has(normalize(name))) continue;
    tried.add(normalize(name));
    const found = await call("/search", { method: "POST", body: { query: name.slice(0, 120), types: ["products"] } });
    const ids = (found?.products || []).slice(0, SEARCH_HITS);
    if (!ids.length) continue;
    const products = await call("/products", { method: "POST", body: { ids }, language: "ru" });
    const best = pickProduct(products || [], wanted, ids);
    if (best) return { id: best.id, score: best.score };
  }
  return null;
}

function kindOf(type) {
  if (["movie", "documovie", "3d", "concert"].includes(type)) return "movie";
  if (["serial", "docuserial", "tvshow"].includes(type)) return "show";
  return null;
}

export function titleRow(product, rates) {
  const detail = product.movie || product.show || {};
  const rate = product.rate || {};
  return {
    id: product.id,
    type: product.type || null,
    title: product.title || null,
    year: Number(String(product.release_date || "").slice(0, 4)) || null,
    runtime: product.runtime ? Math.round(product.runtime / 60) : null,
    rate: typeof rate.mustapp === "number" ? Math.round(rate.mustapp * 100) / 100 : null,
    votes: typeof rates?.total === "number" ? rates.total : null,
    imdb: rate.imdb ?? null,
    rotten_tomatoes: rate.rotten_tomatoes ?? null,
    watch_count: detail.watch_count ?? null,
    want_count: detail.want_count ?? null,
    reviews_count: detail.reviews_count ?? null,
  };
}

async function markError(db, card, error, now) {
  const attempts = (card.attempts || 0) + 1;
  await db.prepare(
    `INSERT INTO must_fetch (kinopub_id, must_id, state, attempts, last_error, fetched_at, next_at)
       VALUES (?, ?, 'error', ?, ?, ?, ?)
     ON CONFLICT(kinopub_id) DO UPDATE SET state = 'error', attempts = excluded.attempts,
       last_error = excluded.last_error, next_at = excluded.next_at`,
  ).bind(card.kinopub_id, card.must_id || null, attempts, String(error?.message || error).slice(0, 300), iso(now),
    iso(now + ERROR_DAYS * DAY * Math.min(attempts, 7))).run().catch(() => {});
}

/** The stored Must id for a kino.pub id or an IMDb id, or `missing`, or null (not crawled). */
export async function storedMustId(db, { kinopub, imdb }) {
  if (!db) return null;
  try {
    if (kinopub) {
      // A Must id set by hand in Title IDs wins over the name match.
      const manual = await manualKeysOfKinopub(db, kinopub);
      if (/^\d+$/.test(manual.must || "")) return { id: Number(manual.must) };
      const row = await db.prepare("SELECT must_id, state FROM must_fetch WHERE kinopub_id = ?").bind(Number(kinopub)).first();
      if (row?.state === "found" && row.must_id) return { id: Number(row.must_id) };
      if (row?.state === "missing") return { missing: true };
    }
    if (imdb) {
      const row = await db.prepare(
        `SELECT m.value FROM title_key i JOIN title_key m ON m.title_id = i.title_id AND m.source = 'must'
          WHERE i.source = 'imdb' AND i.value = ? LIMIT 1`,
      ).bind(imdb).first();
      if (row?.value) return { id: Number(row.value) };
    }
  } catch {
    // Tables not there yet (the cron has not run): live search.
  }
  return null;
}

const iso = (ms) => new Date(ms).toISOString();
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
