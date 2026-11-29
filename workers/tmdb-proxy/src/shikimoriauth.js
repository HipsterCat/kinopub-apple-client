/**
 * Signing in to Shikimori from a TV (Sasha, 2026-11-29). Shikimori's OAuth has no device
 * code, and its token call needs the app's secret, which must not ship in the app. So the
 * worker plays the device-code part:
 *
 *   POST /oauth/shikimori/pin            → { code, url, expires_in }   (a 6-letter code)
 *   GET  /oauth/shikimori/go/{code}      → 302 to shikimori.io/oauth/authorize, state = code
 *   GET  /oauth/shikimori?code=&state=   ← Shikimori's redirect: the code is exchanged for
 *                                          tokens (secret here), kept under the pin 10 min
 *   GET  /oauth/shikimori/pin/{code}     → 202 waiting · 200 tokens (once) · 404 gone
 *   POST /oauth/shikimori/refresh        { refresh_token } → new tokens
 *
 * The TV shows the code and the /go/ link (and its QR); the viewer opens it on a phone.
 * Secrets: SHIKIMORI_CLIENT_ID, SHIKIMORI_CLIENT_SECRET. The redirect URI
 * `{origin}/oauth/shikimori` must be listed in the Piratic app on shikimori.io.
 * Shikimori wants `User-Agent: Piratic` on every call.
 */

const AUTHORIZE = "https://shikimori.io/oauth/authorize";
const TOKEN = "https://shikimori.io/oauth/token";
const USER_AGENT = "Piratic";
const PIN_TTL = 600;
const SCOPE = "user_rates";
// No 0/O, 1/I/L: read off a TV and typed on a phone.
const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

export function isShikimoriAuthPath(pathname) {
  return pathname === "/oauth/shikimori" || pathname.startsWith("/oauth/shikimori/");
}

export async function handleShikimoriAuth(request, env) {
  const url = new URL(request.url);
  const path = url.pathname;
  if (!env.SHIKIMORI_CLIENT_ID || !env.SHIKIMORI_CLIENT_SECRET) {
    return json({ error: "not_configured", hint: "wrangler secret put SHIKIMORI_CLIENT_ID / SHIKIMORI_CLIENT_SECRET" }, 503);
  }
  const redirect = `${url.origin}/oauth/shikimori`;

  if (path === "/oauth/shikimori/pin" && request.method === "POST") {
    const code = newCode();
    await env.DOCUMENTS.put(pinKey(code), JSON.stringify({ state: "pending", at: Date.now() }), { expirationTtl: PIN_TTL });
    return json({ code, url: `${url.origin}/oauth/shikimori/go/${code}`, expires_in: PIN_TTL }, 200);
  }

  const go = path.match(/^\/oauth\/shikimori\/go\/([A-Z0-9]{6})$/i);
  if (go) {
    const code = go[1].toUpperCase();
    if (!(await env.DOCUMENTS.get(pinKey(code)))) return page("Код устарел. Получите новый на телевизоре.", 404);
    return Response.redirect(authorizeURL(env.SHIKIMORI_CLIENT_ID, redirect, code), 302);
  }

  const poll = path.match(/^\/oauth\/shikimori\/pin\/([A-Z0-9]{6})$/i);
  if (poll) {
    const key = pinKey(poll[1].toUpperCase());
    const entry = await env.DOCUMENTS.get(key, { type: "json" });
    if (!entry) return json({ error: "expired" }, 404);
    if (entry.state === "failed") return json({ error: "failed", detail: entry.detail || null }, 400);
    if (entry.state !== "done") return json({ state: "pending" }, 202);
    await env.DOCUMENTS.delete(key);
    return json(entry.tokens, 200);
  }

  if (path === "/oauth/shikimori" && request.method === "GET") {
    const state = (url.searchParams.get("state") || "").toUpperCase();
    const authCode = url.searchParams.get("code");
    const key = pinKey(state);
    if (!/^[A-Z0-9]{6}$/.test(state) || !(await env.DOCUMENTS.get(key))) {
      return page("Код устарел. Получите новый на телевизоре.", 404);
    }
    if (!authCode) {
      await env.DOCUMENTS.put(key, JSON.stringify({ state: "failed", detail: url.searchParams.get("error") || "denied" }),
                              { expirationTtl: PIN_TTL });
      return page("Вход отменён.", 400);
    }
    const result = await tokenCall(env, { grant_type: "authorization_code", code: authCode, redirect_uri: redirect });
    if (!result.ok) {
      await env.DOCUMENTS.put(key, JSON.stringify({ state: "failed", detail: result.detail }), { expirationTtl: PIN_TTL });
      return page("Shikimori не выдал доступ. Попробуйте ещё раз.", 502);
    }
    await env.DOCUMENTS.put(key, JSON.stringify({ state: "done", tokens: result.tokens }), { expirationTtl: PIN_TTL });
    return page("Готово. Вернитесь к телевизору.", 200);
  }

  if (path === "/oauth/shikimori/refresh" && request.method === "POST") {
    const body = await request.json().catch(() => null);
    if (!body?.refresh_token) return json({ error: "bad_request" }, 400);
    const result = await tokenCall(env, { grant_type: "refresh_token", refresh_token: String(body.refresh_token) });
    return result.ok ? json(result.tokens, 200) : json({ error: "refused", detail: result.detail }, result.status === 401 ? 401 : 502);
  }

  return json({ error: "not_found" }, 404);
}

export function authorizeURL(clientID, redirect, state) {
  const query = new URLSearchParams({ client_id: clientID, redirect_uri: redirect, response_type: "code", scope: SCOPE, state });
  return `${AUTHORIZE}?${query}`;
}

async function tokenCall(env, fields) {
  const form = new URLSearchParams({ ...fields, client_id: env.SHIKIMORI_CLIENT_ID, client_secret: env.SHIKIMORI_CLIENT_SECRET });
  let response;
  try {
    response = await fetch(TOKEN, {
      method: "POST",
      headers: { "User-Agent": USER_AGENT, "Content-Type": "application/x-www-form-urlencoded", Accept: "application/json" },
      body: form.toString(),
      signal: AbortSignal.timeout(10000),
    });
  } catch (error) {
    return { ok: false, status: 0, detail: String(error?.message || error).slice(0, 200) };
  }
  const text = await response.text();
  if (!response.ok) return { ok: false, status: response.status, detail: `HTTP ${response.status}: ${text.slice(0, 160)}` };
  try {
    const t = JSON.parse(text);
    if (!t.access_token) return { ok: false, status: 502, detail: "no access_token" };
    return {
      ok: true,
      tokens: { access_token: t.access_token, refresh_token: t.refresh_token || null,
                expires_in: t.expires_in || 86400, created_at: t.created_at || Math.floor(Date.now() / 1000), scope: t.scope || SCOPE },
    };
  } catch {
    return { ok: false, status: 502, detail: "not json" };
  }
}

function newCode() {
  const bytes = crypto.getRandomValues(new Uint8Array(6));
  return [...bytes].map((b) => ALPHABET[b % ALPHABET.length]).join("");
}

const pinKey = (code) => `oauth:shikimori:${code}`;

function json(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", "Access-Control-Allow-Origin": "*" },
  });
}

function page(message, status) {
  const html = `<!doctype html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Piratic · Shikimori</title><style>body{font:20px -apple-system,system-ui,sans-serif;display:grid;place-items:center;min-height:90vh;margin:0 16px;text-align:center;background:#fff;color:#111}@media(prefers-color-scheme:dark){body{background:#000;color:#eee}}</style></head><body><p>${message}</p></body></html>`;
  return new Response(html, { status, headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
}
