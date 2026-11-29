import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { RECHECK_MISSING_MS, RECHECK_NEW_MS, RECHECK_STALE_MS, artworkRecheckDue, ensureKinopoiskId, handleImage, imageSizeFromHeader, resolveAndStore } from "./title.js";
import { d1 } from "./d1.testing.js";

const originalWaitUntil = [];

function ctxSpy() {
  const pending = [];
  return {
    pending,
    waitUntil(promise) {
      pending.push(promise);
      originalWaitUntil.push(promise);
    },
  };
}

function kvEnv(documents = {}) {
  return {
    DOCUMENTS: {
      async get(key, opts) {
        const raw = documents[key];
        if (raw == null) return null;
        return opts?.type === "json" ? raw : JSON.stringify(raw);
      },
      async put() {},
    },
  };
}

function imageRequest(kind, { id = "82852", query = "", lang } = {}) {
  const qs = query ? (query.startsWith("?") ? query : `?${query}`) : "";
  const headers = {};
  if (lang) headers["Accept-Language"] = lang;
  return new Request(`https://example.test/img/${kind}/by/kinopub/${id}${qs}`, { headers });
}

afterEach(async () => {
  await Promise.allSettled(originalWaitUntil.splice(0));
});

const TVOE_COVER = "https://static.cdn.tvoe.live/images/cover.jpg";
const TVOE_LOGO = "https://static.cdn.tvoe.live/images/logo.png";
const TVOE_POSTER = "https://static.cdn.tvoe.live/images/poster.jpg";
const TMDB_TEXTLESS = "https://image.tmdb.org/t/p/original/textless.jpg";
const TMDB_TITLED = "https://image.tmdb.org/t/p/original/titled.jpg";
const TMDB_LOGO_RU = "https://image.tmdb.org/t/p/original/logo-ru.png";
const TMDB_LOGO_EN = "https://image.tmdb.org/t/p/original/logo-en.png";
const TMDB_POSTER_RU = "https://image.tmdb.org/t/p/original/poster-ru.jpg";
const TMDB_POSTER_EN = "https://image.tmdb.org/t/p/original/poster-en.jpg";
const KINOPUB_WIDE = "https://m.staticpop.net/poster/item/wide/82852.jpg";

test("the size-in-path image route is gone", async () => {
  const response = await handleImage(
    new Request("https://example.test/img/backdrop/orig/kinopub/82852"),
    kvEnv(),
    ctxSpy(),
  );
  assert.equal(response.status, 404);
  assert.equal(response.headers.get("location"), null);
});

test("query logo defaults to Russian and prefers tvoe over TMDB", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        logo: [
          { source: "tmdb", url: TMDB_LOGO_RU, lang: "ru" },
          { source: "tvoe", url: TVOE_LOGO, lang: "ru" },
          { source: "tmdb", url: TMDB_LOGO_EN, lang: "en" },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("logo"), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/logo/by/kinopub/82852/ru/logo.png",
  );
});

test("Accept-Language en alone keeps Russian art: English only with ?lang=en", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        logo: [
          { source: "tvoe", url: TVOE_LOGO, lang: "ru" },
          { source: "tmdb", url: TMDB_LOGO_EN, lang: "en", width: 800 },
        ],
        poster: [
          { source: "tmdb", url: TMDB_POSTER_RU, lang: "ru" },
          { source: "tmdb", url: TMDB_POSTER_EN, lang: "en" },
        ],
      },
    },
  });
  const header = { lang: "en-US,en;q=0.9" };
  const logo = await handleImage(imageRequest("logo", header), env, ctxSpy());
  assert.equal(logo.headers.get("location"), "https://example.test/img/logo/by/kinopub/82852/ru/logo.png");
  const poster = await handleImage(imageRequest("poster", { ...header, query: "w=500" }), env, ctxSpy());
  assert.match(poster.headers.get("location"), /\/82852\/ru\/poster\.jpg/);
});

test("lang=en picks the English logo", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        logo: [
          { source: "tvoe", url: TVOE_LOGO, lang: "ru" },
          { source: "tmdb", url: TMDB_LOGO_EN, lang: "en", width: 800 },
        ],
      },
    },
  });
  const response = await handleImage(
    imageRequest("logo", { query: "lang=en" }),
    env,
    ctxSpy(),
  );
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/logo/by/kinopub/82852/en/logo.png");
  assert.equal(response.headers.get("content-language"), "en");
});

test("a Russian logo request with only an English file sends the English logo", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { logo: [{ source: "tmdb", url: TMDB_LOGO_EN, lang: "en", width: 800 }] },
    },
  });
  const response = await handleImage(imageRequest("logo"), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/logo/by/kinopub/82852/en/logo.png");
  assert.equal(response.headers.get("content-language"), "en");
});

test("query logo snaps w up the TMDB ladder and never through tvoe", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { logo: [{ source: "tmdb", url: TMDB_LOGO_EN, lang: "en" }] },
    },
  });
  const response = await handleImage(imageRequest("logo", { query: "w=400", lang: "en" }), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/logo/by/kinopub/82852/en/logo.png?w=400");
});

test("query logo with nothing stored is 404 and still resolves", async () => {
  const ctx = ctxSpy();
  const response = await handleImage(imageRequest("logo"), kvEnv(), ctx);
  assert.equal(response.status, 404);
  assert.equal(response.headers.get("location"), null);
  assert.equal((await response.json()).hint, "no stored logo");
  assert.equal(ctx.pending.length, 0);
});

test("backdrop is textless and wide, prefers tvoe, and ignores Accept-Language and ?lang=", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        backdrop: [
          { source: "tmdb", url: TMDB_TITLED, lang: "ru", width: 3840, height: 2160 },
          { source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 3840, height: 2160 },
          { source: "tvoe", url: TVOE_COVER, lang: null },
          { source: "kinopub", url: KINOPUB_WIDE, lang: null, width: 3840, height: 2160 },
        ],
      },
    },
  });
  const response = await handleImage(
    imageRequest("backdrop", { query: "lang=ru&w=1920", lang: "en" }),
    env,
    ctxSpy(),
  );
  assert.equal(response.status, 302);
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg?w=1920",
  );
  assert.equal(response.headers.get("vary"), null);
});

test("a portrait filed as a backdrop is not stretched across the screen", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        backdrop: [
          { source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 300, height: 600 },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("backdrop"), env, ctxSpy());
  assert.equal(response.status, 404);
  assert.equal(response.headers.get("location"), null);
  assert.equal((await response.json()).hint, "no textless backdrop");
});

test("query backdrop snaps a non-bucket width up and caps an omitted width at 3840", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { backdrop: [{ source: "tvoe", url: TVOE_COVER, lang: null }] },
    },
  });
  const snapped = await handleImage(imageRequest("backdrop", { query: "w=1000" }), env, ctxSpy());
  assert.equal(
    snapped.headers.get("location"),
    "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg?w=1080",
  );
  const maxed = await handleImage(imageRequest("backdrop"), env, ctxSpy());
  assert.equal(
    maxed.headers.get("location"),
    "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg",
  );
});

test("query backdrop unwraps a stored tvoe resizer URL back to the durable CDN file", async () => {
  const stored = `https://tvoe.live/_next/image?url=${encodeURIComponent(TVOE_COVER)}&w=16&q=75`;
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { backdrop: [{ source: "tvoe", url: stored, lang: null }] },
    },
  });
  const response = await handleImage(imageRequest("backdrop", { query: "w=1920" }), env, ctxSpy());
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg?w=1920",
  );
});

