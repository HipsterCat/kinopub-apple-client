/**
 * TMDB proxy.
 *
 * GET /3/...  → api.themoviedb.org/3/...  (Bearer secret)
 * GET /t/p/... → image.tmdb.org/t/p/...   (no auth; bypasses local image.tmdb.org blocks)
 */

import { handleAdmin } from "./admin.js";
import { handleDouban } from "./douban.js";
import { ensureSchema, scheduledRun } from "./kinopoisk.js";
import { pollKinopub } from "./kinopub.js";
import { handleEmail } from "./kinopubmail.js";
import { handleRatings } from "./ratings.js";
import { handleShikimoriAuth, isShikimoriAuthPath } from "./shikimoriauth.js";
import { handlePoiskkino } from "./poiskkino.js";
import { handleWatch, handleWatchProviders } from "./watch.js";
import { handleWatchLogo, isWatchLogoPath } from "./watchlogos.js";
import { handleTvoeProbe } from "./tvoeprobe.js";
import { runTvoeCatalog } from "./tvoecatalog.js";
import { runTvoeMatch } from "./tvoematch.js";
import { handleSeasons } from "./seasons.js";
import { handleSkipDBContribute } from "./skipdb.js";
import { serveUpload } from "./uploads.js";
import { handleImage, handleTitle, handleTitleV2 } from "./title.js";
import { handleTVmaze } from "./tvmaze.js";
import { handleMust } from "./must.js";
import { handleIvi } from "./ivi.js";
import { handleCharacters } from "./characters.js";
import { handleOkko, handleOkkoProbe } from "./okko.js";
import { handleSoap4me, refreshCatalogIfStale } from "./soap4me.js";
import { handleSoap4mePlay } from "./soap4me.js";
import { handleAwards } from "./awards.js";
import { handleParentsGuide } from "./parentsguide.js";
import { handleDTDD } from "./dtdd.js";
import { handleCommonSense } from "./commonsense.js";
import { handleBoxOffice } from "./boxoffice.js";
import { MUST_CRON, runMustCatalog } from "./mustcatalog.js";
import { handleTitles } from "./titles.js";
import { handleArtworkEdits } from "./artworkedits.js";

const TMDB_API = "https://api.themoviedb.org";
const TMDB_IMAGE = "https://image.tmdb.org";
const TMDB_FILES = "https://files.tmdb.org";

