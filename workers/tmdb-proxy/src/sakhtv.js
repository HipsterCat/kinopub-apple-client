/**
 * SakhTV (sakh.tv) in «Где смотреть» (Sasha, 2026-11-29: «это как "где смотреть" можно пока
 * добавить - бд подкачать сперва»). Provider sheet: docs/providers/sakhtv.md.
 *
 * sakh.tv has no lookup by id, and the kp/imdb/tmdb ids in its lists and search are decoys:
 * the real ones are only on each title's page (v1/serials/get, v2/movie/{id}). So the catalogue
 * is crawled title by title (7 624 serials + 12 999 movies on 2026-11-29) and kept here,
 * matched by kp / imdb. Ratings and numbers (kp/imdb rating, views, likes…) are kept too, refreshed
 * live later (Sasha, 2026-11-29). The first pass ran on Sasha's Mac (cloud cannot reach sakh.tv) and is
 * loaded with tools/sakhtv/load_d1.py; the table holds no account data and no stream URLs
 * (those are signed per requesting IP, so the device asks for them itself).
 *
 * Pages: serials https://sakh.tv/show/{tvshow}/, movies https://sakh.tv/movie/{id_alpha}/.
 */

export const SAKHTV_SCHEMA = [
  `CREATE TABLE IF NOT EXISTS sakhtv_title (
    type TEXT NOT NULL,           -- serial | movie
    id INTEGER NOT NULL,          -- sakh.tv numeric id
    slug TEXT NOT NULL,           -- serial: tvshow; movie: id_alpha
    title TEXT,
    original_title TEXT,
    year INTEGER,
    kp_id INTEGER,                -- from the title page, never from lists (decoys)
    imdb_id TEXT,                 -- tt + 7+ digits
    seasons INTEGER,
    hidden INTEGER,
    has_sources INTEGER,
    kp_rating REAL,
    imdb_rating REAL,
    views INTEGER,
    favorites INTEGER,
    popularity REAL,
    likes INTEGER,
    dislikes INTEGER,
    like_score INTEGER,
    agelimits INTEGER,
    runtime INTEGER,
    year_end INTEGER,
    status TEXT,
    release_date TEXT,
    scores_at TEXT,             -- when the numbers above were read (crawl or live refresh)
    found_at TEXT,
    updated_at TEXT,
    PRIMARY KEY (type, id)
  )`,
  `CREATE INDEX IF NOT EXISTS sakhtv_title_kp ON sakhtv_title(kp_id)`,
  `CREATE INDEX IF NOT EXISTS sakhtv_title_imdb ON sakhtv_title(imdb_id)`,
];

const SLUG = /^[0-9a-z][0-9a-z_.-]{0,160}$/i;

/** The SakhTV page for a title, by its kp or imdb id; null when SakhTV has none (or no table yet). */
export async function sakhtvOffer(db, { kp, imdb }) {
  if (!db || !(kp || imdb)) return null;
  const where = [["kp_id", kp ? Number(kp) : null], ["imdb_id", imdb]].filter(([, v]) => v);
  const row = await db.prepare(
    `SELECT type, slug FROM sakhtv_title WHERE (${where.map(([c]) => `${c} = ?`).join(" OR ")})
       AND COALESCE(hidden, 0) = 0
     ORDER BY has_sources DESC LIMIT 1`)
    .bind(...where.map(([, v]) => v)).first().catch(() => null);
  if (!row || !SLUG.test(row.slug || "")) return null;
  const path = row.type === "serial" ? "show" : "movie";
  return sakhtvPage(`${path}/${row.slug}`);
}

/** The offer for a page key `show/{tvshow}` or `movie/{id_alpha}` (title_key source `sakhtv`). */
export function sakhtvPage(key) {
  const match = String(key || "").match(/^(show|movie)\/(.+)$/);
  if (!match || !SLUG.test(match[2])) return null;
  return { id: "sakhtv", name: "SakhTV", kind: "flatrate", url: `https://sakh.tv/${match[1]}/${match[2]}/`, key: `${match[1]}/${match[2]}` };
}