test("query backdrop uses TMDB original only when the file is within 3840", async () => {
  const within = kvEnv({
    "title:kinopub:82852": {
      artwork: { backdrop: [{ source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 3840, height: 2160 }] },
    },
  });
  const atCap = await handleImage(imageRequest("backdrop", { query: "w=1920" }), within, ctxSpy());
  assert.equal(atCap.headers.get("location"), "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg?w=1920");

  const unknown = kvEnv({
    "title:kinopub:82852": {
      artwork: { backdrop: [{ source: "tmdb", url: TMDB_TEXTLESS, lang: null }] },
    },
  });
  const capped = await handleImage(imageRequest("backdrop"), unknown, ctxSpy());
  assert.equal(capped.headers.get("location"), "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg");

  const huge = kvEnv({
    "title:kinopub:82852": {
      artwork: { backdrop: [{ source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 9000, height: 5062 }] },
    },
  });
  const held = await handleImage(imageRequest("backdrop"), huge, ctxSpy());
  assert.equal(held.headers.get("location"), "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg");
});

test("backdrop 404s when the only frame is a kino.pub wide", async () => {
  const ctx = ctxSpy();
  const env = kvEnv({
    "title:kinopub:82852": {
      pending: false,
      artwork: { backdrop: [{ source: "kinopub", url: KINOPUB_WIDE, lang: null, width: 3840, height: 2160 }] },
    },
  });
  const response = await handleImage(imageRequest("backdrop"), env, ctx);
  assert.equal(response.status, 404);
  assert.equal(response.headers.get("location"), null);
  assert.equal(ctx.pending.length, 0);
});

test("backdrop on a cold id 404s and resolves behind it", async () => {
  const ctx = ctxSpy();
  const response = await handleImage(imageRequest("backdrop"), kvEnv(), ctx);
  assert.equal(response.status, 404);
  assert.equal(response.headers.get("location"), null);
  assert.equal(ctx.pending.length, 0);
});

test("Russian poster with a Kinopoisk id prefers TMDB ru over Kinopoisk and never echoes kino.pub", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      ids: { kinopoisk: { value: "326" } },
      artwork: {
        poster: [
          { source: "tmdb", url: TMDB_POSTER_RU, lang: "ru", width: 2000, height: 3000 },
          { source: "kinopub", url: "https://m.staticpop.net/poster/item/big/82852.jpg", lang: null },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("poster"), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg",
  );
});

test("Russian poster falls back to Kinopoisk when TMDB has no ru file", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      ids: { kinopoisk: { value: "326" } },
      artwork: {
        poster: [
          { source: "tmdb", url: TMDB_POSTER_EN, lang: "en", width: 2000, height: 3000 },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("poster"), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg",
  );
});

test("cover picks the language-tagged TMDB backdrop, not the textless one", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        backdrop: [
          { source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 3840, height: 2160 },
          { source: "tmdb", url: TMDB_TITLED, lang: "ru", width: 3840, height: 2160 },
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/en-titled.jpg", lang: "en", width: 1920, height: 1080 },
        ],
      },
    },
  });
  const ru = await handleImage(imageRequest("cover"), env, ctxSpy());
  assert.equal(ru.status, 302);
  assert.equal(ru.headers.get("location"), "https://example.test/img/cover/by/kinopub/82852/ru/cover.jpg");
  assert.equal(ru.headers.get("content-language"), "ru");
  const en = await handleImage(imageRequest("cover", { query: "lang=en" }), env, ctxSpy());
  assert.equal(en.headers.get("location"), "https://example.test/img/cover/by/kinopub/82852/en/cover.jpg");
  assert.equal(en.headers.get("content-language"), "en");
});

test("cover does not fall back to textless or to poster", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        backdrop: [{ source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 3840, height: 2160 }],
        poster: [{ source: "tmdb", url: TMDB_POSTER_RU, lang: "ru", width: 2000, height: 3000 }],
      },
    },
  });
  const response = await handleImage(imageRequest("cover"), env, ctxSpy());
  assert.equal(response.status, 404);
  assert.equal((await response.json()).hint, "no language cover");
});

test("cover admin pin wins over the automatic lang-tagged backdrop", async () => {
  const pinned = "https://image.tmdb.org/t/p/original/pinned-cover-ru.jpg";
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        cover: [{ source: "admin", url: pinned, lang: "ru", pinned: true, width: 1920, height: 1080 }],
        backdrop: [
          { source: "tmdb", url: TMDB_TITLED, lang: "ru", width: 3840, height: 2160 },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("cover"), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/cover/by/kinopub/82852/ru/cover.jpg");
});

test("ensureKinopoiskId keeps an existing id and stores a client hint", async () => {
  const kept = await ensureKinopoiskId({}, {
    ids: { kinopoisk: { value: "326", method: "dump" } },
  });
  assert.equal(kept.ids.kinopoisk.value, "326");
  const fromHint = await ensureKinopoiskId({}, { ids: {} }, { kinopoisk: "999" });
  assert.equal(fromHint.ids.kinopoisk.value, "999");
  assert.equal(fromHint.ids.kinopoisk.method, "client");
});

test("Russian poster prefers tvoe over the Kinopoisk file", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      ids: { kinopoisk: { value: "326" } },
      artwork: { poster: [{ source: "tvoe", url: TVOE_POSTER, lang: "ru" }] },
    },
  });
  const response = await handleImage(imageRequest("poster"), env, ctxSpy());
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg",
  );
});

test("Russian poster without a Kinopoisk id uses the TMDB ru file", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        poster: [
          { source: "tmdb", url: TMDB_POSTER_EN, lang: "en", width: 2000, height: 3000 },
          { source: "tmdb", url: TMDB_POSTER_RU, lang: "ru", width: 2000, height: 3000 },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("poster"), env, ctxSpy());
  assert.equal(response.headers.get("location"), "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg");
});

test("Russian poster with nothing Russian and kino.pub down falls back to an English one", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_EN, lang: "en" }] },
    },
  });
  const response = await handleImage(imageRequest("poster", { query: "lang=ru" }), env, ctxSpy());
  assert.equal(response.status, 302);
  // kino.pub's file (derived from the id) is the Russian rung.
  assert.equal(response.headers.get("location"), "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg");
  assert.equal(response.headers.get("vary"), "Accept-Language");
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    const url = String(target);
    fetched.push(url);
    if (url.includes("/poster/item/")) return new Response("down", { status: 502 });
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const stamped = await handleImage(new Request(response.headers.get("location")), env, ctxSpy());
    assert.equal(stamped.status, 200);
    assert.equal(stamped.headers.get("content-language"), "en");
    assert.equal(fetched.length, 7);
    assert.ok(fetched.at(-1).includes("poster-en.jpg"), fetched.at(-1));
  } finally {
    globalThis.fetch = restore;
  }
});

test("kino.pub poster mirrors are checked before resizing the available source", async () => {
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target, init) => {
    fetched.push({ url: new URL(target), method: init?.method });
    if (fetched.length === 1) return new Response("blocked", { headers: { "content-type": "text/html" } });
    if (fetched.length === 2) throw new DOMException("deadline", "TimeoutError");
    if (fetched.length < 5) return new Response(null, { status: 503 });
    return new Response("img", { headers: { "content-type": "image/webp" } });
  };
  try {
    const request = new Request("https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=584");
    const response = await handleImage(request, kvEnv(), ctxSpy());
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("x-kinopub-image-via"), "weserv");
    const checked = fetched.filter((entry) => entry.method === "HEAD").map(({ url }) => url);
    assert.deepEqual(checked.map((url) => url.hostname),
      ["m.staticpop.net", "m.pushbr.com", "m.boramoraboom.ru", "m.alador.space", "media.service-kp.com"]);
    assert.ok(checked.every((url) => url.pathname === "/poster/item/big/82852.jpg"));
    const { url } = fetched.at(-1);
    assert.equal(url.hostname, "wsrv.nl");
    assert.equal(url.searchParams.get("url"), checked.at(-1).href);
    assert.equal(url.searchParams.get("w"), "600");
    assert.equal(url.searchParams.get("output"), "webp");
    assert.equal(url.searchParams.get("q"), "90");
  } finally {
    globalThis.fetch = restore;
  }
});

