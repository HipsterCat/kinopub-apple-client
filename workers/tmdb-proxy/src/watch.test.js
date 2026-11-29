import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { handleWatch, justWatchNode, mergeOffers, providerList, serviceKey } from "./watch.js";
import { d1 } from "./d1.testing.js";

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

test("Russia: Kinopoisk's names join JustWatch's services; our Кинопоиск HD link wins; no discs", () => {
  const regions = { RU: { flatrate: [
    { provider_id: 115, provider_name: "Okko", logo_path: "/okko.png", display_priority: 1 },
    { provider_id: 570, provider_name: "Premier", logo_path: "/p.png", display_priority: 2 },
    { provider_id: 117, provider_name: "Kinopoisk", logo_path: "/kp.png", display_priority: 3 },
  ], rent: [{ provider_id: 115, provider_name: "Okko", logo_path: "/okko.png", display_priority: 1 }] } };
  const jw = { RU: [
    { monetizationType: "RENT", standardWebURL: "https://okko.tv/movie/anora", retailPrice: "1,00₽", retailPriceValue: 1,
      package: { packageId: 115, clearName: "Okko" } },
    { monetizationType: "BUY", standardWebURL: "https://amazon/dvd", retailPrice: "$9", retailPriceValue: 9,
      package: { packageId: 50, clearName: "Amazon DVD / Blu-ray" } },
  ] };
  const poiskkino = [
    { name: "Okko", url: "https://okko.tv/movie/anora?utm=1" },
    { name: "PREMIER", url: "https://premier.one/show/anora" },
    { name: "Kinopoisk HD", url: "https://hd.kinopoisk.ru/?rt=x" },
    { name: "START", url: "https://start.ru/watch/anora", logo: "https://ya/start" },
  ];
  const own = [{ id: "117", name: "Кинопоиск", kind: "flatrate", url: "https://hd.kinopoisk.ru/film/abc123" }];
  const offers = mergeOffers({ country: "RU", regions, jw, poiskkino, own });
  assert.deepEqual(offers.map((o) => o.provider.name).sort(), ["Okko", "Premier", "START", "Кинопоиск"]);
  const okko = offers.find((o) => o.provider.id === "115");
  assert.equal(okko.url, "https://okko.tv/movie/anora");
  assert.equal(okko.price, null, "a subscription service shows no rental price");
  assert.equal(offers.find((o) => o.provider.id === "117").url, "https://hd.kinopoisk.ru/film/abc123");
  assert.equal(offers.find((o) => o.provider.id === "570").url, "https://premier.one/show/anora");
  assert.equal(serviceKey("Иви"), serviceKey("ivi"));
});

test("all countries with near: services there come first within a kind", () => {
  const regions = { AE: { flatrate: [{ provider_id: 629, provider_name: "OSN+", display_priority: 10 }] },
    US: { flatrate: [{ provider_id: 8, provider_name: "Netflix", display_priority: 1 }] },
    GB: { flatrate: [{ provider_id: 8, provider_name: "Netflix", display_priority: 1 }] } };
  const offers = mergeOffers({ country: "ALL", regions, jw: {}, near: "AE" });
  assert.deepEqual(offers.map((o) => o.provider.name), ["OSN+", "Netflix"]);
});

test("route: our catalog adds Кинопоиск HD and TVOE (page by its slug) for Russia", async () => {
  const e = env();
  e.CATALOG = d1();
  e.CATALOG.sqlite.exec(`INSERT INTO c2_card (kinopub_id, kinopoisk_id, kinopoisk_hd_id, tvoe_id, tvoe_alias)
    VALUES (9, '5405057', '46c5df1e2d51b8e7a3c0b7a95e7f0e3d', 'abc', 'anora')`);
  globalThis.fetch = async () => new Response("down", { status: 503 });
  const body = await (await handleWatch(new URL("https://w/v1/watch?imdb=tt28607951&kinopub=9&country=RU"), e, null)).json();
  assert.deepEqual(body.sources, ["catalog"]);
  assert.deepEqual(body.offers.map((o) => [o.provider.name, o.kinds[0], o.url]), [
    ["Кинопоиск", "flatrate", "https://hd.kinopoisk.ru/film/46c5df1e2d51b8e7a3c0b7a95e7f0e3d"],
    ["TVOE", "free", "https://tvoe.live/p/anora"],
  ]);
});

test("a Russian service not on this title in TMDB still takes TMDB's id from the country list", () => {
  const catalog = [{ id: "1234", name: "Start", logo: "https://tmdb/start.png" }];
  const offers = mergeOffers({ country: "RU", regions: {}, jw: {}, catalog,
                               poiskkino: [{ name: "START", url: "https://start.ru/x" }, { name: "Wink", url: "https://wink.ru/x" }] });
  assert.deepEqual(offers.map((o) => [o.provider.id, o.provider.name]), [["1234", "Start"], ["kp:Wink", "Wink"]]);
});

