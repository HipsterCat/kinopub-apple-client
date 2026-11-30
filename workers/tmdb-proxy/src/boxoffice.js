/**
 * GET /v1/boxoffice?imdb=tt…[&kinopoisk=…][&fresh=1]
 *
 * A film's money for the title page's «Кассовые сборы» card (Sasha, 2026-11-30: a card like
 * the ratings cards — budget, worldwide, domestic and international with their shares, the
 * opening weekend, profit and the gross-to-budget multiple).
 *
 * Sources, best first:
 *   1. IMDb's GraphQL (the API imdb.com's title page is rendered from; Box Office Mojo and
 *      IMDbPro show the same figures): `productionBudget`, `lifetimeGross(boxOfficeArea:
 *      DOMESTIC|WORLDWIDE)`, `openingWeekendGross(boxOfficeArea: DOMESTIC)`. Field names
 *      read from the title page's own `__NEXT_DATA__` (Avatar tt0499549, 2026-11-30:
 *      budget 237 000 000, domestic 785 221 649, worldwide 2 923 710 708, opening
 *      77 025 481 ending 2009-12-20). Same hosts and RU_PROXY fallback as the Parents Guide.
 *   2. Box Office Mojo's title page (`boxofficemojo.com/title/{tt}/`), when IMDb's GraphQL
 *      does not answer: «Domestic (33.8%) $330,078,895», «International», «Worldwide» in
 *      `.mojo-performance-summary-table`, «Domestic Opening» and «Budget» in
 *      `.mojo-summary-values` (Oppenheimer and Avatar, read 2026-11-30).
 *   3. Kinopoisk (`/api/v2.2/films/{id}/box_office`, worker keys through kpGet): budget,
 *      USA, world, Russia and marketing, each with its currency. Russia is the one figure
 *      the others do not have, and Russian films are often only here (budgets in roubles).
 *
 * International is worldwide minus domestic (Box Office Mojo's own arithmetic). Amounts are
 * whole units of `currency`. Kept 7 days (a film in release changes weekly), misses 7 days.
 */
import { kpGet } from "./kinopoisk.js";
import { graphQLTitle } from "./parentsguide.js";

const TTL = 60 * 60 * 24 * 7;
const TIMEOUT_MS = 10000;
const UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const HINT = "/v1/boxoffice?imdb=tt…&kinopoisk=…";

const QUERY = `query BoxOffice($id: ID!) {
  title(id: $id) {
    productionBudget { budget { amount currency } }
    lifetimeGross(boxOfficeArea: DOMESTIC) { total { amount currency } }
    worldwideGross: lifetimeGross(boxOfficeArea: WORLDWIDE) { total { amount currency } }
    openingWeekendGross(boxOfficeArea: DOMESTIC) { gross { total { amount currency } } weekendEndDate }
  }
}`;

export async function handleBoxOffice(url, env, ctx, deps = {}) {
  const imdbRaw = url.searchParams.get("imdb") || "";
  const imdb = /^tt\d{5,10}$/.test(imdbRaw) ? imdbRaw : null;
  const kpRaw = Number(url.searchParams.get("kinopoisk"));
  const kinopoisk = Number.isInteger(kpRaw) && kpRaw > 0 && kpRaw < 1e9 ? kpRaw : null;
  if (!imdb && !kinopoisk) return json({ error: "bad_request", hint: HINT }, 400);

  const key = `boxoffice:v1:${imdb || "-"}:${kinopoisk || "-"}`;
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < TTL * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found" }, 404);
  }

  const errors = [];
  const [imdbPart, kpPart] = await Promise.all([
    imdb ? fromIMDb(imdb, env, deps).catch((e) => { errors.push(`imdb: ${e?.message || e}`); return undefined; }) : null,
    kinopoisk ? fromKinopoiskAPI(kinopoisk, env, deps).catch((e) => { errors.push(`kinopoisk: ${e?.message || e}`); return undefined; }) : null,
  ]);
  // undefined = the source failed (not kept as a miss); null = it answered with nothing.
  if (!imdbPart && !kpPart && (imdbPart === undefined || kpPart === undefined)) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream", message: errors.join(" | ") }, 502);
  }
  const body = combine(imdb, kinopoisk, imdbPart || null, kpPart || null);
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  return body ? json(body, 200) : json({ error: "not_found" }, 404);
}

