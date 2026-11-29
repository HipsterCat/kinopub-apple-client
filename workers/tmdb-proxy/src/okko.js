/**
 * Okko (okko.tv): its viewers' score, through the Russian proxy (Sasha, 2026-11-29: «окко да
 * давай через русский»). okko.tv answers only Russian addresses (an error page from Dubai).
 *
 * GET /v1/okko?kp=652771[&fresh=1] → `{ alias, type, url, score, imdb, paid, reviews }` or
 * `{ alias: null }`.
 *
 * Measured 2026-11-29 through the RU proxy (46.150.246.110): okko.tv itself answers that exit
 * 403 «Отключите VPN» (Servicepipe), but its API api.okko.tv answers keyless, no session:
 * `/screenapi/v5/noauth/moviecard/web/1?elementAlias=metod-frejjda&elementType=SERIAL` →
 * element.averageRating 7.3 (Okko viewers, out of 10, no vote count), imdbRating 6.1,
 * reviews [{author, date, verdict, text, authorRating, likes, dislikes}], inSubscription,
 * contentState.purchaseRequiredStates. No Kinopoisk / IMDb ids in it, so the alias comes
 * from Kinopoisk's own «where to watch» (poiskkino watchability: okko.tv/serial/{alias}).
 * Kept a day.
 *
 * GET /v1/okko/probe?u=https://api.okko.tv/…[&grep=][&ctx=] — what Okko answers through the
 * proxy; okko hosts only.
 */
import { handlePoiskkino } from "./poiskkino.js";
import { RU_HOSTS, hasRuProxy, ruFetch, ruProxies } from "./ruproxy.js";

const API = "https://api.okko.tv/screenapi/v5/noauth/moviecard/web/1";
const TTL = 60 * 60 * 24;
const TYPES = { movie: "MOVIE", serial: "SERIAL" };

export async function handleOkko(url, env, ctx) {
  const kp = /^\d{1,9}$/.test(url.searchParams.get("kp") || "") ? url.searchParams.get("kp") : null;
  if (!kp) return json({ error: "bad_request", hint: "/v1/okko?kp=652771" }, 400);
  const store = { env, ctx, fresh: url.searchParams.get("fresh") === "1" };
  return json(await okkoTitle(store, kp), 200);
}

export async function okkoTitle(store, kp) {
  return cached(store, `okko:kp:${kp}`, TTL, async () => {
    const page = await okkoPage(store, kp);
    if (!page) return { alias: null };
    if (!hasRuProxy(store.env)) throw new Error("no RU proxy");
    const target = `${API}?elementAlias=${encodeURIComponent(page.alias)}&elementType=${page.type}&minProducts=true`;
    const response = await ruFetch(store.env, target, { headers: { Accept: "application/json" } });
    if (!response.ok) throw new Error(`okko ${response.status}`);
    return fromCard(await response.json(), page);
  });
}

/** Okko's page for a Kinopoisk id, from poiskkino's watchability. */
async function okkoPage({ env, ctx }, kp) {
  const response = await handlePoiskkino(new URL(`https://w/v1/poiskkino/${kp}`), env, ctx);
  if (!response.ok) return null;
  const watch = (await response.json()).watch || [];
  for (const w of watch) {
    const page = okkoAlias(w.url);
    if (page) return page;
  }
  return null;
}

/** okko.tv/serial/metod-frejjda?utm… → { type: "SERIAL", alias }. Exported for tests. */
export function okkoAlias(link) {
  let u;
  try { u = new URL(link); } catch { return null; }
  if (!/(^|\.)okko\.tv$/.test(u.hostname)) return null;
  const m = u.pathname.match(/^\/(movie|serial)\/([0-9a-z][0-9a-z_-]{0,120})\/?$/i);
  return m ? { type: TYPES[m[1].toLowerCase()], alias: m[2] } : null;
}

