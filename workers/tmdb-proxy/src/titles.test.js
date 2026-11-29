import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { ensureSchema, readState, resetSchemaForTests, scheduledRun, writeState } from "./kinopoisk.js";
import { backfillTitles, cardEntry, handleTitles, keysOfKinopub, linkTitles, manualKeysOfKinopub, parseQuery } from "./titles.js";
import { sakhtvPage } from "./sakhtv.js";

beforeEach(() => resetSchemaForTests());

function card(db, row) {
  const columns = Object.keys(row);
  db.sqlite.prepare(`INSERT INTO c2_card (${columns.join(",")}) VALUES (${columns.map(() => "?").join(",")})`)
    .run(...Object.values(row));
}

const keysOf = (db) => db.sqlite.prepare("SELECT source, value, title_id FROM title_key ORDER BY source, value").all()
  .map((row) => `${row.title_id}|${row.source}:${row.value}`);

test("query: every source, `any=source:value`, comma lists, duplicates dropped, junk names ignored", () => {
  const q = parseQuery(new URL("https://x/v1/title?tmdb=movie/603,tv/1399,movie/603&any=mal:11,kinopub:56&Bad-Name=1"));
  assert.deepEqual(q.map((item) => `${item.source}:${item.value}`),
    ["tmdb:movie/603", "tmdb:tv/1399", "mal:11", "kinopub:56"]);
});

test("cards sharing any id become one title; kino.pub versions are both on it", async () => {
  const db = d1();
  await ensureSchema(db);
  await linkTitles(db, [
    cardEntry({ kinopub_id: 56, type: "movie", imdb_id: "tt0133093", tmdb_id: "movie/603" }),
    cardEntry({ kinopub_id: 90, type: "movie", kinopoisk_id: "301", tmdb_id: "movie/603" }),
    cardEntry({ kinopub_id: 7, type: "serial", tmdb_id: "tv/1399" }),
  ]);
  assert.deepEqual(keysOf(db), [
    "1|imdb:tt0133093", "2|kinopub:7", "1|kinopub:56", "1|kinopub:90", "1|kinopoisk:301",
    "1|tmdb:movie/603", "2|tmdb:tv/1399",
  ].sort((a, b) => a.split("|")[1].localeCompare(b.split("|")[1])));
  const titles = db.sqlite.prepare("SELECT id, kind, seed FROM title ORDER BY id").all().map((r) => `${r.id}:${r.kind}:${r.seed}`);
  assert.deepEqual(titles, ["1:movie:kinopub:56", "2:show:kinopub:7"]);
});

test("ids that point at two titles are not merged: noted as a conflict; a manual key moves", async () => {
  const db = d1();
  await ensureSchema(db);
  await linkTitles(db, [
    cardEntry({ kinopub_id: 1, imdb_id: "tt1" }),
    cardEntry({ kinopub_id: 2, imdb_id: "tt2" }),
  ]);
  // Card 3 says tt1 and tt2: two titles. Joins the oldest, the other key is a conflict.
  await linkTitles(db, [cardEntry({ kinopub_id: 3, imdb_id: "tt1", tmdb_id: "movie/9", kinopoisk_id: "77" })]);
  await linkTitles(db, [{ kind: "movie", keys: [
    { source: "kinopub", value: "3", method: "kinopub" }, { source: "imdb", value: "tt2", method: "card" },
  ] }]);
  const conflicts = db.sqlite.prepare("SELECT source, value, held_by, wanted_by FROM title_conflict").all();
  assert.deepEqual(conflicts.map((r) => `${r.source}:${r.value} ${r.held_by}→${r.wanted_by}`), ["imdb:tt2 2→1"]);
  // Someone settles it by hand: tt2 belongs with kino.pub 3.
  await linkTitles(db, [{ keys: [
    { source: "kinopub", value: "3", method: "kinopub" }, { source: "imdb", value: "tt2", method: "manual" },
  ] }]);
  await linkTitles(db, [cardEntry({ kinopub_id: 2, imdb_id: "tt2" })]);
  const tt2 = db.sqlite.prepare("SELECT title_id, method FROM title_key WHERE source = 'imdb' AND value = 'tt2'").get();
  assert.deepEqual({ ...tt2 }, { title_id: 1, method: "manual" }, "a manual key stays where it was put");
});

test("backfill: c2_card → titles with scores, a slice a call, then done", async () => {
  const db = d1();
  await ensureSchema(db);
  card(db, { kinopub_id: 1, type: "movie", imdb_id: "tt1", kinopoisk: 7.5, kinopoisk_votes: 100 });
  card(db, { kinopub_id: 2, type: "movie", imdb_id: "tt1" });
  card(db, { kinopub_id: 3, type: "serial", myshows_id: "" });
  assert.equal(await backfillTitles(db, readState, writeState, 2), 2);
  assert.equal(await backfillTitles(db, readState, writeState, 2), 1);
  assert.equal(await backfillTitles(db, readState, writeState, 2), 0);
  assert.equal(await readState(db, "titles:backfill"), "done");
  assert.deepEqual(keysOf(db), ["1|imdb:tt1", "1|kinopub:1", "1|kinopub:2", "2|kinopub:3"]);
  const score = db.sqlite.prepare("SELECT title_id, source, value, votes FROM title_score").all();
  assert.deepEqual(score.map((r) => `${r.title_id}:${r.source}=${r.value}/${r.votes}`), ["1:kinopoisk=7.5/100"]);
});

