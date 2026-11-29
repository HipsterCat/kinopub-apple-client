/**
 * kino.pub catalogue into D1, polled by the worker (Sasha 2026-11-29: «надо добавить наш
 * кф клиент туда как-то чтобы беспалевно опрашивать периодически»).
 *
 * The worker is its own device on the account. It never borrows the app's token:
 * kino.pub rotates the refresh token on every refresh, so two holders of one session
 * sign each other out (see Piratic/Services/Authorization/AuthorizationServiceImpl.swift).
 * Activation is the same device-code flow the Apple TV uses:
 *
 *   POST /admin/kinopub/session/activate   → { user_code, verification_uri }; Sasha types the
 *                                            code at kino.pub/device. The next status call or
 *                                            scheduled run picks the token up. With secrets
 *                                            KINOPUB_LOGIN / KINOPUB_PASSWORD the worker enters
 *                                            the code on the site itself (src/kinopubweb.js), and
 *                                            a run with no live session does so too, at most
 *                                            once in 12 h.
 *   POST /admin/kinopub/session            → state (never the token itself), last run, progress
 *   POST /admin/kinopub/poll               → one run now (ignores quiet hours and the dice)
 *   POST /admin/kinopub/session/forget     → drops the stored session
 *
 * Token: worker_state `kinopub:token` in D1 (not KV: refresh writes, KV daily cap). It is
 * refreshed a few hours before it expires, or on a 401, under a short D1 lock; the new pair
 * is written before anything else. A refused refresh marks the session dead and polling
 * stops until the next activation; a 5xx or timeout keeps it.
 *
 * Polling, per type (movie, serial, …), `GET /v1/items?type=…&sort=-updated&perpage=50&page=N`
 * from page 1 down, a few pages a run, until a page reaches an item not newer than the
 * previous pass's newest `updated_at`. The first pass goes back to KINOPUB_SINCE (default
 * 2026-10-20: older titles are already in D1 from the Mac's snapshot), a few pages per type.
 * Items moving to the front mid-pass only push others back (re-read, never skipped).
 *
 * Discreet: a realistic client (form/query shape of the app, its user agent), 2 pages a
 * run at most with a few seconds between them, a daily cap, about one run in four skipped
 * at random, and nothing at night in Sasha's time zone. A low rate-limit headroom or a 429
 * ends the run.
 *
 *   kinopub_item   one row per kino.pub id: listing fields + the listing JSON untouched
 *   title / title_key / title_score   kino.pub, IMDb, Kinopoisk ids; kino.pub's own score
 *   kp_fetch       a new Kinopoisk id is queued for src/kinopoisk.js (state `queued`)
 */

import { ensureSchema, readState, writeState } from "./kinopoisk.js";
import { kindOf, linkTitles } from "./titles.js";
import { confirmDeviceCode } from "./kinopubweb.js";

const API = "https://api.service-kp.com";
// Public device-auth client every kino.pub client uses (already in Piratic/Info.plist and
// tools/kinopub-snapshot/snapshot.py). Overridable with KINOPUB_CLIENT_ID / _SECRET.
const CLIENT_ID = "xbmc";
const CLIENT_SECRET = "cgg3gtifu46urtfp2zp1nqtba0k2ezxh";
const USER_AGENT = "Piratic/1 CFNetwork/3860.100.1 Darwin/25.1.0";
const DEVICE = { title: "Mac mini", hardware: "Mac (Macmini9,1, Apple M1)", software: "macOS 26.1" };

export const TYPES = ["movie", "serial", "docuserial", "documovie", "concert", "tvshow", "3D"];
export const PER_PAGE = 50;
export const PAGES_PER_RUN = 2;
export const DAILY_REQUESTS = 150;
const SKIP_CHANCE = 0.25;
// Quiet hours, local time (Sasha is in Dubai, UTC+4): 01:00–08:00.
const UTC_OFFSET_HOURS = 4;
const QUIET_FROM = 1;
const QUIET_TO = 8;
// The full catalogue is already in D1 (c2_card, from the Mac's snapshot of 2026-10-23):
// the first pass only goes back to here. KINOPUB_SINCE = ISO date, or "all" for a full walk.
const SINCE = "2026-10-20";
const REFRESH_AHEAD_MS = 6 * 3600 * 1000;
const RATE_LIMIT_FLOOR = 15;
const TIMEOUT_MS = 15000;

