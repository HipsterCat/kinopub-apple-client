/**
 * TVOE's catalogue into D1, from the cron (Sasha, 2026-11-29: «твое постоянно растет как и
 * кинопаб так что надо периодически их опрашивать»).
 *
 * tvoe.live answers Russian, non-datacenter addresses only, so every request goes through
 * RU_PROXY (src/ruproxy.js). api.tvoe.live is not used: it answers 403 without a browser
 * User-Agent, and the worker does not pose as a browser. The site itself is enough:
 *   - once a day `https://tvoe.live/sitemap.xml` (one request, ~2 MB): every title is a
 *     `/p/{slug}` there (4678 on 2026-11-29, the same set as the API); the rest are filter pages;
 *   - for a slug we do not know, `/_next/data/{buildId}/p/{slug}.json` (`pageProps.data`: _id,
 *     name, origName, dateReleased, categoryAlias), a few per run; a removed title is 404.
 * Pages are only by slug (`/p/{slug}`), never by id, so c2_card.tvoe_alias follows tvoe_title.
 *
 * The same page data is the full card (persons, videos, descriptions): kept in tvoe_detail, trimmed
 * (no user reviews, slim episodes), and refreshed after DETAIL_MAX_AGE_DAYS; our cards' titles first.
 */
import { hasRuProxy, ruFetch } from "./ruproxy.js";

const SITE = "https://tvoe.live";
const STATE_KEY = "tvoe:catalog";
const SITEMAP_EVERY_MS = 22 * 3600 * 1000;
const RESOLVE_PER_RUN = 12;
// Full cards: ~20 a run is ~1900 a day, the catalogue in under three days, then new and stale ones.
const DETAIL_PER_RUN = 20;
const DETAIL_MAX_AGE_DAYS = 30;
const VIDEO_KEYS = ["_id", "nameForUser", "duration", "thumbnail", "releaseDate", "published", "creditsStartTime", "audio"];
const PAUSE_MS = 1500;
const RETRY_AFTER_MS = 24 * 3600 * 1000;
// D1 binds at most 100 values a statement.
const ROWS_PER_INSERT = 50;

const SCHEMA = [
  `CREATE TABLE IF NOT EXISTS tvoe_title (
    id TEXT PRIMARY KEY,
    alias TEXT NOT NULL UNIQUE,
    category TEXT,
    name TEXT,
    orig_name TEXT,
    year INTEGER,
    found_at TEXT,
    seen_at TEXT,
    detail_at TEXT
  )`,
  `CREATE TABLE IF NOT EXISTS tvoe_detail (
    id TEXT PRIMARY KEY,
    data TEXT NOT NULL,
    fetched_at TEXT NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS tvoe_slug (
    alias TEXT PRIMARY KEY,
    id TEXT,
    status INTEGER,
    checked_at TEXT,
    seen_at TEXT
  )`,
  // c2_card has no index on tvoe_id: every join from TVOE scanned 54k rows and D1 reset
  // ("exceeded its CPU time limit", first cron run 2026-11-29).
  "CREATE INDEX IF NOT EXISTS c2_card_tvoe ON c2_card(tvoe_id)",
];

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export async function ensureTvoeSchema(db) {
  await db.batch(SCHEMA.map((sql) => db.prepare(sql)));
}

