import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { ensureSchema, resetSchemaForTests } from "./kinopoisk.js";
import { cardEntry, linkTitles } from "./titles.js";
import { handleMust } from "./must.js";
import { mustStatus, resetMustSchemaForTests, runMustCatalog } from "./mustcatalog.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; resetSchemaForTests(); resetMustSchemaForTests(); });

const reply = (body, status = 200) => new Response(JSON.stringify(body), { status });
const NOW = Date.parse("2026-11-29T12:00:00Z");

function mustServer({ refuse = false } = {}) {
  const calls = [];
  globalThis.fetch = async (url, init) => {
    const { pathname } = new URL(url);
    calls.push(`${init.method} ${pathname}`);
    if (refuse) return reply({}, 429);
    if (pathname === "/api/search") {
      const { query } = JSON.parse(init.body);
      return reply({ products: query === "Начало" ? [46813, 16615] : [] });
    }
    if (pathname === "/api/products") {
      return reply([
        { id: 46813, type: "movie", title: "Начало: Афера", release_date: "2010-12-07", runtime: 900 },
        { id: 16615, type: "movie", title: "Начало", release_date: "2010-07-15", runtime: 8880 },
      ]);
    }
    if (pathname === "/api/products/16615") {
      return reply({ id: 16615, type: "movie", title: "Начало", release_date: "2010-07-15", runtime: 8880,
        rate: { mustapp: 8.918, imdb: 8.8, rotten_tomatoes: 86 }, movie: { watch_count: 83449, want_count: 12067, reviews_count: 1143 } });
    }
    if (pathname === "/api/products/16615/watches") return reply({ total: 52017, watches: [] });
    return reply({}, 404);
  };
  return calls;
}

function seed(db) {
  db.sqlite.exec(`INSERT INTO c2_card (kinopub_id, type, title_ru, title_original, year, runtime_min, imdb_id)
    VALUES (10, 'movie', 'Начало', 'Inception', 2010, 148, 'tt1375666'), (9, 'serial', 'Нет такого', NULL, 2020, NULL, NULL)`);
}

test("cron: a card is matched by name, stored, linked; a miss is remembered", async () => {
  const db = d1();
  seed(db);
  const calls = mustServer();
  const report = await runMustCatalog({ CATALOG: db }, NOW, { pause: async () => {} });
  assert.deepEqual(report.titles.map((t) => [t.kinopub_id, t.state, t.must_id ?? null]), [[10, "found", 16615], [9, "missing", null]]);
  const fetch = db.sqlite.prepare("SELECT * FROM must_fetch WHERE kinopub_id = 10").get();
  assert.equal(fetch.must_id, 16615);
  assert.equal(fetch.next_at, "2026-12-29T12:00:00.000Z");
  const row = db.sqlite.prepare("SELECT rate, votes, watch_count FROM must_title WHERE id = 16615").get();
  assert.deepEqual({ ...row }, { rate: 8.92, votes: 52017, watch_count: 83449 });
  const key = db.sqlite.prepare("SELECT title_id FROM title_key WHERE source = 'must' AND value = '16615'").get();
  const score = db.sqlite.prepare("SELECT value, votes FROM title_score WHERE source = 'must' AND title_id = ?").get(key.title_id);
  assert.deepEqual({ ...score }, { value: 8.92, votes: 52017 });
  // «Нет такого»: searched once, then the Russian name only (no original).
  assert.equal(calls.filter((c) => c === "POST /api/search").length, 2);

  const status = await mustStatus({ CATALOG: db });
  assert.deepEqual(status.counts, { found: 1, missing: 1 });
  assert.deepEqual(status.last.states, { found: 1, missing: 1 });

  // Next run: nothing new, nothing due.
  calls.length = 0;
  const again = await runMustCatalog({ CATALOG: db }, NOW + 300000, { pause: async () => {} });
  assert.deepEqual(again.titles, []);
  assert.equal(calls.length, 0);
});

test("cron: Must refusing pauses the crawl for an hour", async () => {
  const db = d1();
  seed(db);
  mustServer({ refuse: true });
  const report = await runMustCatalog({ CATALOG: db }, NOW, { pause: async () => {} });
  assert.match(report.paused, /429/);
  assert.deepEqual(await runMustCatalog({ CATALOG: db }, NOW, { pause: async () => {} }), { skipped: "paused" });
});

test("/v1/must answers a crawled card without searching", async () => {
  const db = d1();
  seed(db);
  // The card's own ids are under our title already (backfillTitles in production).
  await ensureSchema(db);
  await linkTitles(db, [cardEntry({ kinopub_id: 10, type: "movie", imdb_id: "tt1375666" })]);
  const calls = mustServer();
  await runMustCatalog({ CATALOG: db }, NOW, { pause: async () => {} });
  calls.length = 0;
  const response = await handleMust(new URL("https://w/v1/must?kinopub=10&title=Inception"), { CATALOG: db });
  assert.equal((await response.json()).id, 16615);
  assert.ok(!calls.includes("POST /api/search"));
  const byImdb = await handleMust(new URL("https://w/v1/must?imdb=tt1375666&title=x"), { CATALOG: db });
  assert.equal((await byImdb.json()).id, 16615);
  const missing = await handleMust(new URL("https://w/v1/must?kinopub=9&title=x"), { CATALOG: db });
  assert.equal(missing.status, 404);
});
