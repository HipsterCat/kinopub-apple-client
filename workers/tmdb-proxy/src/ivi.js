/**
 * Иви (ivi.ru): its viewers' score and how the title is offered there (Sasha, 2026-11-29:
 * «оценки получить например? смотреть?»).
 *
 * GET /v1/ivi?kp=652771&ru=Метод Фрейда&title=…&year=2012[&series=1][&kinopub=…][&fresh=1]
 *
 * api.ivi.ru/mobileapi is ivi's own app API (docs: Sasha's upload, 2026-11-29). The catalogue
 * commands answer without a partner agreement with the web app's `app_version` (870, the one
 * www.ivi.ru itself sends); only /video/get (the streams) wants a user session and a request
 * signature, so playback stays on ivi: the answer carries its page.
 *
 * There is no lookup by Kinopoisk id (`kp_id` filters are ignored), but every film, series and
 * episode carries `kp_id`: the title is found by searching its Russian name (then the original)
 * and kept only when `kp_id` is ours. Without a kp id: same name, year ±1 and kind.
 *
 * Measured 2026-11-29 (Sasha's Mac, Dubai): «Метод Фрейда» compilation 9187, kp 652771,
 * ivi_rating_10 8.22 from 42 722 votes; `rating.ready` parts director 0.42, actors 0.65,
 * story 0.6, pretty 0.32 are shares, not scores. content_paid_types AVOD+SVOD.
 *
 * Answer: `{ id, kind, url, score, votes, parts, paid, countries? }` or `{ id: null }`, kept in
 * KV a day (score and paid types change; a miss is retried next day).
 */
import { hasRuProxy, ruFetch } from "./ruproxy.js";
import { linkTitles } from "./titles.js";

export const IVI_API = "https://api.ivi.ru/mobileapi";
const APP_VERSION = 870;
const TTL = 60 * 60 * 24;
const TIMEOUT_MS = 8000;
const FIELDS = ["id", "kind", "title", "orig_title", "year", "years", "kp_id", "ivi_rating_10",
  "ivi_rating_10_count", "rating", "content_paid_types", "hru", "share_link", "preorderable"].join(",");
const HINT = "/v1/ivi?kp=652771&ru=Метод Фрейда&year=2012";

export async function handleIvi(url, env, ctx) {
  const params = url.searchParams;
  const kp = /^\d{1,9}$/.test(params.get("kp") || "") ? params.get("kp") : null;
  const titles = [params.get("ru"), params.get("title")].map((t) => (t || "").trim().slice(0, 120)).filter(Boolean);
  if (!kp && !titles.length) return json({ error: "bad_request", hint: HINT }, 400);
  const year = Number(params.get("year")) || null;
  const series = params.has("series") ? params.get("series") === "1" : null;
  const kinopub = /^\d{1,9}$/.test(params.get("kinopub") || "") ? params.get("kinopub") : null;
  const found = await iviTitle({ env, ctx, fresh: params.get("fresh") === "1" }, { kp, titles, year, series });
  if (found?.id && kinopub && env.CATALOG) {
    const write = linkTitles(env.CATALOG, [{ kind: null, keys: [
      { source: "kinopub", value: kinopub, method: "kinopub" },
      { source: "ivi", value: `${found.kind}/${found.id}`, method: kp ? "kp" : "title" },
    ] }]).catch(() => null);
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  }
  return json(found || { id: null }, 200);
}

/** The ivi title for our kp id (or name and year), cached a day. Null when ivi did not answer. */
export async function iviTitle(store, { kp, titles = [], year = null, series = null }) {
  if (!kp && !titles.some(Boolean)) return { id: null };
  const key = kp ? `ivi:kp:${kp}` : `ivi:name:${normalize(titles[0])}:${year || ""}:${series ?? ""}`;
  return cached(store, key, TTL, async () => {
    for (const query of [...new Set(titles.filter(Boolean))]) {
      const body = await iviGet(store.env, `/search/v7/?query=${encodeURIComponent(query)}&from=0&to=9&fields=${FIELDS}`);
      const hit = pick(body?.result || [], { kp, titles, year, series });
      if (hit) return compact(hit);
    }
    return { id: null };
  });
}

