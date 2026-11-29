/**
 * Our own title entity (Sasha 2026-11-29: "отвязаться от кинопаб айди и кинопаба как
 * главного источника": a Plex-style agent where kino.pub is one place to watch among many).
 *
 *   title        (id, kind, seed)                      our id; seed = the key it was made from
 *   title_key    (source, value) → title_id            every external id, kino.pub included;
 *                                                      a title may hold several of one source
 *                                                      (kino.pub versions of one film)
 *   title_score  (title_id, source) → value, votes     every score we hold
 *   title_conflict                                     keys that point at two titles; not merged
 *
 * Titles are joined by any shared key. When a card's keys already belong to two different
 * titles, nothing is merged: the kino.pub key's title wins (else the oldest) and the clash
 * is written to title_conflict for a person to settle. A `manual` key moves to its title and
 * is never moved again.
 *
 * GET /v1/title?tmdb=movie/603,tv/1399&imdb=tt0133093&any=kinopub:56,mal:11
 *   Many at once (up to 100), by any source. A card not linked yet is linked on the spot.
 *   Each result: title_id, kind, type (kino.pub's), title {ru, original}, year, genres (our
 *   ids, primary first), countries, poster (/img route of the first kino.pub card), ids,
 *   ratings, watch [{provider, id}]. Ids we hold nothing for come back in `missing`.
 *   Made for lists (an actor's filmography: his TMDB credits → which are on kino.pub).
 */

const MAX_IDS = 100;
const CHUNK = 90; // D1 allows 100 bound parameters a statement
const SOURCE = /^[a-z][a-z0-9_]{1,31}$/;
export const BACKFILL_CARDS = 400;
const BACKFILL_KEY = "titles:backfill";

export const TITLE_SCHEMA = [
  // Replaced the first draft keyed by kino.pub id (2026-11-29); it held only derived rows.
  "DROP TABLE IF EXISTS title_ids",
  "DROP TABLE IF EXISTS title_ratings",
  `CREATE TABLE IF NOT EXISTS title (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     kind TEXT,
     seed TEXT NOT NULL UNIQUE,
     created_at TEXT NOT NULL
   )`,
  `CREATE TABLE IF NOT EXISTS title_key (
     source TEXT NOT NULL,
     value TEXT NOT NULL,
     title_id INTEGER NOT NULL,
     method TEXT,
     confidence REAL,
     updated_at TEXT,
     PRIMARY KEY (source, value)
   )`,
  "CREATE INDEX IF NOT EXISTS title_key_title ON title_key(title_id)",
  `CREATE TABLE IF NOT EXISTS title_score (
     title_id INTEGER NOT NULL,
     source TEXT NOT NULL,
     value REAL,
     votes INTEGER,
     updated_at TEXT,
     PRIMARY KEY (title_id, source)
   )`,
  `CREATE TABLE IF NOT EXISTS title_conflict (
     source TEXT NOT NULL,
     value TEXT NOT NULL,
     held_by INTEGER NOT NULL,
     wanted_by INTEGER,
     wanted_seed TEXT,
     noted_at TEXT NOT NULL,
     PRIMARY KEY (source, value, wanted_seed)
   )`,
];

// c2_card columns that are ids, by source.
export const CARD_KEYS = {
  imdb: "imdb_id", tmdb: "tmdb_id", tvdb: "tvdb_id", kinopoisk: "kinopoisk_id",
  kinopoisk_hd: "kinopoisk_hd_id", tvoe: "tvoe_id", wikidata: "wikidata_id", myshows: "myshows_id",
};
const CARD_SCORES = {
  imdb: ["imdb", "imdb_votes"], kinopoisk: ["kinopoisk", "kinopoisk_votes"], tmdb: ["tmdb", "tmdb_votes"],
  tvoe: ["tvoe", "tvoe_votes"], rotten_tomatoes: ["rotten_tomatoes", "rotten_tomatoes_votes"],
  metacritic: ["metacritic", "metacritic_votes"],
};

const nowISO = () => new Date().toISOString();
const keyOf = (source, value) => `${source}:${value}`;

export function kindOf(type) {
  if (type === "movie" || type === "documovie" || type === "3d" || type === "concert") return "movie";
  if (type === "serial" || type === "docuserial" || type === "tvshow") return "show";
  return type || null;
}

