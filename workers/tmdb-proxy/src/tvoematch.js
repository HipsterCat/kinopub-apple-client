/**
 * TVOE ↔ kino.pub, matched once in the database (Sasha, 2026-11-29: «по времени duration и
 * названию и году матчить можно было замечательно»).
 *
 * c2_card.tvoe_id came with the card snapshot, so a title newer than it, or a card whose kino.pub
 * id changed since, has no TVOE page. Titles the snapshot linked are skipped. The cron (src/tvoecatalog.js) walks TVOE's titles nobody
 * has linked yet, a batch a run, and finds the kino.pub card by name (Russian or original) and
 * year, then kind, then running time; a match is written to title_key (`tvoe`, `tvoe_alias`,
 * method `match`), which /v1/watch and Title IDs read. A clash is never guessed: no match.
 *
 * tvoeAliasByTitle is the same rule for one title at ask time, for what the cron has not reached.
 */
import { linkTitles } from "./titles.js";

const STATE_KEY = "tvoe:match";
const BATCH = 150;
const LAP_EVERY_MS = 24 * 3600 * 1000;
const SERIES_TYPES = new Set(["serial", "docuserial", "tvshow"]);

/** Lower case, «ё» as «е», letters and digits only: «Фонари» = «фонари». Exported for tests. */
export function titleKey(text) {
  return String(text || "").toLowerCase().replace(/ё/g, "е").replace(/[^\p{L}\p{N}]+/gu, "");
}

const TRANSLIT = { а: "a", б: "b", в: "v", г: "g", д: "d", е: "e", ё: "e", ж: "zh", з: "z", и: "i", й: "y",
  к: "k", л: "l", м: "m", н: "n", о: "o", п: "p", р: "r", с: "s", т: "t", у: "u", ф: "f", х: "h", ц: "ts",
  ч: "ch", ш: "sh", щ: "sch", ъ: "", ы: "y", ь: "", э: "e", ю: "yu", я: "ya" };

/** TVOE's slug of a Russian name: «Фонари» → fonari, «Слово пацана» → slovo-patsana. Exported for tests. */
export function tvoeSlugOf(text) {
  return String(text || "").toLowerCase().split("").map((c) => TRANSLIT[c] ?? c).join("")
    .replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
}

// MARK: - The cron

/**
 * One batch of unlinked TVOE titles, in (year, id) order from where the last run stopped; back to
 * the start once through. Rows without a name are left to the detail step that fills them.
 */
export async function runTvoeMatch(env, now = Date.now()) {
  const db = env?.CATALOG;
  if (!db) return { skipped: "no CATALOG" };
  const state = (await env.DOCUMENTS?.get(STATE_KEY, { type: "json" }).catch(() => null)) || {};
  // Once through, the next lap only a day later: by then the sitemap may have brought new titles.
  if (state.lapAt && now - state.lapAt < LAP_EVERY_MS) return { skipped: "lap done" };
  const after = state.after || [0, ""];
  const { results: batch } = await db.prepare(
    `SELECT t.id, t.alias, t.category, t.name, t.orig_name, t.year FROM tvoe_title t
      WHERE (COALESCE(t.year, 0) > ? OR (COALESCE(t.year, 0) = ? AND t.id > ?))
        AND t.name IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM c2_card c WHERE c.tvoe_id = t.id)
        AND NOT EXISTS (SELECT 1 FROM title_key k WHERE k.source = 'tvoe' AND k.value = t.id)
      ORDER BY COALESCE(t.year, 0), t.id LIMIT ?`,
  ).bind(after[0], after[0], after[1], BATCH).all();
  if (!batch?.length) {
    await env.DOCUMENTS?.put(STATE_KEY, JSON.stringify({ ...state, after: [0, ""], lapAt: now })).catch(() => {});
    return { matched: 0, lap: true };
  }
  // One or two years a run, so the cards to compare with are one query.
  const thisYear = new Date(now).getUTCFullYear();
  const first = batch[0].year || 0;
  const rows = batch.filter((r) => (r.year || 0) <= first + 1);
  const span = first ? [first - 1, first + 2] : [thisYear - 1, thisYear + 1];
  const cards = await kinopubCards(db, span);
  const durations = await tvoeDurations(db, rows.filter((r) => r.category === "filmy").map((r) => r.id));
  const entries = [];
  for (const row of rows) {
    for (const kinopub of pickCards(row, cards, durations.get(row.id), thisYear)) {
      entries.push({ kind: null, keys: [
        { source: "kinopub", value: String(kinopub), method: "kinopub" },
        { source: "tvoe", value: row.id, method: "match", confidence: 0.8 },
        { source: "tvoe_alias", value: row.alias, method: "match", confidence: 0.8 },
      ] });
    }
  }
  if (entries.length) await linkTitles(db, entries);
  const last = rows.at(-1);
  await env.DOCUMENTS?.put(STATE_KEY, JSON.stringify({ after: [last.year || 0, last.id] })).catch(() => {});
  return { checked: rows.length, matched: entries.length };
}

