/**
 * soap4.me signed in from the worker, with Sasha's account (secrets SOAP4ME_LOGIN,
 * SOAP4ME_PASSWORD; Sasha 2026-11-29: «надо сохранить на воркере просто»). The TVML app
 * (a-ignatov-parc/tvos-soap4.me) takes an anonymous token from /auth/check/, posts the login
 * with it in X-Api-Token, then uses the token the answer carries; its XHR also keeps cookies.
 *
 * GET /v1/soap4me/probe  which of token / cookie combinations the API accepts: status, size and
 *   the first characters of each answer, tokens and session ids masked. No account data beyond
 *   what a page of comments shows. Kept 5 minutes so it cannot be used to hammer the login.
 */

import { SOAP_API } from "./soap4me.js";

const USER_AGENT = "ATV: soap4atv 1.0";
const TIMEOUT_MS = 10000;
const PROBE_KEY = "soap4me:probe:play";
const PROBE_TTL = 5 * 60 * 1000;

/** One call as the TVML app makes it. `jar` is a Map of cookies, updated from Set-Cookie. */
export async function soapCall(path, { method = "GET", form = null, token = null, jar = null, fetchImpl = fetch } = {}) {
  const headers = { "User-Agent": USER_AGENT, "X-User-Agent": USER_AGENT, Accept: "application/json" };
  if (token) headers["X-Api-Token"] = token;
  if (jar?.size) headers.Cookie = [...jar].map(([k, v]) => `${k}=${v}`).join("; ");
  let body;
  if (form) {
    headers["Content-Type"] = "application/x-www-form-urlencoded";
    body = new URLSearchParams(form).toString();
  }
  const response = await fetchImpl(path.startsWith("http") ? path : `${SOAP_API}/${path}`, {
    method, headers, body, redirect: "manual", signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  if (jar) {
    const cookies = response.headers.getSetCookie?.() || [];
    for (const line of cookies) {
      const [pair] = line.split(";");
      const at = pair.indexOf("=");
      if (at > 0) jar.set(pair.slice(0, at).trim(), pair.slice(at + 1).trim());
    }
  }
  const text = await response.text();
  return { status: response.status, text };
}

/** Signs in; `{ token, anonymous, jar, answer }` or throws with soap4.me's reason. */
export async function soapSignIn(env, fetchImpl = fetch) {
  if (!env.SOAP4ME_LOGIN || !env.SOAP4ME_PASSWORD) throw new Error("no SOAP4ME_LOGIN / SOAP4ME_PASSWORD");
  const jar = new Map();
  const check = await soapCall("auth/check/", { jar, fetchImpl });
  const anonymous = JSON.parse(check.text || "{}").token || null;
  const login = await soapCall("auth/", { method: "POST", token: anonymous, jar, fetchImpl,
    form: { login: env.SOAP4ME_LOGIN, password: env.SOAP4ME_PASSWORD } });
  let answer = {};
  try { answer = JSON.parse(login.text); } catch { /* not JSON */ }
  if (!answer.ok) throw new Error(`login ${login.status}: ${answer.msg || login.text.slice(0, 80)}`);
  return { token: answer.token || anonymous, anonymous, jar, answer };
}

const SESSION_KEY = "soap4me:session";
const SESSION_TTL = 7 * 86400 * 1000;

/**
 * The worker's signed-in session `{ token, cookies }`, kept in KV a week (never answered to
 * anyone); signs in again when missing, old, or `renew`.
 */
export async function soapSession(env, { renew = false, fetchImpl = fetch } = {}) {
  if (!renew) {
    const stored = await env.DOCUMENTS?.get(SESSION_KEY, { type: "json" }).catch(() => null);
    if (stored?.token && Date.now() - stored.at < SESSION_TTL) return stored;
  }
  const { token, jar } = await soapSignIn(env, fetchImpl);
  const session = { token, cookies: Object.fromEntries(jar), at: Date.now() };
  await env.DOCUMENTS?.put(SESSION_KEY, JSON.stringify(session)).catch(() => null);
  return session;
}

/** A call with the session (login token AND PHPSESSID, both needed); one re-sign-in on 401. */
export async function soapAuthed(env, path, { method = "GET", form = null, fetchImpl = fetch } = {}) {
  for (const renew of [false, true]) {
    const session = await soapSession(env, { renew, fetchImpl });
    const jar = new Map(Object.entries(session.cookies || {}));
    const r = await soapCall(path, { method, form, token: session.token, jar, fetchImpl });
    if (r.status !== 401) return { ...r, token: session.token };
  }
  return { status: 401, text: "" };
}

/** `/comments/{sid}/{s}/{e}/` → top-level-first comments; ids, dates and ratings as numbers. */
export function compactComments(raw) {
  const list = Array.isArray(raw) ? raw : [];
  return list.map((c) => ({
    id: Number(c.cid) || null,
    parent: Number(c.parent) || null,
    date: Number(c.date) ? new Date(Number(c.date) * 1000).toISOString() : null,
    text: String(c.text || "").trim(),
    rating: Number(c.rating) || 0,
    user: c.login ? String(c.login) : null,
  })).filter((c) => c.text);
}

export async function handleSoap4meProbe(env, ctx) {
  const stored = await env.DOCUMENTS?.get(PROBE_KEY, { type: "json" }).catch(() => null);
  if (stored && Date.now() - stored.at < PROBE_TTL) return json(stored.report);
  let report;
  try {
    report = await soapProbe(env);
  } catch (error) {
    report = { error: error?.message || String(error) };
  }
  const write = env.DOCUMENTS?.put(PROBE_KEY, JSON.stringify({ at: Date.now(), report }));
  if (write) { if (ctx?.waitUntil) ctx.waitUntil(write); else await write; }
  return json(report);
}

export async function soapProbe(env, fetchImpl = fetch) {
  const { token, anonymous, jar, answer } = await soapSignIn(env, fetchImpl);
  const secrets = [token, anonymous, answer.sid, ...jar.values(), env.SOAP4ME_PASSWORD].filter((s) => s && s.length > 3);
  const mask = (text) => secrets.reduce((t, s) => t.split(s).join("•••"), String(text || ""))
    .replace(/[0-9a-f]{24,}/gi, "•••");
  const report = {
    login: { keys: Object.keys(answer).sort(), till: answer.till ?? null, tokenIsAnonymous: token === anonymous,
             cookies: [...jar.keys()] },
    tries: [],
  };
  // Known (2026-11-29): only the login token AND the PHPSESSID cookie together reach
  // comments and episode files. Now one stream: House S01E01, the best file.
  const episodes = await soapCall("episodes/1/", { token, jar: new Map(jar), fetchImpl });
  const list = JSON.parse(episodes.text || "{}").episodes || [];
  const first = list.find((e) => String(e.season) === "1" && String(e.episode) === "1");
  const files = first?.files || [];
  report.fileKeys = files[0] ? Object.keys(files[0]).sort() : [];
  report.files = files.map((f) => ({ ...f, hash: f.hash ? "•••" : null }));
  report.episodeKeys = first ? Object.keys(first).sort() : [];
  const best = [...files].sort((a, b) => Number(a.quality) - Number(b.quality) || Number(a.translate) - Number(b.translate)).pop();
  if (best) {
    const hash = await md5(`${token}${best.eid}1${best.hash}`);
    const play = await soapCall(`play/episode/${best.eid}/`, { method: "POST", token, jar: new Map(jar), fetchImpl,
                                                               form: { eid: String(best.eid), hash } });
    report.play = { status: play.status, head: mask(play.text.slice(0, 600)) };
    let stream = null;
    try { stream = JSON.parse(play.text).stream || null; } catch { /* not JSON */ }
    if (stream) {
      // The link itself, unmasked, so the Mac can check whether it plays from another address.
      report.stream = stream;
      const head = await fetchImpl(stream, { method: "HEAD", redirect: "manual", signal: AbortSignal.timeout(TIMEOUT_MS) })
        .catch((e) => ({ status: 0, headers: new Headers(), error: e.message }));
      report.streamFromWorker = { status: head.status, type: head.headers.get("content-type"),
                                  length: head.headers.get("content-length"), location: head.headers.get("location") };
    }
  }
  return report;
}

/** MD5 hex (Cloudflare's crypto.subtle has MD5; standard WebCrypto does not). */
export async function md5(text) {
  const digest = await crypto.subtle.digest("MD5", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body, null, 1), {
    status, headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}