/** IMDb's GraphQL, else Box Office Mojo's page. Null when neither knows any money. */
async function fromIMDb(imdb, env, deps) {
  let graphQLError = null;
  try {
    const title = await (deps.graphQLTitle || graphQLTitle)(imdb, env, { query: QUERY });
    const part = title ? fromGraphQL(title) : null;
    if (part) return part;
  } catch (error) {
    graphQLError = error;
  }
  const fetcher = deps.fetcher || fetch;
  const response = await fetcher(`https://www.boxofficemojo.com/title/${imdb}/`, {
    headers: { "User-Agent": UA, Accept: "text/html", "Accept-Language": "en-US,en" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) {
    if (graphQLError) throw graphQLError;
    return null;
  }
  if (!response.ok) throw new Error(`mojo HTTP ${response.status}${graphQLError ? `; graphql ${graphQLError.message}` : ""}`);
  const part = fromMojoPage(await response.text());
  if (part === undefined) throw new Error(`mojo: no summary${graphQLError ? `; graphql ${graphQLError.message}` : ""}`);
  return part;
}

async function fromKinopoiskAPI(id, env, deps) {
  const answer = await (deps.kpGet || kpGet)(env, `/${id}/box_office`);
  if (!answer?.body) return null;
  let raw;
  try { raw = JSON.parse(answer.body); } catch { return null; }
  return fromKinopoisk(raw);
}

const money = (amount, currency) => {
  const n = Math.round(Number(amount));
  return Number.isFinite(n) && n > 0 ? { amount: n, currency: (currency || "USD").toUpperCase() } : null;
};
const total = (gross) => money(gross?.total?.amount, gross?.total?.currency);

/** IMDb's title → our part; null without a single figure. Exported for tests. */
export function fromGraphQL(title) {
  const part = {
    source: "imdb",
    budget: money(title.productionBudget?.budget?.amount, title.productionBudget?.budget?.currency),
    domestic: total(title.lifetimeGross),
    worldwide: total(title.worldwideGross),
    opening: total(title.openingWeekendGross?.gross),
    openingDate: /^\d{4}-\d{2}-\d{2}$/.test(title.openingWeekendGross?.weekendEndDate || "")
      ? title.openingWeekendGross.weekendEndDate : null,
  };
  return part.budget || part.domestic || part.worldwide ? part : null;
}

/**
 * Box Office Mojo's title page → our part. Null for a page without money, undefined for a
 * page that is not a title page at all (a wall). Exported for tests.
 */
export function fromMojoPage(html) {
  if (!html || !/mojo-performance-summary|mojo-summary-values/.test(html)) return undefined;
  const plain = (chunk) => chunk.replace(/<[^>]+>/g, " ").replace(/&nbsp;/g, " ").replace(/\s+/g, " ").trim();
  const dollars = (text) => {
    const match = /\$\s?([\d,]+)/.exec(text || "");
    return match ? money(match[1].replace(/,/g, ""), "USD") : null;
  };
  const chunks = html.split(/<div class="a-section a-spacing-none[^"]*">/).map(plain);
  const find = (re) => chunks.find((c) => re.test(c));
  const part = {
    source: "boxofficemojo",
    budget: dollars(find(/^Budget\b/)),
    domestic: dollars(find(/^Domestic \(/) || find(/^Domestic \$/)),
    worldwide: dollars(find(/^Worldwide\b/)),
    opening: dollars(find(/^Domestic Opening\b/)),
    openingDate: null,
  };
  return part.budget || part.domestic || part.worldwide ? part : null;
}

/** Kinopoisk's box_office → our part; null when empty. Exported for tests. */
export function fromKinopoisk(raw) {
  const by = {};
  for (const item of raw?.items || []) {
    const type = String(item?.type || "").toUpperCase();
    const value = money(item?.amount, item?.currencyCode);
    if (value && !(type in by)) by[type] = value;
  }
  const part = {
    source: "kinopoisk",
    budget: by.BUDGET || null,
    domestic: by.USA || null,
    worldwide: by.WORLD || null,
    russia: by.RUS || null,
    marketing: by.MARKETING || null,
  };
  return Object.values(part).some((v) => v && typeof v === "object") ? part : null;
}

/** IMDb's figures first, Kinopoisk's for what IMDb lacks. Exported for tests. */
export function combine(imdb, kinopoisk, first, second) {
  if (!first && !second) return null;
  const pick = (field) => first?.[field] || second?.[field] || null;
  const domestic = pick("domestic");
  const worldwide = pick("worldwide");
  const international = domestic && worldwide && domestic.currency === worldwide.currency && worldwide.amount > domestic.amount
    ? { amount: worldwide.amount - domestic.amount, currency: worldwide.currency } : null;
  const sources = [first?.source, second?.source].filter(Boolean);
  return {
    imdb,
    kinopoisk_id: kinopoisk,
    budget: pick("budget"),
    worldwide,
    domestic,
    international,
    opening: first?.opening || null,
    openingDate: first?.openingDate || null,
    russia: second?.russia || null,
    marketing: second?.marketing || null,
    sources,
  };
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
