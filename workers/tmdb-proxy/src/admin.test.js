import assert from "node:assert/strict";
import { test } from "node:test";
import { handleAdmin } from "./admin.js";
import { freshImageLanguages, handleImage } from "./title.js";
import { d1 } from "./d1.testing.js";

function memoryEnv(initial = {}) {
  const documents = { ...initial };
  return {
    ADMIN_TOKEN: "secret",
    documents,
    DOCUMENTS: {
      async get(key, opts) {
        const raw = documents[key];
        if (raw == null) return null;
        return opts?.type === "json" ? raw : JSON.stringify(raw);
      },
      async put(key, value) {
        documents[key] = JSON.parse(value);
      },
    },
  };
}

function admin(path, { token = "secret", body } = {}) {
  return new Request(`https://example.test${path}`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    body: body == null ? undefined : JSON.stringify(body),
  });
}

test("admin routes stay hidden without the token", async () => {
  const env = memoryEnv();
  env.ADMIN_TOKEN = "";
  const response = await handleAdmin(admin("/admin/kinopub/7/forget?kind=logo"), env);
  assert.equal(response.status, 404);
});

test("pick pins a logo and the image route serves that file", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      pending: false,
      artwork: {
        logo: [{ source: "tmdb", url: "https://image.tmdb.org/t/p/original/old.png", lang: "ru", width: 100, height: 40 }],
      },
    },
  });
  const picked = await handleAdmin(admin("/admin/kinopub/7/pick", {
    body: { logo: "https://image.tmdb.org/t/p/original/chosen.png", logo_lang: "en" },
  }), env);
  assert.equal(picked.status, 200);
  const image = await handleImage(
    new Request("https://example.test/img/logo/by/kinopub/7?lang=en", {
      headers: { "Accept-Language": "en-US,en;q=0.9" },
    }),
    env,
    { waitUntil() {} },
  );
  assert.equal(image.status, 302);
  assert.equal(image.headers.get("location"), "https://example.test/img/logo/by/kinopub/7/en/logo.png?v=1");
  assert.equal(image.headers.get("content-language"), "en");
});

test("pick logo merges ru and en pins without dropping the other language", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      pending: false,
      artwork: { logo: [] },
    },
  });
  const ru = await handleAdmin(admin("/admin/kinopub/7/pick", {
    body: {
      logo: "https://image.tmdb.org/t/p/original/ru-logo.png",
      logo_lang: "ru",
    },
  }), env);
  assert.equal(ru.status, 200);
  const en = await handleAdmin(admin("/admin/kinopub/7/pick", {
    body: {
      logo: "https://image.tmdb.org/t/p/original/en-logo.png",
      logo_lang: "en",
    },
  }), env);
  assert.equal(en.status, 200);
  const doc = env.documents["title:kinopub:7"];
  assert.equal(doc.artwork.logo.length, 2);
  const langs = doc.artwork.logo.map((item) => item.lang).sort();
  assert.deepEqual(langs, ["en", "ru"]);
});

test("images returns the ru, en and textless files for one title", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      kind: "movie",
      ids: { tmdb: { value: "movie/550" }, imdb: { value: "tt0137523" } },
    },
  });
  env.TMDB_READ_TOKEN = "test";
  const original = globalThis.fetch;
  globalThis.fetch = async (url) => {
    const asked = new URL(String(url));
    assert.equal(asked.origin + asked.pathname, "https://api.themoviedb.org/3/movie/550/images");
    assert.match(asked.searchParams.get("include_image_language"), /^ru,en,null,q[a-t][a-z]$/);
    return new Response(JSON.stringify({
      logos: [
        { iso_639_1: "en", file_path: "/wide.svg", width: 2000, height: 280 },
        { iso_639_1: "en", file_path: "/white.png", width: 400, height: 600 },
        { iso_639_1: "ru", file_path: "/ru.png", width: 300, height: 300 },
        { iso_639_1: null, file_path: "/blank.png", width: 100, height: 100 },
        { iso_639_1: "de", file_path: "/de.png", width: 10, height: 10 },
      ],
    }), { status: 200, headers: { "content-type": "application/json" } });
  };
  try {
    const response = await handleAdmin(admin("/admin/kinopub/7/images?kind=logo"), env);
    const body = await response.json();
    assert.equal(body.en[0].url, "https://image.tmdb.org/t/p/original/white.png");
    assert.equal(body.en[0].pick, true);
    assert.equal(body.en[1].url, "https://image.tmdb.org/t/p/original/wide.png");
    assert.equal(body.en[1].from, "svg");
    assert.equal(body.ru[0].url, "https://image.tmdb.org/t/p/original/ru.png");
    assert.equal(body.und[0].url, "https://image.tmdb.org/t/p/original/blank.png");
    assert.equal(body.de[0].url, "https://image.tmdb.org/t/p/original/de.png");
    assert.equal(body.de[0].pick, undefined);
    assert.equal(body.en[0].lang, "en");
  } finally {
    globalThis.fetch = original;
  }
});

