/**
 * GET /v1/commonsense/by/imdb/{tt}[&fresh=1]
 *
 * Common Sense Media's review for parents: its age, how much sex, violence, swearing,
 * drink and consumerism there is (0…5), the positive topics (messages, role models,
 * representation, 0…5, more is better), the one-liner, «Parents need to know» and the
 * talking points (Sasha, 2026-11-29: the age card with Common Sense's scales, without
 * having to sign in to Plex). No key.
 *
 * Apple TV's catalogue only carries the age and the one-liner (tv.apple.com's
 * «common-sense-card», measured 2026-11-29); the scales are on commonsensemedia.org.
 *
 * How the page is found: TMDB tells the title's English name, year and kind; the review
 * lives at /movie-reviews/{slug} or /tv-reviews/{slug}, where slug is the name in lower
 * case with dashes (Interstellar → interstellar), sometimes with the year for a remake.
 * The page's JSON-LD names the IMDb id (`sameAs: http://www.imdb.com/title/tt0816692/`),
 * which is how a guessed page is confirmed. Its search page is drawn by script, so it
 * is not used.
 *
 * Page shape (Interstellar, Oppenheimer, The Bear; 2026-11-29):
 *   <span class="rating__age">age 11+</span>                      — the first one is the title's
 *   <p class="review-view-summary-oneliner">…</p>
 *   <div class="content-grid-content" data-text="&lt;p&gt;full text…">
 *     <button id="content-grid-item-violence" …>
 *       <span class="rating__label">Violence &amp; Scariness</span>
 *       <span class="rating__score"><i class="active"></i> <i class="icon-circle-solid active"></i>×N …
 *     («Not present» instead of the dots for 0)
 *   ids: parents-need-know, violence, sex, language, consumerism, drugs, message, role_model, diversity
 *   «Is It Any Good?» → stars as icon-star-solid active; «Talk to Your Kids About» → <li>s.
 *
 * Kept 30 days; misses 7 days; a failing site serves the last copy. Tried directly, then
 * through RU_PROXY when it is set.
 */

import { hasRuProxy, ruFetch } from "./ruproxy.js";

const SITE = "https://www.commonsensemedia.org";
const TTL = 60 * 60 * 24 * 30;
const MISS_TTL = 60 * 60 * 24 * 7;
const TIMEOUT_MS = 10000;
const UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const POSITIVE = new Set(["message", "role_model", "diversity", "educational"]);

export async function handleCommonSense(url, env, ctx, { fetcher = fetch, proxied = ruFetch } = {}) {
  const match = url.pathname.match(/^\/v1\/commonsense\/by\/imdb\/(tt\d{5,10})$/);
  if (!match) return json({ error: "bad_request", hint: "/v1/commonsense/by/imdb/tt…" }, 400);
  const imdb = match[1];
  const key = `commonsense:v2:imdb:${imdb}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body?.age != null ? TTL : MISS_TTL) * 1000) {
    return json(stored.body, stored.body?.age != null ? 200 : 404);
  }
  let body;
  try {
    const title = await tmdbTitle(env, imdb, fetcher);
    body = title ? await findReview(env, imdb, title, { fetcher, proxied }) : null;
  } catch (error) {
    if (stored?.body?.age != null) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream", message: String(error?.message || error) }, 502);
  }
  const answer = body ?? { imdb, age: null };
  await keep(env, ctx, key, { fetchedAt: Date.now(), body: answer });
  return json(answer, body ? 200 : 404);
}

/** The English name, year and kind TMDB knows the title by; null when it does not. */
async function tmdbTitle(env, imdb, fetcher) {
  if (!env?.TMDB_READ_TOKEN) throw new Error("TMDB_READ_TOKEN is not set");
  const response = await fetcher(`https://api.themoviedb.org/3/find/${imdb}?external_source=imdb_id&language=en-US`, {
    headers: { Accept: "application/json", Authorization: `Bearer ${env.TMDB_READ_TOKEN}` },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`TMDB HTTP ${response.status}`);
  const found = await response.json();
  const movie = found?.movie_results?.[0];
  if (movie) return { kind: "movie", names: [movie.title, movie.original_title], year: year(movie.release_date) };
  const show = found?.tv_results?.[0];
  if (show) return { kind: "tv", names: [show.name, show.original_name], year: year(show.first_air_date) };
  return null;
}

/** Tries each likely page until one names this IMDb id. */
async function findReview(env, imdb, title, { fetcher, proxied }) {
  const section = title.kind === "tv" ? "tv-reviews" : "movie-reviews";
  for (const slug of candidateSlugs(title.names, title.year)) {
    const page = `${SITE}/${section}/${slug}`;
    const html = await getPage(env, page, { fetcher, proxied });
    if (html == null) continue;
    const parsed = fromPage(html, { imdb, year: title.year });
    if (parsed) return { imdb, url: page, ...parsed };
  }
  return null;
}

/** The page's HTML; null for a 404; throws when the site cannot be reached at all. */
async function getPage(env, page, { fetcher, proxied }) {
  const init = { headers: { "User-Agent": UA, Accept: "text/html", "Accept-Language": "en-US,en" } };
  const errors = [];
  const attempts = [() => fetcher(page, { ...init, redirect: "follow", signal: AbortSignal.timeout(TIMEOUT_MS) })];
  if (hasRuProxy(env)) attempts.push(() => proxied(env, page, init));
  for (const attempt of attempts) {
    try {
      const response = await attempt();
      if (response.status === 404) return null;
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const html = await response.text();
      // A bot wall answers 200 without the review: try the next way in.
      if (!html.includes("rating__age") && !html.includes("application/ld+json")) throw new Error("no review markup");
      return html;
    } catch (error) {
      errors.push(String(error?.message || error));
    }
  }
  throw new Error(errors.join(" | "));
}