/** A c2_card row → the entry linkTitles takes. */
export function cardEntry(card) {
  const keys = [{ source: "kinopub", value: String(card.kinopub_id), method: "kinopub" }];
  for (const [source, column] of Object.entries(CARD_KEYS)) {
    const value = card[column];
    if (value != null && String(value).trim() !== "") keys.push({ source, value: String(value).trim(), method: "card" });
  }
  return { kind: kindOf(card.type), keys };
}

async function knownKeys(db, keys) {
  const known = new Map();
  const bySource = new Map();
  for (const { source, value } of keys) {
    const list = bySource.get(source) || new Set();
    list.add(value);
    bySource.set(source, list);
  }
  const statements = [];
  for (const [source, values] of bySource) {
    const all = [...values];
    for (let index = 0; index < all.length; index += CHUNK) {
      const slice = all.slice(index, index + CHUNK);
      statements.push(db.prepare(
        `SELECT source, value, title_id, method FROM title_key WHERE source = ? AND value IN (${slice.map(() => "?").join(",")})`,
      ).bind(source, ...slice));
    }
  }
  if (!statements.length) return known;
  for (const answer of await db.batch(statements)) {
    for (const row of answer?.results || []) {
      known.set(keyOf(row.source, row.value), { title: Number(row.title_id), method: row.method });
    }
  }
  return known;
}

/**
 * Entries `{ kind, keys: [{ source, value, method, confidence? }], scores?: { source: { value, votes } } }`
 * → their titles. One read batch, then the writes. A new title is found by its seed in the
 * same transaction, so nothing waits for an inserted id.
 */
export async function linkTitles(db, entries) {
  const at = nowISO();
  const known = await knownKeys(db, entries.flatMap((entry) => entry.keys));
  const statements = [];
  const conflicts = [];
  const results = [];
  for (const entry of entries) {
    if (!entry.keys.length) { results.push(null); continue; }
    const seed = keyOf(entry.keys[0].source, entry.keys[0].value);
    const held = entry.keys.map((key) => known.get(keyOf(key.source, key.value))).filter(Boolean);
    const titles = [...new Set(held.map((item) => item.title))];
    const viaKinopub = entry.keys.find((key) => key.source === "kinopub" && known.has(keyOf(key.source, key.value)));
    // A title is a number, or "seed:…" for one this call creates (same transaction).
    let title = null;
    if (viaKinopub) title = known.get(keyOf(viaKinopub.source, viaKinopub.value)).title;
    else if (titles.some((item) => typeof item === "number")) title = Math.min(...titles.filter((item) => typeof item === "number"));
    else if (titles.length) title = titles[0];
    const creating = title == null;
    if (creating) title = `seed:${seed}`;
    const ref = typeof title === "number"
      ? { sql: "?", bind: [title] }
      : { sql: "(SELECT id FROM title WHERE seed = ?)", bind: [title.slice(5)] };
    if (creating) {
      statements.push(db.prepare("INSERT OR IGNORE INTO title (kind, seed, created_at) VALUES (?, ?, ?)")
        .bind(entry.kind ?? null, seed, at));
    }
    for (const key of entry.keys) {
      const name = keyOf(key.source, key.value);
      const owner = known.get(name);
      if (!owner) {
        statements.push(db.prepare(
          `INSERT OR IGNORE INTO title_key (source, value, title_id, method, confidence, updated_at)
           VALUES (?, ?, ${ref.sql}, ?, ?, ?)`,
        ).bind(key.source, key.value, ...ref.bind, key.method ?? null, key.confidence ?? 1, at));
        known.set(name, { title, method: key.method });
      } else if (owner.title !== title) {
        if (key.method === "manual" && owner.method !== "manual") {
          statements.push(db.prepare(
            `UPDATE title_key SET title_id = ${ref.sql}, method = 'manual', confidence = 1, updated_at = ?
              WHERE source = ? AND value = ?`,
          ).bind(...ref.bind, at, key.source, key.value));
          known.set(name, { title, method: "manual" });
        } else {
          conflicts.push({ key, held: owner.title, title, seed });
        }
      }
    }
    for (const [source, score] of Object.entries(entry.scores || {})) {
      if (!score || score.value == null) continue;
      statements.push(db.prepare(
        `INSERT INTO title_score (title_id, source, value, votes, updated_at) VALUES (${ref.sql}, ?, ?, ?, ?)
         ON CONFLICT(title_id, source) DO UPDATE SET
           value = excluded.value, votes = excluded.votes, updated_at = excluded.updated_at`,
      ).bind(...ref.bind, source, score.value, score.votes ?? null, at));
    }
    results.push({ title: typeof title === "number" ? title : null, seed });
  }
  const idOf = (title) => (typeof title === "number"
    ? { sql: "?", bind: [title] } : { sql: "(SELECT id FROM title WHERE seed = ?)", bind: [title.slice(5)] });
  for (const item of conflicts) {
    const held = idOf(item.held);
    const wanted = idOf(item.title);
    statements.push(db.prepare(
      `INSERT OR IGNORE INTO title_conflict (source, value, held_by, wanted_by, wanted_seed, noted_at)
       VALUES (?, ?, ${held.sql}, ${wanted.sql}, ?, ?)`,
    ).bind(item.key.source, item.key.value, ...held.bind, ...wanted.bind, item.seed, at));
  }
  for (let index = 0; index < statements.length; index += 100) {
    await db.batch(statements.slice(index, index + 100));
  }
  return { results, conflicts: conflicts.length };
}

