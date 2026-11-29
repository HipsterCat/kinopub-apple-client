/**
 * GET /v1/parents/by/imdb/{tt}[&fresh=1]
 *
 * IMDb's Parents Guide for a title: how much sex, violence, swearing, drink and drugs, and
 * frightening scenes it has, as IMDb's voters rate each (None / Mild / Moderate / Severe),
 * and the title's age certificate in every country IMDb knows (Sasha, 2026-11-29: the
 * age card with dot scales). No key.
 *
 * Source: the `__NEXT_DATA__` JSON of `imdb.com/title/{tt}/parentalguide/` (shape measured
 * on Oppenheimer, 2026-11-29):
 *   props.pageProps.contentData.data.title.parentsGuide.categories[] =
 *     { category { id NUDITY|VIOLENCE|PROFANITY|ALCOHOL|FRIGHTENING, text },
 *       severity { id "moderateVotes", votedFor }, totalSeverityVotes,
 *       severityBreakdown[{ voteType NONE|MILD|MODERATE|SEVERE, votedFor }] }
 *   …title.certificates.edges[].node = { rating "16", country { id "RU" } }
 *   …title.certificate = { rating "R", ratingReason "Rated R for…" }
 *
 * Kept 30 days; misses 7 days; a failing page serves the last copy.
 */

const TTL = 60 * 60 * 24 * 30;
const MISS_TTL = 60 * 60 * 24 * 7;
const TIMEOUT_MS = 10000;
const UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const LEVELS = { NONE: 0, MILD: 1, MODERATE: 2, SEVERE: 3 };
const LEVEL_IDS = { noneVotes: 0, mildVotes: 1, moderateVotes: 2, severeVotes: 3 };
const CATEGORIES = {
  NUDITY: "sex",
  VIOLENCE: "violence",
  PROFANITY: "language",
  ALCOHOL: "substances",
  FRIGHTENING: "frightening",
};

export async function handleParentsGuide(url, env, ctx) {
  const match = url.pathname.match(/^\/v1\/parents\/by\/imdb\/(tt\d{5,10})$/);
  if (!match) return json({ error: "bad_request", hint: "/v1/parents/by/imdb/tt…" }, 400);
  const imdb = match[1];
  const key = `parents:imdb:${imdb}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body?.categories?.length ? TTL : MISS_TTL) * 1000) {
    return json(stored.body, 200);
  }
  let html;
  try {
    const response = await fetch(`https://www.imdb.com/title/${imdb}/parentalguide/`, {
      headers: { "User-Agent": UA, Accept: "text/html", "Accept-Language": "en-US,en" },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (response.status === 404) html = "";
    else if (!response.ok) throw new Error(`HTTP ${response.status}`);
    else html = await response.text();
  } catch (error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream", message: String(error?.message || error) }, 502);
  }
  const body = fromPage(imdb, html);
  if (!body && stored?.body) return json({ ...stored.body, stale: true }, 200);
  // A page without the JSON (a bot wall) is not a miss: do not keep it.
  if (!body) return json({ error: "upstream", message: "no page data" }, 502);
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  return json(body, 200);
}

/** The page's HTML → our answer; null when the page carries no data at all. */
export function fromPage(imdb, html) {
  if (html === "") return { imdb, categories: [], certificates: {}, certificate: null };
  const match = /<script id="__NEXT_DATA__"[^>]*>([\s\S]*?)<\/script>/.exec(html || "");
  if (!match) return null;
  let data;
  try { data = JSON.parse(match[1]); } catch { return null; }
  const title = data?.props?.pageProps?.contentData?.data?.title;
  if (!title) return null;
  return fromTitle(imdb, title);
}

export function fromTitle(imdb, title) {
  const categories = [];
  for (const entry of title.parentsGuide?.categories || []) {
    const id = CATEGORIES[entry?.category?.id];
    if (!id) continue;
    const breakdown = [0, 0, 0, 0];
    for (const level of entry.severityBreakdown || []) {
      const index = LEVELS[level?.voteType];
      if (index != null) breakdown[index] = Math.max(0, Number(level.votedFor) || 0);
    }
    const votes = breakdown.reduce((a, b) => a + b, 0);
    let severity = LEVEL_IDS[entry.severity?.id];
    if (severity == null && votes > 0) severity = breakdown.indexOf(Math.max(...breakdown));
    categories.push({ id, severity: severity ?? null, votes, breakdown });
  }
  const order = Object.values(CATEGORIES);
  categories.sort((a, b) => order.indexOf(a.id) - order.indexOf(b.id));

  const certificates = {};
  for (const edge of title.certificates?.edges || []) {
    const country = edge?.node?.country?.id;
    const rating = typeof edge?.node?.rating === "string" ? edge.node.rating.trim() : "";
    // The first one IMDb lists per country is its current one.
    if (/^[A-Z]{2}$/.test(country || "") && rating && !(country in certificates)) certificates[country] = rating;
  }
  const certificate = title.certificate?.rating
    ? { rating: title.certificate.rating, reason: title.certificate.ratingReason || null,
        body: title.certificate.ratingsBody?.id || null }
    : null;
  return { imdb, categories, certificates, certificate };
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