/**
 * kino.pub's cards released in [from, to], ours and the polled ones, with no TVOE page of their
 * own yet: one already linked to a TVOE title is not a second one's.
 */
async function kinopubCards(db, [from, to]) {
  const out = new Map();
  const { results: ours } = await db.prepare(
    `SELECT kinopub_id AS id, type, title_ru, title_original, year, runtime_min FROM c2_card
      WHERE year BETWEEN ? AND ? AND tvoe_id IS NULL AND tvoe_alias IS NULL`,
  ).bind(from, to).all();
  for (const r of ours || []) out.set(r.id, { ...r });
  const polled = await db.prepare(
    "SELECT id, type, title, year FROM kinopub_item WHERE year BETWEEN ? AND ?",
  ).bind(from, to).all().catch(() => ({ results: [] }));
  for (const r of polled.results || []) {
    if (out.has(r.id)) continue;
    const [ru, original] = String(r.title || "").split(" / ");
    out.set(r.id, { id: r.id, type: r.type, title_ru: ru, title_original: original || null, year: r.year, runtime_min: null });
  }
  const linked = await db.prepare(
    `SELECT CAST(k.value AS INTEGER) AS id FROM title_key k
      WHERE k.source = 'kinopub' AND k.title_id IN (SELECT title_id FROM title_key WHERE source = 'tvoe_alias')`,
  ).all().catch(() => ({ results: [] }));
  for (const r of linked.results || []) out.delete(r.id);
  return [...out.values()];
}

/** A film's running time on TVOE, minutes, from its full card (tvoe_detail). */
async function tvoeDurations(db, ids) {
  const out = new Map();
  if (!ids.length) return out;
  const { results } = await db.prepare(
    `SELECT id, json_extract(data, '$.videos.movie.duration') AS seconds FROM tvoe_detail
      WHERE id IN (${ids.map(() => "?").join(", ")})`,
  ).bind(...ids).all().catch(() => ({ results: [] }));
  for (const r of results || []) if (r.seconds > 0) out.set(r.id, r.seconds / 60);
  return out;
}

/**
 * The kino.pub cards of one TVOE title: same name, a year either side (no year on TVOE: a
 * release of the last two years), same kind; of several, the very year, then the running time.
 * Several left that are one film (kino.pub's 3D and flat cards: same names and year) are all its.
 * Exported for tests.
 */
export function pickCards(row, cards, minutes = null, thisYear = new Date().getUTCFullYear()) {
  const keys = new Set([titleKey(row.name), titleKey(row.orig_name)].filter((k) => k.length >= 2));
  if (!keys.size) return [];
  const series = row.category === "serialy" ? true : row.category === "filmy" ? false : null;
  let hits = cards.filter((c) => {
    if (!(keys.has(titleKey(c.title_ru)) || keys.has(titleKey(c.title_original)))) return false;
    if (row.year ? Math.abs((c.year || 0) - row.year) > 1 : (c.year || 0) < thisYear - 1) return false;
    if (series !== null && c.type && SERIES_TYPES.has(c.type) !== series) return false;
    return true;
  });
  if (hits.length > 1 && row.year) {
    const same = hits.filter((c) => c.year === row.year);
    if (same.length) hits = same;
  }
  if (minutes) {
    // A running time that disagrees by more than ten minutes is another film.
    hits = hits.filter((c) => !c.runtime_min || Math.abs(c.runtime_min - minutes) <= 10);
  }
  const one = new Set(hits.map((c) => `${titleKey(c.title_ru)}|${titleKey(c.title_original)}|${c.year}`));
  return one.size === 1 ? hits.map((c) => c.id) : [];
}

// MARK: - At ask time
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