/** `/p/{slug}` pages from the sitemap; filter pages (/filmy/…, /serialy/…) are left out. Exported for tests. */
export function sitemapSlugs(xml) {
  const out = new Set();
  for (const match of String(xml).matchAll(/<loc>\s*https:\/\/tvoe\.live\/p\/([^/<?#\s]+)\/?\s*<\/loc>/g)) {
    out.add(decodeURIComponent(match[1]));
  }
  return [...out];
}

/** `pageProps.data` of a title page → a tvoe_title row. Exported for tests. */
export function titleRow(alias, body) {
  const data = body?.pageProps?.data;
  if (!data?._id || !/^[0-9a-f]{24}$/.test(data._id)) return null;
  const category = { films: "filmy", serials: "serialy" }[data.categoryAlias] || data.categoryAlias || null;
  const year = Number(String(data.dateReleased || "").slice(0, 4)) || null;
  return { id: data._id, alias, category, name: data.name || null, orig_name: data.origName || null, year };
}

/** The page's data without user reviews and with slim videos. Exported for tests. */
export function trimDetail(data) {
  const { reviews, ...rest } = data || {};
  const slim = (v) => Object.fromEntries(VIDEO_KEYS.filter((k) => k in (v || {})).map((k) => [k, v[k]]));
  const videos = rest.videos || {};
  return {
    ...rest,
    reviewsCount: reviews?.totalSize ?? null,
    videos: {
      trailers: (videos.trailers || []).map(slim),
      seasons: (videos.seasons || []).map((season) => (season || []).map(slim)),
      ...(videos.movie && typeof videos.movie === "object" ? { movie: slim(videos.movie) } : {}),
    },
  };
}

/**
 * One cron run. The sitemap at most once in SITEMAP_EVERY_MS; then up to RESOLVE_PER_RUN unknown
 * slugs. `fetcher` is ruFetch, swapped in tests.
 */
export async function runTvoeCatalog(env, now = Date.now(), { fetcher = ruFetch, pause = sleep } = {}) {
  const db = env?.CATALOG;
  if (!db) return { skipped: "no CATALOG" };
  if (!hasRuProxy(env)) return { skipped: "no RU_PROXY" };
  await ensureTvoeSchema(db);
  const state = (await env.DOCUMENTS?.get(STATE_KEY, { type: "json" }).catch(() => null)) || {};
  const report = {};
  const stamp = new Date(now).toISOString();

  if (!state.sitemapAt || now - state.sitemapAt > SITEMAP_EVERY_MS) {
    const response = await fetcher(env, `${SITE}/sitemap.xml`);
    if (!response.ok) return { ...report, sitemap: response.status };
    const slugs = sitemapSlugs(await response.text());
    if (slugs.length < 100) return { ...report, sitemap: `only ${slugs.length} slugs` };
    await storeSlugs(db, slugs, stamp);
    report.sitemap = slugs.length;
    state.sitemapAt = now;
  }

  const retryBefore = new Date(now - RETRY_AFTER_MS).toISOString();
  const queue = (await db.prepare(
    `SELECT alias FROM tvoe_slug
      WHERE (status IS NULL OR (status NOT IN (200, 404) AND checked_at < ?))
        AND alias NOT IN (SELECT alias FROM tvoe_title)
      ORDER BY seen_at DESC LIMIT ?`,
  ).bind(retryBefore, RESOLVE_PER_RUN).all()).results.map((row) => row.alias);

  if (queue.length) {
    report.resolved = [];
    for (const [index, alias] of queue.entries()) {
      if (index > 0) await pause(PAUSE_MS);
      report.resolved.push(await resolveSlug(env, db, state, alias, stamp, fetcher));
    }
  }
  const room = DETAIL_PER_RUN - (report.resolved?.length || 0);
  if (room > 0) {
    const stale = new Date(now - DETAIL_MAX_AGE_DAYS * 86400 * 1000).toISOString();
    const titles = (await db.prepare(
      `SELECT t.id, t.alias FROM tvoe_title t
        WHERE t.detail_at IS NULL OR t.detail_at < ?
        ORDER BY EXISTS (SELECT 1 FROM c2_card c WHERE c.tvoe_id = t.id) DESC, t.detail_at IS NOT NULL, t.detail_at
        LIMIT ?`,
    ).bind(stale, room).all()).results;
    if (titles.length) report.details = [];
    for (const [index, title] of titles.entries()) {
      if (index > 0 || report.resolved?.length) await pause(PAUSE_MS);
      report.details.push(await refreshDetail(env, db, state, title, stamp, fetcher));
    }
  }
  delete state.buildReread;
  await env.DOCUMENTS?.put(STATE_KEY, JSON.stringify(state)).catch(() => {});
  return report;
}

async function storeSlugs(db, slugs, stamp) {
  const statements = [];
  for (let i = 0; i < slugs.length; i += ROWS_PER_INSERT) {
    const part = slugs.slice(i, i + ROWS_PER_INSERT);
    statements.push(db.prepare(
      `INSERT INTO tvoe_slug (alias, seen_at) VALUES ${part.map(() => "(?, ?)").join(", ")}
       ON CONFLICT(alias) DO UPDATE SET seen_at = excluded.seen_at`,
    ).bind(...part.flatMap((alias) => [alias, stamp])));
  }
  // Slugs whose title we already hold (seeded from the API or resolved before) need no request.
  statements.push(db.prepare(
    `UPDATE tvoe_slug SET id = (SELECT id FROM tvoe_title t WHERE t.alias = tvoe_slug.alias), status = 200,
            checked_at = ?
      WHERE id IS NULL AND alias IN (SELECT alias FROM tvoe_title)`,
  ).bind(stamp));
  statements.push(db.prepare(
    "UPDATE tvoe_title SET seen_at = ? WHERE alias IN (SELECT alias FROM tvoe_slug WHERE seen_at = ?)",
  ).bind(stamp, stamp));
  // Our cards follow TVOE's slug for their tvoe_id.
  statements.push(db.prepare(
    `UPDATE c2_card SET tvoe_alias = (SELECT alias FROM tvoe_title t WHERE t.id = c2_card.tvoe_id)
      WHERE tvoe_id IN (SELECT id FROM tvoe_title)
        AND tvoe_alias IS NOT (SELECT alias FROM tvoe_title t WHERE t.id = c2_card.tvoe_id)`,
  ));
  for (let i = 0; i < statements.length; i += 40) await db.batch(statements.slice(i, i + 40));
}

/** Next's build id, from a page's __NEXT_DATA__; read again at most once a run. */
async function buildId(env, state, fetcher, fresh = false) {
  if (state.buildId && !(fresh && !state.buildReread)) return state.buildId;
  if (fresh) state.buildReread = true;
  let status = 0;
  for (const page of ["/", "/filmy"]) {
    const response = await fetcher(env, `${SITE}${page}`);
    status = response.status;
    const id = (await response.text()).match(/"buildId":"([^"]+)"/)?.[1];
    if (id) { state.buildId = id; return id; }
  }
  throw new Error(`no buildId (${status})`);
}

/** `/_next/data/{build}/p/{slug}.json`; a rotated build (404 for every page) is re-read once a run. */
async function pageData(env, state, alias, fetcher) {
  let build = await buildId(env, state, fetcher);
  const path = (id) => `${SITE}/_next/data/${id}/p/${encodeURIComponent(alias)}.json`;
  let response = await fetcher(env, path(build));
  if (response.status === 404) {
    const next = await buildId(env, state, fetcher, true);
    if (next !== build) response = await fetcher(env, path((build = next)));
  }
  if (!response.ok) return { status: response.status };
  const body = await response.json();
  return { status: response.status, body, data: body?.pageProps?.data || null };
}

function detailStatements(db, row, data, stamp) {
  return [
    db.prepare(
      `UPDATE tvoe_title SET name = ?, orig_name = ?, year = ?, category = ?, detail_at = ? WHERE id = ?`,
    ).bind(row.name, row.orig_name, row.year, row.category, stamp, row.id),
    db.prepare("INSERT OR REPLACE INTO tvoe_detail (id, data, fetched_at) VALUES (?, ?, ?)")
      .bind(row.id, JSON.stringify(trimDetail(data)), stamp),
  ];
}

async function resolveSlug(env, db, state, alias, stamp, fetcher) {
  let status;
  try {
    const page = await pageData(env, state, alias, fetcher);
    status = page.status;
    if (page.body) {
      const row = titleRow(alias, page.body);
      if (!row) status = 422;
      else {
        await db.batch([
          db.prepare("DELETE FROM tvoe_title WHERE alias = ? AND id != ?").bind(alias, row.id),
          db.prepare(
            `INSERT INTO tvoe_title (id, alias, category, name, orig_name, year, found_at, seen_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(id) DO UPDATE SET alias = excluded.alias, category = excluded.category,
               name = excluded.name, orig_name = excluded.orig_name, year = excluded.year, seen_at = excluded.seen_at`,
          ).bind(row.id, alias, row.category, row.name, row.orig_name, row.year, stamp, stamp),
          db.prepare("UPDATE c2_card SET tvoe_alias = ? WHERE tvoe_id = ? AND tvoe_alias IS NOT ?").bind(alias, row.id, alias),
          db.prepare("UPDATE tvoe_slug SET id = ?, status = 200, checked_at = ? WHERE alias = ?").bind(row.id, stamp, alias),
          ...detailStatements(db, row, page.data, stamp),
        ]);
        return { alias, id: row.id };
      }
    }
  } catch (error) {
    await db.prepare("UPDATE tvoe_slug SET status = 0, checked_at = ? WHERE alias = ?").bind(stamp, alias).run();
    return { alias, error: String(error?.message || error).slice(0, 200) };
  }
  await db.prepare("UPDATE tvoe_slug SET status = ?, checked_at = ? WHERE alias = ?").bind(status, stamp, alias).run();
  return { alias, status };
}

/** The full card of a title we hold: our cards' titles first, then never fetched, then the oldest. */
async function refreshDetail(env, db, state, title, stamp, fetcher) {
  try {
    const page = await pageData(env, state, title.alias, fetcher);
    if (page.status === 404) {
      // Gone from TVOE: stamped, so it is not asked again for a month.
      await db.prepare("UPDATE tvoe_title SET detail_at = ? WHERE id = ?").bind(stamp, title.id).run();
      return { alias: title.alias, status: 404 };
    }
    const row = page.body && titleRow(title.alias, page.body);
    if (!row || row.id !== title.id) return { alias: title.alias, status: row ? "other id" : page.status };
    await db.batch(detailStatements(db, row, page.data, stamp));
    return { alias: title.alias };
  } catch (error) {
    return { alias: title.alias, error: String(error?.message || error).slice(0, 200) };
  }
}
