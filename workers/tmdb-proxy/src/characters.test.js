import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { characters, fromJikan, fromTVDB, handleCharacters, resetCharacterSchemaForTests, westernOrder } from "./characters.js";
import { d1 } from "./d1.testing.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; resetCharacterSchemaForTests(); });

// Shapes from the public docs (Jikan v4 /anime/{id}/characters, Shikimori /api/animes/{id}/roles,
// TheTVDB v4 Character). Not yet measured live: cloud egress cannot reach them.
const JIKAN = [
  { character: { mal_id: 2, name: "Elric, Alphonse", images: { jpg: { image_url: "https://cdn.myanimelist.net/images/characters/5/al.jpg" } } },
    role: "Main", favorites: 900,
    voice_actors: [
      { person: { mal_id: 9, name: "Kugimiya, Rie", images: { jpg: { image_url: "https://cdn.myanimelist.net/images/voiceactors/rie.jpg" } } }, language: "Japanese" },
    ] },
  { character: { mal_id: 7, name: "Mustang, Roy", images: { jpg: { image_url: "https://cdn.myanimelist.net/images/questionmark_23.gif" } } },
    role: "Supporting", favorites: 5000, voice_actors: [] },
  { character: { mal_id: 11, name: "Elric, Edward", images: { jpg: { image_url: "https://cdn.myanimelist.net/images/characters/9/ed.jpg" } } },
    role: "Main", favorites: 9000,
    voice_actors: [
      { person: { mal_id: 1, name: "Vic Mignogna", images: {} }, language: "English" },
      { person: { mal_id: 2, name: "Park, Romi", images: { jpg: { image_url: "https://cdn.myanimelist.net/images/voiceactors/romi.jpg" } } }, language: "Japanese" },
    ] },
];
const ROLES = [
  { roles: ["Main"], roles_russian: ["Main"], character: { id: 11, name: "Edward Elric", russian: "Эдвард Элрик", image: { original: "/system/characters/original/11.jpg?1" } }, person: null },
  { roles: ["Supporting"], character: { id: 7, name: "Roy Mustang", russian: "Рой Мустанг", image: { original: "/system/characters/original/7.jpg" } }, person: null },
  { roles: ["Seiyu"], character: null, person: { id: 2, name: "Romi Park", russian: "Роми Пак" } },
];

test("westernOrder: MAL's 'Family, Given'", () => {
  assert.equal(westernOrder("Park, Romi"), "Romi Park");
  assert.equal(westernOrder("Vic Mignogna"), "Vic Mignogna");
});

test("fromJikan: main first by favourites, Russian names from Shikimori, Japanese voice first", () => {
  const answer = fromJikan(JIKAN, ROLES);
  assert.equal(answer.source, "mal");
  assert.deepEqual(answer.characters.map((c) => c.name), ["Edward Elric", "Alphonse Elric", "Roy Mustang"]);
  const ed = answer.characters[0];
  assert.equal(ed.name_ru, "Эдвард Элрик");
  assert.equal(ed.main, true);
  assert.deepEqual(ed.voices[0], { name: "Romi Park", name_ru: "Роми Пак", image: "https://cdn.myanimelist.net/images/voiceactors/romi.jpg", lang: "ja", mal: 2 });
  assert.equal(ed.voices[1].lang, "en");
  // MAL's placeholder is no art; Shikimori's picture stands in.
  assert.equal(answer.characters[2].image, "https://shikimori.io/system/characters/original/7.jpg");
  assert.equal(fromJikan([], null).source, null);
});

const TVDB = [
  { id: 5, name: "Bart Simpson", type: 3, peopleType: "Actor", personName: "Nancy Cartwright", peopleId: 300,
    image: "https://artworks.thetvdb.com/banners/person/bart.jpg", personImgURL: "/banners/person/nancy.jpg", sort: 2, isFeatured: true },
  { id: 6, name: "Homer Simpson", type: 3, personName: "Dan Castellaneta", peopleId: 301, image: null, sort: 1, isFeatured: true },
  { id: 7, name: "Groening", type: 6, personName: "Matt Groening", peopleId: 302 },
  { id: 8, name: "Ralph", type: 3, personName: "Nancy Cartwright", peopleId: 300, sort: 0, isFeatured: false },
];

test("fromTVDB: actors only, featured then sort, relative art made absolute", () => {
  const answer = fromTVDB(TVDB);
  assert.equal(answer.source, "tvdb");
  assert.deepEqual(answer.characters.map((c) => c.name), ["Homer Simpson", "Bart Simpson", "Ralph"]);
  assert.equal(answer.characters[1].voices[0].image, "https://artworks.thetvdb.com/banners/person/nancy.jpg");
  assert.equal(answer.characters[0].image, undefined);
  assert.equal(answer.characters[2].main, false);
});

test("characters: MAL hit is cached in D1, TVDB not asked", async () => {
  const db = d1();
  const asked = [];
  globalThis.fetch = async (url) => {
    asked.push(String(url));
    if (String(url).includes("jikan")) return Response.json({ data: JIKAN });
    if (String(url).includes("shikimori")) return Response.json(ROLES);
    throw new Error("unexpected " + url);
  };
  const store = { env: { CATALOG: db } };
  const first = await characters(store, { mal: "5114" });
  assert.equal(first.characters[0].name_ru, "Эдвард Элрик");
  const second = await characters(store, { mal: "5114" });
  assert.deepEqual(second, first);
  assert.equal(asked.length, 2);
});

test("characters: a series by tvdb id, through the saved TVDB token", async () => {
  const db = d1();
  const env = {
    CATALOG: db, TVDB_API_KEY: "k",
    DOCUMENTS: { async get() { return null; }, async put() {}, async delete() {} },
  };
  globalThis.fetch = async (url) => {
    if (String(url).endsWith("/login")) return Response.json({ data: { token: "t" } });
    if (String(url).endsWith("/series/71663/extended")) return Response.json({ data: { characters: TVDB } });
    throw new Error("unexpected " + url);
  };
  const answer = await characters({ env }, { tvdb: "71663", series: true });
  assert.equal(answer.source, "tvdb");
  assert.equal(answer.characters.length, 3);
});

test("handleCharacters: nothing to look up is a 400", async () => {
  const response = await handleCharacters(new URL("https://w/v1/characters?series=1"), {}, null);
  assert.equal(response.status, 400);
});

test("characters: Jikan down, Shikimori alone with each character's seyu", async () => {
  globalThis.fetch = async (url) => {
    const u = String(url);
    if (u.includes("jikan")) throw new Error("timeout");
    if (u.endsWith("/api/animes/5114/roles")) return Response.json(ROLES);
    if (u.endsWith("/api/characters/11")) return Response.json({ id: 11, seyu: [{ id: 2, name: "Romi Park", russian: "Роми Пак", image: { original: "/system/people/original/2.jpg" } }] });
    if (u.endsWith("/api/characters/7")) return Response.json({ id: 7, seyu: [] });
    throw new Error("unexpected " + u);
  };
  const answer = await characters({ env: {} }, { mal: "5114" });
  assert.equal(answer.source, "shikimori");
  assert.deepEqual(answer.characters.map((c) => c.name_ru), ["Эдвард Элрик", "Рой Мустанг"]);
  assert.deepEqual(answer.characters[0].voices[0], { name: "Romi Park", name_ru: "Роми Пак",
    image: "https://shikimori.io/system/people/original/2.jpg", lang: "ja", mal: 2 });
  assert.deepEqual(answer.characters[1].voices, []);
});
