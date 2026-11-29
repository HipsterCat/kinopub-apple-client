/**
 * soap4.me signed in from the worker, with Sasha's account (secrets SOAP4ME_LOGIN,
 * SOAP4ME_PASSWORD; Sasha 2026-11-29: «надо сохранить на воркере просто»). The TVML app
 * (a-ignatov-parc/tvos-soap4.me) takes an anonymous token from /auth/check/, posts the login
 * with it in X-Api-Token, then uses the token the answer carries; its XHR also keeps cookies.
 *
 * Playback (`soapPlay`) and progress (`soapProgress`) are answered only to the owner's devices:
 * `Authorization: Bearer ADMIN_TOKEN`, since it is Sasha's paid account.
 */

import { SOAP_API } from "./soap4me.js";

const USER_AGENT = "ATV: soap4atv 1.0";
const TIMEOUT_MS = 10000;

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

const QUALITY = { 1: "SD", 2: "HD", 3: "Full HD", 4: "4K" };
const TRANSLATE = { 1: "original", 2: "subtitles", 3: "voice+subtitles", 4: "voice" };

/** One episode's files as the signed-in list carries them: no hashes, labels for the picker. */
export function compactFiles(files) {
  return (Array.isArray(files) ? files : []).map((f) => ({
    eid: Number(f.eid) || null,
    quality: Number(f.quality) || 0,
    qualityName: QUALITY[Number(f.quality)] || null,
    translate: Number(f.translate) || 0,
    translateKind: TRANSLATE[Number(f.translate)] || null,
  })).filter((f) => f.eid)
    .sort((a, b) => b.quality - a.quality || b.translate - a.translate);
}

/**
 * The stream of one episode (`eid`, else the best: highest quality, then Russian voice),
 * POST /play/episode/{eid}/ with hash = md5(token + eid + sid + file hash) as the TVML app
 * computes it (a-ignatov-parc/tvos-soap4.me, src/request/soap.js). The link is a progressive
 * MP4 (storage → 302 → cdn), not bound to the worker's address (checked from the Mac, 2026-11-29).
 */
export async function soapPlay(env, { sid, season, episode, eid = null }, fetchImpl = fetch) {
  for (const renew of [false, true]) {
    const session = await soapSession(env, { renew, fetchImpl });
    const jar = () => new Map(Object.entries(session.cookies || {}));
    const list = await soapCall(`episodes/${sid}/`, { token: session.token, jar: jar(), fetchImpl });
    if (list.status === 401) continue;
    if (list.status === 404) return null;
    if (list.status !== 200) throw new Error(`soap4me episodes ${list.status}`);
    const raw = JSON.parse(list.text || "{}");
    const row = (raw.episodes || []).find((e) => Number(e.season) === season && Number(e.episode) === episode);
    if (!row) return null;
    const files = Array.isArray(row.files) ? row.files : [];
    const listed = compactFiles(files);
    const chosen = eid ? listed.find((f) => f.eid === eid) : listed[0];
    if (!chosen) return { sid, season, episode, files: listed, stream: null };
    const file = files.find((f) => Number(f.eid) === chosen.eid);
    const hash = await md5(`${session.token}${chosen.eid}${sid}${file.hash}`);
    const play = await soapCall(`play/episode/${chosen.eid}/`, { method: "POST", token: session.token, jar: jar(), fetchImpl,
                                                                 form: { eid: String(chosen.eid), hash } });
    if (play.status === 401) continue;
    let answer = {};
    try { answer = JSON.parse(play.text); } catch { /* not JSON */ }
    if (!answer.stream) throw new Error(`soap4me play ${play.status}: ${answer.msg || play.text.slice(0, 80)}`);
    const subs = answer.subs && typeof answer.subs === "object" ? answer.subs : {};
    return {
      sid, season, episode, eid: chosen.eid, files: listed,
      stream: String(answer.stream),
      subtitles: Object.entries(subs).filter(([k, v]) => k !== "available" && typeof v === "string" && v.startsWith("http"))
        .map(([language, url]) => ({ language, url })),
      startFrom: Number(answer.start_from) || 0,
      title: row.title_ru || row.title_en || null,
    };
  }
  throw new Error("soap4me play 401");
}

/**
 * Where the account stopped in `eid` (POST /play/episode/{eid}/savets/ {eid, time}, whole
 * seconds), and with `watched` the episode marked seen (POST /episodes/watch/{sid}/{s}/{e}/),
 * as the TVML app saves them (src/request/soap.js saveElapsedTime, markEpisodeAsWatched).
 */
export async function soapProgress(env, { sid, season, episode, eid, time, watched = false }, fetchImpl = fetch) {
  const saved = await soapAuthed(env, `play/episode/${eid}/savets/`, { method: "POST", fetchImpl,
                                                                   form: { eid: String(eid), time: String(Math.floor(time)) } });
  if (saved.status !== 200) throw new Error(`soap4me savets ${saved.status}`);
  let marked = null;
  if (watched) {
    const r = await soapAuthed(env, `episodes/watch/${sid}/${season}/${episode}/`, { method: "POST", fetchImpl });
    marked = r.status === 200;
  }
  return { ok: true, eid, time: Math.floor(time), watched: marked };
}

/** MD5 hex: Cloudflare's crypto.subtle has MD5; elsewhere (node tests) a plain RFC 1321 one. */
export async function md5(text) {
  const bytes = new TextEncoder().encode(text);
  try {
    const digest = await crypto.subtle.digest("MD5", bytes);
    return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
  } catch {
    return md5js(bytes);
  }
}

const S = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
const K = Array.from({ length: 64 }, (_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 2 ** 32) >>> 0);

function md5js(bytes) {
  const length = ((bytes.length + 8) >>> 6) + 1 << 6;
  const data = new Uint8Array(length);
  data.set(bytes);
  data[bytes.length] = 0x80;
  const view = new DataView(data.buffer);
  view.setUint32(length - 8, (bytes.length * 8) >>> 0, true);
  view.setUint32(length - 4, Math.floor(bytes.length / 0x20000000), true);
  let a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  for (let off = 0; off < length; off += 64) {
    let a = a0, b = b0, c = c0, d = d0;
    for (let i = 0; i < 64; i++) {
      let f, g;
      if (i < 16) { f = (b & c) | (~b & d); g = i; }
      else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) % 16; }
      else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) % 16; }
      else { f = c ^ (b | ~d); g = (7 * i) % 16; }
      const s = S[(i >> 4) * 4 + (i % 4)];
      const sum = (a + f + K[i] + view.getUint32(off + g * 4, true)) >>> 0;
      a = d; d = c; c = b;
      b = (b + ((sum << s) | (sum >>> (32 - s)))) >>> 0;
    }
    a0 = (a0 + a) >>> 0; b0 = (b0 + b) >>> 0; c0 = (c0 + c) >>> 0; d0 = (d0 + d) >>> 0;
  }
  const out = new DataView(new ArrayBuffer(16));
  [a0, b0, c0, d0].forEach((v, i) => out.setUint32(i * 4, v, true));
  return [...new Uint8Array(out.buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
