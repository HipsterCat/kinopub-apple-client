import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { afterEach, beforeEach, test } from "node:test";
import {
  ageLimit, backfillIds, collectIfMissing, collectTitle, episodeNames, filmFacts, idStatement,
  resetSchemaForTests, scheduledRun, writeState, SCHEDULED_DAILY_TITLES,
} from "./kinopoisk.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });
beforeEach(() => resetSchemaForTests());

/** D1's surface over node:sqlite: prepare/bind/run/first/all and batch. */
function d1() {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec(readFileSync(new URL("../schema/card2.sql", import.meta.url), "utf8"));
  const statement = (sql, params = []) => ({
    sql, params,
    bind: (...values) => statement(sql, values),
    async run() { sqlite.prepare(sql).run(...params); return { success: true }; },
    async first() { return sqlite.prepare(sql).get(...params) ?? null; },
    async all() { return { results: sqlite.prepare(sql).all(...params) }; },
  });
  return {
    sqlite,
    prepare: (sql) => statement(sql),
    async batch(list) {
      sqlite.exec("BEGIN");
      try {
        const out = [];
        for (const item of list) {
          const prepared = sqlite.prepare(item.sql);
          out.push(/^\s*select/i.test(item.sql)
            ? { results: prepared.all(...item.params) }
            : (prepared.run(...item.params), { success: true }));
        }
        sqlite.exec("COMMIT");
        return out;
      } catch (error) {
        sqlite.exec("ROLLBACK");
        throw error;
      }
    },
  };
}

function reply(body, status = 200) {
  return new Response(typeof body === "string" ? body : JSON.stringify(body), { status });
}

const FILM = {
  kinopoiskId: 4855987, kinopoiskHDId: "abc123", imdbId: "tt1234567",
  nameRu: "Бегущий по лезвию 2099", nameOriginal: "Blade Runner 2099",
  posterUrl: "https://kinopoiskapiunofficial.tech/images/posters/kp/4855987.jpg",
  coverUrl: "https://avatars.mds.yandex.net/get-ott/cover/orig",
  logoUrl: "https://avatars.mds.yandex.net/get-ott/logo/orig",
  ratingKinopoisk: 7.1, ratingKinopoiskVoteCount: 1200, ratingImdb: 6.8, ratingImdbVoteCount: 900,
  ratingFilmCritics: null, ratingAwait: 95, ratingAwaitCount: 3000,
  year: 2026, filmLength: 55, slogan: "Слоган", description: "Длинное описание", shortDescription: "Коротко",
  type: "TV_SERIES", serial: true, ratingMpaa: null, ratingAgeLimits: "age18",
  countries: [{ country: "США" }, { country: "Великобритания" }], genres: [{ genre: "фантастика" }],
};

function insertCard(db, row) {
  const columns = Object.keys(row);
  db.sqlite.prepare(`INSERT INTO c2_card (${columns.join(",")}) VALUES (${columns.map(() => "?").join(",")})`)
    .run(...Object.values(row));
}

test("film facts: age limit, countries, series, ids, images", () => {
  const facts = filmFacts(FILM);
  assert.equal(facts.card.rating_age_ru, 18);
  assert.equal(facts.card.countries, "США, Великобритания");
  assert.equal(facts.series, true);
  assert.equal(facts.ids.imdb, "tt1234567");
  assert.deepEqual(facts.ratings.kinopoisk, { value: 7.1, votes: 1200 });
  assert.equal(facts.ratings.kinopoisk_film_critics, null);
  assert.deepEqual(facts.images.map((image) => image.kind), ["poster", "cover", "logo"]);
  assert.equal(ageLimit("age0"), 0);
  assert.equal(ageLimit(null), null);
});

test("episode names from /seasons", () => {
  const rows = episodeNames({ items: [{ number: 1, episodes: [
    { seasonNumber: 1, episodeNumber: 1, nameRu: "Пилот" },
    { seasonNumber: 1, episodeNumber: 2, nameRu: null },
  ] }] });
  assert.deepEqual(rows, [{ season: 1, number: 1, name_ru: "Пилот" }]);
});