const TOKEN_KEY = "kinopub:token";
const DEVICE_KEY = "kinopub:device";
const LOCK_KEY = "kinopub:lock";
const TYPE_CURSOR_KEY = "kinopub:type";
const LAST_RUN_KEY = "kinopub:last_run";
const progressKey = (type) => `kinopub:pass:${type}`;
const dayKey = (time) => `kinopub:requests:${new Date(time).toISOString().slice(0, 10)}`;

export const KINOPUB_SCHEMA = [
  `CREATE TABLE IF NOT EXISTS kinopub_item (
     id INTEGER PRIMARY KEY,
     type TEXT,
     subtype TEXT,
     title TEXT,
     year INTEGER,
     imdb_id TEXT,
     kinopoisk_id INTEGER,
     rating_percentage REAL,
     rating_votes INTEGER,
     finished INTEGER,
     created_at INTEGER,
     updated_at INTEGER,
     raw TEXT,
     first_seen TEXT NOT NULL,
     last_changed TEXT NOT NULL
   )`,
];

const nowISO = () => new Date().toISOString();
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export class KinopubAuthError extends Error {
  constructor(message) { super(message); this.name = "KinopubAuthError"; }
}

class RateLimited extends Error {
  constructor(message) { super(message); this.name = "RateLimited"; }
}

function base(env) { return (env.KINOPUB_API_BASE || API).replace(/\/$/, ""); }
function client(env) {
  return { client_id: env.KINOPUB_CLIENT_ID || CLIENT_ID, client_secret: env.KINOPUB_CLIENT_SECRET || CLIENT_SECRET };
}
function headers(env, extra = {}) {
  return { "User-Agent": env.KINOPUB_USER_AGENT || USER_AGENT, Accept: "application/json", ...extra };
}

async function ready(db) {
  await ensureSchema(db);
  await db.batch(KINOPUB_SCHEMA.map((sql) => db.prepare(sql)));
}

async function readJSON(db, key) {
  const raw = await readState(db, key);
  if (!raw) return null;
  try { return JSON.parse(raw); } catch { return null; }
}

/** The stored session, or null. */
export async function readToken(db) { return readJSON(db, TOKEN_KEY); }

async function storeToken(db, answer, previous = null) {
  const token = {
    access_token: answer.access_token,
    refresh_token: answer.refresh_token || previous?.refresh_token || null,
    expires_at: new Date(Date.now() + (Number(answer.expires_in) || 86400) * 1000).toISOString(),
    refreshed_at: nowISO(),
    activated_at: previous?.activated_at || nowISO(),
    notified: previous?.notified || false,
  };
  // The old refresh token is gone the moment kino.pub answered: this write must land.
  let lastError = null;
  for (let attempt = 0; attempt < 3; attempt++) {
    try { await writeState(db, TOKEN_KEY, JSON.stringify(token)); return token; } catch (error) { lastError = error; }
  }
  throw lastError;
}

// ── device activation ─────────────────────────────────────────────────────────

