import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { authorizeURL, handleShikimoriAuth } from "./shikimoriauth.js";

const originalFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = originalFetch; });

function env() {
  const docs = {};
  return {
    SHIKIMORI_CLIENT_ID: "cid", SHIKIMORI_CLIENT_SECRET: "sec",
    DOCUMENTS: {
      docs,
      async get(key, opts) { const v = docs[key]; return v == null ? null : opts?.type === "json" ? JSON.parse(v) : v; },
      async put(key, value) { docs[key] = value; },
      async delete(key) { delete docs[key]; },
    },
  };
}
const call = (e, path, init = {}) => handleShikimoriAuth(new Request(`https://w${path}`, init), e);

test("pin → go → callback → poll hands the tokens over once", async () => {
  const e = env();
  const pin = await (await call(e, "/oauth/shikimori/pin", { method: "POST" })).json();
  assert.match(pin.code, /^[A-Z2-9]{6}$/);
  assert.equal(pin.url, `https://w/oauth/shikimori/go/${pin.code}`);
  assert.equal((await call(e, `/oauth/shikimori/pin/${pin.code}`)).status, 202);

  const go = await call(e, `/oauth/shikimori/go/${pin.code}`);
  assert.equal(go.status, 302);
  const target = new URL(go.headers.get("location"));
  assert.equal(target.searchParams.get("redirect_uri"), "https://w/oauth/shikimori");
  assert.equal(target.searchParams.get("state"), pin.code);

  globalThis.fetch = async (url, init) => {
    assert.equal(init.headers["User-Agent"], "Piratic");
    assert.match(init.body, /client_secret=sec/);
    assert.match(init.body, /code=abc/);
    return new Response(JSON.stringify({ access_token: "A", refresh_token: "R", expires_in: 86400, created_at: 1 }));
  };
  assert.equal((await call(e, `/oauth/shikimori?code=abc&state=${pin.code}`)).status, 200);
  const tokens = await (await call(e, `/oauth/shikimori/pin/${pin.code}`)).json();
  assert.equal(tokens.access_token, "A");
  assert.equal((await call(e, `/oauth/shikimori/pin/${pin.code}`)).status, 404);
});

test("unknown pin and missing secrets", async () => {
  assert.equal((await call(env(), "/oauth/shikimori/go/ZZZZZZ")).status, 404);
  const bare = env(); delete bare.SHIKIMORI_CLIENT_SECRET;
  assert.equal((await call(bare, "/oauth/shikimori/pin", { method: "POST" })).status, 503);
  assert.match(authorizeURL("c", "https://w/oauth/shikimori", "ABCDEF"), /scope=user_rates/);
});
