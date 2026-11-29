import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { resetSchemaForTests } from "./kinopoisk.js";
import { handleRatings } from "./ratings.js";
import { titleEntry } from "./critics.js";
import { remember } from "./remember.js";

const originalFetch = globalThis.fetch;
beforeEach(() => { resetSchemaForTests(); globalThis.fetch = originalFetch; });

function env(db) {
  const documents = {};
  return {
    CATALOG: db,
    DOCUMENTS: {
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

const reply = (body, status = 200) => new Response(JSON.stringify(body), { status });
const rows = (db, sql) => db.sqlite.prepare(sql).all();

test("Kinopoisk live scores land on the kino.pub title, keyed by the Kinopoisk id", async () => {
  const db = d1();
  globalThis.fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    if (body.operationName === "MovieDetailsMobileRatingBase") {
      return reply({ data: { movie: { rating: { kinopoisk: { count: 687, value: 6.4 } } } } });
    }
    return reply({ data: { movie: { rating: { imdb: null } } } });
  };
  const response = await handleRatings(new URL("https://w/v1/ratings/kinopoisk/4855987?kinopub=129358"), env(db), null);
  assert.equal(response.status, 200);
  const keys = rows(db, "SELECT source, value, title_id FROM title_key ORDER BY source");
  assert.deepEqual(keys.map((k) => `${k.source}:${k.value}`), ["kinopoisk:4855987", "kinopub:129358"]);
  assert.equal(new Set(keys.map((k) => k.title_id)).size, 1);
  assert.deepEqual(rows(db, "SELECT source, value, votes FROM title_score").map((r) => ({ ...r })),
    [{ source: "kinopoisk", value: 6.4, votes: 687 }]);
});

test("anime scores are stored as mal, with the id's method", async () => {
  const db = d1();
  globalThis.fetch = async (url) => {
    if (String(url).includes("myanimelist.net/anime/5114")) {
      return new Response(`<span itemprop="ratingValue">9.10</span><span itemprop="ratingCount">2,250,000</span>`);
    }
    throw new Error(`unexpected ${url}`);
  };
  await handleRatings(new URL("https://w/v1/ratings/anime?mal=5114"), env(db), null);
  assert.deepEqual(rows(db, "SELECT source, value, method FROM title_key").map((r) => ({ ...r })),
    [{ source: "mal", value: "5114", method: "given" }]);
  assert.deepEqual(rows(db, "SELECT source, value, votes FROM title_score").map((r) => ({ ...r })),
    [{ source: "mal", value: 9.1, votes: 2250000 }]);
});

test("critics: imdb, Wikidata and site slugs become keys; missing sites store nothing", () => {
  const entry = titleEntry(new URL("https://w/v1/ratings/critics?imdb=tt0111161&kinopub=56"), "movie",
    { wikidata: "Q172241", rottenTomatoes: "m/shawshank_redemption", metacritic: null, letterboxd: null },
    { imdb: "tt0111161", rotten_tomatoes: { critics: { score: 89, votes: 147 }, audience: null },
      metacritic: null, letterboxd: { value: 4.6, votes: 3280000 } });
  assert.equal(entry.kind, "movie");
  assert.deepEqual(entry.keys.map((k) => `${k.source}:${k.value}`),
    ["kinopub:56", "imdb:tt0111161", "wikidata:Q172241", "rottentomatoes:m/shawshank_redemption"]);
  assert.deepEqual(entry.scores.rotten_tomatoes, { value: 89, votes: 147 });
  assert.equal(entry.scores.rotten_tomatoes_audience, null);
  assert.equal(entry.scores.metacritic, null);
  assert.deepEqual(entry.scores.letterboxd, { value: 4.6, votes: 3280000 });
});

test("no D1 binding, or a failing one, never breaks the answer", async () => {
  assert.equal(remember({}, null, { keys: [{ source: "mal", value: "1" }] }), undefined);
  const broken = { batch: async () => { throw new Error("d1 down"); }, prepare: () => ({ bind: () => ({}) }) };
  await remember({ CATALOG: broken }, null, { keys: [{ source: "mal", value: "1" }] });
});