async function oauthDevice(env, params) {
  const query = new URLSearchParams({ ...params, ...client(env) });
  const response = await fetch(`${base(env)}/oauth2/device?${query}`, {
    method: "POST", headers: headers(env), signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  const body = await response.json().catch(() => ({}));
  return { status: response.status, body };
}

/** Starts the device-code flow. The code is kept in D1 until it expires. */
export async function startActivation(env, device = {}, options = {}) {
  const db = env.CATALOG;
  await ready(db);
  const { status, body } = await oauthDevice(env, { grant_type: "device_code" });
  if (status !== 200 || !body.code) return { ok: false, status, error: body.error || "device_code" };
  const pending = {
    code: body.code, user_code: body.user_code, verification_uri: body.verification_uri,
    interval: Number(body.interval) || 5, device: { ...DEVICE, ...pickDevice(device) },
  };
  await writeState(db, DEVICE_KEY, JSON.stringify(pending), Number(body.expires_in) || 600);
  const out = { ok: true, user_code: body.user_code, verification_uri: body.verification_uri, expires_in: body.expires_in };
  // With KINOPUB_LOGIN / KINOPUB_PASSWORD the worker types the code on the site itself.
  if (env.KINOPUB_LOGIN && env.KINOPUB_PASSWORD && options.confirm !== false) {
    const site = await (options.confirmImpl || confirmDeviceCode)(env, body.user_code);
    out.site = site;
    if (site.ok) {
      for (let attempt = 0; attempt < 3; attempt++) {
        await (options.pause || sleep)(pending.interval * 1000);
        const result = await finishActivation(env);
        out.activation = result.state;
        if (result.state !== "pending") break;
      }
    }
  }
  return out;
}

// Automatic sign-in when there is no live session: at most once in AUTO_RETRY_HOURS, so a
// refused password is not tried over and over (that is what gets an account noticed).
const AUTO_KEY = "kinopub:auto";
const AUTO_RETRY_HOURS = 12;

async function autoActivate(env, options = {}) {
  const db = env.CATALOG;
  if (!env.KINOPUB_LOGIN || !env.KINOPUB_PASSWORD) return null;
  if (await readState(db, AUTO_KEY)) return null;
  if (await readJSON(db, DEVICE_KEY)) return null; // a code is waiting already
  await writeState(db, AUTO_KEY, nowISO(), AUTO_RETRY_HOURS * 3600);
  const result = await startActivation(env, {}, options);
  return {
    auto: result.activation || (result.ok ? "code issued" : result.error),
    steps: result.site?.steps?.map((item) => `${item.step}:${item.status}`).join(" → "),
    ...(result.site?.error ? { site_error: result.site.error } : {}),
  };
}

function pickDevice(device) {
  const out = {};
  for (const name of ["title", "hardware", "software"]) {
    if (typeof device?.[name] === "string" && device[name].trim()) out[name] = device[name].trim().slice(0, 120);
  }
  return out;
}

/** A pending activation: asks once whether the code was entered. */
export async function finishActivation(env) {
  const db = env.CATALOG;
  const pending = await readJSON(db, DEVICE_KEY);
  if (!pending) return { state: "none" };
  const { status, body } = await oauthDevice(env, { grant_type: "device_token", code: pending.code });
  if (status === 200 && body.access_token) {
    const token = await storeToken(db, body);
    await writeState(db, DEVICE_KEY, "", 1);
    await notifyDevice(env, token, pending.device);
    return { state: "activated" };
  }
  if (body.error === "authorization_pending" || body.error === "slow_down" || status === 400) {
    return { state: "pending", user_code: pending.user_code, verification_uri: pending.verification_uri };
  }
  return { state: "failed", status, error: body.error || null };
}

// The device row shows a name instead of "unknown"; same body the app sends.
async function notifyDevice(env, token, device = DEVICE) {
  try {
    const response = await fetch(`${base(env)}/v1/device/notify`, {
      method: "POST",
      headers: headers(env, { Authorization: `Bearer ${token.access_token}`, "Content-Type": "application/x-www-form-urlencoded" }),
      body: new URLSearchParams({ ...DEVICE, ...device }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (response.ok) await writeState(env.CATALOG, TOKEN_KEY, JSON.stringify({ ...token, notified: true }));
  } catch { /* the name is cosmetic */ }
}

// ── refresh ───────────────────────────────────────────────────────────────────

/** One holder at a time: a conditional upsert, then read who holds it. */
async function lock(db, owner, seconds = 60) {
  const now = nowISO();
  const until = new Date(Date.now() + seconds * 1000).toISOString();
  await db.prepare(
    `INSERT INTO worker_state (key, value, expires_at) VALUES (?, ?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value, expires_at = excluded.expires_at
      WHERE worker_state.expires_at IS NULL OR worker_state.expires_at <= ?`,
  ).bind(LOCK_KEY, owner, until, now).run();
  const row = await db.prepare("SELECT value FROM worker_state WHERE key = ?").bind(LOCK_KEY).first();
  return row?.value === owner;
}

async function unlock(db, owner) {
  await db.prepare("DELETE FROM worker_state WHERE key = ? AND value = ?").bind(LOCK_KEY, owner).run().catch(() => {});
}

/**
 * A live token: refreshed when it expires within REFRESH_AHEAD_MS, or when `force`
 * (a 401). `seen` is the access token the caller was refused with.
 */
export async function liveToken(env, { force = false, seen = null } = {}) {
  const db = env.CATALOG;
  let token = await readToken(db);
  if (!token?.access_token || token.dead) return null;
  const due = Date.parse(token.expires_at || 0) - Date.now() < REFRESH_AHEAD_MS;
  if (!force && !due) return token;
  if (force && seen && token.access_token !== seen) return token; // someone refreshed already
  if (!token.refresh_token) return Date.parse(token.expires_at || 0) > Date.now() ? token : null;

  const owner = crypto.randomUUID();
  if (!(await lock(db, owner))) {
    await sleep(3000);
    token = await readToken(db);
    return token?.dead ? null : token;
  }
  try {
    // Re-read under the lock: another run may have rotated it a moment ago.
    const current = await readToken(db);
    if (current?.refresh_token !== token.refresh_token) return current?.dead ? null : current;
    const response = await fetch(`${base(env)}/oauth2/token`, {
      method: "POST",
      headers: headers(env, { "Content-Type": "application/x-www-form-urlencoded" }),
      body: new URLSearchParams({ grant_type: "refresh_token", refresh_token: token.refresh_token, ...client(env) }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    const body = await response.json().catch(() => ({}));
    if (response.ok && body.access_token) return await storeToken(db, body, token);
    if (response.status === 400 || response.status === 401) {
      // kino.pub refused this refresh token: the session is over until the next activation.
      await writeState(db, TOKEN_KEY, JSON.stringify({ dead: true, reason: body.error || `HTTP ${response.status}`, at: nowISO() }));
      throw new KinopubAuthError(body.error || `refresh refused (HTTP ${response.status})`);
    }
    // 5xx, odd answer: keep the session, use the old token while it lasts.
    return Date.parse(token.expires_at) > Date.now() ? token : null;
  } finally {
    await unlock(db, owner);
  }
}

// ── API ───────────────────────────────────────────────────────────────────────

/** GET with the session; one refresh on a 401. Throws RateLimited when told to slow down. */
export async function kinopubGet(env, path, params = {}) {
  let token = await liveToken(env);
  if (!token) throw new KinopubAuthError("no session");
  for (let attempt = 0; attempt < 2; attempt++) {
    const query = new URLSearchParams(params);
    const response = await fetch(`${base(env)}${path}${String(query) ? `?${query}` : ""}`, {
      headers: headers(env, { Authorization: `Bearer ${token.access_token}` }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (response.status === 401 && attempt === 0) {
      token = await liveToken(env, { force: true, seen: token.access_token });
      if (!token) throw new KinopubAuthError("session refused");
      continue;
    }
    if (response.status === 429) throw new RateLimited("HTTP 429");
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const body = await response.json();
    const remaining = Number(response.headers.get("X-Rate-Limit-Remaining"));
    return { body, slowDown: Number.isFinite(remaining) && response.headers.has("X-Rate-Limit-Remaining") && remaining < RATE_LIMIT_FLOOR };
  }
  throw new KinopubAuthError("session refused");
}

// ── items → D1 ────────────────────────────────────────────────────────────────

export function imdbKey(raw) {
  if (raw == null || raw === "" || raw === 0) return null;
  const digits = String(raw).replace(/^tt/i, "");
  return /^\d{1,10}$/.test(digits) && Number(digits) > 0 ? `tt${digits.padStart(7, "0")}` : null;
}

function positive(value) {
  const n = Number(value);
  return Number.isFinite(n) && n > 0 ? n : null;
}

export function itemRow(item) {
  return {
    id: Number(item.id),
    type: item.type || null,
    subtype: item.subtype || null,
    title: typeof item.title === "string" ? item.title.trim() : null,
    year: positive(item.year),
    imdb_id: imdbKey(item.imdb),
    kinopoisk_id: positive(item.kinopoisk),
    rating_percentage: item.rating_percentage == null ? null : Number(item.rating_percentage),
    rating_votes: item.rating_votes == null ? null : Number(item.rating_votes),
    finished: item.finished ? 1 : 0,
    created_at: positive(item.created_at),
    updated_at: positive(item.updated_at),
  };
}

function itemEntry(row) {
  const keys = [{ source: "kinopub", value: String(row.id), method: "kinopub" }];
  if (row.imdb_id) keys.push({ source: "imdb", value: row.imdb_id, method: "kinopub", confidence: 0.9 });
  if (row.kinopoisk_id) keys.push({ source: "kinopoisk", value: String(row.kinopoisk_id), method: "kinopub", confidence: 0.9 });
  // kino.pub's copies of IMDb/Kinopoisk scores lag the live ones (src/ratings.js): only its own.
  const scores = row.rating_percentage != null && row.rating_votes
    ? { kinopub: { value: row.rating_percentage, votes: row.rating_votes } } : {};
  return { kind: kindOf(row.type), keys, scores };
}

/** Stores a listing page. Only new or changed items are written. Returns what changed. */
export async function storeItems(db, items) {
  const rows = items.filter((item) => Number.isInteger(Number(item?.id)) && Number(item.id) > 0)
    .map((item) => ({ row: itemRow(item), raw: JSON.stringify(item) }));
  if (!rows.length) return { changed: 0, added: 0 };
  const ids = rows.map(({ row }) => row.id);
  const { results } = await db.prepare(
    `SELECT id, updated_at, raw FROM kinopub_item WHERE id IN (${ids.map(() => "?").join(",")})`,
  ).bind(...ids).all();
  const known = new Map((results || []).map((row) => [Number(row.id), row]));
  const at = nowISO();
  const changed = rows.filter(({ row, raw }) => {
    const old = known.get(row.id);
    return !old || Number(old.updated_at) !== row.updated_at || old.raw !== raw;
  });
  if (!changed.length) return { changed: 0, added: 0 };
  const statements = changed.map(({ row, raw }) => db.prepare(
    `INSERT INTO kinopub_item (id, type, subtype, title, year, imdb_id, kinopoisk_id, rating_percentage,
       rating_votes, finished, created_at, updated_at, raw, first_seen, last_changed)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET type = excluded.type, subtype = excluded.subtype, title = excluded.title,
       year = excluded.year, imdb_id = excluded.imdb_id, kinopoisk_id = excluded.kinopoisk_id,
       rating_percentage = excluded.rating_percentage, rating_votes = excluded.rating_votes,
       finished = excluded.finished, created_at = excluded.created_at, updated_at = excluded.updated_at,
       raw = excluded.raw, last_changed = excluded.last_changed`,
  ).bind(row.id, row.type, row.subtype, row.title, row.year, row.imdb_id, row.kinopoisk_id,
    row.rating_percentage, row.rating_votes, row.finished, row.created_at, row.updated_at, raw, at, at));
  // A Kinopoisk id nobody fetched yet: queued for the Kinopoisk run (src/kinopoisk.js).
  for (const { row } of changed) {
    if (!row.kinopoisk_id) continue;
    statements.push(db.prepare(
      `INSERT OR IGNORE INTO kp_fetch (kinopoisk_id, kinopub_id, state, attempts, next_at)
       VALUES (?, ?, 'queued', 0, ?)`,
    ).bind(row.kinopoisk_id, row.id, at));
  }
  for (let index = 0; index < statements.length; index += 50) await db.batch(statements.slice(index, index + 50));
  await linkTitles(db, changed.map(({ row }) => itemEntry(row)));
  return { changed: changed.length, added: changed.filter(({ row }) => !known.has(row.id)).length };
}

// ── the run ───────────────────────────────────────────────────────────────────

/** First pass's watermark, unix seconds. */
export function since(env) {
  if (env?.KINOPUB_SINCE === "all") return 0;
  const at = Date.parse(env?.KINOPUB_SINCE || SINCE);
  return Number.isFinite(at) ? Math.floor(at / 1000) : Math.floor(Date.parse(SINCE) / 1000);
}

export function quietHour(time) {
  const hour = (new Date(time).getUTCHours() + UTC_OFFSET_HOURS + 24) % 24;
  return hour >= QUIET_FROM && hour < QUIET_TO;
}

/**
 * One scheduled run. `force` (admin) skips the night pause and the dice. `random` and
 * `pause` are injectable for tests.
 */
export async function pollKinopub(env, scheduledTime = Date.now(), { force = false, random = Math.random, pause = sleep } = {}) {
  const db = env?.CATALOG;
  if (!db) return { skipped: "no CATALOG" };
  await ready(db);
  const report = await finishPending(env);
  let token = await readToken(db);
  if (!token?.access_token && !(force ? false : quietHour(scheduledTime))) {
    const auto = await autoActivate(env, { pause }).catch((error) => ({ auto: `error: ${error?.message || error}` }));
    if (auto) Object.assign(report, auto);
    token = await readToken(db);
  }
  if (!token?.access_token) return { ...report, skipped: token?.dead ? `session dead: ${token.reason}` : "no session" };
  if (env.KINOPUB_POLL === "off" && !force) return { ...report, skipped: "off" };
  if (!force && quietHour(scheduledTime)) return { ...report, skipped: "night" };
  if (!force && random() < SKIP_CHANCE) return { ...report, skipped: "dice" };

  const budget = Number(env.KINOPUB_DAILY_REQUESTS) || DAILY_REQUESTS;
  const today = Number(await readState(db, dayKey(scheduledTime))) || 0;
  const room = Math.min(Number(env.KINOPUB_PAGES_PER_RUN) || PAGES_PER_RUN, budget - today);
  if (room <= 0) return { ...report, skipped: "daily cap" };

  const cursor = Number(await readState(db, TYPE_CURSOR_KEY)) || 0;
  const type = TYPES[cursor % TYPES.length];
  const pass = (await readJSON(db, progressKey(type))) || { watermark: since(env), page: 1, top: 0 };
  const out = { ...report, type, pages: [] };
  let asked = 0;
  let passDone = false;
  try {
    for (let step = 0; step < room && !passDone; step++) {
      if (step > 0) await pause(2000 + Math.floor(random() * 5000));
      asked += 1;
      const { body, slowDown } = await kinopubGet(env, "/v1/items", {
        type, sort: "-updated", perpage: String(PER_PAGE), page: String(pass.page),
      });
      const items = Array.isArray(body?.items) ? body.items : [];
      const stored = await storeItems(db, items);
      const stamps = items.map((item) => Number(item.updated_at) || 0);
      pass.top = Math.max(pass.top || 0, ...stamps, 0);
      const total = Number(body?.pagination?.total) || 0;
      out.pages.push({ page: pass.page, items: items.length, ...stored });
      // Reached what the previous pass already saw, or the last page: the pass is over.
      if (!items.length || stamps.some((stamp) => stamp && stamp <= pass.watermark) || (total && pass.page >= total)) {
        passDone = true;
      } else {
        pass.page += 1;
      }
      if (slowDown) { out.stopped = "rate limit headroom"; break; }
    }
  } catch (error) {
    out.error = error?.message || String(error);
    if (error instanceof KinopubAuthError) out.stopped = "auth";
    else if (error instanceof RateLimited) out.stopped = "429";
  }
  if (passDone) {
    out.pass_done = true;
    await writeState(db, progressKey(type), JSON.stringify({ watermark: pass.top, page: 1, top: 0, done_at: nowISO() }));
  } else {
    await writeState(db, progressKey(type), JSON.stringify(pass));
  }
  // Next type next run: every type's first pass moves at the same pace.
  await writeState(db, TYPE_CURSOR_KEY, (cursor + 1) % TYPES.length);
  if (asked) await writeState(db, dayKey(scheduledTime), today + asked, 2 * 86400);
  await writeState(db, LAST_RUN_KEY, JSON.stringify({ at: nowISO(), ...out }), 14 * 86400);
  return out;
}

async function finishPending(env) {
  try {
    const result = await finishActivation(env);
    return result.state === "none" ? {} : { activation: result.state };
  } catch (error) {
    return { activation: `error: ${error?.message || error}` };
  }
}

/** Admin: what the session and the passes look like. Never returns a token. */
export async function sessionStatus(env) {
  const db = env.CATALOG;
  await ready(db);
  const activation = await finishActivation(env).catch((error) => ({ state: `error: ${error?.message || error}` }));
  const token = await readToken(db);
  const passes = {};
  for (const type of TYPES) passes[type] = await readJSON(db, progressKey(type));
  const count = await db.prepare("SELECT COUNT(*) AS n, MAX(id) AS max_id FROM kinopub_item").first();
  return {
    activation,
    session: !token ? "none" : token.dead ? { dead: true, reason: token.reason, at: token.at }
      : { expires_at: token.expires_at, refreshed_at: token.refreshed_at, activated_at: token.activated_at, named: token.notified },
    requests_today: Number(await readState(db, dayKey(Date.now()))) || 0,
    items: count?.n || 0, max_id: count?.max_id || null,
    passes,
    last_run: await readJSON(db, LAST_RUN_KEY),
  };
}

export async function forgetSession(env) {
  const db = env.CATALOG;
  await writeState(db, TOKEN_KEY, "", 1);
  await writeState(db, DEVICE_KEY, "", 1);
  await writeState(db, AUTO_KEY, "", 1);
  return { ok: true };
}
