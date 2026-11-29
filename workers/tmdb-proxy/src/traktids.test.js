import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { ensureSchema, resetSchemaForTests } from "./kinopoisk.js";
import { keysOfKinopub, linkTitles } from "./titles.js";
import { rememberTraktIds, traktKeys } from "./traktids.js";

beforeEach(() => resetSchemaForTests());

const IDS = {
  trakt: 328254, slug: "now-that-i-can", imdb: null, tmdb: 334779, tvdb: 473125,
  plex: { guid: "6aa3f3a60df530af9dc0fd39", slug: "now-that-i-can-control" },
};

test("traktKeys maps Trakt's ids to our sources", () => {
  assert.deepEqual(traktKeys(IDS, "show"), {
    trakt: "328254", trakt_slug: "now-that-i-can", tmdb: "tv/334779", tvdb: "473125",
    plex: "6aa3f3a60df530af9dc0fd39", plex_slug: "now-that-i-can-control",
  });
});

test("Trakt's ids fill only the sources the title lacks, once per 30 days", async () => {
  const db = d1();
  await ensureSchema(db);
  await linkTitles(db, [{ kind: "show", keys: [
    { source: "kinopub", value: "5", method: "kinopub" },
    { source: "tvdb", value: "999", method: "manual" },
  ] }]);
  const documents = {};
  const env = {
    CATALOG: db, TRAKT_CLIENT_ID: "public",
    DOCUMENTS: {
      async get(key) { return documents[key] ? JSON.parse(documents[key]) : null; },
      async put(key, value) { documents[key] = value; },
    },
  };
  let calls = 0;
  globalThis.fetch = async (url, init) => {
    calls += 1;
    assert.equal(String(url), "https://api.trakt.tv/shows/tt1234567");
    assert.equal(init.headers["trakt-api-key"], "public");
    return new Response(JSON.stringify({ ids: { ...IDS, imdb: "tt1234567" } }), { status: 200 });
  };
  await rememberTraktIds(env, { kinopub: "5", imdb: "tt1234567", kind: "show" });
  await rememberTraktIds(env, { kinopub: "5", imdb: "tt1234567", kind: "show" });
  assert.equal(calls, 1);
  const keys = await keysOfKinopub(db, "5");
  assert.deepEqual(keys.tvdb, { value: "999", method: "manual" }, "a held source is left alone");
  assert.equal(keys.plex.value, "6aa3f3a60df530af9dc0fd39");
  assert.equal(keys.plex_slug.method, "trakt");
  assert.equal(keys.trakt.value, "328254");
  assert.equal(keys.tmdb.value, "tv/334779");
});
