/**
 * GET /v1/ids?tmdb=movie/603,tv/1399&imdb=tt0133093&kinopoisk=301
 *
 * Many titles at once by any external id → the kino.pub entity with every id and
 * score we hold (Sasha 2026-11-29: an actor's filmography lists the same film twice,
 * once from kino.pub and once from TMDB; matching by id fixes that). Up to 100 ids a
 * call, one D1 batch for the lookup and one for the details.
 *
 * Any `title_ids` source works as a parameter (tvmaze=, mal=, douban=, …). Until the
 * title_ids backfill is through, imdb / tmdb / kinopoisk also match the c2_card columns.
 *
 * { results: [{ query: "tmdb:movie/603", kinopub_id, type, title: { ru, original }, year,
 *               ids: { imdb, tmdb, kinopoisk, … }, ratings: { kinopoisk: { value, votes }, … } }],
 *   missing: ["tmdb:tv/1"] }
 */

import { ensureSchema } from "./kinopoisk.js";

const MAX_IDS = 100;
const SOURCE = /^[a-z][a-z0-9_]{1,31}$/;
const CARD_COLUMN = { imdb: "imdb_id", tmdb: "tmdb_id", kinopoisk: "kinopoisk_id" };
const CARD_IDS = {
  imdb: "imdb_id", tmdb: "tmdb_id", tvdb: "tvdb_id", kinopoisk: "kinopoisk_id",
  kinopoisk_hd: "kinopoisk_hd_id", tvoe: "tvoe_id", wikidata: "wikidata_id", myshows: "myshows_id",
};
const CARD_SCORES = {
  imdb: ["imdb", "imdb_votes"], kinopoisk: ["kinopoisk", "kinopoisk_votes"], tmdb: ["tmdb", "tmdb_votes"],
  tvoe: ["tvoe", "tvoe_votes"], rotten_tomatoes: ["rotten_tomatoes", "rotten_tomatoes_votes"],
  metacritic: ["metacritic", "metacritic_votes"],
};

export function parseQuery(url) {
  const queries = [];
  for (const [source, raw] of url.searchParams) {
    if (!SOURCE.test(source)) continue;
    for (const value of String(raw).split(",").map((item) => item.trim()).filter(Boolean)) {
      if (!queries.some((q) => q.source === source && q.value === value)) queries.push({ source, value });
    }
  }
  return queries;
}

export async function handleIds(url, env) {
  const db = env?.CATALOG;
  if (!db) return json({ error: "misconfigured", hint: "D1 CATALOG is not bound" }, 500);
  const queries = parseQuery(url);
  if (!queries.length) return json({ error: "bad_request", hint: "/v1/ids?tmdb=movie/603,tv/1399&imdb=tt…&kinopoisk=…" }, 400);
  if (queries.length > MAX_IDS) return json({ error: "too_many", max: MAX_IDS }, 400);
  await ensureSchema(db);

  const found = await lookup(db, queries);
  const kinopubIds = [...new Set([...found.values()])];
  const details = kinopubIds.length ? await describe(db, kinopubIds) : new Map();
  const results = [];
  const missing = [];
  for (const q of queries) {
    const key = `${q.source}:${q.value}`;
    const id = found.get(key);
    if (id != null && details.has(id)) results.push({ query: key, ...details.get(id) });
    else missing.push(key);
  }
  return json({ results, missing });
}

/** `source:value` → kino.pub id. title_ids first, then the card columns. */
async function lookup(db, queries) {
  const found = new Map();
  const bySource = new Map();
  for (const q of queries) bySource.set(q.source, [...(bySource.get(q.source) || []), q.value]);
  const statements = [];
  const kinds = [];
  for (const [source, values] of bySource) {
    const marks = values.map(() => "?").join(",");
    statements.push(db.prepare(
      `SELECT source, value, kinopub_id FROM title_ids WHERE source = ? AND value IN (${marks})`,
    ).bind(source, ...values));
    kinds.push(null);
    const column = CARD_COLUMN[source];
    if (column) {
      statements.push(db.prepare(
        `SELECT ? AS source, ${column} AS value, kinopub_id FROM c2_card WHERE ${column} IN (${marks})`,
      ).bind(source, ...values));
      kinds.push(column);
    }
  }
  const answers = await db.batch(statements);
  // title_ids beats a card column. Two kino.pub entries with one id (versions of a
  // film): the lowest kino.pub id answers.
  const origin = new Map();
  answers.forEach((answer, index) => {
    const rank = kinds[index] ? 1 : 0;
    for (const row of answer?.results || []) {
      const key = `${row.source}:${row.value}`;
      const id = Number(row.kinopub_id);
      const held = origin.get(key);
      if (!held || rank < held.rank || (rank === held.rank && id < held.id)) {
        origin.set(key, { rank, id });
        found.set(key, id);
      }
    }
  });
  return found;
}

async function describe(db, kinopubIds) {
  const marks = kinopubIds.map(() => "?").join(",");
  const [cards, ids, ratings] = await db.batch([
    db.prepare(`SELECT * FROM c2_card WHERE kinopub_id IN (${marks})`).bind(...kinopubIds),
    db.prepare(`SELECT kinopub_id, source, value FROM title_ids WHERE kinopub_id IN (${marks})`).bind(...kinopubIds),
    db.prepare(`SELECT kinopub_id, source, value, votes FROM title_ratings WHERE kinopub_id IN (${marks})`)
      .bind(...kinopubIds),
  ]);
  const out = new Map();
  for (const card of cards?.results || []) {
    const entry = {
      kinopub_id: card.kinopub_id,
      type: card.type ?? null,
      title: { ru: card.title_ru ?? null, original: card.title_original ?? null },
      year: card.year ?? null,
      ids: {},
      ratings: {},
    };
    for (const [source, column] of Object.entries(CARD_IDS)) {
      if (card[column] != null && card[column] !== "") entry.ids[source] = String(card[column]);
    }
    for (const [source, [value, votes]] of Object.entries(CARD_SCORES)) {
      if (card[value] != null) entry.ratings[source] = { value: card[value], votes: card[votes] ?? null };
    }
    out.set(card.kinopub_id, entry);
  }
  for (const row of ids?.results || []) {
    const entry = out.get(row.kinopub_id);
    if (entry) entry.ids[row.source] = row.value;
  }
  for (const row of ratings?.results || []) {
    const entry = out.get(row.kinopub_id);
    if (entry && row.value != null) entry.ratings[row.source] = { value: row.value, votes: row.votes ?? null };
  }
  return out;
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "Access-Control-Allow-Origin": "*",
    },
  });
}
