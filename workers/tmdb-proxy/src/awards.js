/**
 * GET /v1/awards/by/kinopoisk/{id}[?kinopub=…][&fresh=1]
 *
 * A title's awards and nominations, as Kinopoisk lists them, for everyone: until now the
 * app asked kinopoiskapiunofficial.tech itself and only with the viewer's own key, so almost
 * nobody saw them (Sasha, 2026-11-29: «Награды и фестивали» row).
 *
 * Upstream: `/api/v2.2/films/{id}/awards` with the worker's Kinopoisk keys (kpGet: shared
 * with the daily crawl, src/kinopoisk.js). Item: { name "Оскар", win, imageUrl,
 * nominationName, year, persons[{ nameRu, nameEn }] }.
 *
 * `imageUrl` is the award's own mark for the big ones (Оскар, Золотой глобус, Канны,
 * Венеция, Берлин, ММКФ, Золотая малина, MTV) and one shared placeholder for the rest
 * (measured over 19 142 rows of tools/kinopoisk-metadata, 2026-11-29); the placeholder
 * is dropped so the app draws its own laurel.
 *
 * Kept 30 days (awards change once a year), misses 7 days; a failing upstream serves the
 * last copy.
 */
import { kpGet } from "./kinopoisk.js";

const TTL = 60 * 60 * 24 * 30;
const MISS_TTL = 60 * 60 * 24 * 7;
const PLACEHOLDER = "ef25bf4b-4eb5-43c3-a066-aa00fbc1b246";
const HINT = "/v1/awards/by/kinopoisk/{id}";

export async function handleAwards(url, env, ctx) {
  const match = url.pathname.match(/^\/v1\/awards\/by\/kinopoisk\/(\d{1,9})$/);
  if (!match) return json({ error: "bad_request", hint: HINT }, 400);
  const id = Number(match[1]);
  const key = `awards:kp:${id}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body?.items?.length ? TTL : MISS_TTL) * 1000) {
    return json(stored.body, 200);
  }
  let answer;
  try {
    answer = await kpGet(env, `/${id}/awards`);
  } catch (error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    const quota = error?.name === "QuotaSpent" || /quota|no kinopoisk key/i.test(String(error?.message));
    return json({ error: quota ? "quota" : "upstream", message: String(error?.message || error) }, quota ? 429 : 502);
  }
  let raw = null;
  try { raw = answer.body ? JSON.parse(answer.body) : null; } catch { raw = null; }
  const body = fromAwards(id, raw);
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  return json(body, 200);
}

/** Kinopoisk's awards answer → ours. Exported for tests. */
export function fromAwards(id, raw) {
  const items = [];
  for (const item of raw?.items || []) {
    const name = text(item?.name);
    if (!name || /тестов/i.test(name)) continue;
    const year = Number(item.year);
    items.push({
      name,
      logo: logo(item.imageUrl),
      won: item.win === true,
      category: text(item.nominationName),
      year: Number.isInteger(year) && year > 1900 ? year : null,
      persons: (item.persons || [])
        .map((person) => text(person?.nameRu) || text(person?.nameEn))
        .filter(Boolean),
    });
  }
  // Newest first, wins before nominations within a year.
  items.sort((a, b) => (b.year ?? 0) - (a.year ?? 0) || Number(b.won) - Number(a.won));
  return { kinopoisk_id: id, items };
}

function logo(raw) {
  const s = text(raw);
  if (!s || !/^https:\/\//.test(s) || s.includes(PLACEHOLDER)) return null;
  return s;
}

function text(value) {
  const s = typeof value === "string" ? value.trim() : "";
  return s || null;
}

async function keep(env, ctx, key, value) {
  const write = env.DOCUMENTS.put(key, JSON.stringify(value));
  if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
  });
}
