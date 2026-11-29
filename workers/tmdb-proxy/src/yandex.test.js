import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { fromDigest, handleYandex } from "./yandex.js";

const originalFetch = globalThis.fetch;
beforeEach(() => { globalThis.fetch = originalFetch; });

// Trimmed from the live answer for ruw7709371 (Дюна, 2021), 2026-11-29.
const DIGEST = {
  view: { views: [
    { id: "ratingOverall", type: "/ugc/rating", rating: {} },
    { id: "zcud", type: "/ugc/review", time: 1686820215168,
      author: { name: "Олег Гладков", pic: "21493/enc-68a7", professionLevel: "Кинокритик 30 уровня", reviewsCount: 18704, verified: true },
      text: "Фильм «Дюна»…  ", rating: { val: 2, max: 5 }, reactions: { likesCount: 44, dislikesCount: 108 }, textLanguage: "RU" },
    { id: "more_reviews", type: "/ugc/button", title: "Ещё отзывы" },
  ] },
  ratingStats: { one: 21366, two: 10040, three: 20073, four: 50591, five: 123055, total: 225125, avgRating: 4.1 },
  pager: { totalCount: 13270, realCount: 1000 },
};

test("digest maps to rating, distribution and reviews", () => {
  const body = fromDigest(DIGEST, "ruw7709371");
  assert.deepEqual(body.rating, { value: 4.1, max: 5, votes: 225125, distribution: [21366, 10040, 20073, 50591, 123055] });
  assert.equal(body.reviews_total, 13270);
  assert.equal(body.reviews.length, 1);
  assert.equal(body.reviews[0].text, "Фильм «Дюна»…");
  assert.equal(body.reviews[0].level, "Кинокритик 30 уровня");
  assert.equal(body.reviews[0].avatar, "https://avatars.mds.yandex.net/get-yapic/21493/enc-68a7/islands-68");
  assert.equal(body.reviews[0].date, "2023-06-15T09:10:15.168Z");
});

test("empty digest is a miss", () => {
  assert.equal(fromDigest({ view: { views: [{ id: "ratingOverall", type: "/ugc/rating", rating: {} }] }, pager: { totalCount: 0 } }, "kp1"), null);
});

test("kp id → Wikidata → ruwiki page id → ugc object; enw tried when ruw is empty", async () => {
  const seen = [];
  globalThis.fetch = async (url) => {
    const u = String(url); seen.push(u);
    const r = (b) => new Response(JSON.stringify(b), { status: 200 });
    if (u.includes("haswbstatement")) return r({ query: { search: [{ title: "Q60834962" }] } });
    if (u.includes("Special:EntityData")) return r({ entities: { Q60834962: { sitelinks: { ruwiki: { title: "Дюна (фильм, 2021)" }, enwiki: { title: "Dune (2021 film)" } } } } });
    if (u.startsWith("https://ru.wikipedia.org")) return r({ query: { pages: { 7709371: { pageid: 7709371 } } } });
    if (u.startsWith("https://en.wikipedia.org")) return r({ query: { pages: { 1: { pageid: 1 } } } });
    if (u.includes("objectId=ruw7709371")) return r({ view: { views: [] }, pager: { totalCount: 0 } });
    if (u.includes("objectId=enw1")) return r(DIGEST);
    throw new Error(u);
  };
  const docs = {};
  const env = { DOCUMENTS: { async get(k) { return docs[k] ?? null; }, async put(k, v) { docs[k] = JSON.parse(v); } } };
  const response = await handleYandex(new URL("https://w/v1/ratings/yandex?kp=409424"), env, null);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.object_id, "enw1");
  assert.equal(body.wikidata, "Q60834962");
  assert.ok(seen.some((u) => u.includes("P2603%3D409424")));
});
