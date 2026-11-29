import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { handleWatch, justWatchNode, mergeOffers } from "./watch.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

function env(documents = {}) {
  return {
    TMDB_READ_TOKEN: "t",
    DOCUMENTS: {
      documents,
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

// Shapes measured on Sasha's Mac, 2026-11-29 (Shawshank: TMDB 278, JustWatch tm119206).
const REGIONS = {
  AE: { link: "x", flatrate: [{ provider_id: 629, provider_name: "OSN+", logo_path: "/osn.png", display_priority: 10 }],
        rent: [{ provider_id: 2, provider_name: "Apple TV Store", logo_path: "/a.png", display_priority: 5 }],
        buy: [{ provider_id: 2, provider_name: "Apple TV Store", logo_path: "/a.png", display_priority: 5 }] },
  RU: { ads: [{ provider_id: 557, provider_name: "More TV", logo_path: "/m.png", display_priority: 14 }] },
  US: { rent: [{ provider_id: 2, provider_name: "Apple TV Store", logo_path: "/a.png", display_priority: 13 }] },
};
const AE_OFFERS = [
  { monetizationType: "FLATRATE", presentationType: "_4K", standardWebURL: "https://osnplus.com/en/movie/19607",
    tvosDeeplink: null, retailPrice: null, package: { packageId: 629, clearName: "OSN+", icon: "/icon/1/s100/osn.png" } },
  { monetizationType: "RENT", presentationType: "HD", standardWebURL: "https://itunes.apple.com/ae/movie/id282875479",
    tvosDeeplink: "com.apple.TVMovies://product/x/282875479/movie", retailPrice: "AED 18.99", retailPriceValue: 18.99,
    package: { packageId: 2, clearName: "Apple TV Store", icon: "/icon/2/s100/itunes.png" } },
  { monetizationType: "BUY", presentationType: "HD", standardWebURL: "https://itunes.apple.com/ae/movie/id282875479",
    tvosDeeplink: "com.apple.TVMovies://product/x/282875479/movie", retailPrice: "AED 54.99", retailPriceValue: 54.99,
    package: { packageId: 2, clearName: "Apple TV Store", icon: "/icon/2/s100/itunes.png" } },
];

test("one country: subscription first, the service's link and lowest price from JustWatch", () => {
  const offers = mergeOffers({ country: "AE", regions: REGIONS, jw: { AE: AE_OFFERS } });
  assert.deepEqual(offers.map((o) => o.provider.name), ["OSN+", "Apple TV Store"]);
  assert.deepEqual(offers[0].kinds, ["flatrate"]);
  assert.equal(offers[0].url, "https://osnplus.com/en/movie/19607");
  assert.equal(offers[0].provider.logo, "https://image.tmdb.org/t/p/w154/osn.png");
  assert.deepEqual(offers[1].kinds, ["rent", "buy"]);
  assert.equal(offers[1].price, "AED 18.99");
  assert.equal(offers[1].tvos, "com.apple.TVMovies://product/x/282875479/movie");
});

test("all countries: each service once with its countries; Russia's poiskkino services added", () => {
  const offers = mergeOffers({ country: "ALL", regions: REGIONS, jw: {},
                               poiskkino: [{ name: "Иви", url: "https://www.ivi.ru/watch/1", logo: null }] });
  const apple = offers.find((o) => o.provider.id === "2");
  assert.deepEqual(apple.countries, ["AE", "US"]);
  assert.deepEqual(offers.find((o) => o.provider.id === "557").kinds, ["ads"]);
  assert.deepEqual(offers.find((o) => o.provider.name === "Иви").countries, ["RU"]);
});

test("JustWatch node: matched on the IMDb id and type, not the first hit", async () => {
  globalThis.fetch = async () => Response.json({ data: { popularTitles: { edges: [
    { node: { id: "tm1", objectType: "MOVIE", content: { externalIds: { imdbId: "tt0000001", tmdbId: 1 } } } },
    { node: { id: "ts320458", objectType: "SHOW", content: { originalReleaseYear: 2022,
      externalIds: { imdbId: "tt11280740", tmdbId: 95396 } } } },
  ] } } });
  assert.equal((await justWatchNode({ title: "Severance", imdb: "tt11280740", tmdb: "tv/95396" })).id, "ts320458");
  assert.equal((await justWatchNode({ title: "Severance", imdb: "tt9", tmdb: "movie/5" })).id, null);
});

test("route: TMDB and JustWatch cached in KV; a dead JustWatch still answers from TMDB", async () => {
  const e = env();
  let calls = 0;
  globalThis.fetch = async (url, init) => {
    calls += 1;
    if (String(url).includes("themoviedb")) return Response.json({ results: REGIONS });
    const body = JSON.parse(init.body);
    if (body.query.startsWith("query S")) {
      return Response.json({ data: { popularTitles: { edges: [
        { node: { id: "tm119206", objectType: "MOVIE", content: { externalIds: { imdbId: "tt0111161", tmdbId: 278 } } } },
      ] } } });
    }
    return Response.json({ data: { node: { offers: AE_OFFERS } } });
  };
  const url = new URL("https://w/v1/watch?tmdb=movie/278&imdb=tt0111161&title=Shawshank&country=AE");
  const first = await (await handleWatch(url, e, null)).json();
  assert.deepEqual(first.sources, ["tmdb", "justwatch"]);
  assert.equal(first.offers[0].provider.name, "OSN+");
  const before = calls;
  await handleWatch(url, e, null);
  assert.equal(calls, before, "second answer from KV");

  const cold = env();
  globalThis.fetch = async (u) => (String(u).includes("themoviedb")
    ? Response.json({ results: REGIONS }) : new Response("down", { status: 503 }));
  const fallback = await (await handleWatch(url, cold, null)).json();
  assert.deepEqual(fallback.sources, ["tmdb"]);
  assert.equal(fallback.offers.length, 2);
});

test("route: needs a TMDB or IMDb id", async () => {
  assert.equal((await handleWatch(new URL("https://w/v1/watch?title=x"), env(), null)).status, 400);
});
