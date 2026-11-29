import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import {
  KP_RATING_BASE, fromAniLibria, fromAniList, fromJikan, fromMALPage, handleRatings, kinopoiskRatings, pickAnime, ratingValue,
} from "./ratings.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

function kvEnv(documents = {}, extra = {}) {
  return {
    ...extra,
    DOCUMENTS: {
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

function reply(body, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

test("rating values: zero and missing are no rating, value rounded to one place", () => {
  assert.equal(ratingValue(null), null);
  assert.equal(ratingValue({ value: 0, count: 10 }), null);
  assert.deepEqual(ratingValue({ value: 6.42, count: 685, isActive: true }), { value: 6.4, votes: 685 });
  assert.deepEqual(ratingValue({ value: 7.1, count: 0 }), { value: 7.1, votes: null });
});

test("Kinopoisk: GraphQL answers both, the key is not used", async () => {
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push(String(url));
    const body = JSON.parse(init.body);
    assert.equal(init.headers["service-id"], "25");
    if (body.operationName === "MovieDetailsMobileRatingBase") {
      assert.equal(body.query, KP_RATING_BASE);
      return reply({ data: { movie: { rating: { kinopoisk: { isActive: true, count: 685, value: 6.4 } } } } });
    }
    return reply({ data: { movie: { rating: {
      imdb: { isActive: true, count: 1200, value: 6.1 },
      worldwideCritics: { isActive: true, count: 76, value: 91 },
      russianCritics: { isActive: true, count: 0, value: 0 },
    } } } });
  };
  const result = await kinopoiskRatings(1234, { KINOPOISK_API_KEY: "k" });
  assert.deepEqual(result.critics, { world: { value: 91, votes: 76 }, russia: null });
  assert.deepEqual(result.kinopoisk, { value: 6.4, votes: 685 });
  assert.deepEqual(result.imdb, { value: 6.1, votes: 1200 });
  assert.equal(result.source, "graphql");
  assert.ok(calls.every((url) => url.includes("graphql.kinopoisk.ru")));
});

test("Kinopoisk: a refused GraphQL falls back to the unofficial API with the key", async () => {
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("graphql")) return reply({ errors: [{ message: "the query is not allowed" }] }, 400);
    assert.equal(init.headers["X-API-KEY"], "secret");
    return reply({ ratingKinopoisk: 6.4, ratingKinopoiskVoteCount: 690, ratingImdb: null });
  };
  const result = await kinopoiskRatings(1234, { KINOPOISK_API_KEY: "secret" });
  assert.deepEqual(result.kinopoisk, { value: 6.4, votes: 690 });
  assert.equal(result.imdb, null);
  assert.equal(result.source, "unofficial");
});

test("Kinopoisk route: cached answer is served, an upstream failure keeps the last copy", async () => {
  const documents = {
    "ratings:kp:5": { fetchedAt: 0, body: { kinopoisk: { value: 7, votes: 10 }, imdb: null } },
  };
  globalThis.fetch = async () => { throw new Error("offline"); };
  const response = await handleRatings(new URL("https://w/v1/ratings/kinopoisk/5"), kvEnv(documents), null);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.stale, true);
  assert.equal(body.kinopoisk.value, 7);
});

test("anime pick: needs the year or the exact title", () => {
  const rows = [
    { mal: 1, year: 2023, titles: ["Something Else"] },
    { mal: 52991, year: 2023, titles: ["Sousou no Frieren", "Frieren: Beyond Journey's End"] },
  ];
  assert.equal(pickAnime(rows, { title: "Frieren: Beyond Journey’s End", year: 2023 }), 52991);
  assert.equal(pickAnime(rows, { title: "Unrelated", year: 2023 }), null);
  assert.equal(pickAnime(rows, { title: "Sousou no Frieren", year: null }), 52991);
});

test("Jikan maps onto MAL v2's names", () => {
  const mapped = fromJikan({ mal_id: 52991, title: "Sousou no Frieren", score: 9.28, scored_by: 712345,
                             rank: 1, popularity: 150, members: 1300000, aired: { from: "2023-09-29T00:00:00+00:00" } });
  assert.deepEqual(mapped, {
    id: 52991, title: "Sousou no Frieren", mean: 9.28, num_scoring_users: 712345, rank: 1, popularity: 150,
    statistics: { num_list_users: 1300000 }, start_date: "2023-09-29", source: "jikan",
  });
});

