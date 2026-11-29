import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { fromAwards, handleAwards } from "./awards.js";
import { fromItem, handleDTDD, topicIndexFrom, withRussian } from "./dtdd.js";
import { fromPage, handleParentsGuide } from "./parentsguide.js";

const originalFetch = globalThis.fetch;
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

// MARK: - Awards

const KP_AWARDS = { total: 4, items: [
  { name: "Ника", win: false, imageUrl: "https://avatars.mds.yandex.net/get-kinopoisk-image/10853012/ef25bf4b-4eb5-43c3-a066-aa00fbc1b246/orig", nominationName: "Лучший фильм", year: 1998, persons: [] },
  { name: "Оскар", win: true, imageUrl: "https://avatars.mds.yandex.net/get-kinopoisk-image/10703859/02831fec/orig", nominationName: "Лучшая мужская роль", year: 2024, persons: [{ nameRu: "Киллиан Мерфи", nameEn: "Cillian Murphy" }] },
  { name: "Оскар", win: false, imageUrl: "https://x/oscar", nominationName: "Лучший звук", year: 2024, persons: [{ nameRu: "", nameEn: "Someone" }] },
  { name: "Сезарище тестовое", win: true, year: 2020 },
] };

test("awards: placeholder logo dropped, test rows dropped, newest and wins first", () => {
  const body = fromAwards(1, KP_AWARDS);
  assert.deepEqual(body.items.map((i) => [i.name, i.year, i.won]), [["Оскар", 2024, true], ["Оскар", 2024, false], ["Ника", 1998, false]]);
  assert.equal(body.items[2].logo, null);
  assert.deepEqual(body.items[0].persons, ["Киллиан Мерфи"]);
  assert.deepEqual(body.items[1].persons, ["Someone"]);
});

test("awards route: worker key, cached", async () => {
  let calls = 0;
  globalThis.fetch = async (url, init) => {
    calls += 1;
    assert.match(String(url), /\/films\/4664634\/awards$/);
    assert.equal(init.headers["X-API-KEY"], "k");
    return new Response(JSON.stringify(KP_AWARDS));
  };
  const e = env({ KINOPOISK_API_KEY: "k" });
  const url = new URL("https://w/v1/awards/by/kinopoisk/4664634");
  assert.equal((await (await handleAwards(url, e, null)).json()).items.length, 3);
  assert.equal((await (await handleAwards(url, e, null)).json()).items.length, 3);
  assert.equal(calls, 1);
  assert.equal((await handleAwards(new URL("https://w/v1/awards/by/kinopoisk/x"), e, null)).status, 400);
});

// MARK: - Parents Guide

const TITLE = {
  parentsGuide: { categories: [
    { category: { id: "VIOLENCE" }, severity: { id: "mildVotes" }, severityBreakdown: [
      { voteType: "NONE", votedFor: 223 }, { voteType: "MILD", votedFor: 1489 },
      { voteType: "MODERATE", votedFor: 316 }, { voteType: "SEVERE", votedFor: 88 }] },
    { category: { id: "NUDITY" }, severity: { id: "moderateVotes" }, severityBreakdown: [
      { voteType: "NONE", votedFor: 317 }, { voteType: "MILD", votedFor: 678 },
      { voteType: "MODERATE", votedFor: 2546 }, { voteType: "SEVERE", votedFor: 2377 }] },
    { category: { id: "SPOILERS" }, severity: null, severityBreakdown: [] },
  ] },
  certificates: { edges: [
    { node: { rating: "18+", country: { id: "RU" } } },
    { node: { rating: "16+", country: { id: "RU" } } },
    { node: { rating: "R", country: { id: "US" } } },
  ] },
  certificate: { rating: "R", ratingReason: "Rated R for some sexuality", ratingsBody: { id: "MPAA" } },
};
const PAGE = `<html><script id="__NEXT_DATA__" type="application/json">${JSON.stringify({ props: { pageProps: { contentData: { data: { title: TITLE } } } } })}</script></html>`;

test("parents guide: five categories in fixed order, levels 0…3, one certificate per country", () => {
  const body = fromPage("tt15398776", PAGE);
  assert.deepEqual(body.categories.map((c) => [c.id, c.severity, c.votes]), [["sex", 2, 5918], ["violence", 1, 2116]]);
  assert.deepEqual(body.categories[1].breakdown, [223, 1489, 316, 88]);
  assert.deepEqual(body.certificates, { RU: "18+", US: "R" });
  assert.deepEqual(body.certificate, { rating: "R", reason: "Rated R for some sexuality", body: "MPAA" });
  assert.equal(fromPage("tt1", "<html>challenge</html>"), null);
});

