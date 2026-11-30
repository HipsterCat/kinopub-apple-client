import assert from "node:assert/strict";
import { test } from "node:test";
import { combine, fromGraphQL, fromKinopoisk, fromMojoPage, handleBoxOffice } from "./boxoffice.js";

function env(documents = {}) {
  return {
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

// Avatar's figures as imdb.com's title page carries them (2026-11-30).
const AVATAR = {
  productionBudget: { budget: { amount: 237000000, currency: "USD" } },
  lifetimeGross: { total: { amount: 785221649, currency: "USD" } },
  worldwideGross: { total: { amount: 2923710708, currency: "USD" } },
  openingWeekendGross: { gross: { total: { amount: 77025481, currency: "USD" } }, weekendEndDate: "2009-12-20" },
};

// Box Office Mojo's markup, trimmed (Oppenheimer, 2026-11-30).
const MOJO = `<div class="a-section a-spacing-none mojo-performance-summary-table">
<h2>All Releases</h2>
<div class="a-section a-spacing-none"><span class="a-size-small">
   Domestic (<span class="percent">33.8%</span>)
 </span><br><span class="a-size-medium a-text-bold"><span class="money">$330,078,895</span></span></div>
<div class="a-section a-spacing-none"><span class="a-size-small">International (<span class="percent">66.2%</span>)</span><br>
<span class="a-size-medium a-text-bold"><span class="money">$645,732,438</span></span></div>
<div class="a-section a-spacing-none"><span class="a-size-small">Worldwide</span><br><span class="a-size-medium a-text-bold"><span class="money">$975,811,333</span></span></div>
</div>
<div class="a-section a-spacing-none mojo-summary-values mojo-hidden-from-mobile"><div class="a-section a-spacing-none"><span>Domestic Distributor</span><span>Universal Pictures</span></div><div class="a-section a-spacing-none"><span>Domestic Opening</span><span><a href="/release/rl1/weekend"><span class="money">$82,455,420</span></a></span></div><div class="a-section a-spacing-none"><span>Budget</span><span><span class="money">$100,000,000</span></span></div></div>`;

test("graphql: budget, domestic, worldwide, opening", () => {
  const part = fromGraphQL(AVATAR);
  assert.deepEqual(part.budget, { amount: 237000000, currency: "USD" });
  assert.equal(part.domestic.amount, 785221649);
  assert.equal(part.worldwide.amount, 2923710708);
  assert.equal(part.opening.amount, 77025481);
  assert.equal(part.openingDate, "2009-12-20");
  assert.equal(fromGraphQL({ productionBudget: null, lifetimeGross: null }), null);
});

test("mojo page: summary and values; a wall is undefined", () => {
  const part = fromMojoPage(MOJO);
  assert.equal(part.domestic.amount, 330078895);
  assert.equal(part.worldwide.amount, 975811333);
  assert.equal(part.opening.amount, 82455420);
  assert.equal(part.budget.amount, 100000000);
  assert.equal(fromMojoPage("<html>Robot check</html>"), undefined);
});

test("kinopoisk: types and currencies", () => {
  const part = fromKinopoisk({ total: 3, items: [
    { type: "BUDGET", amount: 300000000, currencyCode: "RUB" },
    { type: "RUS", amount: 1800000, currencyCode: "USD" },
    { type: "WORLD", amount: 0, currencyCode: "USD" },
  ] });
  assert.deepEqual(part.budget, { amount: 300000000, currency: "RUB" });
  assert.equal(part.russia.amount, 1800000);
  assert.equal(part.worldwide, null);
  assert.equal(fromKinopoisk({ items: [] }), null);
});

test("combine: IMDb first, Kinopoisk fills, international computed", () => {
  const body = combine("tt0499549", 251733, fromGraphQL(AVATAR), {
    source: "kinopoisk", budget: { amount: 1, currency: "USD" }, russia: { amount: 116000000, currency: "USD" },
  });
  assert.equal(body.budget.amount, 237000000);
  assert.equal(body.international.amount, 2923710708 - 785221649);
  assert.equal(body.russia.amount, 116000000);
  assert.deepEqual(body.sources, ["imdb", "kinopoisk"]);
});

test("handler: GraphQL down → Mojo page; kept; Kinopoisk quota does not fail it", async () => {
  const e = env();
  const deps = {
    graphQLTitle: async () => { throw new Error("HTTP 429"); },
    fetcher: async () => new Response(MOJO, { status: 200 }),
    kpGet: async () => { throw new Error("quota"); },
  };
  const response = await handleBoxOffice(new URL("https://w/v1/boxoffice?imdb=tt15398776&kinopoisk=4664634"), e, null, deps);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.worldwide.amount, 975811333);
  assert.deepEqual(body.sources, ["boxofficemojo"]);
  assert.ok(e.DOCUMENTS.documents["boxoffice:v1:tt15398776:4664634"]);
});

test("handler: everything failing is 502, not a kept miss", async () => {
  const e = env();
  const deps = {
    graphQLTitle: async () => { throw new Error("HTTP 429"); },
    fetcher: async () => new Response("wall", { status: 503 }),
  };
  const response = await handleBoxOffice(new URL("https://w/v1/boxoffice?imdb=tt15398776"), e, null, deps);
  assert.equal(response.status, 502);
  assert.equal(Object.keys(e.DOCUMENTS.documents).length, 0);
});