/** c2_card → title / title_key / title_score, a slice of cards per call. */
export async function backfillTitles(db, readState, writeState, size = BACKFILL_CARDS) {
  const stored = await readState(db, BACKFILL_KEY);
  if (stored === "done") return 0;
  const from = Number(stored) || 0;
  const { results } = await db.prepare(
    "SELECT * FROM c2_card WHERE kinopub_id > ? ORDER BY kinopub_id LIMIT ?",
  ).bind(from, size).all();
  if (!results?.length) {
    await writeState(db, BACKFILL_KEY, "done");
    return 0;
  }
  await linkTitles(db, results.map((card) => ({ ...cardEntry(card), scores: cardScores(card) })));
  await writeState(db, BACKFILL_KEY, results[results.length - 1].kinopub_id);
  return results.length;
}

function cardScores(card) {
  const scores = {};
  for (const [source, [value, votes]] of Object.entries(CARD_SCORES)) {
    if (card[value] != null) scores[source] = { value: card[value], votes: card[votes] ?? null };
  }
  return scores;
}

/**
 * Every id our title holds, for the title of one kino.pub id: `{ source: { value, method } }`.
 * A `manual` key (set by hand in Title IDs) wins over a found one of the same source.
 * Empty when the table is missing or the kino.pub id is not linked.
 */
export async function keysOfKinopub(db, kinopub) {
  const out = {};
  if (!db || !/^\d{1,9}$/.test(String(kinopub || ""))) return out;
  try {
    const { results } = await db.prepare(
      `SELECT source, value, method FROM title_key
        WHERE title_id = (SELECT title_id FROM title_key WHERE source = 'kinopub' AND value = ?)`,
    ).bind(String(kinopub)).all();
    for (const row of results || []) {
      if (row.source === "kinopub") continue;
      if (!out[row.source] || (row.method === "manual" && out[row.source].method !== "manual")) {
        out[row.source] = { value: row.value, method: row.method };
      }
    }
  } catch {
    // No title table yet.
  }
  return out;
}

/** Only the ids set by hand: `{ source: value }`. */
export async function manualKeysOfKinopub(db, kinopub) {
  const keys = await keysOfKinopub(db, kinopub);
  return Object.fromEntries(Object.entries(keys)
    .filter(([, key]) => key.method === "manual").map(([source, key]) => [source, key.value]));
}

export function parseQuery(url) {
  const queries = [];
  const add = (source, value) => {
    if (!SOURCE.test(source) || !value) return;
    if (!queries.some((q) => q.source === source && q.value === value)) queries.push({ source, value });
  };
  for (const [name, raw] of url.searchParams) {
    for (const item of String(raw).split(",").map((part) => part.trim()).filter(Boolean)) {
      if (name === "any") {
        const at = item.indexOf(":");
        if (at > 0) add(item.slice(0, at), item.slice(at + 1));
      } else {
        add(name, item);
      }
    }
  }
  return queries;
}