test("scheduled backfill runs in the first quarter of an hour only", async () => {
  const db = d1();
  card(db, { kinopub_id: 1, imdb_id: "tt1" });
  await scheduledRun({ CATALOG: db }, Date.UTC(2026, 10, 29, 6, 30));
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) AS n FROM title").get().n, 0);
  await scheduledRun({ CATALOG: db }, Date.UTC(2026, 10, 29, 7, 0));
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) AS n FROM title").get().n, 1);
});

test("GET /v1/title: many ids at once by any source, unlinked cards linked on the spot", async () => {
  const db = d1();
  card(db, { kinopub_id: 56, type: "movie", title_ru: "Матрица", title_original: "The Matrix", year: 1999,
    genres: "sci-fi, action", countries: "США, Австралия",
    imdb_id: "tt0133093", tmdb_id: "movie/603", kinopoisk_id: "301", kinopoisk: 8.5, kinopoisk_votes: 900000 });
  card(db, { kinopub_id: 90, type: "movie", tmdb_id: "movie/603", year: 1999 });
  card(db, { kinopub_id: 7, type: "serial", tmdb_id: "tv/1399", title_ru: "Игра престолов" });
  const env = { CATALOG: db };
  await ensureSchema(db);
  await linkTitles(db, [{ keys: [{ source: "kinopub", value: "56" }, { source: "mal", value: "11", method: "anilist" }] }]);

  const response = await handleTitles(new URL("https://x/v1/title?tmdb=movie/603,tv/1399,tv/1&any=mal:11,kinopub:90"),
    env, ensureSchema);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.deepEqual(body.missing, ["tmdb:tv/1"]);
  const matrix = body.results.find((r) => r.query === "tmdb:movie/603");
  assert.deepEqual(matrix.title, { ru: "Матрица", original: "The Matrix" });
  assert.equal(matrix.year, 1999);
  assert.equal(matrix.type, "movie");
  assert.deepEqual(matrix.genres, ["sci-fi", "action"]);
  assert.deepEqual(matrix.countries, ["США", "Австралия"]);
  assert.equal(matrix.poster, "/img/poster/by/kinopub/56");
  assert.equal(matrix.ids.imdb, "tt0133093");
  assert.equal(matrix.ids.mal, "11");
  assert.deepEqual(matrix.watch, [{ provider: "kinopub", id: 56 }, { provider: "kinopub", id: 90 }]);
  assert.deepEqual(matrix.ratings.kinopoisk, { value: 8.5, votes: 900000 });
  for (const query of ["mal:11", "kinopub:90"]) {
    assert.equal(body.results.find((r) => r.query === query).title_id, matrix.title_id);
  }
  assert.equal(body.results.find((r) => r.query === "tmdb:tv/1399").title.ru, "Игра престолов");
});

test("GET /v1/title: no ids is a 400, more than 100 too", async () => {
  const db = d1();
  assert.equal((await handleTitles(new URL("https://x/v1/title"), { CATALOG: db }, ensureSchema)).status, 400);
  const many = Array.from({ length: 101 }, (_, i) => `movie/${i}`).join(",");
  assert.equal((await handleTitles(new URL(`https://x/v1/title?tmdb=${many}`), { CATALOG: db }, ensureSchema)).status, 400);
});

test("keysOfKinopub: every id of the title, a manual key over a found one", async () => {
  const db = d1();
  await ensureSchema(db);
  await linkTitles(db, [{ kind: "show", keys: [
    { source: "kinopub", value: "129352", method: "kinopub" },
    { source: "must", value: "111", method: "search" },
    { source: "rottentomatoes", value: "tv/the_dig", method: "wikidata" },
  ] }]);
  await linkTitles(db, [{ kind: "show", keys: [
    { source: "kinopub", value: "129352", method: "kinopub" },
    { source: "must", value: "222", method: "manual" },
  ] }]);
  const keys = await keysOfKinopub(db, "129352");
  assert.deepEqual(keys.must, { value: "222", method: "manual" });
  assert.equal(keys.rottentomatoes.value, "tv/the_dig");
  assert.deepEqual(await manualKeysOfKinopub(db, "129352"), { must: "222" });
  assert.deepEqual(await keysOfKinopub(db, "1"), {});
});

test("sakhtvPage reads a show/movie key", () => {
  assert.equal(sakhtvPage("show/the-dig").url, "https://sakh.tv/show/the-dig/");
  assert.equal(sakhtvPage("movie/abc123").url, "https://sakh.tv/movie/abc123/");
  assert.equal(sakhtvPage("serial/x"), null);
  assert.equal(sakhtvPage(undefined), null);
});
