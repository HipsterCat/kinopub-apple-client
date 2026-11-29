/**
 * GET /v1/dtdd/by/imdb/{tt}[&fresh=1]
 *
 * Does the Dog Die?: which sensitive things happen in a title, as its community votes
 * (Sasha, 2026-11-29: «Чувствительные сцены» card). API v3, documented at
 * doesthedogdie.com/api/3.0, header X-API-KEY (secret DTDD_API_KEY, Sasha's free key).
 *
 *   /api/v3/items?imdb=tt…      → [{ id, name, releaseYear, itemTypeName, imdbId }]
 *   /api/v3/items/{id}          → topicItemStats[{ topicId, topicName, yesSum, noSum,
 *                                  numComments, severity { levels, counts, verified } }]
 *   /api/v3/topics, /topiccategories, /topicsupercategories → kept a week, so each topic
 *                                  answers with its category ("Animals", "Violence"…)
 *
 * Free tier: non-commercial, 30 requests a minute, 5 000 a month. A new title costs two
 * requests, so answers are kept 30 days (misses 7) and the worker stops at DAILY_CAP.
 *
 * Licence (§6): every screen showing this data says «Powered by DoesTheDogDie.com», linked.
 * The app does that on the card; the answer carries `attribution` to make it hard to forget.
 */

import { DTDD_RU } from "./dtddru.js";

const API = "https://www.doesthedogdie.com/api/v3";
const TTL = 60 * 60 * 24 * 30;
const MISS_TTL = 60 * 60 * 24 * 7;
const TOPICS_TTL = 60 * 60 * 24 * 7;
const DAILY_CAP = 150;
const TIMEOUT_MS = 8000;
const ATTRIBUTION = { text: "Powered by DoesTheDogDie.com", url: "https://www.doesthedogdie.com" };

export async function handleDTDD(url, env, ctx) {
  // Every topic's id, English and Russian name and group, from the weekly copy: what the app's
  // Russian names are written against, and Settings' «темы, которые меня волнуют» list.
  if (url.pathname === "/v1/dtdd/topics") {
    const index = env.DTDD_API_KEY ? await topicIndex(env, ctx) : {};
    return json(withRussian(index), 200);
  }
  const match = url.pathname.match(/^\/v1\/dtdd\/by\/imdb\/(tt\d{5,10})$/);
  if (!match) return json({ error: "bad_request", hint: "/v1/dtdd/by/imdb/tt…" }, 400);
  const imdb = match[1];
  const key = `dtdd:v2:imdb:${imdb}`; // v2: with name_ru
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  const fresh = url.searchParams.get("fresh") === "1";
  if (!fresh && stored && Date.now() - stored.fetchedAt < (stored.body ? TTL : MISS_TTL) * 1000) {
    return stored.body ? json(stored.body, 200) : json({ error: "not_found" }, 404);
  }
  if (!env.DTDD_API_KEY) {
    return stored?.body ? json({ ...stored.body, stale: true }, 200) : json({ error: "not_configured" }, 503);
  }
  if (!(await spend(env, ctx, 2))) {
    return stored?.body ? json({ ...stored.body, stale: true }, 200) : json({ error: "quota" }, 429);
  }
  let body;
  try {
    const found = await get(env, `/items?imdb=${imdb}`);
    const item = (Array.isArray(found) ? found : []).find((entry) => entry?.imdbId === imdb) ?? null;
    if (item) {
      const [detail, topics] = await Promise.all([get(env, `/items/${item.id}`), topicIndex(env, ctx)]);
      body = fromItem(imdb, detail || item, topics);
    } else {
      body = null;
    }
  } catch (error) {
    if (stored?.body) return json({ ...stored.body, stale: true }, 200);
    return json({ error: "upstream", message: String(error?.message || error) }, 502);
  }
  await keep(env, ctx, key, { fetchedAt: Date.now(), body });
  return body ? json(body, 200) : json({ error: "not_found" }, 404);
}