test("stats returns the image counters", async () => {
  const env = memoryEnv();
  env.documents["stats:img"] = { timeout: 2, missing: 5, waited: 1 };
  const response = await handleAdmin(admin("/admin/stats"), env);
  const body = await response.json();
  assert.equal(body.timeout, 2);
  assert.equal(body.missing, 5);
  assert.equal(body.waited, 1);
});

test("link pins ids onto a new stub and does not download", async () => {
  const env = memoryEnv();
  const response = await handleAdmin(admin("/admin/kinopub/17262/link", {
    body: {
      kinopoisk: "471002",
      imdb: "tt4573370",
      tmdb: 55165,
      kind: "show",
    },
  }), env);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.created, true);
  assert.equal(body.pending, true);
  assert.equal(body.ids.tmdb, "tv/55165");
  const doc = env.documents["title:kinopub:17262"];
  assert.equal(doc.ids.imdb.method, "manual");
  assert.equal(doc.ids.kinopoisk.value, "471002");
  assert.equal(doc.kind, "show");
  assert.equal(doc.pending, true);
  assert.equal(doc.built_at, undefined);
});

test("link keeps a built document and adds myshows", async () => {
  const env = memoryEnv({
    "title:kinopub:127783": {
      version: 2,
      kind: "show",
      pending: false,
      built_at: "2026-01-01T00:00:00.000Z",
      title: { ru: "Подруга моей девушки", original: "彼女の友達" },
      artwork: { poster: [{ source: "tmdb", url: "https://image.tmdb.org/t/p/original/p.jpg" }] },
      ids: { kinopub: { value: "127783", confidence: 1, method: "client" } },
    },
  });
  const response = await handleAdmin(admin("/admin/kinopub/127783/link", {
    body: { imdb: "tt43650454", tmdb: "tv/336654", myshows: "101353" },
  }), env);
  assert.equal(response.status, 200);
  const doc = env.documents["title:kinopub:127783"];
  assert.equal(doc.pending, false);
  assert.equal(doc.built_at, "2026-01-01T00:00:00.000Z");
  assert.equal(doc.artwork.poster.length, 1);
  assert.equal(doc.ids.tmdb.value, "tv/336654");
  assert.equal(doc.ids.tmdb.method, "manual");
  assert.equal(doc.ids.myshows.value, "101353");
  assert.equal(doc.ids.imdb.value, "tt43650454");
});

test("link takes any id source and writes manual keys to the title table, one per source", async () => {
  const env = { ...memoryEnv(), CATALOG: d1() };
  const first = await handleAdmin(admin("/admin/kinopub/129352/link", {
    body: { myshows: "100686", tvmaze: "81234", mal: "5114", kind: "show" },
  }), env);
  assert.equal(first.status, 200);
  const doc = env.documents["title:kinopub:129352"];
  assert.equal(doc.ids.tvmaze.value, "81234");
  assert.equal(doc.ids.mal.method, "manual");
  // A second link fixes the MyShows id: the old value leaves the title.
  await handleAdmin(admin("/admin/kinopub/129352/link", { body: { myshows: "100700" } }), env);
  const keys = env.CATALOG.sqlite.prepare(
    "SELECT source, value, method, title_id FROM title_key ORDER BY source").all();
  assert.deepEqual(keys.map((row) => `${row.source}:${row.value}:${row.method}`),
    ["kinopub:129352:kinopub", "mal:5114:manual", "myshows:100700:manual", "tvmaze:81234:manual"]);
  assert.equal(new Set(keys.map((row) => row.title_id)).size, 1);
});

test("link rejects an id with spaces or a bad source name", async () => {
  const env = memoryEnv();
  for (const body of [{ tvmaze: "12 34" }, { "Bad-Source": "1" }]) {
    const response = await handleAdmin(admin("/admin/kinopub/2/link", { body }), env);
    assert.equal(response.status, 400);
  }
  assert.equal(env.documents["title:kinopub:2"], undefined);
});

