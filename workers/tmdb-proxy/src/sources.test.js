import assert from "node:assert/strict";
import { test } from "node:test";
import { handleAdmin } from "./admin.js";
import { extraImageFiles, tpdbPosters, urlKey, withMusicArtwork } from "./sources.js";
import { serveUpload } from "./uploads.js";

function memoryEnv(initial = {}) {
  const documents = { ...initial };
  const blobs = {};
  return {
    ADMIN_TOKEN: "secret",
    documents,
    blobs,
    DOCUMENTS: {
      async get(key, opts) {
        if (blobs[key]) return opts?.type === "stream" ? { cancel() {} } : blobs[key].value;
        const raw = documents[key];
        if (raw == null) return null;
        return opts?.type === "json" ? raw : JSON.stringify(raw);
      },
      async getWithMetadata(key) {
        return blobs[key] ? { value: blobs[key].value, metadata: blobs[key].metadata } : { value: null };
      },
      async put(key, value, options) {
        if (value instanceof Uint8Array) blobs[key] = { value, metadata: options?.metadata };
        else documents[key] = JSON.parse(value);
      },
      async delete(key) { delete documents[key]; },
    },
  };
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

function routedFetch(routes) {
  const calls = [];
  const impl = async (input, init) => {
    const url = String(input);
    calls.push(url);
    for (const [prefix, answer] of routes) {
      if (url.startsWith(prefix)) return typeof answer === "function" ? answer(url, init) : jsonResponse(answer);
    }
    // Our own rows are checked with HEAD: answer as a picture unless a route said otherwise.
    if (init?.method === "HEAD") return new Response(null, { status: 200, headers: { "Content-Type": "image/jpeg" } });
    return new Response("missing", { status: 404 });
  };
  impl.calls = calls;
  return impl;
}

const movieDoc = {
  kind: "movie",
  ids: { tmdb: { value: "movie/603" }, imdb: { value: "tt0133093" }, wikidata: { value: "Q83495" } },
  artwork: {
    logo: [{ source: "tvoe", url: "https://static.cdn.tvoe.live/logo/matrix.png", lang: "ru" }],
    poster: [], backdrop: [], cover: [],
  },
};

test("fanart, wikidata and our own rows join the logo list with a source each", async () => {
  const fetchImpl = routedFetch([
    ["https://webservice.fanart.tv/v3/movies/603", {
      hdmovielogo: [
        { id: "1", url: "https://assets.fanart.tv/fanart/movies/603/hdmovielogo/a.png", lang: "en", likes: "3" },
        { id: "2", url: "https://assets.fanart.tv/fanart/movies/603/hdmovielogo/b.png", lang: "ru", likes: "9" },
      ],
      movieposter: [{ id: "3", url: "https://assets.fanart.tv/fanart/movies/603/movieposter/c.jpg", lang: "en" }],
    }],
    ["https://www.wikidata.org/wiki/Special:EntityData/Q83495.json", {
      entities: { Q83495: { claims: { P154: [{ mainsnak: { datavalue: { value: "The Matrix logo.svg" } } }] } } },
    }],
  ]);
  const env = memoryEnv();
  const { files, sources } = await extraImageFiles(env, 7, movieDoc, "logo", {
    fetch: fetchImpl, keys: { fanart: "k", tvdb: null },
  });
  assert.deepEqual(files.map((f) => [f.source, f.lang]), [
    ["tvoe", "ru"], ["fanart", "ru"], ["fanart", "en"], ["wikidata", null],
  ]);
  const fanart = files.find((f) => f.source === "fanart");
  assert.equal(fanart.preview, "https://assets.fanart.tv/preview/movies/603/hdmovielogo/b.png");
  assert.equal(fanart.width, 800);
  assert.equal(files.at(-1).url,
    "https://commons.wikimedia.org/wiki/Special:FilePath/The_Matrix_logo.svg?width=1200");
  assert.deepEqual(sources.fanart, { status: "ok", count: 2 });
  assert.deepEqual(sources.tvdb, { status: "no_key", count: 0 });
  assert.equal(sources.tvoe.count, 1);
});

test("card rows in c2_image are named by their URL, TMDB copies are left out", async () => {
  const env = memoryEnv();
  env.CATALOG = {
    prepare() {
      return { bind() { return { async all() { return { results: [
        { kind: "logo", lang: "ru", url: "https://avatars.mds.yandex.net/get-ott/1/2a/orig", source: "card" },
        { kind: "logo", lang: "en", url: "https://image.tmdb.org/t/p/original/x.png", source: "card" },
        { kind: "poster", lang: "ru", url: "https://static.cdn.tvoe.live/p.jpg", source: "card" },
      ] }; } }; } };
    },
  };
  const doc = { kind: "movie", ids: {}, artwork: {} };
  const logos = await extraImageFiles(env, 3, doc, "logo", { fetch: routedFetch([]), keys: {} });
  assert.deepEqual(logos.files.map((f) => [f.source, f.lang]), [["kinopoisk", "ru"]]);
  const posters = await extraImageFiles(env, 3, doc, "poster", { fetch: routedFetch([]), keys: {} });
  assert.deepEqual(posters.files.map((f) => f.source), ["tvoe"]);
});

test("TheTVDB logs in once, finds the series and keeps textless backgrounds for backdrops", async () => {
  let logins = 0;
  const fetchImpl = routedFetch([
    ["https://api4.thetvdb.com/v4/login", () => { logins += 1; return jsonResponse({ data: { token: "t" } }); }],
    ["https://api4.thetvdb.com/v4/series/81189/artworks", {
      data: { artworks: [
        { type: 3, image: "https://artworks.thetvdb.com/a.jpg", thumbnail: "https://artworks.thetvdb.com/a_t.jpg",
          language: null, includesText: false, width: 1920, height: 1080, score: 5 },
        { type: 3, image: "https://artworks.thetvdb.com/b.jpg", language: "eng", includesText: true },
        { type: 2, image: "https://artworks.thetvdb.com/p.jpg", language: "rus" },
      ] },
    }],
  ]);
  const env = memoryEnv();
  const doc = { kind: "show", ids: { tvdb: { value: "81189" } }, artwork: {} };
  const backdrops = await extraImageFiles(env, 1, doc, "backdrop", { fetch: fetchImpl, keys: { tvdb: "x" } });
  assert.deepEqual(backdrops.files.map((f) => f.url), ["https://artworks.thetvdb.com/a.jpg"]);
  assert.equal(backdrops.files[0].preview, "https://artworks.thetvdb.com/a_t.jpg");
  const covers = await extraImageFiles(env, 1, doc, "cover", { fetch: fetchImpl, keys: { tvdb: "x" } });
  assert.deepEqual(covers.files.map((f) => [f.url, f.lang]), [["https://artworks.thetvdb.com/b.jpg", "en"]]);
  const posters = await extraImageFiles(env, 1, doc, "poster", { fetch: fetchImpl, keys: { tvdb: "x" } });
  assert.deepEqual(posters.files.map((f) => f.lang), ["ru"]);
  assert.equal(logins, 1);
});

test("a source that fails or has no key does not hold the others", async () => {
  const fetchImpl = routedFetch([
    ["https://webservice.fanart.tv/", () => new Response("down", { status: 503 })],
  ]);
  const { files, sources } = await extraImageFiles(memoryEnv(), 7, movieDoc, "poster", {
    fetch: fetchImpl, keys: { fanart: "k" },
  });
  assert.deepEqual(files, []);
  assert.equal(sources.fanart.status, "failed");
  assert.equal(sources.tvdb.status, "no_key");
});

test("urlKey matches a TMDB file across sizes and extensions", () => {
  assert.equal(urlKey("https://image.tmdb.org/t/p/original/abc.svg"),
    urlKey("https://image.tmdb.org/t/p/w500/abc.png"));
  assert.notEqual(urlKey("https://avatars.mds.yandex.net/get-kinopoisk-image/1/a/orig"),
    urlKey("https://avatars.mds.yandex.net/get-kinopoisk-image/1/b/orig"));
});

function admin(path, { body, raw, type = "application/json" } = {}) {
  return new Request(`https://worker.test${path}`, {
    method: "POST",
    headers: { Authorization: "Bearer secret", "Content-Type": type },
    body: raw ?? (body == null ? undefined : JSON.stringify(body)),
  });
}

test("images?sources=1 answers for a title TMDB does not know", async () => {
  const env = memoryEnv({
    "title:kinopub:9": { kind: "movie", ids: {}, artwork: {
      poster: [{ source: "kinopoisk", url: "https://kinopoiskapiunofficial.tech/images/posters/kp/1.jpg", lang: "ru" }],
    } },
  });
  const saved = globalThis.fetch;
  globalThis.fetch = routedFetch([]);
  try {
    const response = await handleAdmin(admin("/admin/kinopub/9/images?kind=poster&sources=1"), env);
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.tmdb, null);
    assert.equal(body.ru[0].source, "kinopoisk");
    assert.deepEqual(body.sources.find((s) => s.id === "tmdb"), { id: "tmdb", count: 0, status: "no_id" });
    assert.equal(Object.keys(body).at(-1), "sources");
    // Without the flag the old contract stands.
    const old = await handleAdmin(admin("/admin/kinopub/9/images?kind=poster"), env);
    assert.equal(old.status, 400);
  } finally {
    globalThis.fetch = saved;
  }
});