test("providers: each once at its best place, Russia's added under their /v1/watch ids", () => {
  const list = providerList([
    [{ id: "8", name: "Netflix", logo: null, rank: 3 }, { id: "117", name: "Kinopoisk", logo: null, rank: 1 }],
    [{ id: "8", name: "Netflix", logo: null, rank: 2 }],
  ], true);
  // Russia's own lead, Кинопоиск under TMDB's id and the name Russians know; then TMDB's order.
  assert.deepEqual(list.slice(0, 2).map((p) => [p.id, p.name]), [["117", "Кинопоиск"], ["kp:Okko", "Okko"]]);
  assert.ok(list.find((p) => p.id === "kp:START").logo.startsWith("https://avatars.mds.yandex.net/"));
  assert.ok(list.some((p) => p.id === "tvoe"));
  assert.equal(list.filter((p) => p.id === "117").length, 1);
  assert.equal(list.at(-1).id, "8");
});

test("Wink, TVOE, Иви and Okko get the worker's own logo; others keep theirs", async () => {
  const { withOwnLogo } = await import("./watch.js");
  const { handleWatchLogo } = await import("./watchlogos.js");
  const origin = "https://w.example";
  assert.equal(withOwnLogo({ name: "Wink", logo: "https://ya/w" }, origin), `${origin}/v1/watch/logo/wink.png`);
  assert.equal(withOwnLogo({ name: "Okko", logo: "https://ya/o" }, origin), `${origin}/v1/watch/logo/okko.png`);
  assert.equal(withOwnLogo({ name: "Иви", logo: "https://ya/i" }, origin), `${origin}/v1/watch/logo/ivi.png`);
  assert.equal(withOwnLogo({ name: "Кинопоиск", logo: "https://ya/k" }, origin), `${origin}/v1/watch/logo/kinopoisk.png`);
  assert.equal(withOwnLogo({ name: "Netflix", logo: "https://t/n" }, origin), "https://t/n");
  assert.equal(withOwnLogo({ name: "TVOE", logo: null }, origin), `${origin}/v1/watch/logo/tvoe.png`);
  const res = handleWatchLogo(new URL(`${origin}/v1/watch/logo/wink.png`));
  assert.equal(res.headers.get("content-type"), "image/png");
  const bytes = new Uint8Array(await res.arrayBuffer());
  assert.deepEqual([...bytes.slice(1, 4)], [0x50, 0x4e, 0x47]);
  assert.equal(handleWatchLogo(new URL(`${origin}/v1/watch/logo/nope.png`)).status, 404);
});

test("route: AniLibria's release of the anime, by the MAL id under our title", async () => {
  const e = env({ "ids:anilibria:52991": { fetchedAt: Date.now(), hit: { id: 9542, alias: "sousou-no-frieren" } } });
  e.CATALOG = d1();
  e.CATALOG.sqlite.exec(`CREATE TABLE IF NOT EXISTS title_key (source TEXT, value TEXT, title_id INTEGER);
    INSERT INTO title_key VALUES ('kinopub', '77', 5), ('mal', '52991', 5)`);
  globalThis.fetch = async () => new Response("down", { status: 503 });
  const body = await (await handleWatch(new URL("https://w/v1/watch?imdb=tt22248376&kinopub=77&country=RU"), e, null)).json();
  assert.deepEqual(body.offers.map((o) => [o.provider.id, o.kinds[0], o.url]), [
    ["anilibria", "free", "https://anilibria.top/anime/releases/release/sousou-no-frieren"],
  ]);
});

test("More TV is Wink: dropped beside Wink, renamed without it", async () => {
  const { withoutMoreTv, providerList } = await import("./watch.js");
  assert.deepEqual(withoutMoreTv([{ name: "Wink" }, { name: "More TV" }]).map((p) => p.name), ["Wink"]);
  assert.deepEqual(withoutMoreTv([{ name: "more.tv" }, { name: "Okko" }]).map((p) => p.name), ["Wink", "Okko"]);
  const list = providerList([[{ id: "557", name: "More TV", rank: 3 }, { id: "9", name: "Wink", rank: 5 }]], true);
  assert.equal(list.filter((p) => /wink|more/i.test(p.name)).length, 1);
  assert.equal(list.find((p) => p.name === "Wink").id, "9");
});

test("Sasha's marks for every Russian service, by any spelling of its name", async () => {
  const { withOwnLogo } = await import("./watch.js");
  const o = "https://w.example";
  for (const [name, key] of [["Амедиатека", "amediateka"], ["AniLibria", "anilibria"], ["KION", "kion"],
    ["PREMIER", "premier"], ["Rutube", "rutube"], ["Смотрим", "smotrim"], ["START", "start"],
    ["VK Видео", "vkvideo"], ["VK Video", "vkvideo"], ["Zona", "zona"], ["SakhTV", "sakhtv"]]) {
    assert.equal(withOwnLogo({ name, logo: "x" }, o), `${o}/v1/watch/logo/${key}.png`, name);
  }
});