export async function handleTitles(url, env, ensureSchema) {
  const db = env?.CATALOG;
  if (!db) return json({ error: "misconfigured", hint: "D1 CATALOG is not bound" }, 500);
  const queries = parseQuery(url);
  const hint = "/v1/title?tmdb=movie/603,tv/1399&imdb=tt…&kinopoisk=…&kinopub=…&any=mal:11";
  if (!queries.length) return json({ error: "bad_request", hint }, 400);
  if (queries.length > MAX_IDS) return json({ error: "too_many", max: MAX_IDS }, 400);
  await ensureSchema(db);

  let known = await knownKeys(db, queries);
  const unlinked = queries.filter((q) => !known.has(keyOf(q.source, q.value)));
  if (unlinked.length && await linkCards(db, unlinked)) known = await knownKeys(db, queries);

  const titleIds = [...new Set([...known.values()].map((item) => item.title))];
  const details = titleIds.length ? await describe(db, titleIds) : new Map();
  const results = [];
  const missing = [];
  for (const q of queries) {
    const name = keyOf(q.source, q.value);
    const owner = known.get(name);
    if (owner && details.has(owner.title)) results.push({ query: name, ...details.get(owner.title) });
    else missing.push(name);
  }
  return json({ results, missing });
}

/** Cards matching ids not linked yet (the backfill has not reached them): link them now. */
async function linkCards(db, queries) {
  const statements = [];
  for (const q of queries) {
    const column = q.source === "kinopub" ? "kinopub_id" : CARD_KEYS[q.source];
    if (!column) continue;
    statements.push(db.prepare(`SELECT * FROM c2_card WHERE ${column} = ?`)
      .bind(q.source === "kinopub" ? Number(q.value) : q.value));
  }
  if (!statements.length) return false;
  const cards = new Map();
  for (const answer of await db.batch(statements)) {
    for (const card of answer?.results || []) cards.set(card.kinopub_id, card);
  }
  if (!cards.size) return false;
  const ordered = [...cards.values()].sort((a, b) => a.kinopub_id - b.kinopub_id);
  await linkTitles(db, ordered.map((card) => ({ ...cardEntry(card), scores: cardScores(card) })));
  return true;
}

async function describe(db, titleIds) {
  const out = new Map();
  for (let index = 0; index < titleIds.length; index += CHUNK) {
    const slice = titleIds.slice(index, index + CHUNK);
    const marks = slice.map(() => "?").join(",");
    const [titles, keys, scores] = await db.batch([
      db.prepare(`SELECT id, kind FROM title WHERE id IN (${marks})`).bind(...slice),
      db.prepare(`SELECT title_id, source, value FROM title_key WHERE title_id IN (${marks})
                   ORDER BY source, CAST(value AS INTEGER), value`).bind(...slice),
      db.prepare(`SELECT title_id, source, value, votes FROM title_score WHERE title_id IN (${marks})`).bind(...slice),
    ]);
    for (const row of titles?.results || []) {
      out.set(row.id, {
        title_id: row.id, kind: row.kind, type: null, title: null, year: null, genres: [], countries: [],
        poster: null, ids: {}, ratings: {}, watch: [],
      });
    }
    for (const row of keys?.results || []) {
      const entry = out.get(row.title_id);
      if (!entry) continue;
      if (row.source === "kinopub") entry.watch.push({ provider: "kinopub", id: Number(row.value) });
      if (entry.ids[row.source] == null) entry.ids[row.source] = row.value;
    }
    for (const row of scores?.results || []) {
      const entry = out.get(row.title_id);
      if (entry && row.value != null) entry.ratings[row.source] = { value: row.value, votes: row.votes ?? null };
    }
  }
  // Name and year from the first kino.pub card, until titles carry their own.
  const firstCard = new Map();
  for (const entry of out.values()) if (entry.watch.length) firstCard.set(entry.watch[0].id, entry);
  const cardIds = [...firstCard.keys()];
  for (let index = 0; index < cardIds.length; index += CHUNK) {
    const slice = cardIds.slice(index, index + CHUNK);
    const { results } = await db.prepare(
      `SELECT kinopub_id, type, title_ru, title_original, year, genres, countries FROM c2_card WHERE kinopub_id IN (${slice.map(() => "?").join(",")})`,
    ).bind(...slice).all();
    for (const card of results || []) {
      const entry = firstCard.get(card.kinopub_id);
      entry.title = { ru: card.title_ru ?? null, original: card.title_original ?? null };
      entry.year = card.year ?? null;
      entry.type = card.type ?? null;
      entry.genres = list(card.genres);
      entry.countries = list(card.countries);
      // The app's own image route (language, tiers and fallbacks live there).
      entry.poster = `/img/poster/by/kinopub/${card.kinopub_id}`;
    }
  }
  return out;
}

/** "drama, crime" (c2_card) → ["drama", "crime"]. */
const list = (text) => (text ? String(text).split(",").map((item) => item.trim()).filter(Boolean) : []);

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