test("an upload is stored once, served immutable and pinned for its language", async () => {
  const env = memoryEnv();
  const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);
  const response = await handleAdmin(
    admin("/admin/kinopub/5/upload?kind=poster&lang=ru&width=1000&height=1500", { raw: png, type: "image/png" }), env);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.match(body.url, /^https:\/\/worker\.test\/img\/upload\/[0-9a-f]{64}\.png$/);
  const doc = env.documents["title:kinopub:5"];
  assert.deepEqual(doc.artwork.poster.map((a) => [a.source, a.lang, a.pinned, a.width]), [["upload", "ru", true, 1000]]);
  assert.equal(doc.uploads[0].url, body.url);

  const served = await serveUpload(new Request(body.url), env);
  assert.equal(served.status, 200);
  assert.equal(served.headers.get("Content-Type"), "image/png");
  assert.match(served.headers.get("Cache-Control"), /immutable/);
  assert.deepEqual(new Uint8Array(await served.arrayBuffer()), png);

  const text = await handleAdmin(admin("/admin/kinopub/5/upload?kind=poster", { raw: "hello", type: "text/plain" }), env);
  assert.equal(text.status, 415);
});

test("keys are saved in KV, reported by name and removed with an empty string", async () => {
  const env = memoryEnv();
  const saved = await (await handleAdmin(admin("/admin/keys", { body: { fanart: " abc ", tvdb: "def" } }), env)).json();
  assert.deepEqual(saved.configured.sort(), ["fanart", "tvdb"]);
  assert.equal(env.documents["config:source-keys"].fanart, "abc");
  const removed = await (await handleAdmin(admin("/admin/keys", { body: { tvdb: "" } }), env)).json();
  assert.deepEqual(removed.configured, ["fanart"]);
});

