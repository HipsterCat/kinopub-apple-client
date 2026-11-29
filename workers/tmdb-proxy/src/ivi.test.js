import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { compact, handleIvi, iviOffers, pick } from "./ivi.js";
import { mergeOffers } from "./watch.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

// Shapes measured on Sasha's Mac, 2026-11-29 (search/v7 with app_version=870).
const FREUD = { years: [2012, 2013, 2015], id: 9187, kind: 2, title: "Метод Фрейда", orig_title: "", kp_id: 652771,
  kp_rating: "7.56", imdb_rating: "6.10", ivi_rating_10: 8.22, ivi_rating_10_count: 42722,
  rating: { ready: { votes: 42722, main: 8.22, director: 0.42, pretty: 0.32, actors: 0.65, story: 0.6 } },
  content_paid_types: ["AVOD", "SVOD"], hru: "metod_frejda", share_link: "https://www.ivi.ru/watch/metod_frejda" };
const BLIND = { years: [2022], id: 16528, kind: 2, title: "Слепой метод", kp_id: 5030577, ivi_rating_10: 7.99,
  content_paid_types: ["AVOD", "SVOD"], hru: "slepoj-metod" };

function env() {
  const documents = {};
  return { DOCUMENTS: { documents, async get(k) { return documents[k] ?? null; },
                        async put(k, v) { documents[k] = JSON.parse(v); } } };
}

test("pick: our kp id, not the first hit", () => {
  assert.equal(pick([BLIND, FREUD], { kp: "652771" }).id, 9187);
  assert.equal(pick([BLIND], { kp: "652771" }), null);
});

test("pick without kp: same name, kind and year ±1", () => {
  assert.equal(pick([BLIND, FREUD], { titles: ["Метод фрейда"], year: 2013, series: true }).id, 9187);
  assert.equal(pick([FREUD], { titles: ["Метод Фрейда"], year: 2020 }), null);
  assert.equal(pick([FREUD], { titles: ["Метод Фрейда"], series: false }), null);
});

test("compact: score, votes, shares and the page", () => {
  const c = compact(FREUD);
  assert.deepEqual(c, { id: 9187, kind: "compilation", kp: 652771, title: "Метод Фрейда",
    url: "https://www.ivi.ru/watch/metod_frejda", score: 8.22, votes: 42722,
    parts: { director: 0.42, actors: 0.65, story: 0.6, pretty: 0.32 }, paid: ["AVOD", "SVOD"] });
  assert.equal(compact({ id: 1, kind: 1, hru: "x" }).url, "https://www.ivi.ru/watch/x");
});

test("watch: ivi's kinds on one Иви row with its page", () => {
  const own = iviOffers(compact(FREUD));
  const offers = mergeOffers({ country: "RU", regions: {}, jw: {}, own,
                               poiskkino: [{ name: "Иви", url: "https://www.ivi.ru/watch/9187", logo: null }] });
  assert.equal(offers.length, 1);
  assert.deepEqual(offers[0].kinds, ["flatrate", "ads"]);
  assert.equal(offers[0].url, "https://www.ivi.ru/watch/metod_frejda");
  assert.equal(offers[0].provider.id, "kp:Иви");
});

test("route: searches the Russian name, keeps the match a day", async () => {
  const asked = [];
  globalThis.fetch = async (u) => { asked.push(String(u)); return Response.json({ result: [BLIND, FREUD] }); };
  const e = env();
  const url = new URL("https://w/v1/ivi?kp=652771&ru=" + encodeURIComponent("Метод Фрейда"));
  const body = await (await handleIvi(url, e, null)).json();
  assert.equal(body.score, 8.22);
  assert.match(asked[0], /search\/v7\/\?query=%D0%9C.*app_version=870/);
  await handleIvi(url, e, null);
  assert.equal(asked.length, 1);
  assert.ok(e.DOCUMENTS.documents["ivi:kp:652771"]);
});