test("an explicit wide poster starts on its own host when weserv is disabled", async () => {
  const env = { ...kvEnv(), WESERV_DISABLED: "1" };
  const source = "https://m.boramoraboom.ru/poster/item/wide/82852.jpg?size=full";
  const request = imageRequest("cover", { query: `src=${encodeURIComponent(source)}` });
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(target);
    if (fetched.length === 1) return new Response(null, { status: 404 });
    return new Response("img", { headers: { "content-type": "image/jpeg" } });
  };
  try {
    const redirect = await handleImage(request, env, ctxSpy());
    const response = await handleImage(new Request(redirect.headers.get("location")), env, ctxSpy());
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("x-kinopub-image-via"), "legacy");
    const mirror = "https://m.staticpop.net/poster/item/wide/82852.jpg?size=full";
    assert.deepEqual(fetched, [source, mirror, mirror]);
  } finally {
    globalThis.fetch = restore;
  }
});

const KINOPUB_POSTER = "https://m.staticpop.net/poster/item/big/82852.jpg";

test("Russian poster: kino.pub src is the last rung in the language", async () => {
  const src = `src=${encodeURIComponent(KINOPUB_POSTER)}`;
  const withRu = kvEnv({
    "title:kinopub:82852": {
      ids: { kinopoisk: { value: "326" } },
      artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_RU, lang: "ru" }] },
    },
  });
  const first = await handleImage(imageRequest("poster", { query: `w=600&${src}` }), withRu, ctxSpy());
  assert.equal(first.status, 302);
  // The 302 carries src so the stamped proxy can walk the same chain.
  assert.match(first.headers.get("location"), /\/ru\/poster\.jpg\?w=600&src=/);

  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(String(target));
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const noRu = kvEnv({
      "title:kinopub:82852": {
        artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_EN, lang: "en" }] },
      },
    });
    const stamped = await handleImage(
      new Request(`https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=600&${src}`),
      noRu, ctxSpy(),
    );
    assert.equal(stamped.status, 200);
    assert.equal(fetched.length, 2);
    assert.ok(fetched[1].includes(encodeURIComponent(KINOPUB_POSTER)), fetched[1]);
    assert.ok(fetched[1].startsWith("https://wsrv.nl/"));
  } finally {
    globalThis.fetch = restore;
  }
});

test("stamped poster walks past a dead Kinopoisk file to kino.pub", async () => {
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    const url = String(target);
    fetched.push(url);
    if (url.includes("kinopoiskapiunofficial")) return new Response("down", { status: 502 });
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const env = kvEnv({ "title:kinopub:82852": { ids: { kinopoisk: { value: "326" } }, artwork: {} } });
    const src = encodeURIComponent(KINOPUB_POSTER);
    const response = await handleImage(
      new Request(`https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=600&src=${src}`),
      env, ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("content-language"), "und");
    // A failed origin check moves on before the resize.
    assert.equal(fetched.length, 3);
    assert.ok(fetched[2].includes("staticpop"), fetched[2]);
  } finally {
    globalThis.fetch = restore;
  }
});

test("lang=en on the query wins over a missing Accept-Language", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        poster: [
          { source: "tmdb", url: TMDB_POSTER_RU, lang: "ru" },
          { source: "tmdb", url: TMDB_POSTER_EN, lang: "en" },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("poster", { query: "lang=en" }), env, ctxSpy());
  assert.equal(response.headers.get("location"), "https://example.test/img/poster/by/kinopub/82852/en/poster.jpg");
});

test("English poster uses the TMDB en file and not the Kinopoisk one", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      ids: { kinopoisk: { value: "326" } },
      artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_EN, lang: "en", width: 500, height: 750 }] },
    },
  });
  const response = await handleImage(imageRequest("poster", { query: "w=400&lang=en" }), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/poster/by/kinopub/82852/en/poster.jpg?w=400");
});

test("poster with no other file ends on kino.pub's own, derived from the id", async () => {
  const ctx = ctxSpy();
  const response = await handleImage(imageRequest("poster", { query: "w=100" }), kvEnv(), ctx);
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=154");
  assert.equal(ctx.pending.length, 0);
});

test("a Kinopoisk hint on a cold poster answers the Russian file", async () => {
  const response = await handleImage(
    imageRequest("poster", { query: "kinopoisk=326" }),
    kvEnv({ "title:kinopub:82852": { artwork: {} } }),
    ctxSpy(),
  );
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?kinopoisk=326",
  );
});

test("poster w under 360 uses the small Kinopoisk file", async () => {
  const response = await handleImage(
    imageRequest("poster", { query: "kinopoisk=326&w=300" }),
    kvEnv({ "title:kinopub:82852": { artwork: {} } }),
    ctxSpy(),
  );
  assert.equal(
    response.headers.get("location"),
    "https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=320&kinopoisk=326",
  );
});

test("season poster does not fall back to the title poster or to kino.pub", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_RU, lang: "ru" }] },
      seasons: [
        { number: 1, poster: "https://image.tmdb.org/t/p/original/s1.jpg" },
        { number: 2, poster: KINOPUB_WIDE },
      ],
    },
  });
  const hit = await handleImage(imageRequest("poster", { query: "s=1&w=400" }), env, ctxSpy());
  assert.equal(hit.headers.get("location"), "https://example.test/img/poster/by/kinopub/82852/und/poster.jpg?w=400&s=1");
  const miss = await handleImage(imageRequest("poster", { query: "s=2" }), env, ctxSpy());
  assert.equal(miss.status, 404);
  assert.equal((await miss.json()).hint, "no season poster");
});

test("season poster lang map prefers ru then falls through to en", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      seasons: [{
        number: 1,
        poster: {
          en: "https://image.tmdb.org/t/p/original/s1-en.jpg",
        },
      }],
    },
  });
  // Default Accept-Language is Russian — must not 404 when only en exists.
  const hit = await handleImage(imageRequest("poster", { query: "s=1&w=400" }), env, ctxSpy());
  assert.equal(hit.status, 302);
  assert.equal(
    hit.headers.get("location"),
    "https://example.test/img/poster/by/kinopub/82852/en/poster.jpg?w=400&s=1",
  );
  assert.equal(hit.headers.get("content-language"), "en");
});

test("stamped logo goes through wsrv.nl with w, q=90, output=webp", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { logo: [{ source: "tmdb", url: TMDB_LOGO_EN, lang: "en", width: 2000, height: 400 }] },
    },
  });
  const original = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (url) => {
    fetched.push(String(url));
    return new Response(Uint8Array.from([1, 2, 3]), {
      status: 200,
      headers: { "content-type": "image/webp" },
    });
  };
  try {
    // A logo tops out at 1280: a wider ask is the same render.
    for (const [asked, w] of [["700", "700"], ["780", "780"], ["1100", "1280"], ["1920", "1280"], ["2400", "1280"]]) {
      fetched.length = 0;
      const response = await handleImage(
        new Request(`https://example.test/img/logo/by/kinopub/82852/en/logo.png?w=${asked}`),
        env,
        ctxSpy(),
      );
      assert.equal(response.status, 200, `w=${w}`);
      assert.equal(response.headers.get("x-kinopub-image-via"), "weserv", `w=${w}`);
      assert.equal(response.headers.get("content-type"), "image/webp");
      const upstream = new URL(fetched[0]);
      assert.equal(upstream.hostname, "wsrv.nl", `w=${w}`);
      assert.equal(upstream.searchParams.get("w"), w);
      assert.equal(upstream.searchParams.get("q"), "90");
      assert.equal(upstream.searchParams.get("output"), "webp");
      assert.equal(
        upstream.searchParams.get("url"),
        "https://image.tmdb.org/t/p/original/logo-en.png",
      );
    }
  } finally {
    globalThis.fetch = original;
  }
});

