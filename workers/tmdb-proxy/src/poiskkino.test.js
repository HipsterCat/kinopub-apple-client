import assert from "node:assert/strict";
import { afterEach, beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { resetSchemaForTests } from "./kinopoisk.js";
import { fromMovie, handlePoiskkino } from "./poiskkino.js";

const originalFetch = globalThis.fetch;
beforeEach(() => resetSchemaForTests());
afterEach(() => { globalThis.fetch = originalFetch; });

function env(extra = {}, documents = {}) {
  return {
    ...extra,
    DOCUMENTS: {
      documents,
      async get(key, options) {
        const value = documents[key];
        if (value == null) return null;
        return options?.type === "json" ? value : String(value);
      },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

const MATRIX = {
  id: 301, type: "movie", isSeries: false,
  externalId: { imdb: "tt0133093", tmdb: 603, kpHD: "x" },
  rating: { kp: 8.5, imdb: 8.7, filmCritics: 7.76, russianFilmCritics: 100, await: null },
  votes: { kp: 900000, imdb: 2000000, filmCritics: 154, russianFilmCritics: 9 },
  watchability: { items: [
    { name: "Иви", logo: { url: "https://x/ivi.png" }, url: "https://www.ivi.ru/watch/matrix" },
    { name: "Broken", url: null },
  ] },
  budget: { value: 63000000, currency: "$" },
  fees: { world: { value: 463517383, currency: "$" }, russia: { value: 0 }, usa: { value: 171479930, currency: "$" } },
};

test("poiskkino movie → watch links, KP critics, ids, money", () => {
  const body = fromMovie(MATRIX);
  assert.equal(body.imdb, "tt0133093");
  assert.equal(body.tmdb, "movie/603");
  assert.deepEqual(body.critics, { world: { value: 7.8, votes: 154 }, russia: { value: 100, votes: 9 } });
  assert.deepEqual(body.watch, [{ name: "Иви", url: "https://www.ivi.ru/watch/matrix", logo: "https://x/ivi.png" }]);
  assert.deepEqual(body.budget, { value: 63000000, currency: "$" });
  assert.equal(body.fees.russia, null);
  assert.equal(fromMovie({ id: 1, type: "tv-series", externalId: { tmdb: 1399 } }).tmdb, "tv/1399");
});

test("route: asks with the key and selectFields, caches, files ids and critics under the title", async () => {
  const db = d1();
  let asked = null;
  globalThis.fetch = async (url, init) => {
    asked = { url: String(url), key: init.headers["X-API-KEY"] };
    return new Response(JSON.stringify({ docs: [MATRIX] }));
  };
  const e = { ...env({ POISKKINO_API_KEY: "k" }), CATALOG: db };
  const response = await handlePoiskkino(new URL("https://w/v1/poiskkino/301?kinopub=56"), e, null);
  assert.equal(response.status, 200);
  assert.equal(asked.key, "k");
  assert.ok(asked.url.startsWith("https://api.poiskkino.dev/v1.5/movie?id=301&selectFields=id"));
  assert.ok(e.DOCUMENTS.documents["poiskkino:301"].body.watch.length === 1);
  const keys = db.sqlite.prepare("SELECT source, value FROM title_key ORDER BY source").all().map((r) => `${r.source}:${r.value}`);
  assert.deepEqual(keys, ["imdb:tt0133093", "kinopoisk:301", "kinopub:56", "tmdb:movie/603"]);
  const scores = db.sqlite.prepare("SELECT source FROM title_score ORDER BY source").all().map((r) => r.source);
  assert.deepEqual(scores, ["kinopoisk_critics", "kinopoisk_critics_ru"]);

  globalThis.fetch = async () => { throw new Error("must come from KV"); };
  assert.equal((await handlePoiskkino(new URL("https://w/v1/poiskkino/301"), e, null)).status, 200);
});

test("route: the day's allowance spent → last copy, never a request", async () => {
  const day = new Date().toISOString().slice(0, 10);
  const documents = {
    [`poiskkino:spent:${day}`]: 180,
    "poiskkino:5": { fetchedAt: 0, body: { kinopoisk_id: 5, watch: [] } },
  };
  globalThis.fetch = async () => { throw new Error("no request over the cap"); };
  const response = await handlePoiskkino(new URL("https://w/v1/poiskkino/5"), env({ POISKKINO_API_KEY: "k" }, documents), null);
  assert.equal(response.status, 200);
  assert.equal((await response.json()).stale, true);
  const none = await handlePoiskkino(new URL("https://w/v1/poiskkino/6"), env({ POISKKINO_API_KEY: "k" }, documents), null);
  assert.equal(none.status, 429);
});

test("route: no key yet", async () => {
  const response = await handlePoiskkino(new URL("https://w/v1/poiskkino/7"), env(), null);
  assert.equal(response.status, 503);
});