test("link rejects a bare tmdb id with no kind", async () => {
  const env = memoryEnv();
  const response = await handleAdmin(admin("/admin/kinopub/1/link", {
    body: { tmdb: "55165" },
  }), env);
  assert.equal(response.status, 400);
  assert.equal(env.documents["title:kinopub:1"], undefined);
});

test("forget clears the logo", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      pending: false,
      artwork: { logo: [{ source: "tmdb", url: "https://image.tmdb.org/t/p/original/old.png", lang: "ru" }] },
    },
  });
  const response = await handleAdmin(admin("/admin/kinopub/7/forget?kind=logo"), env);
  assert.equal(response.status, 200);
  assert.equal(env.documents["title:kinopub:7"].artwork.logo.length, 0);
  assert.equal(env.documents["title:kinopub:7"].art_rev, 1);
});

function memoryCatalog() {
  const rows = [];
  const run = (sql, args) => {
    if (sql.startsWith("DELETE")) {
      const [id, kind, lang] = args;
      const byLang = sql.includes("lang IS ?");
      for (let i = rows.length - 1; i >= 0; i--) {
        const row = rows[i];
        if (row.kinopub_id === id && row.kind === kind && (!byLang || row.lang === lang)
            && row.person_id == null && row.season == null && row.episode == null) rows.splice(i, 1);
      }
    } else {
      const [kinopub_id, kind, lang, url, source, width, height] = args;
      rows.push({ kinopub_id, kind, lang, url, source, width, height });
    }
  };
  return {
    rows,
    prepare(sql) {
      return {
        bind(...args) {
          return { run: async () => run(sql, args), sql, args };
        },
      };
    },
    async batch(statements) {
      for (const statement of statements) run(statement.sql, statement.args);
    },
  };
}

test("a logo pick replaces every file of its language, pinned or not", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      pending: false,
      artwork: {
        logo: [
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/auto-ru.png", lang: "ru" },
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/auto-en.png", lang: "en" },
        ],
      },
    },
  });
  const response = await handleAdmin(admin("/admin/kinopub/7/pick", {
    body: { logo: "https://image.tmdb.org/t/p/original/mine.png", logo_lang: "ru",
            logo_width: 1200, logo_height: 400 },
  }), env);
  assert.equal(response.status, 200);
  const logos = env.documents["title:kinopub:7"].artwork.logo;
  assert.deepEqual(logos.map((item) => item.url).sort(), [
    "https://image.tmdb.org/t/p/original/auto-en.png",
    "https://image.tmdb.org/t/p/original/mine.png",
  ]);
  const mine = logos.find((item) => item.pinned);
  assert.equal(mine.width, 1200);
  assert.equal(mine.height, 400);
});

test("a pick is written to c2_image and forget clears it", async () => {
  const env = memoryEnv({ "title:kinopub:7": { pending: false, artwork: { logo: [] } } });
  env.CATALOG = memoryCatalog();
  env.CATALOG.rows.push(
    { kinopub_id: 7, kind: "logo", lang: "ru", url: "https://old/ru.png" },
    { kinopub_id: 7, kind: "logo", lang: "en", url: "https://old/en.png" },
    { kinopub_id: 7, kind: "logo", lang: null, url: "https://old/season.png", season: 1 },
  );
  await handleAdmin(admin("/admin/kinopub/7/pick", {
    body: { logo: "https://image.tmdb.org/t/p/original/mine.png", logo_lang: "ru" },
  }), env);
  assert.deepEqual(env.CATALOG.rows.map((row) => row.url).sort(), [
    "https://image.tmdb.org/t/p/original/mine.png",
    "https://old/en.png",
    "https://old/season.png",
  ]);
  await handleAdmin(admin("/admin/kinopub/7/forget?kind=logo"), env);
  assert.deepEqual(env.CATALOG.rows.map((row) => row.url), ["https://old/season.png"]);
});

