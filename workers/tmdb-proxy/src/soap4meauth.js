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
const PROBE_KEY = "soap4me:probe";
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
  const variants = [
    ["login-token+cookie", token, jar],
    ["login-token", token, null],
    ["anon-token+cookie", anonymous, jar],
    ["cookie-only", null, jar],
  ];
  for (const path of ["auth/check/", "soap/my/", "comments/1/1/1/", "episodes/1/"]) {
    for (const [name, t, j] of variants) {
      const r = await soapCall(path, { token: t, jar: j ? new Map(j) : null, fetchImpl }).catch((e) => ({ status: 0, text: e.message }));
      report.tries.push({ path, variant: name, status: r.status, bytes: r.text.length,
                          files: /"files"\s*:\s*\[/.test(r.text), head: mask(r.text.slice(0, 160)) });
    }
  }
  return report;
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body, null, 1), {
    status, headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}