test("stamped logo falls back to TMDB ladder when weserv fails", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { logo: [{ source: "tmdb", url: TMDB_LOGO_EN, lang: "en", width: 2000, height: 400 }] },
    },
  });
  const original = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (url) => {
    const href = String(url);
    fetched.push(href);
    if (href.includes("wsrv.nl")) {
      return new Response("nope", { status: 502 });
    }
    return new Response(Uint8Array.from([1, 2, 3]), {
      status: 200,
      headers: { "content-type": "image/png" },
    });
  };
  try {
    const response = await handleImage(
      new Request("https://example.test/img/logo/by/kinopub/82852/en/logo.png?w=400"),
      env,
      ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("x-kinopub-image-via"), "legacy");
    assert.equal(fetched.length, 2);
    assert.match(fetched[0], /wsrv\.nl/);
    assert.match(fetched[1], /\/t\/p\/w454\//);
  } finally {
    globalThis.fetch = original;
  }
});

test("WESERV_DISABLED uses the legacy resize path", async () => {
  const env = {
    ...kvEnv({
      "title:kinopub:82852": {
        artwork: { logo: [{ source: "tmdb", url: TMDB_LOGO_EN, lang: "en", width: 2000, height: 400 }] },
      },
    }),
    WESERV_DISABLED: "1",
  };
  const original = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (url) => {
    fetched.push(String(url));
    return new Response(Uint8Array.from([1, 2, 3]), {
      status: 200,
      headers: { "content-type": "image/png" },
    });
  };
  try {
    const response = await handleImage(
      new Request("https://example.test/img/logo/by/kinopub/82852/en/logo.png?w=780"),
      env,
      ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("x-kinopub-image-via"), "legacy");
    assert.equal(fetched.length, 1);
    assert.match(fetched[0], /\/t\/p\/w780\//);
  } finally {
    globalThis.fetch = original;
  }
});


test("stamped thumbnail wraps the TMDB face / ladder URL through wsrv.nl as WebP", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      seasons: [{
        number: 1,
        episodes: [{ number: 5, thumbnail: "https://image.tmdb.org/t/p/original/still.jpg" }],
      }],
    },
  });
  const original = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (url) => {
    fetched.push(String(url));
    return new Response(Uint8Array.from([0xff, 0xd8, 0xff]), {
      status: 200,
      headers: { "content-type": "image/webp" },
    });
  };
  try {
    const cases = [
      ["320", "https://image.tmdb.org/t/p/w320_and_h180_face/still.jpg"],
      ["400", "https://image.tmdb.org/t/p/w454_and_h254_face/still.jpg"],
      ["454", "https://image.tmdb.org/t/p/w454_and_h254_face/still.jpg"],
      ["780", "https://image.tmdb.org/t/p/w780/still.jpg"],
      ["1280", "https://image.tmdb.org/t/p/w1280/still.jpg"],
      ["1920", "https://image.tmdb.org/t/p/w1920_and_h1080_face/still.jpg"],
    ];
    for (const [w, ladder] of cases) {
      fetched.length = 0;
      const response = await handleImage(
        new Request(`https://example.test/img/thumbnail/by/kinopub/82852/und/thumbnail.jpg?w=${w}&s=1&e=5`),
        env,
        ctxSpy(),
      );
      assert.equal(response.status, 200, `w=${w}`);
      assert.equal(response.headers.get("x-kinopub-image-via"), "weserv", `w=${w}`);
      assert.equal(response.headers.get("content-type"), "image/webp");
      const upstream = new URL(fetched[0]);
      assert.equal(upstream.hostname, "wsrv.nl", `w=${w}`);
      assert.equal(upstream.searchParams.get("url"), ladder, `w=${w}`);
      assert.equal(upstream.searchParams.get("w"), w);
      assert.equal(upstream.searchParams.get("q"), "90");
      assert.equal(upstream.searchParams.get("output"), "webp");
    }
  } finally {
    globalThis.fetch = original;
  }
});

test("thumbnail is the episode still, needs both s and e, and accepts a kino.pub thumb last", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      seasons: [{
        number: 1,
        episodes: [
          { number: 5, thumbnail: TVOE_COVER },
          { number: 6, thumbnail: "https://m.staticpop.net/thumb/item/123/1280.jpg" },
        ],
      }],
    },
  });
  const hit = await handleImage(imageRequest("thumbnail", { query: "s=01&e=05&w=1000" }), env, ctxSpy());
  assert.equal(hit.status, 302);
  assert.equal(
    hit.headers.get("location"),
    "https://example.test/img/thumbnail/by/kinopub/82852/und/thumbnail.jpg?w=1080&s=1&e=5",
  );
  const kinopubThumb = await handleImage(imageRequest("thumbnail", { query: "s=1&e=6&w=584" }), env, ctxSpy());
  assert.equal(kinopubThumb.status, 302);
  assert.equal(
    kinopubThumb.headers.get("location"),
    "https://example.test/img/thumbnail/by/kinopub/82852/und/thumbnail.jpg?w=600&s=1&e=6",
  );
  const ctx = ctxSpy();
  const missing = await handleImage(imageRequest("thumbnail", { query: "s=1" }), kvEnv(), ctx);
  assert.equal(missing.status, 400);
  assert.equal(ctx.pending.length, 0);
});

test("thumbnail miss is not edge-cached; src= seeds a staticpop thumb through weserv", async () => {
  const documents = {};
  const env = {
    DOCUMENTS: {
      async get(key, opts) {
        const raw = documents[key];
        if (raw == null) return null;
        return opts?.type === "json" ? raw : JSON.stringify(raw);
      },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
  const miss = await handleImage(
    imageRequest("thumbnail", { id: "128431", query: "s=1&e=6&w=584" }),
    env,
    ctxSpy(),
  );
  assert.equal(miss.status, 404);
  assert.equal(miss.headers.get("cache-control"), "no-store");

  const src = "https://m.staticpop.net/thumb/item/abc/1280.jpg";
  const original = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (url) => {
    fetched.push(String(url));
    if (new URL(url).searchParams.get("output") === "json") return Response.json({ format: "jpeg" });
    return new Response(Uint8Array.from([0xff, 0xd8, 0xff]), {
      status: 200,
      headers: { "content-type": "image/webp" },
    });
  };
  try {
    const redirect = await handleImage(
      new Request(
        `https://example.test/img/thumbnail/by/kinopub/128431?s=1&e=6&w=584&src=${encodeURIComponent(src)}`,
      ),
      env,
      ctxSpy(),
    );
    assert.equal(redirect.status, 302);
    assert.equal(
      documents["title:kinopub:128431"].seasons[0].episodes[0].thumbnail,
      src,
    );
    const stamped = await handleImage(
      new Request(redirect.headers.get("location")),
      env,
      ctxSpy(),
    );
    assert.equal(stamped.status, 200);
    assert.equal(stamped.headers.get("x-kinopub-image-via"), "weserv");
    assert.equal(fetched.length, 2);
    const upstream = new URL(fetched[1]);
    assert.equal(upstream.hostname, "wsrv.nl");
    assert.equal(upstream.searchParams.get("url"), src);
    assert.equal(upstream.searchParams.get("w"), "600");
    assert.equal(upstream.searchParams.get("output"), "webp");
  } finally {
    globalThis.fetch = original;
  }
});

test("thumbnail skips a processing PNG and a stale WebP, then resizes the third host's JPEG", async (t) => {
  const path = "/thumb/d/aa/fbfdda8071272f52e34173399083bd27/4317000/480.jpg";
  const source = `https://m.boramoraboom.ru${path}`;
  const fetched = [];
  t.mock.method(globalThis, "fetch", async (raw) => {
    const url = new URL(raw);
    const origin = new URL(url.searchParams.get("url"));
    const output = url.searchParams.get("output");
    assert.equal(url.hostname, "wsrv.nl");
    assert.equal(url.searchParams.get("w"), "600");
    assert.equal(origin.pathname, path);
    fetched.push(`${origin.hostname} ${output}`);
    if (output === "json") {
      return Response.json({ format: origin.hostname === "m.boramoraboom.ru" ? "png" : "jpeg" }, {
        headers: { "x-upstream-response-length": "6048" },
      });
    }
    const stale = origin.hostname === "m.staticpop.net";
    return new Response(stale ? "processing" : "real frame", {
      headers: { "content-type": "image/webp", "x-upstream-response-length": stale ? "3890" : "6048" },
    });
  });
  // No KV: the stamped route still has the original source from the client.
  const request = imageRequest("thumbnail", { query: `s=1&e=1&w=584&src=${encodeURIComponent(source)}` });
  const redirect = await handleImage(request, {}, ctxSpy());
  assert.equal(redirect.status, 302);
  const response = await handleImage(new Request(redirect.headers.get("location")), {}, ctxSpy());
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "image/webp");
  assert.equal(await response.text(), "real frame");
  assert.deepEqual(fetched, [
    "m.boramoraboom.ru json", "m.staticpop.net json", "m.staticpop.net webp",
    "m.pushbr.com json", "m.pushbr.com webp",
  ]);
});

test("a thumbnail still processing on every mirror is a miss without negative caching", async (t) => {
  t.mock.method(globalThis, "fetch", async (raw) => {
    if (new URL(raw).hostname === "wsrv.nl") return Response.json({ format: "png" });
    return new Response("processing", { headers: { "content-type": "image/png" } });
  });
  const source = "https://m.pushbr.com/thumb/a/bc/hash/1000/480.jpg";
  const request = new Request(
    `https://example.test/img/thumbnail/by/kinopub/82852/und/thumbnail.jpg?s=1&e=1&src=${encodeURIComponent(source)}`,
  );
  const response = await handleImage(request, {}, ctxSpy());
  assert.equal(response.status, 404);
  assert.equal(response.headers.get("cache-control"), "no-store");
});

test("backdrop ignores season params and stays on the title frame", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: { backdrop: [{ source: "tmdb", url: TMDB_TEXTLESS, lang: null, width: 1920, height: 1080 }] },
      seasons: [{ number: 1, poster: "https://image.tmdb.org/t/p/original/s1.jpg" }],
    },
  });
  const response = await handleImage(imageRequest("backdrop", { query: "s=1&e=5" }), env, ctxSpy());
  assert.equal(response.headers.get("location"), "https://example.test/img/backdrop/by/kinopub/82852/und/backdrop.jpg?s=1&e=5");
});

