import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { aggregateRating, bandedCount, metacriticTones, claimValue, fromLetterboxdPage, fromMDBList, fromRTPage, handleCritics } from "./critics.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

// Shawshank's scorecard as rottentomatoes.com served it to Sasha's Mac (2026-11-29).
const scorecard = {
  audienceScore: { averageRating: "4.7", bandedRatingCount: "250,000+ Ratings", certified: false, scorePercent: "98%" },
  criticsScore: { averageRating: "8.40", certified: true, likedCount: 131, notLikedCount: 16, ratingCount: 147,
                  reviewCount: 147, scorePercent: "89%" },
  hideAudienceScore: false,
};
const rtHTML = `<media-scorecard-manager>
        <script
            id="media-scorecard-json"
            data-json="mediaScorecard"
            type="application/json">${JSON.stringify(scorecard)}</script>`;
const lbHTML = `<script type="application/ld+json">
/* <![CDATA[ */
{"@type":"Movie","aggregateRating":{"bestRating":5,"reviewCount":370726,"@type":"AggregateRating","ratingValue":4.6,"ratingCount":3280647}}
/* ]]> */
</script>`;

function kvEnv(documents = {}, extra = {}) {
  return {
    ...extra,
    DOCUMENTS: {
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

test("RT scorecard: critics with count and certified, audience with banded count", () => {
  assert.deepEqual(fromRTPage(rtHTML, "https://www.rottentomatoes.com/m/shawshank_redemption"), {
    url: "https://www.rottentomatoes.com/m/shawshank_redemption",
    critics: { score: 89, votes: 147, average: 8.4, certified: true, positive: 131, negative: 16 },
    audience: { score: 98, votes: 250000, average: 4.7, verified: false },
  });
  assert.equal(fromRTPage("<html></html>", "x"), null);
  assert.equal(bandedCount("5,000+ Ratings"), 5000);
});

test("Metacritic tones: this title's summary from the Nuxt payload, not another title's", () => {
  const nuxt = JSON.stringify([
    { url: 1, positiveCount: 2, neutralCount: 3, negativeCount: 3 }, "/movie/other/critic-reviews/", 8, 0,
    { url: 5, positiveCount: 6, neutralCount: 7, negativeCount: 3 }, "/movie/schindlers-list/critic-reviews/", 29, 1,
  ]);
  const html = `<script type="application/json" id="__NUXT_DATA__" data-ssr="true">${nuxt}</script>`;
  assert.deepEqual(metacriticTones(html, "https://www.metacritic.com/movie/schindlers-list/"),
                   { positive: 29, mixed: 1, negative: 0 });
  assert.deepEqual(metacriticTones("<p></p>", "https://www.metacritic.com/movie/x/"), {});
});

test("Letterboxd JSON-LD inside CDATA comments", () => {
  assert.deepEqual(fromLetterboxdPage(lbHTML, "https://letterboxd.com/film/the-shawshank-redemption/"), {
    url: "https://letterboxd.com/film/the-shawshank-redemption/", value: 4.6, votes: 3280647, reviews: 370726,
  });
  assert.equal(aggregateRating("<p>nothing</p>"), null);
});

test("Wikidata claim: preferred over normal, deprecated skipped", () => {
  const value = (v, rank = "normal") => ({ rank, mainsnak: { datavalue: { value: v } } });
  assert.equal(claimValue([value("old", "deprecated"), value("a"), value("b", "preferred")]), "b");
  assert.equal(claimValue(undefined), null);
});

test("MDBList ratings by source name", () => {
  const mapped = fromMDBList({ ratings: [
    { source: "tomatoes", value: 95, votes: 242 }, { source: "popcorn", value: 80, votes: 5000 },
    { source: "metacritic", value: 85, votes: 40 }, { source: "letterboxd", value: 4.1, votes: 1000 },
  ] });
  assert.equal(mapped.rotten_tomatoes.critics.score, 95);
  assert.equal(mapped.rotten_tomatoes.audience.votes, 5000);
  assert.equal(mapped.metacritic.score, 85);
  assert.equal(mapped.letterboxd.value, 4.1);
  assert.equal(mapped.roger_ebert, undefined);
  assert.deepEqual(fromMDBList({ ratings: [{ source: "rogerebert", value: 3.5, score: 88 }] }).roger_ebert,
    { url: null, stars: 3.5 });
  assert.equal(fromMDBList({ ratings: [{ source: "rogerebert", value: null, score: 100 }] }).roger_ebert.stars, 4);
});

test("route: Wikidata ids, then RT + Metacritic + Letterboxd pages, cached", async () => {
  const documents = {};
  const mcHTML = `<script type="application/ld+json">{"@type":"Movie","aggregateRating":{"ratingValue":82,"reviewCount":22}}</script>`;
  globalThis.fetch = async (url) => {
    const u = String(url);
    if (u.includes("list=search")) return Response.json({ query: { search: [{ title: "Q172241" }] } });
    if (u.includes("EntityData/Q172241")) {
      return Response.json({ entities: { Q172241: { claims: {
        P1258: [{ rank: "normal", mainsnak: { datavalue: { value: "m/shawshank_redemption" } } }],
        P1712: [{ rank: "normal", mainsnak: { datavalue: { value: "movie/the-shawshank-redemption" } } }],
        P6127: [{ rank: "normal", mainsnak: { datavalue: { value: "the-shawshank-redemption" } } }],
      } } } });
    }
    if (u.startsWith("https://www.rottentomatoes.com/m/shawshank_redemption")) return new Response(rtHTML);
    if (u.startsWith("https://www.metacritic.com/movie/the-shawshank-redemption/")) return new Response(mcHTML);
    if (u.startsWith("https://letterboxd.com/film/the-shawshank-redemption/")) return new Response(lbHTML);
    throw new Error(`unexpected ${u}`);
  };
  const response = await handleCritics(new URL("https://w/v1/ratings/critics?imdb=tt0111161&type=movie"), kvEnv(documents), null);
  const body = await response.json();
  assert.equal(body.rotten_tomatoes.critics.score, 89);
  assert.equal(body.metacritic.score, 82);
  assert.equal(body.metacritic.votes, 22);
  assert.equal(body.letterboxd.value, 4.6);
  assert.deepEqual(body.sources, ["rottentomatoes", "metacritic", "letterboxd"]);
  assert.equal(documents["ids:critics2:tt0111161"].ids.rottenTomatoes, "m/shawshank_redemption");

  // A site failing next time keeps its last copy.
  globalThis.fetch = async () => { throw new Error("offline"); };
  const again = await handleCritics(new URL("https://w/v1/ratings/critics?imdb=tt0111161&fresh=1"), kvEnv(documents), null);
  assert.equal((await again.json()).rotten_tomatoes.critics.score, 89);
});

test("MDBList only for titles RT or Metacritic know; Ebert's page from Wikidata P6932", async () => {
  const { criticsRatings } = await import("./critics.js");
  const asked = [];
  globalThis.fetch = async (url) => {
    const u = String(url);
    asked.push(u);
    if (u.includes("mdblist")) return Response.json({ ratings: [{ source: "rogerebert", value: 4 }] });
    return new Response("", { status: 404 });
  };
  const env = { MDBLIST_API_KEY: "k" };
  const none = await criticsRatings({ imdb: "tt1", type: "movie", ids: {}, env, previous: null });
  assert.ok(!asked.some((u) => u.includes("mdblist")), "no RT/MC: MDBList not asked");
  assert.equal(none.roger_ebert, null);
  asked.length = 0;
  const known = await criticsRatings({ imdb: "tt2", type: "movie", env, previous: null,
    ids: { rottenTomatoes: "m/x", rogerEbert: "schindlers-list-1993" } });
  assert.ok(asked.some((u) => u.includes("mdblist")));
  assert.equal(known.roger_ebert.url, "https://www.rogerebert.com/reviews/schindlers-list-1993");
});
