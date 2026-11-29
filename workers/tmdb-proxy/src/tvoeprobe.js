/**
 * GET /v1/tvoe/probe[?fresh=1] — a fixed set of looks at tvoe.live through the Russian proxy,
 * to learn how the site opens a title by its id (Sasha, 2026-11-29: «Надо найти или
 * разобраться как это делают они»). No caller-chosen URL: it is not a proxy. One request at a
 * time with a pause (Qrator bans bursts); the answer is kept an hour.
 *
 * `?check=1`: each proxy separately, to a neutral site and to tvoe.live.
 * `?only=1`: just the first page, to see whether the tunnel works at all. The probes stop at
 * the first tunnel error (every later one would wait out the same timeout).
 *
 * Test title «Фонари»: _id 6a0c350f1910d721c17d77dd, page /p/fonari.
 */
import { hasRuProxy, ruCheck, ruFetch } from "./ruproxy.js";

const ID = "6a0c350f1910d721c17d77dd";
const SLUG = "fonari";
const SITE = "https://tvoe.live";
const API = "https://api.tvoe.live";
const KEY = "tvoe:probe";
const PAUSE_MS = 1200;

export async function handleTvoeProbe(url, env, ctx) {
  if (!hasRuProxy(env)) return json({ error: "not_configured", hint: "secret RU_PROXY" }, 503);
  // `?check=1`: every proxy on its own, to ifconfig.me and to tvoe.live's front page.
  if (url.searchParams.get("check") === "1") {
    // The catalog API straight from Cloudflare, no proxy: is it geo-blocked like the site?
    const direct = await fetch(`${API}/movies?limit=1`, { headers: { accept: "application/json" } })
      .then(async (r) => ({ status: r.status, body: (await r.text()).slice(0, 300) }))
      .catch((error) => ({ error: String(error?.message || error) }));
    return json({ direct, proxies: await ruCheck(env) }, 200);
  }
  const fresh = url.searchParams.get("fresh") === "1";
  const stored = await env.DOCUMENTS.get(KEY, { type: "json" });
  if (!fresh && stored && Date.now() - stored.at < 3600 * 1000) return json(stored.body, 200);

  const out = { at: new Date().toISOString(), probes: [] };
  let broken = false;
  const look = async (target, extract) => {
    if (broken) return "";
    try {
      const response = await ruFetch(env, target);
      const text = await response.text();
      const row = { url: target, status: response.status, location: response.headers.get("location"),
                    type: response.headers.get("content-type"), bytes: text.length };
      if (extract) Object.assign(row, extract(text));
      out.probes.push(row);
      await new Promise((r) => setTimeout(r, PAUSE_MS));
      return text;
    } catch (error) {
      out.probes.push({ url: target, error: String(error?.message || error) });
      broken = true;
      return "";
    }
  };

  const page = await look(`${SITE}/p/${SLUG}`, (html) => ({
    buildId: html.match(/"buildId":"([^"]+)"/)?.[1] || null,
    canonical: html.match(/<link[^>]+rel="canonical"[^>]+href="([^"]+)"/)?.[1] || null,
    ogUrl: html.match(/property="og:url"[^>]+content="([^"]+)"/)?.[1] || null,
    itunes: html.match(/name="apple-itunes-app"[^>]+content="([^"]+)"/)?.[1] || null,
    scripts: [...html.matchAll(/<script[^>]+src="([^"]+)"/g)].map((m) => m[1]).slice(0, 40),
  }));
  const buildId = page.match(/"buildId":"([^"]+)"/)?.[1];
  if (url.searchParams.get("only") === "1") return json(out, 200);

  for (const path of [`/p/${ID}`, `/movie/${ID}`, `/film/${ID}`, `/watch/${ID}`, `/video/${ID}`, `/m/${ID}`]) {
    await look(`${SITE}${path}`);
  }
  await look(`${SITE}/.well-known/apple-app-site-association`, (text) => ({ body: text.slice(0, 4000) }));

  if (buildId) {
    const manifest = await look(`${SITE}/_next/static/${buildId}/_buildManifest.js`, (text) => ({ body: text.slice(0, 12000) }));
    const chunks = [...new Set([...manifest.matchAll(/"(static\/chunks\/pages\/[^"]+\.js)"/g)].map((m) => m[1]))]
      .filter((c) => /pages\/(p\/|_app|index)/.test(c)).slice(0, 4);
    for (const chunk of chunks) {
      await look(`${SITE}/_next/${chunk}`, (js) => ({ snippets: snippets(js) }));
    }
  }

  for (const path of [`/v2/movies/${ID}`, `/movies/${ID}`, `/v2/movie/${ID}`, `/movie/${ID}`, `/v2/catalog/${ID}`,
                      `/content/${ID}`, `/v2/content/${ID}`, `/v2/movies?ids=${ID}`]) {
    await look(`${API}${path}`, (text) => ({ body: text.slice(0, 600) }));
  }

  if (broken) return json(out, 502);
  const write = env.DOCUMENTS.put(KEY, JSON.stringify({ at: Date.now(), body: out }));
  if (ctx?.waitUntil) ctx.waitUntil(write); else await write;
  return json(out, 200);
}

/** Where the code builds links or asks for a title: ±160 characters around each hint. */
export function snippets(js) {
  const found = [];
  for (const hint of [/"\/p\/"/g, /\/p\/\$\{/g, /similarItems/g, /\.url\b/g, /_id/g, /api\.tvoe/g, /\/v2\//g]) {
    for (const match of js.matchAll(hint)) {
      found.push(js.slice(Math.max(0, match.index - 160), match.index + 160));
      if (found.length >= 30) return found;
    }
  }
  return found;
}

function json(body, status) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}