test("a taller smaller PNG logo beats a wide SVG", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        logo: [
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/wide.svg", lang: "ru", width: 2000, height: 280 },
          { source: "tmdb", url: "https://image.tmdb.org/t/p/original/white.png", lang: "ru", width: 420, height: 640 },
        ],
      },
    },
  });
  const response = await handleImage(imageRequest("logo"), env, ctxSpy());
  assert.equal(response.headers.get("location"), "https://example.test/img/logo/by/kinopub/82852/ru/logo.png");
  assert.equal(response.headers.get("content-language"), "ru");
});

test("the stamped logo URL asks weserv for the PNG twin of an SVG path", async () => {
  const env = kvEnv({
    "title:kinopub:82852": {
      artwork: {
        logo: [{ source: "tmdb", url: "https://image.tmdb.org/t/p/original/mark.svg", lang: "en", width: 800, height: 200 }],
      },
    },
  });
  const original = globalThis.fetch;
  let fetched = "";
  globalThis.fetch = async (url) => {
    fetched = String(url);
    return new Response(Uint8Array.from([1, 2, 3]), {
      status: 200,
      headers: { "content-type": "image/webp" },
    });
  };
  try {
    const response = await handleImage(
      new Request("https://example.test/img/logo/by/kinopub/82852/en/logo.png"),
      env,
      ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("content-language"), "en");
    assert.equal(response.headers.get("x-kinopub-image-via"), "weserv");
    const upstream = new URL(fetched);
    assert.equal(upstream.hostname, "wsrv.nl");
    assert.equal(upstream.searchParams.get("url"), "https://image.tmdb.org/t/p/original/mark.png");
    assert.equal(upstream.searchParams.get("output"), "webp");
  } finally {
    globalThis.fetch = original;
  }
});

