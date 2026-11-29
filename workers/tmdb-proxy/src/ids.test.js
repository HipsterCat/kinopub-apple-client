import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { handleIds, parseQuery } from "./ids.js";
import { ensureSchema, idStatement, resetSchemaForTests } from "./kinopoisk.js";

beforeEach(() => resetSchemaForTests());

function card(db, row) {
  const columns = Object.keys(row);
  db.sqlite.prepare(`INSERT INTO c2_card (${columns.join(",")}) VALUES (${columns.map(() => "?").join(",")})`)
    .run(...Object.values(row));
}

test("query: every source, comma lists, duplicates dropped, junk names ignored", () => {
  const q = parseQuery(new URL("https://x/v1/ids?tmdb=movie/603,tv/1399,movie/603&imdb=tt1&Bad-Name=1&mal=5"));
  assert.deepEqual(q.map((item) => `${item.source}:${item.value}`), ["tmdb:movie/603", "tmdb:tv/1399", "imdb:tt1", "mal:5"]);
});

test("many ids at once → kino.pub entity with every id and score; title_ids beats a card column", async () => {
  const db = d1();
  card(db, { kinopub_id: 56, type: "movie", title_ru: "Матрица", title_original: "The Matrix", year: 1999,
    imdb_id: "tt0133093", tmdb_id: "movie/603", kinopoisk_id: "301", kinopoisk: 8.5, kinopoisk_votes: 900000 });
  card(db, { kinopub_id: 90, type: "movie", tmdb_id: "movie/603", year: 1999 });
  card(db, { kinopub_id: 7, type: "serial", tmdb_id: "tv/1399" });
  card(db, { kinopub_id: 8, type: "serial", tmdb_id: "tv/1399" });
  await ensureSchema(db);
  await idStatement(db, 56, "tmdb", "movie/603", "card").run();
  await idStatement(db, 56, "mal", "11", "anilist").run();
  db.sqlite.prepare("INSERT INTO title_ratings (kinopub_id, source, value, votes) VALUES (56, 'kinopoisk_await', 90, 10)").run();

  const response = await handleIds(new URL("https://x/v1/ids?tmdb=movie/603,tv/1399,tv/1&mal=11"), { CATALOG: db });
  const body = await response.json();
  assert.equal(response.status, 200);
  assert.deepEqual(body.missing, ["tmdb:tv/1"]);
  const matrix = body.results.find((r) => r.query === "tmdb:movie/603");
  assert.equal(matrix.kinopub_id, 56, "title_ids wins over another card with the same TMDB id");
  assert.deepEqual(matrix.title, { ru: "Матрица", original: "The Matrix" });
  assert.equal(matrix.ids.imdb, "tt0133093");
  assert.equal(matrix.ids.mal, "11");
  assert.deepEqual(matrix.ratings.kinopoisk, { value: 8.5, votes: 900000 });
  assert.deepEqual(matrix.ratings.kinopoisk_await, { value: 90, votes: 10 });
  assert.equal(body.results.find((r) => r.query === "tmdb:tv/1399").kinopub_id, 7, "lowest kino.pub id among versions");
  assert.equal(body.results.find((r) => r.query === "mal:11").kinopub_id, 56);
});

test("no ids is a 400, more than 100 too", async () => {
  const db = d1();
  assert.equal((await handleIds(new URL("https://x/v1/ids"), { CATALOG: db })).status, 400);
  const many = Array.from({ length: 101 }, (_, i) => `movie/${i}`).join(",");
  assert.equal((await handleIds(new URL(`https://x/v1/ids?tmdb=${many}`), { CATALOG: db })).status, 400);
});