test("parents guide route: GraphQL first", async () => {
  let asked = null;
  globalThis.fetch = async (url, init) => {
    asked = { url: String(url), body: JSON.parse(init.body) };
    return new Response(JSON.stringify({ data: { title: TITLE } }));
  };
  const e = env();
  const response = await handleParentsGuide(new URL("https://w/v1/parents/by/imdb/tt15398776"), e, null);
  assert.equal(asked.url, "https://api.graphql.imdb.com/");
  assert.equal(asked.body.variables.id, "tt15398776");
  assert.deepEqual((await response.json()).certificates, { RU: "18+", US: "R" });
});

test("parents guide route: a bot wall is not cached as a miss", async () => {
  globalThis.fetch = async (url) => String(url).includes("graphql")
    ? new Response("{}", { status: 403 }) : new Response("<html>challenge</html>");
  const e = env();
  const response = await handleParentsGuide(new URL("https://w/v1/parents/by/imdb/tt15398776"), e, null);
  assert.equal(response.status, 502);
  assert.equal(e.DOCUMENTS.documents["parents:imdb:tt15398776"], undefined);
  globalThis.fetch = async (url) => String(url).includes("graphql")
    ? new Response("{}", { status: 403 }) : new Response(PAGE);
  const ok = await handleParentsGuide(new URL("https://w/v1/parents/by/imdb/tt15398776"), e, null);
  assert.equal((await ok.json()).categories.length, 2);
});

// MARK: - Does the Dog Die

const ITEM = { id: 10752, name: "Old Yeller", imdbId: "tt0050798", topicItemStats: [
  { topicId: 153, topicName: "a dog dies", yesSum: 57, noSum: 3, numComments: 7,
    severity: { levels: ["Implied", "Depicted", "Excessive"], counts: [2, 9, 1], verified: null } },
  { topicId: 9, topicName: "there's a jump scare", yesSum: 2, noSum: 40, numComments: 0, severity: null },
  { topicId: 10, topicName: "nobody voted", yesSum: 0, noSum: 12 },
] };

test("dtdd: present when yes > no, severity by most votes, categories joined", () => {
  const topics = topicIndexFrom([{ id: 153, topicCategoryId: 56 }], [{ id: 56, name: "Animal Injury or Death", topicSuperCategoryId: 3 }], [{ id: 3, name: "Disturbing Content", shortName: "Disturbing" }]);
  const body = fromItem("tt0050798", ITEM, topics);
  assert.deepEqual(body.topics.map((t) => [t.id, t.present]), [[153, true], [9, false]]);
  assert.deepEqual(body.topics[0].severity, { level: 2, of: 3, label: "Depicted", verified: false });
  assert.equal(body.topics[0].category, "Animal Injury or Death");
  assert.equal(body.topics[0].group, "Disturbing");
  assert.equal(body.topics[0].name_ru, "Гибель собаки");
  assert.equal(body.attribution.text, "Powered by DoesTheDogDie.com");
  assert.equal(withRussian(topics)[153].name_ru, "Гибель собаки");
  assert.equal(withRussian(topics)[153].group, "Disturbing");
});

test("dtdd route: no key → 503; with key: search by imdb, then the item", async () => {
  assert.equal((await handleDTDD(new URL("https://w/v1/dtdd/by/imdb/tt0050798"), env(), null)).status, 503);
  const asked = [];
  globalThis.fetch = async (url, init) => {
    asked.push(String(url).replace("https://www.doesthedogdie.com/api/v3", ""));
    assert.equal(init.headers["X-API-KEY"], "k");
    if (String(url).includes("/items?imdb=")) return new Response(JSON.stringify([ITEM]));
    if (String(url).endsWith("/items/10752")) return new Response(JSON.stringify(ITEM));
    return new Response("[]");
  };
  const e = env({ DTDD_API_KEY: "k" });
  const response = await handleDTDD(new URL("https://w/v1/dtdd/by/imdb/tt0050798"), e, null);
  assert.equal(response.status, 200);
  assert.ok(asked.includes("/items?imdb=tt0050798"));
  assert.ok(asked.includes("/items/10752"));
  assert.equal((await response.json()).url, "https://www.doesthedogdie.com/media/10752");
});
