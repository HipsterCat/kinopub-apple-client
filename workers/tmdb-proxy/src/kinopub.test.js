import assert from "node:assert/strict";
import { afterEach, beforeEach, test } from "node:test";
import { d1 } from "./d1.testing.js";
import { ensureSchema, resetSchemaForTests, writeState } from "./kinopoisk.js";
import {
  imdbKey, kinopubGet, pollKinopub, quietHour, readToken, sessionStatus, startActivation, storeItems,
} from "./kinopub.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });
beforeEach(() => resetSchemaForTests());

function reply(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", ...headers } });
}

// 12:00 in Dubai: not a quiet hour.
const NOON = Date.parse("2026-11-29T08:00:00Z");
const noDice = { random: () => 0.9, pause: async () => {} };

async function withSession(db, token = {}) {
  await ensureSchema(db);
  await writeState(db, "kinopub:token", JSON.stringify({
    access_token: "A1", refresh_token: "R1", expires_at: new Date(Date.now() + 20 * 3600e3).toISOString(), ...token,
  }));
}

function item(id, updated, extra = {}) {
  return { id, type: "movie", title: `Фильм ${id} / Film ${id}`, year: 2026, imdb: 133090 + id, kinopoisk: 1000 + id,
           rating_percentage: 90, rating_votes: 10, updated_at: updated, created_at: updated, ...extra };
}

test("imdb ids are written the way the cards hold them", () => {
  assert.equal(imdbKey(133093), "tt0133093");
  assert.equal(imdbKey("tt1234567"), "tt1234567");
  assert.equal(imdbKey(0), null);
  assert.equal(imdbKey(null), null);
});

test("quiet hours are Dubai's night", () => {
  assert.equal(quietHour(Date.parse("2026-11-29T22:00:00Z")), true); // 02:00
  assert.equal(quietHour(Date.parse("2026-11-29T04:00:00Z")), false); // 08:00
  assert.equal(quietHour(NOON), false);
});

test("activation: device code, then the token on the next look, device named", async () => {
  const db = d1();
  const calls = [];
  let entered = false;
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), init });
    const u = new URL(url);
    if (u.pathname === "/oauth2/device" && u.searchParams.get("grant_type") === "device_code") {
      return reply({ code: "C", user_code: "ABC123", verification_uri: "https://kino.pub/device", expires_in: 600, interval: 5 });
    }
    if (u.pathname === "/oauth2/device") {
      return entered ? reply({ access_token: "A1", refresh_token: "R1", expires_in: 86400 })
        : reply({ error: "authorization_pending" }, 400);
    }
    if (u.pathname === "/v1/device/notify") return reply({ status: 200 });
    throw new Error(`unexpected ${url}`);
  };
  const env = { CATALOG: db };
  const started = await startActivation(env, { title: "Kitchen TV" });
  assert.equal(started.user_code, "ABC123");
  assert.equal(new URL(calls[0].url).searchParams.get("client_id"), "xbmc");
  assert.equal((await sessionStatus(env)).activation.state, "pending");
  entered = true;
  const status = await sessionStatus(env);
  assert.equal(status.activation.state, "activated");
  assert.equal(status.session.named, true);
  assert.equal(JSON.stringify(status).includes("A1"), false, "the token never leaves the worker");
  const notify = calls.find((call) => call.url.endsWith("/v1/device/notify"));
  assert.equal(new URLSearchParams(notify.init.body).get("title"), "Kitchen TV");
  assert.equal((await readToken(db)).refresh_token, "R1");
});

test("items: new and changed rows only, ids into titles, Kinopoisk id queued", async () => {
  const db = d1();
  const env = { CATALOG: db };
  await withSession(db);
  await sessionStatus(env); // schema
  const first = await storeItems(db, [item(1, 100), item(2, 100)]);
  assert.deepEqual(first, { changed: 2, added: 2 });
  assert.deepEqual(await storeItems(db, [item(1, 100), item(2, 100)]), { changed: 0, added: 0 });
  assert.deepEqual(await storeItems(db, [item(1, 200)]), { changed: 1, added: 0 });
  const keys = db.sqlite.prepare("SELECT source, value FROM title_key ORDER BY source, value").all();
  assert.deepEqual(keys.map((row) => `${row.source}:${row.value}`),
    ["imdb:tt0133091", "imdb:tt0133092", "kinopoisk:1001", "kinopoisk:1002", "kinopub:1", "kinopub:2"]);
  const score = db.sqlite.prepare("SELECT source, value, votes FROM title_score").all();
  assert.deepEqual(score.map((row) => row.source), ["kinopub", "kinopub"]);
  const queued = db.sqlite.prepare("SELECT kinopoisk_id, state FROM kp_fetch ORDER BY kinopoisk_id").all();
  assert.deepEqual(queued.map((row) => [row.kinopoisk_id, row.state]), [[1001, "queued"], [1002, "queued"]]);
});

