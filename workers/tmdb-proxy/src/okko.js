/**
 * Okko (okko.tv): its viewers' score, through the Russian proxy (Sasha, 2026-11-29: «окко да
 * давай через русский»). okko.tv answers only Russian addresses (an error page from Dubai).
 *
 * GET /v1/okko/probe?u=https://okko.tv/… — step one: what a public okko.tv page and its
 * scripts ask for, through the proxy. Status, headers and the first bytes; okko hosts only.
 */
import { RU_HOSTS, hasRuProxy, ruFetch } from "./ruproxy.js";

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
  try {
    const response = await ruFetch(env, target.href, { headers: { Accept: "text/html,application/json,*/*" } });
    const text = await response.text();
    const out = { status: response.status, bytes: text.length,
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