test("a title is stored: raw, card gaps filled, chosen values kept, ids, ratings, images, episode names", async () => {
  const db = d1();
  insertCard(db, {
    kinopub_id: 129358, kinopoisk_id: "4855987", title_ru: "Наше название", synopsis_ru: null,
    imdb_id: null, kinopoisk: null, imdb: 7.0, imdb_votes: 5000,
  });
  db.sqlite.prepare("INSERT INTO c2_episode (kinopub_id, season, number, name_ru) VALUES (129358, 1, 1, NULL)").run();
  db.sqlite.prepare("INSERT INTO c2_episode (kinopub_id, season, number, name_ru) VALUES (129358, 1, 2, 'Своё')").run();
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push(String(url));
    assert.equal(init.headers["X-API-KEY"], "k1");
    if (String(url).endsWith("/seasons")) {
      return reply({ items: [{ number: 1, episodes: [
        { seasonNumber: 1, episodeNumber: 1, nameRu: "Пилот" },
        { seasonNumber: 1, episodeNumber: 2, nameRu: "Чужое" },
      ] }] });
    }
    return reply(FILM);
  };
  const result = await collectTitle({ CATALOG: db, KINOPOISK_API_KEY: "k1" }, 129358, 4855987);
  assert.equal(result.state, "done");
  assert.equal(calls.length, 2);

  const card = db.sqlite.prepare("SELECT * FROM c2_card WHERE kinopub_id = 129358").get();
  assert.equal(card.title_ru, "Наше название", "a stored value is never overwritten");
  assert.equal(card.synopsis_ru, "Длинное описание");
  assert.equal(card.slogan, "Слоган");
  assert.equal(card.rating_age_ru, 18);
  assert.equal(card.imdb_id, "tt1234567");
  assert.equal(card.kinopoisk, 7.1);
  assert.equal(card.kinopoisk_votes, 1200);
  assert.equal(card.imdb, 7.0, "IMDb's own number stays");
  assert.equal(card.rating_await, 95);

  const raw = db.sqlite.prepare("SELECT endpoint, status FROM kp_raw ORDER BY endpoint").all();
  assert.deepEqual(raw.map((row) => row.endpoint), ["details", "seasons"]);
  const ids = Object.fromEntries(db.sqlite.prepare("SELECT source, value FROM title_ids").all()
    .map((row) => [row.source, row.value]));
  assert.deepEqual(ids, { kinopoisk: "4855987", imdb: "tt1234567", kinopoisk_hd: "abc123" });
  const ratings = db.sqlite.prepare("SELECT source FROM title_ratings ORDER BY source").all().map((row) => row.source);
  assert.deepEqual(ratings, ["imdb", "kinopoisk", "kinopoisk_await"]);
  const images = db.sqlite.prepare("SELECT kind, lang, source FROM c2_image ORDER BY kind").all();
  assert.deepEqual(images.map((row) => `${row.kind}/${row.lang}/${row.source}`),
    ["cover/ru/kinopoisk", "logo/ru/kinopoisk", "poster/ru/kinopoisk"]);
  const episodes = db.sqlite.prepare("SELECT number, name_ru FROM c2_episode ORDER BY number").all();
  assert.deepEqual(episodes.map((row) => row.name_ru), ["Пилот", "Своё"]);
  assert.equal(db.sqlite.prepare("SELECT state FROM kp_fetch").get().state, "done");

  // Again: images are not duplicated, and an opened title is not fetched twice.
  await collectTitle({ CATALOG: db, KINOPOISK_API_KEY: "k1" }, 129358, 4855987);
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) AS n FROM c2_image").get().n, 3);
  calls.length = 0;
  assert.equal(await collectIfMissing({ CATALOG: db, KINOPOISK_API_KEY: "k1" }, 129358, 4855987), null);
  assert.equal(calls.length, 0);
});

test("a card without a Kinopoisk id gets the one the app sent; another card's id is left alone", async () => {
  const db = d1();
  insertCard(db, { kinopub_id: 1, kinopoisk_id: null });
  insertCard(db, { kinopub_id: 2, kinopoisk_id: "999", slogan: null });
  globalThis.fetch = async () => reply({ ...FILM, serial: false, type: "FILM" });
  await collectTitle({ CATALOG: db, KINOPOISK_API_KEY: "k" }, 1, 4855987);
  await collectTitle({ CATALOG: db, KINOPOISK_API_KEY: "k" }, 2, 4855987);
  assert.equal(db.sqlite.prepare("SELECT kinopoisk_id FROM c2_card WHERE kinopub_id = 1").get().kinopoisk_id, "4855987");
  const other = db.sqlite.prepare("SELECT kinopoisk_id, slogan FROM c2_card WHERE kinopub_id = 2").get();
  assert.deepEqual({ ...other }, { kinopoisk_id: "999", slogan: null });
});

test("a manual id is never replaced, and a manual one replaces any other", async () => {
  const db = d1();
  await db.batch([
    db.prepare("CREATE TABLE title_ids (kinopub_id INTEGER, source TEXT, value TEXT, method TEXT, confidence REAL, updated_at TEXT, PRIMARY KEY (kinopub_id, source))"),
  ]);
  await idStatement(db, 1, "imdb", "tt1", "manual").run();
  await idStatement(db, 1, "imdb", "tt2", "kinopoisk").run();
  await idStatement(db, 1, "mal", "5", "anilist").run();
  await idStatement(db, 1, "mal", "6", "manual").run();
  const ids = Object.fromEntries(db.sqlite.prepare("SELECT source, value FROM title_ids").all().map((r) => [r.source, r.value]));
  assert.deepEqual(ids, { imdb: "tt1", mal: "6" });
});

