/**
 * POST /v1/skipdb/contribute?imdb=tt…&s=&e=   (a film: no s / e)
 *
 * Hands IntroDB's skip times for one episode or film on to SkipDB, where SkipDB has no
 * segment of that kind yet (Sasha, 2026-11-29). The app calls it after playback asked both.
 *
 * Why only IntroDB (introdb.app): its live data is open, ODbL 1.0, the licence SkipDB
 * publishes under (introdb.app/docs/terms). TheIntroDB (theintrodb.org) forbids passing
 * its data on, building a derived database from it and asking it from a server for many
 * users (its terms 4.3, 6.1), so nothing of TheIntroDB ever comes here.
 *
 * The caller sends ids only, never times: the worker reads both databases itself, so
 * nobody can post their own numbers under our key. One episode is looked at once a week
 * at most (KV), a segment is posted once ever, and at most three posts go out per call.
 *
 * Needs the SKIPDB_API_KEY secret (`wrangler secret put SKIPDB_API_KEY`). Without it the
 * route answers 503 and posts nothing.
 */

const INTRODB = "https://api.introdb.app/segments";
const SKIPDB = "https://api.skipdb.tv/api/segments";
const USER_AGENT = "Piratic/1.0 (https://github.com/HipsterCat/kinopub-apple-client)";
const CHECK_TTL = 60 * 60 * 24 * 7;
const UPSTREAM_TIMEOUT_MS = 8000;
/** IntroDB's kind → SkipDB's segment_type, with SkipDB's length limits (skipdb.tv/docs). */
const KINDS = [
  { introdb: "intro", skipdb: "intro", maxMs: 5 * 60_000 },
  { introdb: "recap", skipdb: "recap", maxMs: 5 * 60_000 },
  { introdb: "outro", skipdb: "outro", maxMs: 15 * 60_000 },
];
const MIN_MS = 5_000;
/** IntroDB rows agreed on by fewer people are left to it. */
const MIN_CONFIDENCE = 0.8;

export async function handleSkipDBContribute(request, env, ctx) {
  if (request.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const url = new URL(request.url);
  const target = parseTarget(url.searchParams);
  if (!target) return json({ error: "bad_request", hint: "/v1/skipdb/contribute?imdb=tt…&s=&e=" }, 400);
  if (!env.SKIPDB_API_KEY) return json({ error: "not_configured", hint: "SKIPDB_API_KEY secret missing" }, 503);

  const checkKey = `skipdb-contrib:${target.imdb}:${target.season ?? "-"}:${target.episode ?? "-"}`;
  if (await env.DOCUMENTS.get(checkKey)) return json({ status: "checked_recently" }, 200);

  let introdb, skipdb;
  try {
    [introdb, skipdb] = await Promise.all([getJSON(introDBURL(target)), getJSON(skipDBURL(target))]);
  } catch (error) {
    return json({ error: "upstream", detail: String(error?.message || error) }, 502);
  }
  if (!introdb || !skipdb) {
    // One of them does not know the title at all: nothing to compare, look again later.
    await env.DOCUMENTS.put(checkKey, "1", { expirationTtl: CHECK_TTL });
    return json({ status: "nothing_to_send" }, 200);
  }

  const offers = contributions(introdb, skipdb, target);
  const posted = [];
  for (const offer of offers.slice(0, 3)) {
    const sentKey = `skipdb-sent:${target.imdb}:${target.season ?? "-"}:${target.episode ?? "-"}:${offer.segment_type}`;
    if (await env.DOCUMENTS.get(sentKey)) continue;
    const answer = await post(env.SKIPDB_API_KEY, offer);
    posted.push({ segment_type: offer.segment_type, status: answer.status, result: answer.body?.status ?? null });
    // 2xx and 409 (already there) both settle it; a 4xx refusal will not change either.
    if (answer.status < 500 && answer.status !== 429) {
      await env.DOCUMENTS.put(sentKey, JSON.stringify({ at: Date.now(), status: answer.status }));
    }
  }
  await env.DOCUMENTS.put(checkKey, "1", { expirationTtl: CHECK_TTL });
  return json({ status: posted.length ? "sent" : "nothing_to_send", posted }, 200);
}

export function parseTarget(params) {
  const imdb = params.get("imdb") || "";
  if (!/^tt\d{7,9}$/.test(imdb)) return null;
  const s = params.get("s"), e = params.get("e");
  if ((s == null) !== (e == null)) return null;
  if (s == null) return { imdb, season: null, episode: null };
  const season = Number(s), episode = Number(e);
  if (!Number.isInteger(season) || !Number.isInteger(episode) || season < 1 || episode < 1) return null;
  return { imdb, season, episode };
}

export function introDBURL({ imdb, season, episode }) {
  const url = new URL(INTRODB);
  url.searchParams.set("imdb_id", imdb);
  if (season != null) {
    url.searchParams.set("season", String(season));
    url.searchParams.set("episode", String(episode));
  } else {
    url.searchParams.set("is_movie", "true");
  }
  return url.toString();
}

export function skipDBURL({ imdb, season, episode }) {
  const url = new URL(SKIPDB);
  url.searchParams.set("imdb_id", imdb);
  if (season != null) {
    url.searchParams.set("season", String(season));
    url.searchParams.set("episode", String(episode));
  }
  return url.toString();
}

/**
 * What IntroDB knows and SkipDB lacks, as SkipDB's POST bodies. A film gets end credits
 * only (IntroDB times no intro for films). No duration_ms: IntroDB does not say which cut
 * it timed, and a wrong runtime would mislead SkipDB's matching.
 */
export function contributions(introdb, skipdb, target) {
  const offers = [];
  for (const kind of KINDS) {
    if (target.season == null && kind.skipdb !== "outro") continue;
    if (skipdb?.segments?.[kind.skipdb]) continue;
    const row = introdb?.[kind.introdb];
    if (!row || !Number.isFinite(row.start_ms) || !Number.isFinite(row.end_ms)) continue;
    if ((row.confidence ?? 0) < MIN_CONFIDENCE) continue;
    const length = row.end_ms - row.start_ms;
    if (row.start_ms < 0 || length < MIN_MS || length > kind.maxMs) continue;
    const body = { imdb_id: target.imdb, segment_type: kind.skipdb,
                   start_ms: Math.round(row.start_ms), end_ms: Math.round(row.end_ms) };
    if (target.season != null) {
      body.season = target.season;
      body.episode = target.episode;
    }
    offers.push(body);
  }
  return offers;
}

async function getJSON(url) {
  const response = await fetch(url, {
    headers: { Accept: "application/json", "User-Agent": USER_AGENT },
    signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`${new URL(url).host} answered ${response.status}`);
  return response.json();
}

async function post(key, body) {
  try {
    const response = await fetch(SKIPDB, {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json",
                 Accept: "application/json", "User-Agent": USER_AGENT },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
    });
    let parsed = null;
    try { parsed = await response.json(); } catch { /* not JSON */ }
    return { status: response.status, body: parsed };
  } catch (error) {
    return { status: 599, body: { error: String(error?.message || error) } };
  }
}

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Access-Control-Allow-Origin": "*" },
  });
}