/** The search hit that is our title. Exported for tests. */
export function pick(results, { kp, titles = [], year = null, series = null }) {
  const usable = results.filter((r) => r && r.id && !r.preorderable);
  if (kp) return usable.find((r) => String(r.kp_id || "") === String(kp)) || null;
  const names = new Set(titles.map(normalize).filter(Boolean));
  return usable.find((r) => {
    if (series != null && (r.kind === 2) !== series) return false;
    if (![r.title, r.orig_title].some((n) => names.has(normalize(n)))) return false;
    const first = r.year || r.years?.[0];
    return !year || !first || Math.abs(Number(first) - year) <= 1;
  }) || null;
}

/** What the app shows. Exported for tests. */
export function compact(r) {
  const ready = r.rating?.ready || null;
  const parts = ready ? Object.fromEntries(["director", "actors", "story", "pretty"]
    .filter((k) => typeof ready[k] === "number").map((k) => [k, ready[k]])) : null;
  return {
    id: r.id,
    kind: r.kind === 2 ? "compilation" : "video",
    kp: r.kp_id || null,
    title: r.title || null,
    url: r.share_link || (r.hru ? `https://www.ivi.ru/watch/${r.hru}` : `https://www.ivi.ru/watch/${r.id}`),
    score: typeof r.ivi_rating_10 === "number" ? r.ivi_rating_10 : null,
    // ivi counts votes only above 9; below that it sends none.
    votes: Number.isFinite(r.ivi_rating_10_count) ? r.ivi_rating_10_count : null,
    parts: parts && Object.keys(parts).length ? parts : null,
    paid: (r.content_paid_types || []).filter((t) => PAID_KINDS[t]),
  };
}

// ivi's paid types → /v1/watch kinds.
export const PAID_KINDS = { AVOD: "ads", SVOD: "flatrate", TVOD: "rent", EST: "buy" };

/** /v1/watch offers for an ivi title: one per kind, all on its page. */
export function iviOffers(found) {
  if (!found?.id) return [];
  return [...new Set((found.paid || []).map((t) => PAID_KINDS[t]).filter(Boolean))]
    // No id of its own: /v1/watch gives it the one Settings knows Иви by (TMDB's, else kp:Иви).
    .map((kind) => ({ id: null, name: "Иви", kind, url: found.url }));
}

async function iviGet(env, path) {
  const target = `${IVI_API}${path}&app_version=${APP_VERSION}`;
  const headers = { Accept: "application/json" };
  let response = null;
  try {
    response = await fetch(target, { headers, signal: AbortSignal.timeout(TIMEOUT_MS) });
  } catch (error) {
    if (!hasRuProxy(env)) throw error;
  }
  // ivi answers abroad too (measured from Dubai); the Russian exit is only the fallback.
  if ((!response || !response.ok) && hasRuProxy(env)) response = await ruFetch(env, target, { headers });
  if (!response.ok) throw new Error(`ivi ${response.status}`);
  const body = await response.json();
  if (body?.error) throw new Error(`ivi ${body.error.code}: ${body.error.message}`);
  return body;
}

function normalize(name) {
  return String(name || "").toLowerCase().replace(/ё/g, "е").replace(/[^a-zа-я0-9]/g, "");
}

/** KV-cached value; a failing source answers null and keeps the last copy. */
async function cached({ env, ctx, fresh }, key, ttl, load) {
  const stored = env.DOCUMENTS ? await env.DOCUMENTS.get(key, { type: "json" }) : null;
  if (!fresh && stored && Date.now() - stored.fetchedAt < ttl * 1000) return stored.value;
  try {
    const value = await load();
    if (env.DOCUMENTS) {
      const write = env.DOCUMENTS.put(key, JSON.stringify({ fetchedAt: Date.now(), value }));
      if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
    }
    return value;
  } catch (error) {
    if (stored) return stored.value;
    return { id: null, error: String(error?.message || error).slice(0, 200) };
  }
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
  });
}
