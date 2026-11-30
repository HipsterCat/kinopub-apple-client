import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { compactTitle, handleMust, normalize, pickProduct, plainText } from "./must.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

function kvEnv(documents = {}) {
  return {
    MUSTAPP_BEARER: "token",
    DOCUMENTS: {
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

const reply = (body, status = 200) => new Response(JSON.stringify(body), { status });

const inception = { id: 16615, type: "movie", title: "Inception", release_date: "2010-07-15", runtime: 8880 };
const doc = { id: 46813, type: "movie", title: "Inception: The Cobol Job", release_date: "2010-12-07", runtime: 900 };

test("names compare without case, ё and punctuation", () => {
  assert.equal(normalize("Ёлки: Новые!"), "елки новые");
});

test("the right type, year and name win", () => {
  const wanted = { type: "movie", titles: ["Inception"], year: 2010, runtime: 148 };
  assert.equal(pickProduct([doc, inception], wanted, [16615, 46813]).id, 16615);
  assert.equal(pickProduct([inception], { ...wanted, type: "show" }), null);
  assert.equal(pickProduct([inception], { ...wanted, year: 2014 }), null);
  assert.equal(pickProduct([{ ...inception, title: "x", title_ru: "Начало" }], { ...wanted, titles: ["Начало"] }).id, 16615);
});

test("review text loses HTML and Windows-1251 mojibake", () => {
  assert.equal(plainText("said вЂњincepвЂќ and itвЂ™s<b> </b>it"), "said “incep” and it’s it");
});

test("a title keeps reviews with text and the services with links", () => {
  const ru = { id: 1, type: "show", title: "Во все тяжкие", release_date: "2008-01-20",
    rate: { mustapp: 9.26150608, imdb: 9.5, rotten_tomatoes: null },
    show: { watch_count: 10, want_count: 2, reviews_count: 3 } };
  const reviews = { total: 3, watches: [
    { rate: 10, season: { number: 5 }, review: { body: " Ох ", reviewed_at: "2026-10-04" }, user: { uri: "a", name: " " }, discussion: { likes_count: 1 } },
    { rate: 3, review: { body: "<b> </b>" }, user: { uri: "b" } },
    { rate: 8, review: { body: "Great<b> </b>show\r\nreally" }, user: { uri: "c", name: "C" } },
  ] };
  const streamings = [{ name: "Netflix", type: "netflix", subscription_required: true, link: "https://www.netflix.com/title/70143836", price: null }];
  const body = compactTitle(ru, { title: "Breaking Bad" }, reviews, { total: 2125 }, streamings);
  assert.equal(body.titleOriginal, "Breaking Bad");
  assert.deepEqual(body.rating, { must: 9.3, votes: 2125, imdb: 9.5, rottenTomatoes: null });
  assert.equal(body.reviews.length, 2);
  assert.equal(body.reviews[1].body, "Great show\nreally");
  assert.deepEqual(body.reviews[0], { rate: 10, body: "Ох", date: "2026-10-04", season: 5, likes: 1, user: { uri: "a", name: "a" } });
  assert.equal(body.streamings[0].subscription, true);
});

test("/v1/must finds the title by name and caches the match", async () => {
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push([String(url), init.method, init.headers["Accept-Language"], init.headers.Bearer]);
    const path = new URL(url).pathname;
    if (path === "/api/search") return reply({ products: [46813, 16615] });
    if (path === "/api/products" && init.method === "POST") return reply([doc, inception]);
    if (path === "/api/products/16615") return reply({ ...inception, rate: { mustapp: 8.9 }, movie: { watch_count: 5 } });
    if (path.endsWith("/watches")) return reply({ total: 7, watches: [] });
    if (path.endsWith("/streamings")) return reply([]);
    return reply({}, 404);
  };
  const documents = {};
  const response = await handleMust(new URL("https://w/v1/must?tmdb=movie/27205&title=Inception&year=2010"), kvEnv(documents));
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.id, 16615);
  assert.equal(body.rating.votes, 7);
  assert.equal(documents["must:match:movie/27205"].body.id, 16615);
  assert.ok(calls.every(([, , , bearer]) => bearer === "token"));
  assert.ok(calls.some(([, , language]) => language === "ru"));
  assert.equal((await handleMust(new URL("https://w/v1/must?year=2010"), kvEnv())).status, 400);
});

test("a reviews page pages on from the offset and stops at the end", async () => {
  const asked = [];
  globalThis.fetch = async (url) => {
    asked.push(String(url));
    const watches = Array.from({ length: 40 }, (_, i) => ({
      rate: 8, review: { body: i % 2 ? `Отзыв ${i}` : "", reviewed_at: "2026-11-01" },
      discussion: { likes_count: i }, user: { uri: `u${i}` },
    }));
    return reply({ total: 80, watches });
  };
  const response = await handleMust(new URL("https://w/v1/must/16615/reviews?type=show&offset=40"), kvEnv(), null);
  const body = await response.json();
  assert.match(asked[0], /\/products\/16615\/seasons\/watches\?limit=40&offset=40&with_reviews=true/);
  assert.equal(body.total, 80);
  assert.equal(body.next, null);
  assert.equal(body.reviews.length, 20);
  assert.equal(body.reviews[0].body, "Отзыв 1");
});