test("404 is a miss; a network error is retried later; spent keys try the second, then stop the run", async () => {
  const db = d1();
  insertCard(db, { kinopub_id: 10, kinopoisk_id: "10" });
  insertCard(db, { kinopub_id: 11, kinopoisk_id: "11" });
  insertCard(db, { kinopub_id: 12, kinopoisk_id: "12" });
  const env = { CATALOG: db, KINOPOISK_API_KEY: "a", KINOPOISK_UNOFFICIAL_API_KEY: "b" };
  const keys = [];
  globalThis.fetch = async (url, init) => {
    keys.push(init.headers["X-API-KEY"]);
    if (String(url).endsWith("/12")) return reply("", 404);
    if (String(url).endsWith("/11")) throw new Error("timeout");
    return reply("", 402);
  };
  const report = await scheduledRun(env, Date.UTC(2026, 10, 29, 6, 30));
  assert.deepEqual(report.titles.map((t) => `${t.kinopub_id}:${t.state}`), ["12:miss", "11:error", "10:spent"]);
  assert.deepEqual(keys.slice(-2), ["a", "b"], "the second key is tried after a 402");
  const states = Object.fromEntries(db.sqlite.prepare("SELECT kinopoisk_id, state FROM kp_fetch").all()
    .map((r) => [r.kinopoisk_id, r.state]));
  assert.deepEqual(states, { 11: "error", 12: "miss" }, "spent is not an attempt");
  assert.equal((await scheduledRun(env, Date.UTC(2026, 10, 29, 6, 45))).skipped, "spent");
  const retry = db.sqlite.prepare("SELECT attempts, next_at FROM kp_fetch WHERE kinopoisk_id = 11").get();
  assert.equal(retry.attempts, 1);
  assert.ok(retry.next_at > new Date().toISOString());
});

test("scheduled order: newest kino.pub id first, a cursor walks down, finished titles are skipped", async () => {
  const db = d1();
  for (let id = 1; id <= 12; id += 1) insertCard(db, { kinopub_id: id, kinopoisk_id: String(100 + id) });
  insertCard(db, { kinopub_id: 13, kinopoisk_id: null });
  const asked = [];
  globalThis.fetch = async (url) => {
    asked.push(Number(String(url).split("/").pop()));
    return reply({ ...FILM, serial: false, type: "FILM" });
  };
  const env = { CATALOG: db, KINOPOISK_API_KEY: "k" };
  await scheduledRun(env, Date.UTC(2026, 10, 29, 6, 30));
  assert.deepEqual(asked, [112, 111, 110, 109, 108, 107, 106, 105]);
  asked.length = 0;
  await scheduledRun(env, Date.UTC(2026, 10, 29, 6, 45));
  assert.deepEqual(asked, [104, 103, 102, 101]);
  asked.length = 0;
  await scheduledRun(env, Date.UTC(2026, 10, 29, 7, 30));
  assert.deepEqual(asked, [], "pass done; nothing is fetched twice");
});

test("ids backfill from card columns, a slice an hour, keeps what is there", async () => {
  const db = d1();
  insertCard(db, { kinopub_id: 1, imdb_id: "tt1", tmdb_id: "movie/5", kinopoisk_id: "7" });
  insertCard(db, { kinopub_id: 2, imdb_id: "tt2", myshows_id: "" });
  const env = { CATALOG: db };
  await scheduledRun(env, Date.UTC(2026, 10, 29, 6, 30));
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) AS n FROM title_ids").get().n, 0, "not in this quarter");
  await idStatement(db, 1, "imdb", "tt-manual", "manual").run();
  await backfillIds(env, 1);
  await backfillIds(env, 1);
  await backfillIds(env, 1);
  const rows = db.sqlite.prepare("SELECT kinopub_id, source, value FROM title_ids ORDER BY kinopub_id, source").all()
    .map((r) => `${r.kinopub_id}:${r.source}=${r.value}`);
  assert.deepEqual(rows, ["1:imdb=tt-manual", "1:kinopoisk=7", "1:tmdb=movie/5", "2:imdb=tt2"]);
});

test("the scheduled run stops at its daily share, so opened titles and live ratings keep some quota", async () => {
  const db = d1();
  insertCard(db, { kinopub_id: 1, kinopoisk_id: "1" });
  insertCard(db, { kinopub_id: 2, kinopoisk_id: "2" });
  let asked = 0;
  globalThis.fetch = async () => { asked += 1; return reply({ ...FILM, serial: false, type: "FILM" }); };
  const env = { CATALOG: db, KINOPOISK_API_KEY: "k" };
  const time = Date.UTC(2026, 10, 29, 6, 30);
  await scheduledRun(env, time);
  await writeState(db, "kp:scheduled:2026-11-29", SCHEDULED_DAILY_TITLES - 1);
  db.sqlite.exec("DELETE FROM kp_fetch; DELETE FROM worker_state WHERE key = 'kp:cursor'");
  asked = 0;
  const report = await scheduledRun(env, time);
  assert.equal(asked, 1);
  assert.equal(report.titles.length, 1);
  assert.equal((await scheduledRun(env, time)).skipped, "daily share used");
});
