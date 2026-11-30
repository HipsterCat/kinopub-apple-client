import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { catalogRow, compactEpisodes, compactTitle, handleSoap4me, imdbId, pageURL, resetSoapSchemaForTests,
         runSoapCatalog, soap4meOffer, handleSoap4mePlay, runSoapMovies, moviePageURL, matchSoapMovies } from "./soap4me.js";
import { md5 } from "./soap4meauth.js";
import { handleWatch } from "./watch.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; resetSoapSchemaForTests(); });

function env() {
  const documents = {};
  return {
    TMDB_READ_TOKEN: "t",
    CATALOG: d1(),
    DOCUMENTS: {
      documents,
      async get(key) { return documents[key] ?? null; },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
}

// As GET /v2/soap/ answered on Sasha's Mac, 2026-11-29 (numbers are strings).
const HOUSE = { sid: "1", title: "House M.D.", title_ru: "Доктор Хаус", year: "2004", likes: "9404", episode_runtime: "45",
  country: "US", status: "1", network: "FOX", imdb_id: "tt0412142", imdb_votes: "560444", imdb_rating: "8.7",
  kinopoisk_id: "178710", kinopoisk_votes: "535830", kinopoisk_rating: "8.791", tvdb_id: "73255", tvmaze_id: "118",
  soap_rating: "9.4", soap_votes: "424", updated: "1782183420", trailers: 0, genres: ["drama"] };
const DEXTER = { sid: "2070", title: "Dexter Original Sin", title_ru: "Декстер: Первородный грех", year: "2024",
  status: "0", imdb_id: "tt32252772", kinopoisk_id: "5626999", tvdb_id: "430780", tvmaze_id: "67316",
  soap_rating: "8.8", soap_votes: "55" };

test("catalogRow reads string numbers and real ids", () => {
  const row = catalogRow(HOUSE);
  assert.equal(row.sid, 1);
  assert.equal(row.imdb_id, "tt0412142");
  assert.equal(row.kp_id, 178710);
  assert.equal(row.tvdb_id, 73255);
  assert.equal(row.soap_rating, 9.4);
  assert.equal(row.soap_votes, 424);
  assert.equal(row.status, 1);
  assert.equal(catalogRow({ title: "no sid" }), null);
});

test("imdbId pads and refuses junk", () => {
  assert.equal(imdbId("tt412142"), "tt0412142");
  assert.equal(imdbId("412142"), "tt0412142");
  assert.equal(imdbId("0"), null);
  assert.equal(imdbId("abc"), null);
});

test("pageURL: the description's link on soap4.me, else the title with underscores", () => {
  assert.equal(pageURL({ link: "https://soap4youand.me/soap/Castle_(2009)/" }), "https://soap4.me/soap/Castle_(2009)/");
  assert.equal(pageURL({ title: "Dexter Original Sin" }), "https://soap4.me/soap/Dexter_Original_Sin/");
});

test("catalogue run fills D1; offer and route find a title by imdb, kp or tvdb", async () => {
  const e = env();
  const report = await runSoapCatalog(e, Date.parse("2026-11-29T21:00:00Z"), async () => [HOUSE, DEXTER, { junk: 1 }]);
  assert.equal(report.series, 2);
  assert.equal((await soap4meOffer(e.CATALOG, { kp: "5626999" })).url, "https://soap4.me/soap/Dexter_Original_Sin/");
  assert.equal(await soap4meOffer(e.CATALOG, { imdb: "tt0000001" }), null);

  globalThis.fetch = async (url) => {
    if (String(url).endsWith("/soap/description/1/")) {
      return Response.json({ ...HOUSE, soap_rating: "9.5", soap_votes: "430", reviews: "2",
                             link: "https://soap4youand.me/soap/House_M.D./", description: "…" });
    }
    if (String(url).endsWith("/reviews/1/")) {
      return Response.json([
        { id: "7", text: "Старый", date: "1300000000", review_likes: "3", review_dislikes: "1", user: "a" },
        { id: "8", text: "Новый", date: "1600000000", review_likes: "5", review_dislikes: "0", user: "b" },
      ]);
    }
    return new Response("no", { status: 404 });
  };
  const body = await (await handleSoap4me(new URL("https://w/v1/soap4me?tvdb=73255"), e, null)).json();
  assert.equal(body.sid, 1);
  assert.equal(body.url, "https://soap4.me/soap/House_M.D./");
  assert.equal(body.rating.soap, 9.5);
  assert.equal(body.rating.soapVotes, 430);
  assert.equal(body.status, "ended");
  assert.deepEqual(body.reviews.map((r) => r.text), ["Новый", "Старый"]);
  // The live numbers and link are written back to the row.
  const row = e.CATALOG.sqlite.prepare("SELECT soap_rating, link FROM soap4me_title WHERE sid = 1").get();
  assert.equal(row.soap_rating, 9.5);
  assert.equal(row.link, "https://soap4youand.me/soap/House_M.D./");
  const missing = await handleSoap4me(new URL("https://w/v1/soap4me?imdb=tt0000001"), e, null);
  assert.equal(missing.status, 404);
});

test("episodes: one per season/episode, ratings as numbers", () => {
  const out = compactEpisodes({ episodes: [
    { sid: "1", season: "1", episode: "2", title_en: "Paternity", title_ru: "Отцовство", rating: 9.1, votes: "40",
      first_aired: "2004-11-23", screenshots: { small: "s.jpg", big: "b.jpg" } },
    { sid: "1", season: "1", episode: "1", title_en: "Pilot", rating: 0, votes: "0", screenshots: null },
    { sid: "1", season: "1", episode: "2", title_en: "Paternity (dupe)" },
  ] });
  assert.deepEqual(out.map((e) => [e.season, e.episode, e.title, e.rating]), [[1, 1, "Pilot", null], [1, 2, "Paternity", 9.1]]);
  assert.equal(out[1].still, "b.jpg");
  assert.equal(out[1].votes, 40);
});

test("compactTitle without a live description keeps the row", () => {
  const out = compactTitle({ ...catalogRow(DEXTER) }, null, []);
  assert.equal(out.status, "running");
  assert.equal(out.rating.soap, 8.8);
  assert.equal(out.url, "https://soap4.me/soap/Dexter_Original_Sin/");
});

test("«Где смотреть» lists soap4.me for a series it carries", async () => {
  const e = env();
  await runSoapCatalog(e, Date.now(), async () => [DEXTER]);
  globalThis.fetch = async () => new Response("down", { status: 503 });
  const body = await (await handleWatch(new URL("https://w/v1/watch?imdb=tt32252772&country=RU"), e, null)).json();
  assert.deepEqual(body.offers.map((o) => [o.provider.id, o.url]), [["soap4me", "https://soap4.me/soap/Dexter_Original_Sin/"]]);
});

test("comments: worker signs in (anonymous token, login with it, token + cookie), then reads them", async () => {
  const e = env();
  e.SOAP4ME_LOGIN = "u"; e.SOAP4ME_PASSWORD = "p";
  const seen = [];
  globalThis.fetch = async (url, init = {}) => {
    const u = String(url);
    seen.push([u.replace(/^https:\/\/[^/]+\/v2\//, ""), init.headers?.["X-Api-Token"] || null, init.headers?.Cookie || null]);
    if (u.endsWith("/auth/check/")) {
      return new Response(JSON.stringify({ logged: 0, token: "anon" }), { headers: { "Set-Cookie": "PHPSESSID=s1; path=/" } });
    }
    if (u.endsWith("/auth/")) return Response.json({ ok: 1, token: "tok", till: "1858195447" });
    if (u.endsWith("/comments/1/1/1/")) {
      if (init.headers?.["X-Api-Token"] !== "tok" || init.headers?.Cookie !== "PHPSESSID=s1") return new Response("{}", { status: 401 });
      return Response.json([{ cid: "1349", parent: "0", date: "1500221205", text: "Пишет что файл не найден", rating: "-2", login: "el_brujo", my: "0", voted: "0" },
                            { cid: "1350", parent: "1349", date: "1500221300", text: "", rating: "0", login: "x" }]);
    }
    return new Response("no", { status: 404 });
  };
  const body = await (await handleSoap4me(new URL("https://w/v1/soap4me/1/comments/1/1"), e, null)).json();
  assert.deepEqual(body.comments, [{ id: 1349, parent: null, date: "2017-07-16T16:06:45.000Z", text: "Пишет что файл не найден", rating: -2, user: "el_brujo" }]);
  assert.deepEqual(seen.slice(0, 2).map((s) => [s[0], s[1]]), [["auth/check/", null], ["auth/", "anon"]]);
  // The session is kept: a second episode does not sign in again.
  seen.length = 0;
  await handleSoap4me(new URL("https://w/v1/soap4me/1/comments/1/2"), e, null);
  assert.equal(seen.filter((s) => s[0] === "auth/").length, 0);
});

test("play: owner only; best file, md5(token+eid+sid+hash), stream and subtitles", async () => {
  const e = env();
  e.SOAP4ME_LOGIN = "u"; e.SOAP4ME_PASSWORD = "p"; e.ADMIN_TOKEN = "admin";
  let posted = null;
  globalThis.fetch = async (url, init = {}) => {
    const u = String(url);
    if (u.endsWith("/auth/check/")) return new Response(JSON.stringify({ token: "anon" }), { headers: { "Set-Cookie": "PHPSESSID=s1" } });
    if (u.endsWith("/auth/")) return Response.json({ ok: 1, token: "tok" });
    if (u.endsWith("/episodes/1/")) {
      return Response.json({ episodes: [{ season: "1", episode: "1", title_ru: "Пилот", files: [
        { eid: "150723", hash: "h3", quality: "3", translate: "3" },
        { eid: "150983", hash: "h4", quality: "4", translate: "4" },
      ] }] });
    }
    if (u.endsWith("/play/episode/150983/")) {
      posted = Object.fromEntries(new URLSearchParams(init.body));
      return Response.json({ ok: 1, stream: "https://storage.soap4youand.me/x/150983/y/", start_from: "0",
                             subs: { available: 1, en: "https://s/en.srt", ru: 0 } });
    }
    return new Response("no", { status: 404 });
  };
  const denied = await handleSoap4mePlay(new Request("https://w/v1/soap4me/1/play/1/1"), new URL("https://w/v1/soap4me/1/play/1/1"), e);
  assert.equal(denied.status, 404);
  const request = new Request("https://w/v1/soap4me/1/play/1/1", { headers: { Authorization: "Bearer admin" } });
  const body = await (await handleSoap4mePlay(request, new URL(request.url), e)).json();
  assert.equal(body.eid, 150983);
  assert.equal(body.stream, "https://storage.soap4youand.me/x/150983/y/");
  assert.deepEqual(body.files.map((f) => [f.eid, f.qualityName, f.translateKind]), [[150983, "4K", "voice"], [150723, "Full HD", "voice+subtitles"]]);
  assert.deepEqual(body.subtitles, [{ language: "en", url: "https://s/en.srt" }]);
  assert.equal(posted.hash, await md5("tok1509831h4"));
  assert.ok(!JSON.stringify(body).includes("h4"));
});

test("progress: owner only; savets with whole seconds, then watched", async () => {
  const e = env();
  e.SOAP4ME_LOGIN = "u"; e.SOAP4ME_PASSWORD = "p"; e.ADMIN_TOKEN = "admin";
  const posts = [];
  globalThis.fetch = async (url, init = {}) => {
    const u = String(url);
    if (u.endsWith("/auth/check/")) return new Response(JSON.stringify({ token: "anon" }), { headers: { "Set-Cookie": "PHPSESSID=s1" } });
    if (u.endsWith("/auth/")) return Response.json({ ok: 1, token: "tok" });
    posts.push([u.replace(/^https:\/\/[^/]+\/v2\//, ""), init.body ? Object.fromEntries(new URLSearchParams(init.body)) : null]);
    return Response.json({ ok: 1 });
  };
  const path = "https://w/v1/soap4me/1/progress/1/2";
  const post = (headers) => new Request(path, { method: "POST", headers, body: JSON.stringify({ eid: 150983, time: 612.7, watched: true }) });
  assert.equal((await handleSoap4mePlay(post({}), new URL(path), e)).status, 404);
  const body = await (await handleSoap4mePlay(post({ Authorization: "Bearer admin" }), new URL(path), e)).json();
  assert.deepEqual(body, { ok: true, eid: 150983, time: 612, watched: true });
  assert.deepEqual(posts, [["play/episode/150983/savets/", { eid: "150983", time: "612" }], ["episodes/watch/1/1/2/", null]]);
});

test("episodes list carries files without hashes when signed in", () => {
  const out = compactEpisodes({ episodes: [{ season: "1", episode: "1", files: [{ eid: "5", hash: "secret", quality: "2", translate: "4" }] }] });
  assert.deepEqual(out[0].files, [{ eid: 5, quality: 2, qualityName: "HD", translate: 4, translateKind: "voice" }]);
  assert.ok(!JSON.stringify(out).includes("secret"));
});

test("films: /movies/ into D1, offered in «Где смотреть» only for a film", async () => {
  const e = env();
  const report = await runSoapMovies(e, Date.now(), async () => [
    { id: "77", title: "Inception", title_ru: "Начало", year: "2010", imdb_id: "tt1375666", kinopoisk_id: "447301",
      soap_rating: "9.1", soap_votes: "12", imdb_rating: "8.8" },
    { title: "no id" },
  ]);
  assert.equal(report.movies, 1);
  assert.ok(report.keys.includes("imdb_id"));
  assert.equal((await soap4meOffer(e.CATALOG, { kp: "447301", film: true })).movieId, 77);
  assert.equal(await soap4meOffer(e.CATALOG, { kp: "447301" }), null);
  assert.equal(moviePageURL({ link: "https://soap4youand.me/movies/Inception/" }), "https://soap4.me/movies/Inception/");
});

test("catalogue run: a series whose `updated` moved drops its cached episode list", async () => {
  const e = env();
  const deleted = [];
  e.DOCUMENTS.delete = async (key) => { deleted.push(key); };
  await runSoapCatalog(e, Date.now(), async () => [HOUSE, DEXTER]);
  e.DOCUMENTS.documents["soap4me:episodes:1"] = { fetchedAt: Date.now(), value: {} };
  const report = await runSoapCatalog(e, Date.now(), async () => [{ ...HOUSE, updated: "1782190000" }, DEXTER]);
  assert.equal(report.updated, 1);
  assert.deepEqual(deleted, ["soap4me:episodes:1"]);
});

test("films: matched by the description's ids, else TMDB by original title and year", async () => {
  const e = env();
  e.SOAP4ME_LOGIN = "u"; e.SOAP4ME_PASSWORD = "p";
  await runSoapMovies(e, Date.now(), async () => [
    { id: "1", title: "Inception", title_original: "Inception", year: "2010", soap_votes: "9" },
    { id: "2", title: "Amélie", title_original: "Le Fabuleux Destin d'Amélie Poulain", year: "2001", soap_votes: "5" },
  ]);
  globalThis.fetch = async (url) => {
    const u = String(url);
    if (u.endsWith("/auth/check/")) return new Response(JSON.stringify({ token: "anon" }), { headers: { "Set-Cookie": "PHPSESSID=s1" } });
    if (u.endsWith("/auth/")) return Response.json({ ok: 1, token: "tok" });
    if (u.endsWith("/movies/description/1/")) return Response.json({ id: "1", imdb_id: "tt1375666", kinopoisk_id: "447301" });
    if (u.endsWith("/movies/description/2/")) return Response.json({ id: "2", description: "…" });
    if (u.includes("/search/movie?")) {
      return Response.json({ results: [{ id: 194, original_title: "Le Fabuleux Destin d'Amélie Poulain", title: "Amélie", release_date: "2001-04-25" }] });
    }
    if (u.endsWith("/movie/194/external_ids")) return Response.json({ imdb_id: "tt0211915" });
    return new Response("no", { status: 404 });
  };
  e.TMDB_READ_TOKEN = "t";
  const report = await matchSoapMovies(e);
  assert.deepEqual([report.soap, report.tmdb, report.none], [1, 1, 0]);
  assert.equal((await soap4meOffer(e.CATALOG, { imdb: "tt0211915", film: true })).movieId, 2);
  assert.equal((await soap4meOffer(e.CATALOG, { kp: "447301", film: true })).movieId, 1);
  assert.deepEqual(await matchSoapMovies(e), { pending: 0 });
  // The daily list (no ids) keeps the matched ones.
  await runSoapMovies(e, Date.now(), async () => [{ id: "1", title: "Inception", year: "2010" }]);
  assert.equal((await soap4meOffer(e.CATALOG, { kp: "447301", film: true })).movieId, 1);
});

test("film play and progress: owner only, stream from the description, savets + watched", async () => {
  const e = env();
  e.SOAP4ME_LOGIN = "u"; e.SOAP4ME_PASSWORD = "p"; e.ADMIN_TOKEN = "admin";
  await runSoapMovies(e, Date.now(), async () => [{ id: "77", title: "Inception", year: "2010" }]);
  e.CATALOG.sqlite.prepare("UPDATE soap4me_movie SET imdb_id = 'tt1375666' WHERE id = 77").run();
  const posts = [];
  globalThis.fetch = async (url, init = {}) => {
    const u = String(url);
    if (u.endsWith("/auth/check/")) return new Response(JSON.stringify({ token: "anon" }), { headers: { "Set-Cookie": "PHPSESSID=s1" } });
    if (u.endsWith("/auth/")) return Response.json({ ok: 1, token: "tok" });
    if (u.endsWith("/movies/description/77/")) return Response.json({ id: "77", title_ru: "Начало", stream_url: "https://storage.soap4youand.me/m/77/", start_from: "120" });
    if (init.method === "POST") { posts.push([u.replace(/^https:\/\/[^/]+\/v2\//, ""), init.body || null]); return Response.json({ ok: 1 }); }
    return new Response("no", { status: 404 });
  };
  const auth = { Authorization: "Bearer admin" };
  const playURL = "https://w/v1/soap4me/movie/play?imdb=tt1375666";
  assert.equal((await handleSoap4mePlay(new Request(playURL), new URL(playURL), e)).status, 404);
  const body = await (await handleSoap4mePlay(new Request(playURL, { headers: auth }), new URL(playURL), e)).json();
  assert.deepEqual([body.id, body.stream, body.startFrom, body.title], [77, "https://storage.soap4youand.me/m/77/", 120, "Начало"]);
  const progressURL = "https://w/v1/soap4me/movie/77/progress";
  const saved = await (await handleSoap4mePlay(new Request(progressURL, { method: "POST", headers: auth, body: JSON.stringify({ time: 5000.4, watched: true }) }),
                                               new URL(progressURL), e)).json();
  assert.deepEqual(saved, { ok: true, id: 77, time: 5000, watched: true });
  assert.deepEqual(posts, [["movies/savets/77/", "time=5000"], ["movies/watch/77/", null]]);
});