test("anime route: resolves by AniList, rates by Jikan, caches both", async () => {
  const documents = {};
  globalThis.fetch = async (url) => {
    if (String(url).includes("anilist")) {
      return reply({ data: { Page: { media: [
        { idMal: 52991, seasonYear: 2023, title: { romaji: "Sousou no Frieren", english: "Frieren" }, synonyms: [] },
      ] } } });
    }
    if (String(url).includes("myanimelist.net")) return reply({}, 403);
    if (String(url).includes("jikan")) return reply({ data: { mal_id: 52991, score: 9.3, scored_by: 700000 } });
    throw new Error(`unexpected ${url}`);
  };
  const response = await handleRatings(
    new URL("https://w/v1/ratings/anime?title=Sousou%20no%20Frieren&year=2023"), kvEnv(documents), null);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.id, 52991);
  assert.equal(body.mean, 9.3);
  assert.equal(body.num_scoring_users, 700000);
  assert.equal(documents["ratings:anime:v3:52991"].body.mean, 9.3);
  assert.equal(Object.keys(documents).filter((k) => k.startsWith("ids:mal:")).length, 1);
});

test("anime route: Jikan down, Shikimori's score without votes", async () => {
  globalThis.fetch = async (url) => {
    if (String(url).includes("jikan") || String(url).includes("myanimelist.net")) return reply({}, 504);
    return reply({ id: 5114, myanimelist_id: 5114, name: "FMA:B", score: "9.09", aired_on: "2009-04-05" });
  };
  const response = await handleRatings(new URL("https://w/v1/ratings/anime?mal=5114"), kvEnv(), null);
  const body = await response.json();
  assert.equal(body.source, "shikimori");
  assert.equal(body.mean, 9.09);
  assert.equal(body.num_scoring_users, null);
});

test("MAL page microdata: score, votes, rank, popularity, members", () => {
  const html = `<meta property="og:title" content="Sousou no Frieren">
    <div class="score-label score-9" itemprop="ratingValue">9.28</div>
    <span itemprop="ratingCount" style="display: none">712,345</span>
    <span class="numbers ranked" title="based on the top anime page.">Ranked <strong>#1</strong></span>
    <span class="numbers popularity">Popularity <strong>#150</strong></span>
    <span class="numbers members">Members <strong>1,300,000</strong></span>`;
  assert.deepEqual(fromMALPage(html, 52991), {
    id: 52991, title: "Sousou no Frieren", mean: 9.28, num_scoring_users: 712345, rank: 1, popularity: 150,
    statistics: { num_list_users: 1300000 }, start_date: null, source: "mal-page",
  });
  assert.equal(fromMALPage("<html>captcha</html>", 1), null);
});

test("anime route: MAL page first, with votes", async () => {
  globalThis.fetch = async (url) => {
    if (String(url).includes("myanimelist.net/anime/5114")) {
      return new Response(`<span itemprop="ratingValue">9.10</span><span itemprop="ratingCount">2,250,000</span>`);
    }
    throw new Error(`unexpected ${url}`);
  };
  const response = await handleRatings(new URL("https://w/v1/ratings/anime?mal=5114"), kvEnv(), null);
  const body = await response.json();
  assert.equal(body.source, "mal-page");
  assert.equal(body.num_scoring_users, 2250000);
});

test("Kinopoisk: the key also works under KINOPOISK_UNOFFICIAL_API_KEY", async () => {
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("graphql")) return reply({}, 503);
    assert.equal(init.headers["X-API-KEY"], "other");
    return reply({ ratingKinopoisk: 7.0, ratingKinopoiskVoteCount: 5 });
  };
  const result = await kinopoiskRatings(9, { KINOPOISK_UNOFFICIAL_API_KEY: "other" });
  assert.deepEqual(result.kinopoisk, { value: 7, votes: 5 });
});