test("a pass walks pages until it reaches the previous pass, then the next type", async () => {
  const db = d1();
  const env = { CATALOG: db, KINOPUB_SINCE: "all" };
  await withSession(db);
  const pages = { 1: [item(5, 500), item(4, 400)], 2: [item(3, 300), item(2, 200)], 3: [item(1, 100)] };
  const asked = [];
  globalThis.fetch = async (url, init) => {
    const u = new URL(url);
    assert.equal(init.headers.Authorization, "Bearer A1");
    assert.match(init.headers["User-Agent"], /CFNetwork/);
    asked.push(`${u.searchParams.get("type")}:${u.searchParams.get("page")}`);
    const page = Number(u.searchParams.get("page"));
    return reply({ items: u.searchParams.get("type") === "movie" ? pages[page] || [] : [], pagination: { total: 3 } });
  };
  const one = await pollKinopub(env, NOON, noDice);
  assert.equal(one.type, "movie");
  assert.equal(one.pass_done, undefined);
  const two = await pollKinopub(env, NOON, noDice); // serial: empty, done
  assert.equal(two.type, "serial");
  for (let index = 0; index < 5; index++) await pollKinopub(env, NOON, noDice);
  const back = await pollKinopub(env, NOON, noDice); // movie again, page 3 = last
  assert.equal(back.type, "movie");
  assert.equal(back.pass_done, true);
  assert.deepEqual(asked.filter((entry) => entry.startsWith("movie")), ["movie:1", "movie:2", "movie:3"]);
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) AS n FROM kinopub_item").get().n, 5);

  // Next pass: one new item on top, page 1 reaches item 5 (watermark 500) and stops.
  pages[1] = [item(6, 600), item(5, 500)];
  for (let index = 0; index < 6; index++) await pollKinopub(env, NOON, noDice);
  const again = await pollKinopub(env, NOON, noDice);
  assert.equal(again.type, "movie");
  assert.equal(again.pass_done, true);
  assert.equal(again.pages.length, 1);
  assert.equal(again.pages[0].added, 1);
});

test("the first pass stops at KINOPUB_SINCE: older titles are already in D1", async () => {
  const db = d1();
  const env = { CATALOG: db };
  await withSession(db);
  const old = Date.parse("2026-10-01T00:00:00Z") / 1000;
  const fresh = Date.parse("2026-11-20T00:00:00Z") / 1000;
  globalThis.fetch = async () => reply({ items: [item(2, fresh), item(1, old)], pagination: { total: 600 } });
  const report = await pollKinopub(env, NOON, noDice);
  assert.equal(report.pass_done, true);
  assert.equal(report.pages.length, 1);
});

test("night, dice and the daily cap ask nothing", async () => {
  const db = d1();
  const env = { CATALOG: db, KINOPUB_DAILY_REQUESTS: "1" };
  await withSession(db);
  globalThis.fetch = async () => reply({ items: [item(1, 1)], pagination: { total: 9 } });
  assert.equal((await pollKinopub(env, Date.parse("2026-11-29T22:00:00Z"), noDice)).skipped, "night");
  assert.equal((await pollKinopub(env, NOON, { random: () => 0.1, pause: async () => {} })).skipped, "dice");
  assert.equal((await pollKinopub(env, NOON, noDice)).pages.length, 1);
  assert.equal((await pollKinopub(env, NOON, noDice)).skipped, "daily cap");
});