test("ThePosterDB: search, the page whose TMDB id matches, its posters with thumbnails", async () => {
  const thumb = (n) => `<picture><source srcset="https://images.theposterdb.com/prod/public/images/posters/optimized/movies/633/h${n}.webp" type="image/webp"><img src="https://images.theposterdb.com/prod/public/images/posters/optimized/movies/633/h${n}.jpg"></picture>`;
  const titlePage = `<div data-media-source="tmdb" data-media-id="603"></div>`
    + `${thumb(1)}<div class="overlay" data-poster-id='147307' data-poster-type='movie'></div>`
    + `<div class="overlay" data-poster-id='147308' data-poster-type='movie'></div>`
    + `${thumb(3)}<div class="overlay" data-poster-id='147309' data-poster-type='movie'></div>`;
  const agents = [];
  const fetchImpl = routedFetch([
    ["https://theposterdb.com/search?term=The%20Matrix&section=movies", (url, init) => {
      agents.push(init.headers["User-Agent"]);
      return new Response(`<a href="https://theposterdb.com/posters/9">x</a><a href="https://theposterdb.com/posters/633">y</a>`);
    }],
    ["https://theposterdb.com/posters/9", () => new Response(`<div data-media-source="tmdb" data-media-id="1"></div>`)],
    ["https://theposterdb.com/posters/633", () => new Response(titlePage)],
  ]);
  const doc = { kind: "movie", title: { original: "The Matrix" }, ids: { tmdb: { value: "movie/603" } }, artwork: {} };
  const { files, sources } = await extraImageFiles(memoryEnv(), 1, doc, "poster", { fetch: fetchImpl, keys: {} });
  assert.deepEqual(files.map((f) => [f.url, f.preview?.split("/").at(-1) ?? null, f.lang]), [
    ["https://theposterdb.com/api/assets/147307", "h1.jpg", "en"],
    ["https://theposterdb.com/api/assets/147308", null, "en"],
    ["https://theposterdb.com/api/assets/147309", "h3.jpg", "en"],
  ]);
  assert.deepEqual(sources.tpdb, { status: "ok", count: 3 });
  assert.match(agents[0], /Piratic/);
  assert.deepEqual(tpdbPosters("<p>nothing</p>"), []);
});