/** What the app shows from Okko's movie card. Exported for tests. */
export function fromCard(body, { alias, type }) {
  const element = findElement(body, alias) || body?.element;
  if (!element) return { alias: null };
  const reviews = (element.reviews || body?.reviews || [])
    .filter((r) => r && r.text)
    .slice(0, 20)
    .map((r) => ({ author: r.author || null, date: r.date ? new Date(r.date).toISOString() : null,
                   verdict: r.verdict || null, text: r.text, rating: r.authorRating ?? null,
                   likes: r.likes ?? 0, dislikes: r.dislikes ?? 0, critic: r.reviewType === "CRITIC_REVIEW" }));
  return {
    alias,
    type,
    url: `https://okko.tv/${type === "MOVIE" ? "movie" : "serial"}/${alias}`,
    title: element.name || null,
    score: typeof element.averageRating === "number" && element.averageRating > 0 ? element.averageRating : null,
    imdb: typeof element.imdbRating === "number" ? element.imdbRating : null,
    inSubscription: !!element.inSubscription,
    paid: element.contentState?.purchaseRequiredStates || [],
    reviews,
  };
}

/** The card's own element (the answer also holds collections, genres… with ratings of their own). */
function findElement(node, alias, depth = 0) {
  if (!node || typeof node !== "object" || depth > 6) return null;
  if (node.alias === alias && (node.type === "SERIAL" || node.type === "MOVIE" || "averageRating" in node)) return node;
  for (const value of Object.values(node)) {
    if (value && typeof value === "object") {
      const hit = findElement(value, alias, depth + 1);
      if (hit) return hit;
    }
  }
  return null;
}

async function cached({ env, ctx, fresh }, key, ttl, load) {
  const stored = await env.DOCUMENTS.get(key, { type: "json" });
  if (!fresh && stored && Date.now() - stored.fetchedAt < ttl * 1000) return stored.value;
  try {
    const value = await load();
    const write = env.DOCUMENTS.put(key, JSON.stringify({ fetchedAt: Date.now(), value }));
    if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
    return value;
  } catch (error) {
    return stored?.value ?? { alias: null, error: String(error?.message || error).slice(0, 200) };
  }
}

export const OKKO_HOSTS = ["okko.tv", "api.okko.tv", "static.okko.tv"];

export async function handleOkkoProbe(url, env) {
  let target;
  try { target = new URL(url.searchParams.get("u") || "https://okko.tv/serial/metod-freyda"); } catch {
    return json({ error: "bad_url" }, 400);
  }
  if (target.protocol !== "https:" || !OKKO_HOSTS.includes(target.hostname) || !RU_HOSTS.has(target.hostname)) {
    return json({ error: "host_not_allowed" }, 400);
  }
  if (!hasRuProxy(env)) return json({ error: "no_ru_proxy" }, 503);
  const grep = url.searchParams.get("grep");
  const from = Number(url.searchParams.get("from")) || 0;
  // ?via=N: only the N-th proxy of RU_PROXY (0-based), to see which exits a site lets in.
  const via = url.searchParams.get("via");
  const proxies = ruProxies(env);
  const useEnv = via != null && proxies[Number(via)] ? { ...env, RU_PROXY: proxies[Number(via)] } : env;
  try {
    const response = await ruFetch(useEnv, target.href, { headers: { Accept: "text/html,application/json,*/*" } });
    const text = await response.text();
    const out = { proxies: proxies.length, status: response.status, bytes: text.length,
                  headers: Object.fromEntries([...response.headers].filter(([k]) => !/cookie/i.test(k))) };
    if (grep) {
      const re = new RegExp(grep, "g");
      const ctx = Math.min(Number(url.searchParams.get("ctx")) || 200, 3000);
      out.hits = [...text.matchAll(re)].slice(0, 40).map((m) => text.slice(Math.max(0, m.index - ctx), m.index + ctx));
    } else {
      out.body = text.slice(from, from + 6000);
      out.scripts = [...text.matchAll(/<script[^>]+src="([^"]+)"/g)].map((m) => m[1]).slice(0, 40);
    }
    return json(out, 200);
  } catch (error) {
    return json({ error: String(error?.message || error).slice(0, 300) }, 502);
  }
}

function json(body, status) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
}
