import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { compactShow, handleTVmaze, plainText } from "./tvmaze.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

function kvEnv(documents = {}) {
  return {
    DOCUMENTS: {
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

function reply(body, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

const episode = (season, number, extra = {}) => ({
  id: season * 100 + number, season, number, name: `E${number}`, type: "regular",
  airdate: "2026-12-06", airtime: "21:00", airstamp: "2026-12-07T02:00:00+00:00", runtime: 60,
  rating: { average: 8.1 }, image: { medium: "m.jpg", original: "https://static.tvmaze.com/o.jpg" },
  summary: "<p>One <i>two</i> &amp; three.</p>", ...extra,
});

const show = {
  id: 82, url: "https://www.tvmaze.com/shows/82/x", name: "X", language: "English", status: "Running",
  network: { name: "HBO", country: { timezone: "America/New_York" } }, externals: { imdb: "tt1", thetvdb: 2 },
  _embedded: {
    episodes: [episode(1, 1), episode(1, 2), { ...episode(1, 3), number: null, type: "significant_special" }],
    nextepisode: episode(1, 2),
    previousepisode: episode(1, 1),
  },
};

test("summaries lose their HTML", () => {
  assert.equal(plainText("<p>One <i>two</i> &amp; three.</p><p>Next</p>"), "One two & three.\n\nNext");
  assert.equal(plainText(null), null);
});

test("compact show: timezone, next/previous, specials without a number dropped", () => {
  const body = compactShow(show);
  assert.equal(body.timezone, "America/New_York");
  assert.equal(body.episodes.length, 2);
  assert.deepEqual(body.next, {
    id: 102, season: 1, number: 2, name: "E2", type: "regular", airdate: "2026-12-06", airtime: "21:00",
    airstamp: "2026-12-07T02:00:00+00:00", runtime: 60, rating: 8.1,
    image: "https://static.tvmaze.com/o.jpg", summary: "One two & three.",
  });
});

test("route: lookup then one embedded call, kept in KV, served from KV next time", async () => {
  const calls = [];
  globalThis.fetch = async (url) => {
    calls.push(String(url));
    if (String(url).includes("/lookup/shows?imdb=tt0944947")) return reply({ id: 82 });
    if (String(url).includes("/shows/82?embed[]=episodes")) return reply(show);
    return reply({}, 500);
  };
  const documents = {};
  const env = kvEnv(documents);
  const first = await handleTVmaze(new URL("https://w/v1/tvmaze/show?imdb=tt0944947"), env);
  assert.equal(first.status, 200);
  assert.equal((await first.json()).id, 82);
  assert.ok(documents["tvmaze:imdb:tt0944947"].body);
  const second = await handleTVmaze(new URL("https://w/v1/tvmaze/show?imdb=tt0944947"), env);
  assert.equal(second.status, 200);
  assert.equal(calls.length, 2);
});

test("route: unknown show is a remembered 404, bad ids are 400", async () => {
  globalThis.fetch = async () => reply({}, 404);
  const documents = {};
  const missing = await handleTVmaze(new URL("https://w/v1/tvmaze/show?tvdb=5"), kvEnv(documents));
  assert.equal(missing.status, 404);
  assert.equal(documents["tvmaze:thetvdb:5"].body, null);
  const bad = await handleTVmaze(new URL("https://w/v1/tvmaze/show?imdb=abc"), kvEnv());
  assert.equal(bad.status, 400);
});

test("route: upstream failure serves the stale copy", async () => {
  globalThis.fetch = async () => reply({}, 503);
  const documents = { "tvmaze:imdb:tt0000001": { fetchedAt: 0, body: { id: 1, status: "Running" } } };
  const response = await handleTVmaze(new URL("https://w/v1/tvmaze/show?imdb=tt0000001"), kvEnv(documents));
  assert.equal(response.status, 200);
  assert.equal((await response.json()).stale, true);
});