/** Common Sense's slugs: lower case, apostrophes dropped, & → and, the rest dashes. */
export function slugify(name) {
  return String(name || "")
    .normalize("NFKD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/['’`]/g, "")
    .replace(/&/g, " and ")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

export function candidateSlugs(names, year) {
  const out = [];
  for (const name of names || []) {
    const slug = slugify(name);
    if (!slug) continue;
    for (const candidate of [slug, year ? `${slug}-${year}` : null]) {
      if (candidate && !out.includes(candidate)) out.push(candidate);
    }
  }
  return out.slice(0, 4);
}

/**
 * A review page → { age, stars, oneLiner, parentsNeedToKnow, topics, talkingPoints }; null
 * when the page is another title's (its JSON-LD names another IMDb id, or, without one,
 * another year) or carries no age.
 */
export function fromPage(html, { imdb, year: expectedYear } = {}) {
  if (!html) return null;
  const sameAs = [...html.matchAll(/imdb\.com\/title\/(tt\d+)/g)].map((m) => m[1]);
  if (imdb && sameAs.length && !sameAs.includes(imdb)) return null;
  if (imdb && !sameAs.length && expectedYear) {
    const created = year((html.match(/"dateCreated":"(\d{4}-\d{2}-\d{2})"/) || [])[1]);
    if (created && Math.abs(created - expectedYear) > 1) return null;
  }
  const ageMatch = html.match(/class="rating__age">\s*age\s+(\d+)\+/i);
  if (!ageMatch) return null;
  const age = Number(ageMatch[1]);

  const topics = [];
  let parentsNeedToKnow = null;
  const grid = /<div class="content-grid-content"\s+data-text="([^"]*)"\s*>\s*<button id="content-grid-item-([a-z_-]+)"[\s\S]*?<\/button>/g;
  for (const m of html.matchAll(grid)) {
    const id = m[2];
    const text = plain(decode(m[1]));
    if (id === "parents-need-know") {
      parentsNeedToKnow = text || null;
      continue;
    }
    const button = m[0];
    const label = plain(decode((button.match(/class="rating__label">([\s\S]*?)<\/span>/) || [])[1] || ""));
    if (!label) continue;
    const score = button.match(/class="rating__score"[^>]*>([\s\S]*?)<\/span>/)?.[1] || "";
    const rating = (score.match(/icon-circle-solid active/g) || []).length;
    topics.push({ id, label, rating, positive: POSITIVE.has(id), text: text || null });
  }
  // Without the full-text wrappers (an older page): the buttons alone, teaser as text.
  if (!topics.length) {
    for (const m of html.matchAll(/<button id="content-grid-item-([a-z_-]+)"[\s\S]*?<\/button>/g)) {
      const id = m[1];
      if (id === "parents-need-know" || topics.some((t) => t.id === id)) continue;
      const label = plain(decode((m[0].match(/class="rating__label">([\s\S]*?)<\/span>/) || [])[1] || ""));
      if (!label) continue;
      const score = m[0].match(/class="rating__score"[^>]*>([\s\S]*?)<\/span>/)?.[1] || "";
      topics.push({ id, label, rating: (score.match(/icon-circle-solid active/g) || []).length,
        positive: POSITIVE.has(id), text: null });
    }
  }

  // The full paragraph is in the modal's slider; the grid button carries only a teaser.
  const slide = html.match(/<h3>Parents Need to Know<\/h3>\s*<div class="paragraph-inline paragraph-formatted">([\s\S]*?)<\/div>/);
  if (slide) parentsNeedToKnow = plain(slide[1]) || parentsNeedToKnow;
  if (!parentsNeedToKnow) {
    const teaser = html.match(/id="content-grid-item-parents-need-know"[\s\S]*?class="rating__teaser[^"]*"[^>]*>([\s\S]*?)<\/span>/);
    parentsNeedToKnow = teaser ? plain(teaser[1]) || null : null;
  }
  const oneLiner = plain(decode((html.match(/class="review-view-summary-oneliner">([\s\S]*?)<\/p>/) || [])[1] || "")) || null;
  const good = html.split(/Is It Any Good\?/)[1] || "";
  const starsBlock = (good.match(/class="rating__score"[^>]*>([\s\S]*?)<\/span>/) || [])[1] || "";
  const stars = (starsBlock.match(/icon-star-solid active/g) || []).length || null;
  const talk = (html.split(/Talk to Your Kids About/)[1] || "").split(/<\/ul>/)[0];
  const talkingPoints = [...talk.matchAll(/<li>([\s\S]*?)<\/li>/g)].map((m) => plain(decode(m[1]))).filter(Boolean);

  return { age, stars, oneLiner, parentsNeedToKnow, topics, talkingPoints };
}

function decode(text) {
  return String(text || "")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#0?39;/g, "'")
    .replace(/&nbsp;/g, " ")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&amp;/g, "&");
}

function plain(html) {
  return decode(String(html || "").replace(/<[^>]+>/g, " ")).replace(/\s+/g, " ").replace(/\s+([.,;:!?])/g, "$1").trim();
}

function year(date) {
  const y = Number(String(date || "").slice(0, 4));
  return y > 1800 ? y : null;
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