export default {
  // wrangler.toml [triggers]: Kinopoisk details into D1, a few titles a run.
  async scheduled(event, env, ctx) {
    // Must ids and scores (src/mustcatalog.js) on a trigger of its own: its own 50 subrequests.
    if (event.cron === MUST_CRON) {
      ctx.waitUntil(runMustCatalog(env, event.scheduledTime).then((report) => {
        console.log(JSON.stringify({ must_catalog: report }));
      }).catch((error) => {
        console.log(JSON.stringify({ must_catalog: "failed", message: error?.message || String(error) }));
      }));
      return;
    }
    ctx.waitUntil(scheduledRun(env, event.scheduledTime).then((report) => {
      console.log(JSON.stringify({ kinopoisk_run: report }));
    }).catch((error) => {
      console.log(JSON.stringify({ kinopoisk_run: "failed", message: error?.message || String(error) }));
    }));
    // kino.pub catalogue into D1 (src/kinopub.js): a page or two, most runs.
    ctx.waitUntil(pollKinopub(env, event.scheduledTime).then((report) => {
      console.log(JSON.stringify({ kinopub_poll: report }));
    }).catch((error) => {
      console.log(JSON.stringify({ kinopub_poll: "failed", message: error?.message || String(error) }));
    }));
    // soap4.me's whole catalogue (src/soap4me.js), one call, once a day.
    ctx.waitUntil(refreshCatalogIfStale(env, event.scheduledTime).then((report) => {
      if (!report?.skipped) console.log(JSON.stringify({ soap4me_catalog: report }));
    }).catch((error) => {
      console.log(JSON.stringify({ soap4me_catalog: "failed", message: error?.message || String(error) }));
    }));
    // TVOE's catalogue (src/tvoecatalog.js): the sitemap once a day, a few new titles a run.
    // Then TVOE ↔ kino.pub for titles nobody has linked (src/tvoematch.js), a batch a run.
    ctx.waitUntil(runTvoeCatalog(env, event.scheduledTime).then(async (report) => ({
      ...report,
      match: await runTvoeMatch(env, event.scheduledTime).catch((error) => error?.message || String(error)),
    })).then((report) => {
      console.log(JSON.stringify({ tvoe_catalog: report }));
    }).catch((error) => {
      console.log(JSON.stringify({ tvoe_catalog: "failed", message: error?.message || String(error) }));
    }));
  },

  // Cloudflare Email Routing → worker: kino.pub's sign-in code (src/kinopubmail.js).
  async email(message, env) {
    const result = await handleEmail(message, env).catch((error) => ({ failed: error?.message || String(error) }));
    console.log(JSON.stringify({ kinopub_mail: result }));
  },

  async fetch(request, env, ctx) {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders() });
    }

    const url = new URL(request.url);
    if (url.pathname.startsWith("/admin/")) {
      return handleAdmin(request, env, ctx);
    }

    // Shikimori sign-in from a TV: code on screen, OAuth on the phone, secret here.
    if (isShikimoriAuthPath(url.pathname)) {
      return handleShikimoriAuth(request, env);
    }

    // IntroDB's open skip times handed on to SkipDB (POST, ids only).
    if (url.pathname === "/v1/skipdb/contribute") {
      return handleSkipDBContribute(request, env, ctx);
    }

    // Playback with Sasha's paid account: his devices only, GET play / POST progress (Bearer ADMIN_TOKEN), else 404.
    if (/^\/v1\/soap4me\/(\d+\/(play|progress)|movie)\//.test(url.pathname)) {
      return handleSoap4mePlay(request, url, env);
    }

    if (request.method !== "GET" && request.method !== "HEAD") {
      return json({ error: "method_not_allowed" }, 405);
    }

    // Our own API, keyed by kino.pub id. Everything below it is the raw TMDB
    // passthrough the app used before this existed.
    // Before the title route: /v1/title/by/kinopub/{id}/seasons/2-4 would
    // otherwise be read as a title id of "2-4".
    if (/^\/v1\/title\/by\/kinopub\/\d+\/seasons\//.test(url.pathname)) {
      return handleSeasons(request, env, ctx);
    }

    if (url.pathname === "/v2/title" || url.pathname === "/v2/title/"
        || url.pathname.startsWith("/v2/title/by/kinopub/")
        || url.pathname.startsWith("/v1/card/by/kinopub/")) {
      return handleTitleV2(url, env, ctx);
    }

    // Titles whose pictures an admin changed: devices drop their cached files (src/artworkedits.js).
    if (url.pathname === "/v1/artwork/edits") {
      return handleArtworkEdits(url, env);
    }

    if (url.pathname.startsWith("/v1/title/by/kinopub/")) {
      return handleTitle(url, env, ctx);
    }

    // Our own title by any id (src/titles.js). Exact path: /v1/title/by/kinopub/… is below.
    if (url.pathname === "/v1/title" || url.pathname === "/v1/title/") {
      return handleTitles(url, env, ensureSchema);
    }

    if (url.pathname.startsWith("/v1/ratings/")) {
      return handleRatings(url, env, ctx);
    }

    if (url.pathname === "/v1/tvoe/probe") {
      return handleTvoeProbe(url, env, ctx);
    }

    if (isWatchLogoPath(url.pathname)) {
      return handleWatchLogo(url);
    }

    if (url.pathname === "/v1/watch/providers") {
      return handleWatchProviders(url, env, ctx);
    }

    if (url.pathname === "/v1/watch") {
      return handleWatch(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/poiskkino/")) {
      return handlePoiskkino(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/tvmaze/")) {
      return handleTVmaze(url, env, ctx);
    }

    // soap4.me (src/soap4me.js): its catalogue in D1 by id, scores and reviews live on open.
    if (url.pathname === "/v1/soap4me" || url.pathname.startsWith("/v1/soap4me/")) {
      return handleSoap4me(url, env, ctx);
    }

    // Иви (src/ivi.js): its viewers' score and paid types, found by kp id.
    // Okko (src/okko.js): its viewers' score and reviews, through the RU proxy.
    if (url.pathname === "/v1/okko/probe") {
      return handleOkkoProbe(url, env);
    }
    if (url.pathname === "/v1/okko") {
      return handleOkko(url, env, ctx);
    }

    if (url.pathname === "/v1/ivi") {
      return handleIvi(url, env, ctx);
    }

    // Characters with art and their voices (src/characters.js): MAL/Shikimori, else TVDB.
    if (url.pathname === "/v1/characters") {
      return handleCharacters(url, env, ctx);
    }

    if (url.pathname === "/v1/must" || url.pathname.startsWith("/v1/must/")) {
      return handleMust(url, env, ctx);
    }

    // Budget and grosses for the «Кассовые сборы» card (src/boxoffice.js).
    if (url.pathname === "/v1/boxoffice") {
      return handleBoxOffice(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/awards/")) {
      return handleAwards(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/parents/")) {
      return handleParentsGuide(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/dtdd/")) {
      return handleDTDD(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/commonsense/")) {
      return handleCommonSense(url, env, ctx);
    }

    if (url.pathname.startsWith("/v1/douban/")) {
      return handleDouban(url, env, ctx);
    }

    if (url.pathname.startsWith("/img/upload/")) {
      return serveUpload(request, env);
    }

    if (url.pathname.startsWith("/img/")) {
      return handleImage(request, env, ctx);
    }

    if (url.pathname.startsWith("/t/p/")) {
      return proxyImage(url, ctx);
    }

    if (url.pathname.startsWith("/3/")) {
      return proxyAPI(url, env, ctx);
    }

    // Daily id dumps. Same reason as the image route: files.tmdb.org resolves
    // to 127.0.0.1 on hijacked networks, and these need no auth.
    if (url.pathname.startsWith("/p/exports/")) {
      return proxyFile(TMDB_FILES + url.pathname, ctx, 60 * 60 * 12);
    }

    return json({
      error: "not_found",
      hint: "/v2/title/by/kinopub/{id} · /v2/title?imdb=&kinopoisk=&runtime=&year=&name_ru=&name_original= · /v1/title/by/kinopub/{id} · /v1/title/by/kinopub/{id}/seasons/2-4 · /img/{logo|backdrop|cover|poster|thumbnail}/by/kinopub/{id}?w=&s=&e= · /v1/title?tmdb=movie/603,tv/1399&imdb=&kinopub=&any=mal:11 · /v1/douban/by/imdb/{tt} · /v1/must?tmdb=&imdb=&title=&title_ru=&year= · /v1/must/{id} · /v1/ivi?kp=&ru=&year= · /v1/okko?kp= · /v1/characters?kinopub=&imdb=&tvdb=&mal=&series=1 · /v1/soap4me?imdb=&kp=&tvdb= · /v1/soap4me/{sid}/episodes · /v1/ratings/kinopoisk/{id} · /v1/ratings/anime?mal=&title=&title_ru=&year= · /3/… · /t/p/… · /p/exports/…",
    }, 404);
  },
};

async function proxyAPI(url, env, ctx) {
  const token = env.TMDB_READ_TOKEN;
  if (!token) {
    return json({ error: "misconfigured", hint: "TMDB_READ_TOKEN secret missing" }, 500);
  }

  const upstreamBase = env.TMDB_API_BASE || TMDB_API;
  const upstreamURL = new URL(url.pathname + url.search, upstreamBase);

  const cache = caches.default;
  const cacheKey = new Request(upstreamURL.toString(), { method: "GET" });
  const cached = await cache.match(cacheKey);
  if (cached) return withCORS(cached);

  const upstream = await fetch(upstreamURL.toString(), {
    method: "GET",
    headers: {
      Accept: "application/json",
      Authorization: `Bearer ${token}`,
    },
  });

  const ttl = Number(env.CACHE_TTL_SECONDS || 21600);
  const headers = new Headers(upstream.headers);
  headers.set("Cache-Control", `public, max-age=${ttl}`);
  headers.set("Access-Control-Allow-Origin", "*");

  const response = new Response(upstream.body, {
    status: upstream.status,
    statusText: upstream.statusText,
    headers,
  });

  if (upstream.status >= 200 && upstream.status < 300) {
    ctx.waitUntil(cache.put(cacheKey, response.clone()));
  }

  return response;
}

async function proxyImage(url, ctx) {
  // /t/p/w185/abc.jpg → https://image.tmdb.org/t/p/w185/abc.jpg
  return proxyFile(TMDB_IMAGE + url.pathname, ctx, 604800);
}

// Unauthenticated passthrough with edge caching — images and export dumps.
async function proxyFile(upstreamURL, ctx, maxAge) {
  const cache = caches.default;
  const cacheKey = new Request(upstreamURL, { method: "GET" });
  const cached = await cache.match(cacheKey);
  if (cached) return withCORS(cached);

  const upstream = await fetch(upstreamURL, {
    method: "GET",
    headers: { Accept: "*/*" },
  });

  const headers = new Headers(upstream.headers);
  headers.set("Cache-Control", `public, max-age=${maxAge}`);
  headers.set("Access-Control-Allow-Origin", "*");

  const response = new Response(upstream.body, {
    status: upstream.status,
    statusText: upstream.statusText,
    headers,
  });

  if (upstream.status >= 200 && upstream.status < 300) {
    ctx.waitUntil(cache.put(cacheKey, response.clone()));
  }

  return response;
}

function corsHeaders() {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
    "Access-Control-Allow-Headers": "Accept",
  };
}

function withCORS(response) {
  const headers = new Headers(response.headers);
  headers.set("Access-Control-Allow-Origin", "*");
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      ...corsHeaders(),
    },
  });
}
