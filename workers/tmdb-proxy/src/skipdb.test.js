import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { contributions, handleSkipDBContribute, introDBURL, parseTarget } from "./skipdb.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

// IntroDB's answer for Breaking Bad S1E2, as measured 2026-11-29.
const introdbBB = {
  imdb_id: "tt0903747", media_type: "tv", season: 1, episode: 2,
  intro: { start_ms: 314500, end_ms: 331000, confidence: 1, submission_count: 5 },
  recap: null,
  outro: { start_ms: 2843000, end_ms: 2901000, confidence: 1, submission_count: 1 },
  post_credits: null, no_intro: false, no_recap: false, no_outro: false,
};
const target = { imdb: "tt0903747", season: 1, episode: 2 };

function env(documents = {}, key = "skdb_test") {
  return {
    SKIPDB_API_KEY: key,
    DOCUMENTS: {
      async get(k) { return documents[k] ?? null; },
      async put(k, v) { documents[k] = v; },
    },
  };
}

test("ids only, both or neither of season and episode", () => {
  assert.deepEqual(parseTarget(new URLSearchParams("imdb=tt0903747&s=1&e=2")), target);
  assert.deepEqual(parseTarget(new URLSearchParams("imdb=tt0133093")), { imdb: "tt0133093", season: null, episode: null });
  assert.equal(parseTarget(new URLSearchParams("imdb=tt0903747&s=1")), null);
  assert.equal(parseTarget(new URLSearchParams("imdb=903747&s=1&e=2")), null);
  assert.equal(parseTarget(new URLSearchParams("imdb=tt0903747&s=0&e=2")), null);
});

test("a film asks IntroDB as a movie", () => {
  assert.equal(introDBURL({ imdb: "tt0133093", season: null, episode: null }),
               "https://api.introdb.app/segments?imdb_id=tt0133093&is_movie=true");
});

test("only kinds SkipDB lacks, without a runtime", () => {
  const skipdb = { segments: { intro: { start_ms: 314000, end_ms: 331000 }, recap: null, outro: null, preview: null } };
  assert.deepEqual(contributions(introdbBB, skipdb, target), [
    { imdb_id: "tt0903747", segment_type: "outro", start_ms: 2843000, end_ms: 2901000, season: 1, episode: 2 },
  ]);
});

test("unsure, too short or too long rows stay with IntroDB", () => {
  const skipdb = { segments: { intro: null, recap: null, outro: null, preview: null } };
  const introdb = {
    intro: { start_ms: 0, end_ms: 3000, confidence: 1 },
    recap: { start_ms: 0, end_ms: 60000, confidence: 0.5 },
    outro: { start_ms: 0, end_ms: 20 * 60_000, confidence: 1 },
  };
  assert.deepEqual(contributions(introdb, skipdb, target), []);
});

test("a film offers its end credits only", () => {
  const skipdb = { segments: { intro: null, recap: null, outro: null, preview: null } };
  const film = { intro: { start_ms: 0, end_ms: 60000, confidence: 1 },
                 outro: { start_ms: 7_000_000, end_ms: 7_400_000, confidence: 1 } };
  const offers = contributions(film, skipdb, { imdb: "tt0133093", season: null, episode: null });
  assert.deepEqual(offers.map((o) => o.segment_type), ["outro"]);
  assert.equal("season" in offers[0], false);
});

test("no key, nothing posted", async () => {
  globalThis.fetch = async () => { throw new Error("must not fetch"); };
  const request = new Request("https://w/v1/skipdb/contribute?imdb=tt0903747&s=1&e=2", { method: "POST" });
  const response = await handleSkipDBContribute(request, env({}, null), null);
  assert.equal(response.status, 503);
});

test("posts the missing kind once, with the key, and remembers it", async () => {
  const documents = {};
  const posts = [];
  globalThis.fetch = async (input, init = {}) => {
    const url = String(input);
    if (init.method === "POST") {
      posts.push({ auth: init.headers.Authorization, body: JSON.parse(init.body) });
      return new Response(JSON.stringify({ id: 1, status: "approved" }), { status: 201 });
    }
    if (url.startsWith("https://api.introdb.app/")) return new Response(JSON.stringify(introdbBB));
    return new Response(JSON.stringify({ segments: { intro: { start_ms: 1, end_ms: 9000 }, recap: null, outro: null, preview: null } }));
  };
  const request = () => new Request("https://w/v1/skipdb/contribute?imdb=tt0903747&s=1&e=2", { method: "POST" });
  const first = await (await handleSkipDBContribute(request(), env(documents), null)).json();
  assert.equal(first.status, "sent");
  assert.equal(posts.length, 1);
  assert.equal(posts[0].auth, "Bearer skdb_test");
  assert.equal(posts[0].body.segment_type, "outro");
  const again = await (await handleSkipDBContribute(request(), env(documents), null)).json();
  assert.equal(again.status, "checked_recently");
  assert.equal(posts.length, 1);
});