test("images lists the most-voted file first and marks it the pick", async () => {
  const env = memoryEnv({
    "title:kinopub:7": { kind: "movie", ids: { tmdb: { value: "movie/550" } } },
  });
  env.TMDB_READ_TOKEN = "t";
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response(JSON.stringify({
    backdrops: [
      { file_path: "/big.jpg", iso_639_1: null, width: 3840, height: 2160, vote_average: 1.2 },
      { file_path: "/liked.jpg", iso_639_1: null, width: 1920, height: 1080, vote_average: 5.6 },
    ],
  }), { status: 200 });
  try {
    const response = await handleAdmin(admin("/admin/kinopub/7/images?kind=backdrop"), env);
    const body = await response.json();
    assert.equal(body.und[0].url, "https://image.tmdb.org/t/p/original/liked.jpg");
    assert.equal(body.und[0].pick, true);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("images adopts TMDB's fresh list as the stored automatic choice, keeping pins", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      kind: "movie",
      art_rev: 3,
      ids: { tmdb: { value: "movie/550" } },
      artwork: {
        logo: [
          { source: "admin", url: "https://image.tmdb.org/t/p/original/pinned-ru.png", lang: "ru", pinned: true },
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/stale-en.png", lang: "en" },
        ],
      },
    },
  });
  env.TMDB_READ_TOKEN = "t";
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response(JSON.stringify({
    logos: [
      { file_path: "/fresh-en.png", iso_639_1: "en", width: 800, height: 300, vote_average: 5.3 },
      { file_path: "/old-en.png", iso_639_1: "en", width: 1600, height: 600, vote_average: 0 },
      { file_path: "/tmdb-ru.png", iso_639_1: "ru", width: 800, height: 300, vote_average: 9 },
    ],
  }), { status: 200 });
  try {
    const response = await handleAdmin(admin("/admin/kinopub/7/images?kind=logo"), env);
    const body = await response.json();
    const doc = env.documents["title:kinopub:7"];
    assert.deepEqual(doc.artwork.logo.map((item) => item.url), [
      "https://image.tmdb.org/t/p/original/pinned-ru.png",
      "https://image.tmdb.org/t/p/original/fresh-en.png",
    ]);
    assert.equal(doc.art_rev, 4);
    assert.deepEqual(body.stored.map((item) => item.url), doc.artwork.logo.map((item) => item.url));
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("freshImageLanguages adds a private-use code that changes every minute", () => {
  const a = freshImageLanguages("ru,en,null", 0);
  const b = freshImageLanguages("ru,en,null", 60_000);
  assert.equal(a, "ru,en,null,qaa");
  assert.equal(b, "ru,en,null,qab");
  assert.match(freshImageLanguages("ru,en,null", 519 * 60_000), /^ru,en,null,qt[a-z]$/);
});

test("cover images lists lang-tagged backdrops and skips textless", async () => {
  const env = memoryEnv({
    "title:kinopub:7": { kind: "movie", ids: { tmdb: { value: "movie/550" } }, artwork: { cover: [] } },
  });
  env.TMDB_READ_TOKEN = "t";
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response(JSON.stringify({
    backdrops: [
      { file_path: "/textless.jpg", iso_639_1: null, width: 3840, height: 2160, vote_average: 5.6 },
      { file_path: "/ru.jpg", iso_639_1: "ru", width: 1920, height: 1080, vote_average: 4.2 },
      { file_path: "/en.jpg", iso_639_1: "en", width: 1920, height: 1080, vote_average: 5.1 },
    ],
  }), { status: 200 });
  try {
    const response = await handleAdmin(admin("/admin/kinopub/7/images?kind=cover"), env);
    const body = await response.json();
    assert.equal(body.kind, "cover");
    assert.equal(body.und.length, 0);
    assert.equal(body.ru[0].url, "https://image.tmdb.org/t/p/original/ru.jpg");
    assert.equal(body.ru[0].pick, true);
    assert.equal(body.en[0].url, "https://image.tmdb.org/t/p/original/en.jpg");
    // Automatic candidates land on artwork.backdrop for /img/cover to read.
    const doc = env.documents["title:kinopub:7"];
    assert.ok(doc.artwork.backdrop.some((item) => item.lang === "ru"));
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test("pick cover pins per language without wiping textless backdrops", async () => {
  const env = memoryEnv({
    "title:kinopub:7": {
      artwork: {
        backdrop: [
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/textless.jpg", lang: null },
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/auto-ru.jpg", lang: "ru" },
        ],
        cover: [],
      },
    },
  });
  const response = await handleAdmin(admin("/admin/kinopub/7/pick", {
    body: {
      cover: "https://image.tmdb.org/t/p/original/mine-ru.jpg",
      cover_lang: "ru",
      cover_width: 1920,
      cover_height: 1080,
    },
  }), env);
  assert.equal(response.status, 200);
  const doc = env.documents["title:kinopub:7"];
  assert.equal(doc.artwork.cover.length, 1);
  assert.equal(doc.artwork.cover[0].url, "https://image.tmdb.org/t/p/original/mine-ru.jpg");
  assert.equal(doc.artwork.cover[0].lang, "ru");
  assert.equal(doc.artwork.cover[0].pinned, true);
  assert.equal(doc.artwork.backdrop.length, 2);
});