test("route: SakhTV by the card's kp id, serial page by its slug; hidden titles left out", async () => {
  const e = env();
  e.CATALOG = d1();
  e.CATALOG.sqlite.exec(`INSERT INTO c2_card (kinopub_id, kinopoisk_id, imdb_id) VALUES (12, '277537', 'tt0773262')`);
  e.CATALOG.sqlite.exec(`INSERT INTO sakhtv_title (type, id, slug, kp_id, imdb_id, hidden, has_sources)
    VALUES ('serial', 1, 'dexter', 277537, 'tt0773262', 0, 1), ('movie', 2, 'gone-2020', 1926, 'tt0094074', 1, 1)`);
  globalThis.fetch = async () => new Response("down", { status: 503 });
  const body = await (await handleWatch(new URL("https://w/v1/watch?imdb=tt0773262&kinopub=12&country=RU"), e, null)).json();
  assert.deepEqual(body.offers.map((o) => [o.provider.id, o.kinds[0], o.url]), [
    ["sakhtv", "flatrate", "https://sakh.tv/show/dexter/"],
  ]);
  const hidden = await (await handleWatch(new URL("https://w/v1/watch?imdb=tt0094074&kp=1926&country=RU"), e, null)).json();
  assert.equal(hidden.offers.length, 0);
});

test("route: a title newer than our cards finds its TVOE page by name and year", async () => {
  const e = env();
  e.CATALOG = d1();
  e.CATALOG.sqlite.exec(`INSERT INTO tvoe_title (id, alias, category, name, orig_name, year) VALUES
    ('6a0c350f1910d721c17d77dd', 'fonari', 'serialy', 'Фонари', 'Lanterns', 2026),
    ('b1', 'fonari-film', 'filmy', 'Фонари', 'Lanterns', 2026),
    ('b2', 'dom', 'filmy', 'Дом', 'Home', 2026)`);
  globalThis.fetch = async () => new Response("down", { status: 503 });
  const ask = async (q) => (await (await handleWatch(new URL(`https://w/v1/watch?${q}&country=RU`), e, null)).json())
    .offers.filter((o) => o.provider.id === "tvoe").map((o) => o.url);
  assert.deepEqual(await ask("tmdb=tv/124364&kinopub=1&title=Lanterns&year=2026"), ["https://tvoe.live/p/fonari"]);
  assert.deepEqual(await ask("tmdb=tv/124364&kinopub=1&title=Other&ru=%D0%A4%D0%BE%D0%BD%D0%B0%D1%80%D0%B8&year=2025"),
                   ["https://tvoe.live/p/fonari"], "the Russian name, a year either side");
  assert.deepEqual(await ask("tmdb=tv/124364&kinopub=1&title=Lanterns"), [], "no year, no guess");
  assert.deepEqual(await ask("tmdb=movie/5&kinopub=1&title=Home&year=2020"), [], "another year");
});

test("a TVOE title not described yet is found by its slug, the Russian name in Latin letters", async () => {
  const { tvoeSlugOf } = await import("./tvoematch.js");
  assert.equal(tvoeSlugOf("Слово пацана. Кровь на асфальте"), "slovo-patsana-krov-na-asfalte");
  const e = env();
  e.CATALOG = d1();
  e.CATALOG.sqlite.exec(`INSERT INTO tvoe_slug (alias, status) VALUES ('fonari', NULL), ('dom', 200), ('dom-2026', 200)`);
  e.CATALOG.sqlite.exec(`INSERT INTO tvoe_title (id, alias, category, name, orig_name, year) VALUES ('d1', 'dom', 'filmy', NULL, NULL, 2001)`);
  globalThis.fetch = async () => new Response("down", { status: 503 });
  const ask = async (q) => (await (await handleWatch(new URL(`https://w/v1/watch?${q}&country=RU`), e, null)).json())
    .offers.filter((o) => o.provider.id === "tvoe").map((o) => o.url);
  assert.deepEqual(await ask("tmdb=tv/95350&title=Lanterns&ru=%D0%A4%D0%BE%D0%BD%D0%B0%D1%80%D0%B8&year=2026"), ["https://tvoe.live/p/fonari"]);
  assert.deepEqual(await ask("tmdb=movie/9&title=Home&ru=%D0%94%D0%BE%D0%BC&year=2026"), ["https://tvoe.live/p/dom-2026"], "the year's slug, not the 2001 film");
  assert.deepEqual(await ask("tmdb=tv/95350&title=Lanterns&year=2026"), [], "no Russian name, no slug");
});
