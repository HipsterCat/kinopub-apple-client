import { test } from "node:test";
import assert from "node:assert/strict";
import { candidateSlugs, fromPage, handleCommonSense, slugify } from "./commonsense.js";

// Cut from commonsensemedia.org/movie-reviews/interstellar (2026-11-29), markup kept as served.
const PAGE = `
<script type="application/ld+json">{"@context":"https://schema.org","@graph":[{"@type":"Movie","@id":"https://www.commonsensemedia.org/movie-reviews/interstellar#movie","name":"Interstellar","dateCreated":"2014-09-04","sameAs":"http://www.imdb.com/title/tt0816692/"}]}</script>
<span class="rating__age">
      age 11+
    </span>
<p class="review-view-summary-oneliner">Ambitious intergalactic drama focuses on a father's promise.</p>
<div class="content-grid-content" data-text="&lt;p&gt;Parents need to know that &lt;em&gt;Interstellar&lt;/em&gt; is a sci-fi thriller.&lt;/p&gt; "> <button id="content-grid-item-parents-need-know" data-start-at="0" class="rating rating--sm"> <span class="rating__teaser rating__teaser-long" role="img"> <p>Parents need to know</p> </span> </button> </div>
<div class="content-grid-content" data-text="&lt;p&gt;Several scenes of intense peril.&lt;/p&gt; "> <button id="content-grid-item-violence" data-start-at="1" class="rating rating--sm rating--interactive"> <span class="rating__label">Violence &amp; Scariness</span> <span class="rating__score" role="img"> <i class="active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid"></i> </span> <span class="rating__teaser"> <p>Several</p> </span> </button> </div>
<div class="content-grid-content" data-text="&lt;p&gt;Strong language is infrequent: &quot;f---ing.&quot;&lt;/p&gt; "> <button id="content-grid-item-language" data-start-at="2" class="rating rating--sm rating--interactive"> <span class="rating__label">Language</span> <span class="rating__score" role="img"> <i class="active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid"></i> <i class="icon-circle-solid"></i> <i class="icon-circle-solid"></i> </span> </button> </div>
<div class="content-grid-content" data-text=""> <button id="content-grid-item-drugs" data-start-at="4" class="rating rating--sm rating--interactive rating--disabled"> <span class="rating__label">Drinking, Drugs &amp; Smoking</span> <span class="rating__score" role="img"> Not present </span> </button> </div>
<div class="content-grid-content" data-text="&lt;p&gt;Cooper is an attentive father.&lt;/p&gt;"> <button id="content-grid-item-role_model" data-start-at="6" class="rating rating--sm rating--interactive"> <span class="rating__label">Positive Role Models</span> <span class="rating__score" role="img"> <i class="active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid active"></i> <i class="icon-circle-solid"></i> <i class="icon-circle-solid"></i> </span> </button> </div>
<li class="slider__slide"> <h3>Parents Need to Know</h3> <div class="paragraph-inline paragraph-formatted"> <p>Parents need to know that <em>Interstellar</em> is a sci-fi thriller/family drama.</p> </div> </li>
<h2>Is It Any Good?</h2> <div class="ratings"> <span class="rating rating--inline"> <span class="rating__score" role="img"> <i class="active"></i> <i class="icon-star-solid active"></i> <i class="icon-star-solid active"></i> <i class="icon-star-solid active"></i> <i class="icon-star-solid active"></i> <i class="icon-star-solid"></i> </span></span></div>
<h2>Talk to Your Kids About ...</h2> <div class="reveal__content collapse"> <ul> <li><p>Families can talk about <em>Gravity</em>.</p> </li> <li><p>How would you describe the parents?</p> </li> </ul> </div>
`;

test("review page: age, scales (Not present = 0), positives, texts, stars, talking points", () => {
  const review = fromPage(PAGE, { imdb: "tt0816692", year: 2014 });
  assert.equal(review.age, 11);
  assert.equal(review.stars, 4);
  assert.equal(review.oneLiner, "Ambitious intergalactic drama focuses on a father's promise.");
  assert.equal(review.parentsNeedToKnow, "Parents need to know that Interstellar is a sci-fi thriller/family drama.");
  assert.deepEqual(review.topics.map((t) => [t.id, t.label, t.rating, t.positive]), [
    ["violence", "Violence & Scariness", 4, false],
    ["language", "Language", 2, false],
    ["drugs", "Drinking, Drugs & Smoking", 0, false],
    ["role_model", "Positive Role Models", 3, true],
  ]);
  assert.equal(review.topics[1].text, 'Strong language is infrequent: "f---ing."');
  assert.equal(review.topics[2].text, null);
  assert.deepEqual(review.talkingPoints, ["Families can talk about Gravity.", "How would you describe the parents?"]);
});

test("a page naming another IMDb id is not this title's", () => {
  assert.equal(fromPage(PAGE, { imdb: "tt0000001" }), null);
});

test("slugs: apostrophes dropped, & spelled out, year variant", () => {
  assert.equal(slugify("Harry Potter and the Sorcerer's Stone"), "harry-potter-and-the-sorcerers-stone");
  assert.equal(slugify("Spider-Man: No Way Home"), "spider-man-no-way-home");
  assert.equal(slugify("Fast & Furious"), "fast-and-furious");
  assert.equal(slugify("Amélie"), "amelie");
  assert.deepEqual(candidateSlugs(["Dune", "Dune"], 2021), ["dune", "dune-2021"]);
});

test("route: TMDB name → guessed page → kept answer", async () => {
  const kv = new Map();
  const env = {
    TMDB_READ_TOKEN: "t",
    DOCUMENTS: {
      get: async (k) => (kv.has(k) ? JSON.parse(kv.get(k)) : null),
      put: async (k, v) => kv.set(k, v),
    },
  };
  const calls = [];
  const fetcher = async (href) => {
    calls.push(href);
    if (href.includes("/3/find/tt0816692")) {
      return new Response(JSON.stringify({ movie_results: [{ title: "Interstellar", original_title: "Interstellar", release_date: "2014-11-05" }] }));
    }
    if (href.endsWith("/movie-reviews/interstellar")) return new Response(PAGE);
    return new Response("", { status: 404 });
  };
  const response = await handleCommonSense(new URL("https://w/v1/commonsense/by/imdb/tt0816692"), env, null, { fetcher });
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.age, 11);
  assert.equal(body.url, "https://www.commonsensemedia.org/movie-reviews/interstellar");
  assert.ok(kv.has("commonsense:v2:imdb:tt0816692"));
  const again = await handleCommonSense(new URL("https://w/v1/commonsense/by/imdb/tt0816692"), env, null, { fetcher });
  assert.equal((await again.json()).age, 11);
  assert.equal(calls.length, 2);
});

test("route: no page for the title is a kept 404", async () => {
  const kv = new Map();
  const env = {
    TMDB_READ_TOKEN: "t",
    DOCUMENTS: { get: async (k) => (kv.has(k) ? JSON.parse(kv.get(k)) : null), put: async (k, v) => kv.set(k, v) },
  };
  const fetcher = async (href) =>
    href.includes("/3/find/")
      ? new Response(JSON.stringify({ tv_results: [{ name: "Слово пацана", original_name: "Слово пацана", first_air_date: "2023-11-09" }] }))
      : new Response("", { status: 404 });
  const response = await handleCommonSense(new URL("https://w/v1/commonsense/by/imdb/tt29276489"), env, null, { fetcher });
  assert.equal(response.status, 404);
  assert.ok(kv.has("commonsense:v2:imdb:tt29276489"));
});