test("Kinopoisk: a spent first key hands over to the second", async () => {
  const used = [];
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("graphql")) return reply({}, 503);
    used.push(init.headers["X-API-KEY"]);
    if (init.headers["X-API-KEY"] === "first") return reply({ message: "quota" }, 402);
    return reply({ ratingKinopoisk: 6.4, ratingKinopoiskVoteCount: 687 });
  };
  const result = await kinopoiskRatings(4855987, { KINOPOISK_API_KEY: "first", KINOPOISK_UNOFFICIAL_API_KEY: "second" });
  assert.deepEqual(used, ["first", "second"]);
  assert.deepEqual(result.kinopoisk, { value: 6.4, votes: 687 });
});

test("AniList: average score, voters from the distribution", () => {
  const mapped = fromAniList({
    id: 154587, siteUrl: "https://anilist.co/anime/154587", averageScore: 91, meanScore: 90,
    popularity: 420000, favourites: 52000,
    stats: { scoreDistribution: [{ score: 100, amount: 90000 }, { score: 90, amount: 60000 }, { score: 10, amount: 500 }] },
  });
  assert.equal(mapped.id, 154587);
  assert.equal(mapped.score, 91);
  assert.equal(mapped.votes, 150500);
  assert.equal(mapped.distribution.length, 3);
  assert.equal(fromAniList(null), null);
  assert.equal(fromAniList({ id: "x" }), null);
});

test("anime route: AniList rides along, and stands alone when MAL is silent", async () => {
  const documents = {};
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("anilist")) {
      assert.match(init.body, /idMal/);
      return reply({ data: { Media: { id: 154587, averageScore: 91, stats: { scoreDistribution: [{ score: 90, amount: 7 }] } } } });
    }
    return reply({}, 504);
  };
  const response = await handleRatings(new URL("https://w/v1/ratings/anime?mal=52991"), kvEnv(documents), null);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.mean, null);
  assert.equal(body.anilist.id, 154587);
  assert.equal(body.anilist.score, 91);
  assert.equal(body.anilist.votes, 7);
});

const LIBRIA_HIT = {
  id: 9542, alias: "sousou-no-frieren", year: 2023, name: { main: "Провожающая в последний путь Фрирен" },
  rating: { average: 9.47, votes: 45 }, episodes_total: 28, is_ongoing: false,
  shikimori: { id: 52991, url: "https://shikimori.io/animes/52991", votes: 72404, rating: 8.83 },
  mal: { id: 52991, url: "https://myanimelist.net/anime/52991", votes: 956757, rating: 9.24 },
};

test("AniLibria: release, Shikimori's own users and MAL's numbers from one search hit", () => {
  const mapped = fromAniLibria(LIBRIA_HIT);
  assert.equal(mapped.release.url, "https://anilibria.top/anime/releases/release/sousou-no-frieren");
  assert.equal(mapped.release.score, 9.47);
  assert.deepEqual(mapped.shikimori, { id: 52991, url: "https://shikimori.io/animes/52991", score: 8.83, votes: 72404 });
  assert.deepEqual(mapped.mal, { score: 9.24, votes: 956757 });
  assert.equal(fromAniLibria({ id: 1 }), null);
});

test("anime route: AniLibria's hit by MAL id fills MAL's votes and adds Shikimori", async () => {
  const documents = {};
  globalThis.fetch = async (url) => {
    if (String(url).includes("anilibria.top")) {
      assert.match(String(url), /query=Sousou/);
      return reply([{ ...LIBRIA_HIT, id: 10085, alias: "s2", mal: { id: 59978 }, shikimori: { id: 59978 } }, LIBRIA_HIT]);
    }
    if (String(url).includes("anilist")) return reply({ data: { Media: null } });
    if (String(url).includes("shikimori")) return reply({ id: 52991, score: "9.25" });
    return reply({}, 504);
  };
  const response = await handleRatings(
    new URL("https://w/v1/ratings/anime?mal=52991&title=Sousou%20no%20Frieren"), kvEnv(documents), null);
  const body = await response.json();
  assert.equal(body.mean, 9.24);
  assert.equal(body.num_scoring_users, 956757);
  assert.equal(body.source, "anilibria");
  assert.equal(body.anilibria.id, 9542);
  assert.equal(body.shikimori.score, 8.83);
  assert.equal(documents["ids:anilibria:52991"].hit.id, 9542);
});