/** An item with its topic stats → our answer. `topics` maps topic id → { category, group }. */
export function fromItem(imdb, item, topics = {}) {
  const list = [];
  for (const stat of item?.topicItemStats || []) {
    const yes = Math.max(0, Number(stat?.yesSum) || 0);
    const no = Math.max(0, Number(stat?.noSum) || 0);
    if (!stat?.topicName || yes === 0) continue;
    const severity = stat.severity && Array.isArray(stat.severity.levels) ? severityOf(stat.severity) : null;
    const known = topics[stat.topicId] || {};
    list.push({
      id: stat.topicId,
      name: stat.topicName,
      name_ru: DTDD_RU[stat.topicId] ?? null,
      yes,
      no,
      // DTDD's own answer: a topic is "yes" when more people say so than not.
      present: yes > no,
      comments: Math.max(0, Number(stat.numComments) || 0),
      severity,
      category: known.category ?? null,
      group: known.group ?? null,
    });
  }
  list.sort((a, b) => Number(b.present) - Number(a.present) || b.yes - a.yes);
  return {
    imdb,
    dtdd_id: item?.id ?? null,
    url: item?.id ? `https://www.doesthedogdie.com/media/${item.id}` : null,
    topics: list,
    attribution: ATTRIBUTION,
  };
}

/** The level the most members chose, or the reviewers' verified one. */
function severityOf(severity) {
  const levels = severity.levels;
  if (!levels.length) return null;
  if (Number.isInteger(severity.verified) && levels[severity.verified - 1]) {
    return { level: severity.verified, of: levels.length, label: levels[severity.verified - 1], verified: true };
  }
  const counts = (severity.counts || []).map((n) => Number(n) || 0);
  const best = Math.max(0, ...counts);
  if (best === 0) return null;
  const index = counts.indexOf(best);
  return { level: index + 1, of: levels.length, label: levels[index], verified: false };
}

/** topic id → { category, group }, from the three list endpoints, kept a week. */
async function topicIndex(env, ctx) {
  const key = "dtdd:topics";
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  // v2 keeps the names too.
  if (stored?.version === 2 && Date.now() - stored.fetchedAt < TOPICS_TTL * 1000) return stored.index;
  try {
    if (!(await spend(env, ctx, 3))) return stored?.index ?? {};
    const [topics, categories, groups] = await Promise.all([
      get(env, "/topics"), get(env, "/topiccategories"), get(env, "/topicsupercategories"),
    ]);
    const index = topicIndexFrom(topics, categories, groups);
    await keep(env, ctx, key, { version: 2, fetchedAt: Date.now(), index });
    return index;
  } catch {
    return stored?.index ?? {};
  }
}

export function withRussian(index) {
  const out = {};
  for (const [id, topic] of Object.entries(index || {})) out[id] = { ...topic, name_ru: DTDD_RU[id] ?? null };
  return out;
}

export function topicIndexFrom(topics, categories, groups) {
  const groupById = new Map((groups || []).map((g) => [g.id, g.shortName || g.name]));
  const categoryById = new Map((categories || []).map((c) => [c.id, { name: c.name, group: groupById.get(c.topicSuperCategoryId) ?? null }]));
  const index = {};
  for (const topic of topics || []) {
    const category = categoryById.get(topic.topicCategoryId);
    index[topic.id] = { name: topic.name ?? null, category: category?.name ?? null, group: category?.group ?? null };
  }
  return index;
}

async function get(env, path) {
  const response = await fetch(`${API}${path}`, {
    headers: { "X-API-KEY": env.DTDD_API_KEY, Accept: "application/json" },
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

/** `count` requests off today's allowance; false once DAILY_CAP is spent (UTC day). */
async function spend(env, ctx, count) {
  const key = `dtdd:spent:${new Date().toISOString().slice(0, 10)}`;
  const spent = Number(await env.DOCUMENTS.get(key)) || 0;
  if (spent + count > DAILY_CAP) return false;
  const write = env.DOCUMENTS.put(key, String(spent + count), { expirationTtl: 60 * 60 * 48 });
  if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  return true;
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