test("RuPaul S1E1 still is loaded from the season, not left as an empty episode list", async () => {
  const documents = {
    "title:kinopub:58162": {
      pending: false,
      kind: "show",
      ids: { tmdb: { value: "tv/92611" }, imdb: { value: "tt9780442" } },
      seasons: [{ number: 1, episodes: [], poster: "https://image.tmdb.org/t/p/original/season.jpg" }],
      artwork: { logo: [], backdrop: [], poster: [] },
    },
  };
  const env = {
    TMDB_READ_TOKEN: "test",
    DOCUMENTS: {
      async get(key, opts) {
        const raw = documents[key];
        if (raw == null) return null;
        return opts?.type === "json" ? raw : JSON.stringify(raw);
      },
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
  const poster = await handleImage(
    new Request("https://example.test/img/poster/by/kinopub/58162?s=1"),
    env,
    ctxSpy(),
  );
  assert.equal(poster.status, 302);
  assert.match(poster.headers.get("location"), /\/und\/poster\.jpg\?s=1$/);

  const original = globalThis.fetch;
  let seasonURL = "";
  globalThis.fetch = async (url) => {
    seasonURL = String(url);
    return new Response(JSON.stringify({
      name: "Series 1",
      episodes: [{
        episode_number: 1,
        name: "Episode 1",
        still_path: "/dzT1jnR9Pg75Ur09AWtf3eKtinr.jpg",
        runtime: 60,
      }],
    }), { status: 200, headers: { "content-type": "application/json" } });
  };
  try {
    const response = await handleImage(
      new Request("https://example.test/img/thumbnail/by/kinopub/58162?S=1&E=1&imdb=tt9780442"),
      env,
      ctxSpy(),
    );
    assert.equal(response.status, 302);
    assert.equal(
      response.headers.get("location"),
      "https://example.test/img/thumbnail/by/kinopub/58162/und/thumbnail.jpg?s=1&e=1",
    );
    assert.match(seasonURL, /\/tv\/92611\/season\/1/);
    assert.equal(
      documents["title:kinopub:58162"].seasons[0].episodes[0].thumbnail,
      "https://image.tmdb.org/t/p/original/dzT1jnR9Pg75Ur09AWtf3eKtinr.jpg",
    );
  } finally {
    globalThis.fetch = original;
  }
});

test("query route rejects a non-numeric id and an unknown namespace", async () => {
  const badId = await handleImage(imageRequest("logo", { id: "tt123" }), kvEnv(), ctxSpy());
  assert.equal(badId.status, 400);
  const other = await handleImage(
    new Request("https://example.test/img/logo/by/imdb/tt123"),
    kvEnv(),
    ctxSpy(),
  );
  assert.equal(other.status, 404);
});

test("a manual tmdb id is fetched directly and kept", async () => {
  const calls = [];
  const documents = {};
  const original = globalThis.fetch;
  globalThis.fetch = async (url) => {
    calls.push(String(url));
    if (String(url).includes("/3/tv/55165")) {
      return new Response(JSON.stringify({
        id: 55165,
        name: "Следствие вели...",
        original_name: "Следствие вели...",
        images: {},
        videos: { results: [] },
        seasons: [],
        external_ids: {},
      }), { status: 200, headers: { "content-type": "application/json" } });
    }
    return new Response("no", { status: 404 });
  };
  const base = {
    version: 2,
    kind: "show",
    pending: true,
    factsChecked: true,
    title: { ru: null, original: null },
    ids: {
      kinopub: { value: "17262", confidence: 1, method: "manual" },
      imdb: { value: "tt4573370", confidence: 1, method: "manual" },
      kinopoisk: { value: "471002", confidence: 1, method: "manual" },
      tmdb: { value: "tv/55165", confidence: 1, method: "manual" },
      myshows: { value: "101353", confidence: 1, method: "manual" },
    },
    artwork: { poster: [], backdrop: [], logo: [] },
  };
  const env = {
    TMDB_READ_TOKEN: "token",
    DOCUMENTS: {
      async put(key, value) { documents[key] = JSON.parse(value); },
    },
  };
  try {
    const merged = await resolveAndStore(env, "17262", { imdb: "tt0000000" }, base);
    assert.equal(merged.ids.tmdb.method, "manual");
    assert.equal(merged.ids.tmdb.value, "tv/55165");
    assert.equal(merged.ids.imdb.value, "tt4573370");
    assert.equal(merged.ids.myshows.value, "101353");
    assert.equal(merged.pending, false);
    assert.equal(merged.title.ru, "Следствие вели...");
    assert.ok(calls.some((url) => url.includes("/3/tv/55165")));
    assert.equal(calls.some((url) => url.includes("/3/find/")), false);
    assert.equal(documents["title:kinopub:17262"].ids.tmdb.method, "manual");
  } finally {
    globalThis.fetch = original;
  }
});

test("without a manual tmdb id, resolve still finds by imdb", async () => {
  const calls = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url) => {
    const href = String(url);
    calls.push(href);
    if (href.includes("/3/find/tt4573370")) {
      return new Response(JSON.stringify({
        tv_results: [{ id: 55165 }],
        movie_results: [],
      }), { status: 200, headers: { "content-type": "application/json" } });
    }
    if (href.includes("/3/tv/55165")) {
      return new Response(JSON.stringify({
        id: 55165,
        name: "Следствие вели...",
        images: {},
        videos: { results: [] },
        seasons: [],
      }), { status: 200, headers: { "content-type": "application/json" } });
    }
    return new Response("no", { status: 404 });
  };
  const base = {
    version: 2,
    kind: "show",
    pending: true,
    factsChecked: true,
    title: { ru: null, original: null },
    ids: { kinopub: { value: "17262", confidence: 1, method: "client" } },
    artwork: { poster: [], backdrop: [], logo: [] },
  };
  const env = {
    TMDB_READ_TOKEN: "token",
    DOCUMENTS: { async put() {} },
  };
  try {
    const merged = await resolveAndStore(env, "17262", { imdb: "tt4573370" }, base);
    assert.equal(merged.ids.tmdb.value, "tv/55165");
    assert.equal(merged.ids.tmdb.method, "find:imdb");
    assert.ok(calls.some((url) => url.includes("/3/find/tt4573370")));
  } finally {
    globalThis.fetch = original;
  }
});

const KINOPUB_WIDE_SRC = "https://m.staticpop.net/poster/item/wide/82852.jpg";

test("wide card cover with src: language cover, then textless backdrop, then kino.pub wide", async () => {
  const src = `src=${encodeURIComponent(KINOPUB_WIDE_SRC)}`;
  const textless = { source: "tmdb", url: "https://image.tmdb.org/t/p/original/textless.jpg", lang: null, width: 3840, height: 2160 };
  const withBackdrop = kvEnv({ "title:kinopub:82852": { artwork: { backdrop: [textless] } } });
  const toBackdrop = await handleImage(imageRequest("cover", { query: `w=780&${src}` }), withBackdrop, ctxSpy());
  assert.equal(toBackdrop.status, 302);
  assert.match(toBackdrop.headers.get("location"), /\/img\/cover\/by\/kinopub\/82852\/und\/cover\.jpg\?w=780&src=/);

  const bare = kvEnv({ "title:kinopub:82852": { artwork: {} } });
  const toWide = await handleImage(imageRequest("cover", { query: `w=780&${src}` }), bare, ctxSpy());
  assert.equal(toWide.status, 302);
  assert.match(toWide.headers.get("location"), /\/ru\/cover\.jpg\?w=780&src=/);

  const strict = await handleImage(imageRequest("cover", { query: "w=780" }), withBackdrop, ctxSpy());
  assert.equal(strict.status, 404);

  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(String(target));
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const stamped = await handleImage(
      new Request(`https://example.test/img/cover/by/kinopub/82852/und/cover.jpg?w=780&${src}`),
      withBackdrop, ctxSpy(),
    );
    assert.equal(stamped.status, 200);
    assert.equal(stamped.headers.get("content-language"), "und");
    assert.ok(fetched[1].startsWith("https://wsrv.nl/") && fetched[1].includes("textless"), fetched[1]);
  } finally {
    globalThis.fetch = restore;
  }
});

test("stamped Russian poster: TMDB, then tvoe, then Kinopoisk", async () => {
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(String(target));
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const env = kvEnv({
      "title:kinopub:82852": {
        ids: { kinopoisk: { value: "326" } },
        artwork: { poster: [
          { source: "tvoe", url: TVOE_POSTER, lang: "ru" },
          { source: "tmdb", url: TMDB_POSTER_RU, lang: "ru" },
        ] },
      },
    });
    await handleImage(new Request("https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=600"), env, ctxSpy());
    assert.ok(fetched[0].includes("poster-ru.jpg"), fetched[0]);
    const noTmdb = kvEnv({
      "title:kinopub:82852": {
        ids: { kinopoisk: { value: "326" } },
        artwork: { poster: [{ source: "tvoe", url: TVOE_POSTER, lang: "ru" }] },
      },
    });
    fetched.length = 0;
    await handleImage(new Request("https://example.test/img/poster/by/kinopub/82852/ru/poster.jpg?w=600"), noTmdb, ctxSpy());
    assert.ok(fetched[0].includes("static.cdn.tvoe.live"), fetched[0]);
  } finally {
    globalThis.fetch = restore;
  }
});

test("recheck: new titles daily, older ones weekly when a language is missing, monthly anyway", () => {
  const now = Date.parse("2026-11-26T12:00:00Z");
  const at = (ms) => new Date(now - ms).toISOString();
  const doc = (built, released) => ({
    built_at: built,
    released_at: released,
    artwork: {
      poster: [{ source: "tmdb", url: TMDB_POSTER_EN, lang: "en" }],
      logo: [{ source: "tmdb", url: TMDB_LOGO_EN, lang: "en" }],
      backdrop: [{ source: "tmdb", url: TMDB_TITLED, lang: "en", width: 1920, height: 1080 }],
    },
  });
  const fresh = at(3 * RECHECK_NEW_MS);
  const old = "2020-01-01";
  // New title: everything after a day.
  assert.equal(artworkRecheckDue(doc(at(60_000), fresh), "poster", "en", now), false);
  assert.equal(artworkRecheckDue(doc(at(RECHECK_NEW_MS), fresh), "poster", "en", now), true);
  // Old title, language missing: after a week, for logo, poster and cover alike.
  for (const kind of ["logo", "poster", "cover"]) {
    assert.equal(artworkRecheckDue(doc(at(RECHECK_NEW_MS), old), kind, "ru", now), false, kind);
    assert.equal(artworkRecheckDue(doc(at(RECHECK_MISSING_MS), old), kind, "ru", now), true, kind);
  }
  // Old title, language present: only after a month.
  assert.equal(artworkRecheckDue(doc(at(RECHECK_MISSING_MS), old), "logo", "en", now), false);
  assert.equal(artworkRecheckDue(doc(at(RECHECK_STALE_MS), old), "logo", "en", now), true);
  assert.equal(artworkRecheckDue({ ...doc(at(RECHECK_STALE_MS), old), pending: true }, "logo", "en", now), false);
});

test("a due recheck with a fallback on hand serves it and refreshes behind the response", async () => {
  const ctx = ctxSpy();
  const env = kvEnv({
    "title:kinopub:82853": {
      built_at: new Date(Date.now() - RECHECK_STALE_MS - 1000).toISOString(),
      artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_RU, lang: "ru" }] },
    },
  });
  const response = await handleImage(imageRequest("poster", { id: "82853", query: "lang=ru" }), env, ctx);
  assert.equal(response.status, 302);
  assert.match(response.headers.get("location"), /\/ru\/poster\.jpg/);
  assert.equal(ctx.pending.length, 1);
});