test("a concert gets its artist's fanart.tv logo and background by name", async () => {
  const mbid = "65f4f0c5-ef9e-490c-aee3-909e7ae6b2ab";
  let searches = 0;
  const fetchImpl = routedFetch([
    ["https://musicbrainz.org/ws/2/artist/", (url, init) => {
      searches += 1;
      assert.match(init.headers["User-Agent"], /Piratic/);
      assert.match(decodeURIComponent(url), /artist:"Metallica"/);
      return jsonResponse({ artists: [
        { id: "x", name: "Metallica Tribute", score: 95 },
        { id: mbid, name: "Metallica", score: 100 },
      ] });
    }],
    [`https://webservice.fanart.tv/v3/music/${mbid}`, {
      hdmusiclogo: [{ url: "https://assets.fanart.tv/fanart/music/m/hdmusiclogo/a.png", likes: "4" }],
      artistbackground: [{ url: "https://assets.fanart.tv/fanart/music/m/artistbackground/b.jpg", likes: "2" }],
    }],
  ]);
  const draft = { ids: {}, artwork: { logo: [], backdrop: [] } };
  const next = await withMusicArtwork(memoryEnv(), draft, "Metallica", { fetch: fetchImpl, keys: { fanart: "k" }, now: 1 });
  assert.equal(next.ids.musicbrainz.value, mbid);
  assert.deepEqual(next.artwork.logo.map((a) => [a.source, a.lang, a.width]), [["fanart", null, 800]]);
  assert.deepEqual(next.artwork.backdrop.map((a) => a.width), [1920]);
  // The picker lists the same artist's files for a document with that id.
  const picker = await extraImageFiles(memoryEnv(), 1, { ids: next.ids, artwork: {} }, "backdrop", {
    fetch: fetchImpl, keys: { fanart: "k" },
  });
  assert.deepEqual(picker.files.map((f) => f.source), ["fanart"]);

  // An unknown artist is remembered for a week.
  const unknown = routedFetch([["https://musicbrainz.org/", () => { searches += 1; return jsonResponse({ artists: [] }); }]]);
  const missed = await withMusicArtwork(memoryEnv(), draft, "Nobody", { fetch: unknown, keys: { fanart: "k" }, now: 10 });
  assert.equal(missed.music_checked, 10);
  assert.equal(await withMusicArtwork(memoryEnv(), missed, "Nobody", { fetch: unknown, keys: { fanart: "k" }, now: 20 }), null);
  assert.equal(searches, 2);
});

test("TVmaze posters carry the show's language, backgrounds none, main first", async () => {
  const env = memoryEnv();
  const doc = {
    kind: "show",
    ids: { tmdb: { value: "tv/1399" }, imdb: { value: "tt0944947" }, tvdb: { value: "121361" } },
    artwork: { logo: [], poster: [], backdrop: [], cover: [] },
  };
  const image = (id, type, main, w, h) => ({
    id, type, main,
    resolutions: {
      original: { url: `https://static.tvmaze.com/uploads/images/original_untouched/0/${id}.jpg`, width: w, height: h },
      medium: { url: `https://static.tvmaze.com/uploads/images/medium_portrait/0/${id}.jpg` },
    },
  });
  const fetchImpl = routedFetch([
    ["https://api.tvmaze.com/lookup/shows?imdb=tt0944947", { id: 82, language: "English" }],
    ["https://api.tvmaze.com/shows/82/images", [
      image(1, "poster", false, 680, 1000), image(2, "poster", true, 680, 1000),
      image(3, "background", true, 1920, 1080), image(4, "banner", true, 758, 140),
    ]],
  ]);
  const posters = await extraImageFiles(env, 9, doc, "poster", { fetch: fetchImpl, keys: {} });
  assert.deepEqual(posters.files.filter((f) => f.source === "tvmaze").map((f) => [f.url.split("/").pop(), f.lang]),
    [["2.jpg", "en"], ["1.jpg", "en"]]);
  assert.equal(posters.sources.tvmaze.count, 2);
  const backdrops = await extraImageFiles(env, 9, doc, "backdrop", { fetch: fetchImpl, keys: {} });
  assert.deepEqual(backdrops.files.filter((f) => f.source === "tvmaze").map((f) => [f.width, f.lang]), [[1920, null]]);
  const movie = await extraImageFiles(env, 7, movieDoc, "poster", { fetch: routedFetch([]), keys: {} });
  assert.equal(movie.files.some((f) => f.source === "tvmaze"), false);
});

test("a Kinopoisk «no poster» or a dead tvoe file is not offered", async () => {
  const placeholder = new Response(null, { status: 200, headers: { "Content-Type": "image/gif" } });
  Object.defineProperty(placeholder, "url", { value: "https://st.kp.yandex.net/images/no-poster.gif" });
  const fetchImpl = routedFetch([
    ["https://kinopoiskapiunofficial.tech/images/posters/kp/1.jpg", () => placeholder],
    ["https://static.cdn.tvoe.live/gone.jpg", () => new Response(null, { status: 404 })],
  ]);
  const doc = { kind: "movie", ids: {}, artwork: { poster: [
    { source: "kinopoisk", url: "https://kinopoiskapiunofficial.tech/images/posters/kp/1.jpg", lang: "ru" },
    { source: "tvoe", url: "https://static.cdn.tvoe.live/gone.jpg", lang: "ru" },
    { source: "tvoe", url: "https://static.cdn.tvoe.live/ok.jpg", lang: "ru" },
  ] } };
  const { files } = await extraImageFiles(memoryEnv(), 1, doc, "poster", { fetch: fetchImpl, keys: {} });
  assert.deepEqual(files.map((f) => f.url), ["https://static.cdn.tvoe.live/ok.jpg"]);
});