test("401: one refresh, the rotated pair stored, the request repeated", async () => {
  const db = d1();
  const env = { CATALOG: db };
  await withSession(db);
  await sessionStatus(env); // schema
  const seen = [];
  globalThis.fetch = async (url, init) => {
    const u = new URL(url);
    if (u.pathname === "/oauth2/token") {
      const body = new URLSearchParams(init.body);
      assert.equal(body.get("refresh_token"), "R1");
      assert.equal(body.get("grant_type"), "refresh_token");
      return reply({ access_token: "A2", refresh_token: "R2", expires_in: 86400 });
    }
    seen.push(init.headers.Authorization);
    return init.headers.Authorization === "Bearer A1" ? reply({ error: "expired" }, 401) : reply({ ok: 1 });
  };
  const { body } = await kinopubGet(env, "/v1/items", { type: "movie" });
  assert.deepEqual(body, { ok: 1 });
  assert.deepEqual(seen, ["Bearer A1", "Bearer A2"]);
  const token = await readToken(db);
  assert.equal(token.refresh_token, "R2");
  assert.equal(db.sqlite.prepare("SELECT COUNT(*) AS n FROM worker_state WHERE key = 'kinopub:lock'").get().n, 0);
});

test("a token close to expiry is refreshed before use; a refused refresh ends the session", async () => {
  const db = d1();
  const env = { CATALOG: db };
  await withSession(db, { expires_at: new Date(Date.now() + 3600e3).toISOString() });
  await sessionStatus(env);
  globalThis.fetch = async (url) => {
    if (new URL(url).pathname === "/oauth2/token") return reply({ error: "invalid_grant" }, 400);
    throw new Error("must not ask with a dying token");
  };
  const report = await pollKinopub(env, NOON, noDice);
  assert.equal(report.stopped, "auth");
  assert.equal((await readToken(db)).dead, true);
  assert.match((await pollKinopub(env, NOON, noDice)).skipped, /session dead/);
});

test("a 5xx on refresh keeps the session", async () => {
  const db = d1();
  const env = { CATALOG: db };
  await withSession(db, { expires_at: new Date(Date.now() + 3600e3).toISOString() });
  await sessionStatus(env);
  globalThis.fetch = async (url) => (new URL(url).pathname === "/oauth2/token"
    ? reply({}, 502) : reply({ items: [], pagination: { total: 1 } }));
  const report = await pollKinopub(env, NOON, noDice);
  assert.equal(report.error, undefined);
  assert.equal((await readToken(db)).refresh_token, "R1");
});

test("with KINOPUB_LOGIN a run with no session activates by itself, once in 12 h", async () => {
  const db = d1();
  await ensureSchema(db);
  const env = { CATALOG: db, KINOPUB_LOGIN: "me", KINOPUB_PASSWORD: "pw" };
  let confirmed = null;
  let codes = 0;
  globalThis.fetch = async (url) => {
    const u = new URL(url);
    if (u.pathname === "/oauth2/device" && u.searchParams.get("grant_type") === "device_code") {
      codes += 1;
      return reply({ code: "C", user_code: "XYZ", verification_uri: "https://kino.pub/device", expires_in: 600, interval: 1 });
    }
    if (u.pathname === "/oauth2/device") {
      return confirmed ? reply({ access_token: "A9", refresh_token: "R9", expires_in: 86400 }) : reply({ error: "authorization_pending" }, 400);
    }
    if (u.pathname === "/v1/device/notify") return reply({ status: 200 });
    return reply({ items: [], pagination: { total: 1 } });
  };
  // The site step is a stand-in here; src/kinopubweb.test.js covers the page flow.
  const { startActivation: start } = await import("./kinopub.js");
  const result = await start(env, {}, {
    pause: async () => {},
    confirmImpl: async (_env, code) => { confirmed = code; return { ok: true, steps: [] }; },
  });
  assert.equal(confirmed, "XYZ");
  assert.equal(result.activation, "activated");
  assert.equal((await readToken(db)).access_token, "A9");

  // Session gone → the cron tries once, then waits 12 h.
  await writeState(db, "kinopub:token", JSON.stringify({ dead: true, reason: "invalid_grant" }));
  await writeState(db, "kinopub:auto", "", 1);
  confirmed = null;
  const first = await pollKinopub(env, NOON, noDice);
  assert.ok(first.auto, "tried");
  const before = codes;
  await pollKinopub(env, NOON, noDice);
  assert.equal(codes, before, "not again within 12 h");
});