test("a cover TMDB lacks in Russian comes from the D1 card covers", async () => {
  const kp = "https://avatars.mds.yandex.net/get-ott/cover-ru.jpg";
  const env = {
    ...kvEnv({ "title:kinopub:82852": { built_at: new Date().toISOString(), artwork: {} } }),
    CATALOG: {
      prepare() {
        return { bind() { return { async all() { return { results: [{ lang: "ru", url: kp, width: 1920, height: 1080 }] }; } }; } };
      },
    },
  };
  const response = await handleImage(imageRequest("cover", { query: "w=780&lang=ru" }), env, ctxSpy());
  assert.equal(response.status, 302);
  assert.match(response.headers.get("location"), /\/ru\/cover\.jpg\?w=780/);
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(String(target));
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const stamped = await handleImage(new Request("https://example.test/img/cover/by/kinopub/82852/ru/cover.jpg?w=780"), env, ctxSpy());
    assert.equal(stamped.status, 200);
    assert.ok(fetched[0].includes(encodeURIComponent(kp)), fetched[0]);
  } finally {
    globalThis.fetch = restore;
  }
});

test("the stamped poster keeps the Kinopoisk hint so its rung comes before kino.pub", async () => {
  const src = encodeURIComponent("https://m.staticpop.net/poster/item/medium/82852.jpg");
  const env = kvEnv({ "title:kinopub:82852": { built_at: new Date().toISOString(), artwork: { poster: [] } } });
  const first = await handleImage(imageRequest("poster", { query: `w=780&lang=ru&kinopoisk=4915923&src=${src}` }), env, ctxSpy());
  const location = first.headers.get("location");
  assert.match(location, /kinopoisk=4915923/);
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(String(target));
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    await handleImage(new Request(location), env, ctxSpy());
    assert.ok(fetched[0].includes("kinopoiskapiunofficial.tech"), fetched[0]);
  } finally {
    globalThis.fetch = restore;
  }
});

test("wide=1 asks the wide-card chain with kino.pub's wide derived from the id", async () => {
  const bare = kvEnv({ "title:kinopub:82852": { built_at: new Date().toISOString(), artwork: {} } });
  const response = await handleImage(imageRequest("cover", { query: "w=780&lang=ru&wide=1" }), bare, ctxSpy());
  assert.equal(response.status, 302);
  assert.equal(response.headers.get("location"), "https://example.test/img/cover/by/kinopub/82852/ru/cover.jpg?w=780&wide=1");
  const strict = await handleImage(imageRequest("cover", { query: "w=780&lang=ru" }), bare, ctxSpy());
  assert.equal(strict.status, 404);
  const fetched = [];
  const restore = globalThis.fetch;
  globalThis.fetch = async (target) => {
    fetched.push(String(target));
    return new Response("img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    await handleImage(new Request(response.headers.get("location")), bare, ctxSpy());
    assert.ok(fetched[1].includes(encodeURIComponent("https://m.staticpop.net/poster/item/wide/82852.jpg")), fetched[1]);
  } finally {
    globalThis.fetch = restore;
  }
});

test("Kinopoisk's no-poster GIF gets skipped before wsrv can turn it into a WebP", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (target, init) => {
    const url = new URL(target);
    fetched.push({ url, method: init?.method });
    if (url.hostname === "kinopoiskapiunofficial.tech") {
      return new Response(null, { headers: { "content-type": "image/gif" } });
    }
    return new Response("img", { headers: { "content-type": "image/webp" } });
  };
  try {
    const response = await handleImage(
      new Request("https://example.test/img/poster/by/kinopub/129379/ru/poster.jpg?w=320&kinopoisk=14892763"),
      kvEnv(), ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("x-kinopub-image-source"), "kinopub");
    assert.equal(fetched[0].method, "HEAD");
    assert.equal(fetched.filter(({ url }) => url.hostname === "kinopoiskapiunofficial.tech").length, 1);
    assert.equal(fetched.at(-1).url.searchParams.get("url"),
      "https://m.staticpop.net/poster/item/big/129379.jpg");
  } finally {
    globalThis.fetch = restore;
  }
});

test("320px and 600px render the same Russian poster even when one wsrv resize fails", async () => {
  const env = kvEnv({
    "title:kinopub:128311": {
      ids: { kinopoisk: { value: "14029992" } },
      artwork: { poster: [{ source: "tmdb", url: TMDB_POSTER_RU, lang: "ru", width: 2000 }] },
    },
  });
  const original = "https://image.tmdb.org/t/p/original/poster-ru.jpg";
  const restore = globalThis.fetch;
  const resizedAt = [];
  globalThis.fetch = async (target, init) => {
    const url = new URL(target);
    if (url.hostname === "wsrv.nl") {
      assert.equal(url.searchParams.get("url"), original);
      assert.equal(url.searchParams.get("output"), "webp");
      const width = url.searchParams.get("w");
      resizedAt.push(width);
      return width === "320"
        ? new Response(null, { status: 503 })
        : new Response("same poster", { headers: { "content-type": "image/webp" } });
    }
    assert.equal(url.hostname, "image.tmdb.org");
    assert.ok(url.pathname.endsWith("/poster-ru.jpg"));
    if (init?.method === "HEAD") assert.equal(url.href, original);
    return new Response("same poster", { headers: { "content-type": "image/jpeg" } });
  };
  try {
    for (const width of [320, 600]) {
      const response = await handleImage(
        new Request(`https://example.test/img/poster/by/kinopub/128311/ru/poster.jpg?w=${width}&kinopoisk=14029992`),
        env, ctxSpy(),
      );
      assert.equal(response.status, 200);
      assert.equal(response.headers.get("content-language"), "ru");
      assert.equal(response.headers.get("x-kinopub-image-source"), "tmdb");
      assert.equal(response.headers.get("x-kinopub-image-via"), width === 320 ? "legacy" : "weserv");
      assert.equal(await response.text(), "same poster");
    }
    assert.deepEqual(resizedAt, ["320", "600"]);
  } finally {
    globalThis.fetch = restore;
  }
});

function recordingFetch(fetched, { dead = [] } = {}) {
  return async (target, init) => {
    const url = String(target);
    fetched.push(url);
    if (url.includes("kinopoiskapiunofficial")) {
      // Kinopoisk's "no poster": the redirect chain ends on its grey GIF.
      const response = new Response("gif", { status: 200, headers: { "content-type": "image/gif" } });
      Object.defineProperty(response, "url", { value: "https://st.kp.yandex.net/images/no-poster.gif" });
      return response;
    }
    if (dead.some((part) => url.includes(part))) return new Response("down", { status: 502 });
    return new Response(init?.method === "HEAD" ? null : "img", { status: 200, headers: { "content-type": "image/webp" } });
  };
}

function recordingD1(statements) {
  const rows = [];
  return {
    rows,
    prepare(sql) {
      return {
        bind(...args) {
          return {
            sql, args,
            async first() {
              statements.push({ sql, args });
              return /^SELECT 1/.test(sql) && rows.some((r) => r.url === args[2] && r.kind === args[1]) ? { 1: 1 } : null;
            },
            async all() { return { results: [] }; },
          };
        },
      };
    },
    async batch(list) {
      for (const st of list) {
        statements.push({ sql: st.sql, args: st.args });
        if (/^INSERT/.test(st.sql)) {
          const [kinopub_id, kind, lang, url, source] = st.args;
          rows.push({ kinopub_id, kind, lang, url, source });
        }
      }
    },
  };
}

const TMDB_POSTERS = [
  { source: "tmdb", url: "https://image.tmdb.org/t/p/w780/en.jpg", lang: "en", width: 2000, height: 3000 },
  { source: "tmdb", url: "https://image.tmdb.org/t/p/w780/textless.jpg", lang: null, width: 2000, height: 3000 },
  { source: "tmdb", url: "https://image.tmdb.org/t/p/w780/ko.jpg", lang: "ko", width: 2000, height: 3000 },
];

test("a Russian poster walks ru, then en, then the textless one (Sasha 2026-11-28)", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  // Kinopoisk has only its grey «K» and kino.pub's CDN is down: the next step is English.
  globalThis.fetch = recordingFetch(fetched, { dead: ["/poster/item/"] });
  try {
    const env = kvEnv({ "title:kinopub:129379": { ids: { kinopoisk: { value: "77777001" } }, artwork: { poster: TMDB_POSTERS } } });
    const response = await handleImage(
      new Request("https://example.test/img/poster/by/kinopub/129379/ru/poster.jpg?w=300&kinopoisk=77777001"),
      env, ctxSpy(),
    );
    assert.equal(response.status, 200);
    const served = fetched.filter((u) => u.includes("image.tmdb.org"));
    assert.ok(served[0].includes("en.jpg"), served.join("\n"));
    assert.ok(!fetched.some((u) => u.includes("textless.jpg") || u.includes("ko.jpg")), fetched.join("\n"));
  } finally {
    globalThis.fetch = restore;
  }
});

test("an English poster walks en, then ru, then the textless one", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = recordingFetch(fetched);
  try {
    const env = kvEnv({ "title:kinopub:5": { artwork: { poster: [
      { source: "tmdb", url: "https://image.tmdb.org/t/p/w780/ru.jpg", lang: "ru", width: 2000, height: 3000 },
      ...TMDB_POSTERS.filter((a) => a.lang !== "en"),
    ] } } });
    const response = await handleImage(
      new Request("https://example.test/img/poster/by/kinopub/5/en/poster.jpg?w=300&lang=en"), env, ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.ok(fetched.find((u) => u.includes("image.tmdb.org")).includes("ru.jpg"), fetched.join("\n"));
  } finally {
    globalThis.fetch = restore;
  }
});

test("only the textless poster is left after ru and en", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = recordingFetch(fetched, { dead: ["/poster/item/"] });
  try {
    const env = kvEnv({ "title:kinopub:6": { artwork: { poster: TMDB_POSTERS.filter((a) => a.lang !== "en") } } });
    const response = await handleImage(
      new Request("https://example.test/img/poster/by/kinopub/6/ru/poster.jpg?w=300"), env, ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.ok(fetched.find((u) => u.includes("image.tmdb.org")).includes("textless.jpg"), fetched.join("\n"));
  } finally {
    globalThis.fetch = restore;
  }
});

test("a wide card with no Russian cover takes the English one before the textless backdrop", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = recordingFetch(fetched);
  try {
    const env = kvEnv({ "title:kinopub:7": { artwork: { backdrop: [
      { source: "tmdb", url: "https://image.tmdb.org/t/p/w1280/plain.jpg", lang: null, width: 3840, height: 2160 },
      { source: "tmdb", url: "https://image.tmdb.org/t/p/w1280/cover-en.jpg", lang: "en", width: 3840, height: 2160 },
    ] } } });
    const response = await handleImage(
      new Request("https://example.test/img/cover/by/kinopub/7/ru/cover.jpg?w=780&wide=1"), env, ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.ok(fetched.find((u) => u.includes("image.tmdb.org")).includes("cover-en.jpg"), fetched.join("\n"));
  } finally {
    globalThis.fetch = restore;
  }
});

test("the poster a request was served is kept in D1, once, replacing that source's older pick", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = recordingFetch(fetched);
  try {
    const statements = [];
    const db = recordingD1(statements);
    db.rows.push({ kinopub_id: 8, kind: "poster", lang: "ru", url: "https://image.tmdb.org/t/p/original/old-ru.jpg", source: "tmdb" });
    const env = {
      ...kvEnv({ "title:kinopub:8": { artwork: { poster: [
        { source: "tmdb", url: "https://image.tmdb.org/t/p/w780/new-ru.jpg", lang: "ru", width: 2000, height: 3000 },
      ] } } }),
      CATALOG: db,
    };
    const ctx = ctxSpy();
    const response = await handleImage(
      new Request("https://example.test/img/poster/by/kinopub/8/ru/poster.jpg?w=300"), env, ctx,
    );
    assert.equal(response.status, 200);
    await Promise.all(ctx.pending);
    const insert = statements.find((st) => /^INSERT INTO c2_image/.test(st.sql));
    assert.deepEqual(insert.args.slice(0, 5),
      [8, "poster", "ru", "https://image.tmdb.org/t/p/original/new-ru.jpg", "tmdb"]);
    const clear = statements.find((st) => /^DELETE FROM c2_image/.test(st.sql));
    assert.deepEqual(clear.args, [8, "poster", "ru", "tmdb"]);
    // A second request for the same file writes nothing.
    const before = statements.length;
    const again = ctxSpy();
    await handleImage(new Request("https://example.test/img/poster/by/kinopub/8/ru/poster.jpg?w=454"), env, again);
    await Promise.all(again.pending);
    assert.equal(statements.filter((st, i) => i >= before && !/^SELECT/.test(st.sql)).length, 0);
  } finally {
    globalThis.fetch = restore;
  }
});

function jpegHeader(width, height) {
  // SOI, APP0 (16 bytes), SOF0 with height/width.
  return new Uint8Array([
    0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    0xff, 0xc0, 0x00, 0x11, 0x08, height >> 8, height & 0xff, width >> 8, width & 0xff, 0x03, 0x01, 0x22, 0x00,
  ]);
}

test("image size comes from a JPEG, PNG or WebP header", () => {
  assert.deepEqual(imageSizeFromHeader(jpegHeader(2160, 2160)), { width: 2160, height: 2160 });
  const png = new Uint8Array(24);
  png.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0x07, 0x80, 0, 0, 0x04, 0x38]);
  assert.deepEqual(imageSizeFromHeader(png), { width: 1920, height: 1080 });
  const webp = new Uint8Array(30);
  webp.set([...Buffer.from("RIFF"), 0, 0, 0, 0, ...Buffer.from("WEBPVP8X"), 0, 0, 0, 0, 0, 0, 0, 0, 0x7f, 0x07, 0x00, 0x37, 0x04, 0x00]);
  assert.deepEqual(imageSizeFromHeader(webp), { width: 1920, height: 1080 });
  assert.equal(imageSizeFromHeader(new Uint8Array([1, 2, 3])), null);
});

test("a square catalog cover is not a wide card: the English cover wins (Dexter: Resurrection)", async () => {
  const restore = globalThis.fetch;
  const fetched = [];
  globalThis.fetch = async (target, init) => {
    const url = String(target);
    fetched.push(url);
    if (url.startsWith("https://avatars.example/square.jpg")) {
      return new Response(jpegHeader(2160, 2160), { status: init?.headers?.Range ? 206 : 200, headers: { "content-type": "image/jpeg" } });
    }
    return new Response(init?.method === "HEAD" ? null : "img", { status: 200, headers: { "content-type": "image/webp" } });
  };
  try {
    const db = d1();
    db.sqlite.prepare("INSERT INTO c2_image (kinopub_id, kind, lang, url, source) VALUES (?, ?, ?, ?, ?)")
      .run(113263, "cover", "ru", "https://avatars.example/square.jpg", "kinopoisk");
    const env = {
      ...kvEnv({ "title:kinopub:113263": { artwork: { backdrop: [
        { source: "tmdb", url: "https://image.tmdb.org/t/p/w1280/cover-en.jpg", lang: "en", width: 1920, height: 1080 },
      ] } } }),
      CATALOG: db,
    };
    const response = await handleImage(
      new Request("https://example.test/img/cover/by/kinopub/113263/ru/cover.jpg?w=700&wide=1"), env, ctxSpy(),
    );
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("x-kinopub-image-source"), "tmdb");
    assert.ok(fetched.some((u) => u.includes("cover-en.jpg")), fetched.join("\n"));
    const row = db.sqlite.prepare("SELECT width, height FROM c2_image WHERE kinopub_id = 113263").get();
    assert.deepEqual({ ...row }, { width: 2160, height: 2160 });
  } finally {
    globalThis.fetch = restore;
  }
});
